#!/bin/sh
# dns-setup.sh - 通用 DNS 配置工具
# 版本：2.8.0
# 自动从 AKDNS 官方脚本读取节点；每协议默认测速 3 次（分批并发）
# 支持 Alpine/openrc、Debian/Ubuntu/systemd，防止 DHCP 覆盖 resolv.conf
# v2.2.0 新增：验证失败自动回滚、手动输入 IPv4 校验、并发测速、unbound.conf 一并还原

VERSION="2.8.0"
AKDNS_URL="https://raw.githubusercontent.com/akile-network/aktools/refs/heads/main/akdns.sh"
UNBOUND_CONF="/etc/unbound/unbound.conf"
BACKUP_DIR="/var/lib/dns-setup/backup"
MANAGED_MARKER="/etc/dns-setup-managed"
RESOLV_LINK_SAVE="/var/lib/dns-setup/resolv.link"
PRE_STATE_DIR=""
ROLLBACK_NEEDED=0
CLEANUP_TMP=""
DRY_RUN=0
ASSUME_YES=0
NODE_CACHE="/var/lib/dns-setup/nodes.cache"
BACKUP_KEEP="${BACKUP_KEEP:-10}"
# 以下各项可由环境变量覆盖，便于 CDN/故障转移等场景调优：
#   CACHE_MIN_TTL  —— 强制最小缓存时间。CDN 调度/DDNS 场景应调小（如 60）。
#   SCAN_TIMEOUT   —— 单次探测超时秒数。繁忙 VPS 上 1s 容易把好节点判死。
#   SCAN_COUNT     —— 每个节点每协议采样次数。2 次取平均噪声偏大。
TEST_DOMAIN="${TEST_DOMAIN:-www.google.com}"
CACHE_MIN_TTL="${CACHE_MIN_TTL:-0}"
COUNT="${SCAN_COUNT:-3}"
TIMEOUT="${SCAN_TIMEOUT:-1}"
DNS_LIST=""
PROTOCOL=auto
MANUAL=''
SHOW_DIFF=0
BENCH=0
MSG_MB=4
RR_MB=8

memory_mb() {
    # Take the lowest visible host / cgroup v1 / v2 limit.
    {
        awk '/^MemTotal:/{print $2*1024}' /proc/meminfo 2>/dev/null
        for family in v2 v1; do
            if [ "$family" = v2 ]; then
                base=/sys/fs/cgroup; name=memory.max
                rel=$(awk -F: '$1==0 {print $3; exit}' /proc/self/cgroup 2>/dev/null)
            else
                base=/sys/fs/cgroup/memory; name=memory.limit_in_bytes
                rel=$(awk -F: '$2 ~ /(^|,)memory(,|$)/ {print $3; exit}' /proc/self/cgroup 2>/dev/null)
            fi
            case "$rel" in *..*) rel='';; esac
            dir=$base${rel%/}
            while :; do
                if [ -r "$dir/$name" ]; then cat "$dir/$name"; fi
                [ "$dir" != "$base" ] || break
                dir=${dir%/*}
            done
        done
    } | awk '$1+0>0 && (!m || $1+0<m){m=$1+0} END{print (m ? int(m/1048576) : 256)}'
}

resource_profile() {
    if [ "$1" -le 256 ]; then MSG_MB=2; default_jobs=4
    elif [ "$1" -le 512 ]; then MSG_MB=4; default_jobs=6
    elif [ "$1" -le 1024 ]; then MSG_MB=8; default_jobs=6
    else MSG_MB=16; default_jobs=8; fi
    RR_MB=$((MSG_MB*2))
    SCAN_PARALLEL=${SCAN_PARALLEL:-$default_jobs}
}

G='\033[0;32m'
Y='\033[1;33m'
R='\033[0;31m'
C='\033[0;36m'
N='\033[0m'

ok() { printf "${G}[成功]${N} %s\n" "$*"; }
info() { printf "${C}[信息]${N} %s\n" "$*"; }
warn() { printf "${Y}[警告]${N} %s\n" "$*"; }
err() { printf "${R}[错误]${N} %s\n" "$*"; }
pause() { printf "\n按回车键返回菜单..."; read -r _dummy; }

require_root() {
    if [ "$(id -u)" -ne 0 ]; then
        err "需要 root 权限运行，请使用 sudo 或切换到 root 用户。"
        exit 1
    fi
}

ask_yes() {
    read -r answer || return 1
    case "$answer" in y|Y|yes|YES) return 0;; *) return 1;; esac
}

require_tty() {
    # 交互菜单依赖 stdin，非终端环境（curl | sh）下会无限循环刷屏
    if [ ! -t 0 ]; then
        err "当前不是交互式终端，请使用命令行参数：--auto / --status / --restore"
        exit 2
    fi
}

detect_system() {
    if [ -f /etc/alpine-release ]; then
        OS="Alpine Linux"
        INIT="openrc"
    elif [ -f /etc/debian_version ]; then
        OS="Debian/Ubuntu"
        INIT="systemd"
    else
        OS="其他 Linux"
        INIT="unknown"
    fi
}


missing_deps() {
    for dep in unbound unbound-checkconf dig; do
        command -v "$dep" >/dev/null 2>&1 || echo "$dep"
    done
    [ -n "$MANUAL" ] || command -v wget >/dev/null 2>&1 || command -v curl >/dev/null 2>&1 || echo 'wget/curl'
}
install_deps() {
    case "$INIT" in
        openrc) apk add --no-cache unbound bind-tools curl ;;
        systemd) apt-get update -qq && apt-get install -y unbound dnsutils curl ;;
        *) return 1 ;;
    esac
}
ensure_deps() {
    missing=$(missing_deps)
    [ -n "$missing" ] || return 0
    warn "缺少依赖：$missing"
    if [ "$DRY_RUN" = 1 ]; then err '预演不装包，无法完成测速或配置校验。'; return 1; fi
    if [ "$ASSUME_YES" != 1 ]; then
        printf '是否现在安装？[y/N] '
        read -r reply || return 1
        case "$reply" in y|Y|yes|YES) ;; *) return 1;; esac
    fi
    ROLLBACK_NEEDED=1
    install_deps && [ -z "$(missing_deps)" ]
}

RAW_HOST="raw.githubusercontent.com"
RAW_IP_CACHE="/var/lib/dns-setup/raw_ip"

fetch_by_ip() {
    # DNS 已经坏了的时候，还需要下载 AKDNS 脚本才能修 DNS（鸡生蛋）。
    # 这里用公共解析器直接拿 raw.githubusercontent.com 的 IP 绕过本机 DNS。
    host="$1"
    url="$2"
    output="$3"
    ip=""
    for resolver in 1.1.1.1 8.8.8.8 9.9.9.9; do
        ip=$(dig +short +time=3 +tries=1 @$resolver "$host" A 2>/dev/null |
            grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' | head -1)
        [ -n "$ip" ] && break
    done
    if [ -z "$ip" ] && [ -f "$RAW_IP_CACHE" ]; then
        ip=$(cat "$RAW_IP_CACHE" 2>/dev/null | head -1)
    fi
    [ -n "$ip" ] || return 1
    if curl -fsSL --max-time 20 --resolve "$host:443:$ip" "$url" -o "$output" 2>/dev/null && [ -s "$output" ]; then
        if [ "$DRY_RUN" = 0 ]; then printf '%s\n' "$ip" > "$RAW_IP_CACHE" || :; fi
        return 0
    fi
    rm -f "$output"
    return 1
}

download_text() {
    output="$1"
    if command -v wget >/dev/null 2>&1; then
        wget -q -T 15 -O "$output" "$AKDNS_URL" && return 0
    fi
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --max-time 20 "$AKDNS_URL" -o "$output" && return 0
    fi
    # 常规下载失败（多半是本机 DNS 已断），走 IP 直连兜底
    info "常规下载失败，尝试绕过本机 DNS 直连获取..."
    fetch_by_ip "$RAW_HOST" "$AKDNS_URL" "$output"
}


normalize_nodes() {
    awk '{for(i=1;i<=NF;i++) {ip=$i; if(split(ip,a,".")!=4) continue; good=1;
        for(j=1;j<=4;j++) if(a[j]!~/^[0-9]+$/ || length(a[j])>3 || a[j]+0>255) good=0;
        if(good && !seen[ip]++ && count++<64) print ip}}'
}
load_akdns_nodes() {
    DNS_LIST=''
    akdns_file=$RUN_DIR/akdns
    if download_text "$akdns_file"; then
        DNS_LIST=$(sed -n '/^DNS_LIST=(/,/^)/p' "$akdns_file" | tr '"' ' ' | normalize_nodes)
    fi
    if [ -z "$DNS_LIST" ]; then
        if [ -s "$NODE_CACHE" ]; then
            DNS_LIST=$(normalize_nodes < "$NODE_CACHE")
            warn "下载或解析失败，使用上次缓存，更新时间：$(date -r "$NODE_CACHE" 2>/dev/null || echo unknown)"
            if find "$NODE_CACHE" -mtime +6 2>/dev/null | grep -q .; then warn '缓存超过 7 天，将重新测速。'; fi
        fi
        [ -n "$DNS_LIST" ] || { err '无有效缓存，请通过菜单手工配置。'; return 1; }
    elif [ "$DRY_RUN" != 1 ]; then
        printf '%s\n' "$DNS_LIST" > "$NODE_CACHE.new" && mv -f "$NODE_CACHE.new" "$NODE_CACHE" || warn '节点缓存更新失败'
    fi
    return 0
}

valid_ip6() {
    # 严格校验 IPv6：必须是 8 组 hex（允许 :: 压缩一次），或 IPv4 映射地址。
    # 旧实现 ^[0-9A-Fa-f:]+$ 会放行 ":::::"、"12345::" 这类非法地址。
    case "$1" in
        ::ffff:*.*) valid_ip "${1#::ffff:}"; return $? ;;
        *:::*|:[!:]*|*[!:]:) return 1 ;;
        *:*) ;;
        *) return 1 ;;
    esac
    # 注意：Alpine 的 /bin/sh 配 busybox awk，没有 rindex()。
    # 这里只用 split / length / index / sub 这些 POSIX 基础能力实现。
    printf '%s\n' "$1" | awk '
        {
            s = $0
            if (s ~ /[^0-9A-Fa-f:]/) exit 1
            n = split(s, g, ":")
            cnt = 0
            for (i = 1; i <= n; i++) {
                if (g[i] == "") continue
                if (length(g[i]) > 4) exit 1
                if (g[i] !~ /^[0-9A-Fa-f]+$/) exit 1
                cnt++
            }
            if (s ~ /::/) {
                # 剥离第一处 :: 之前的部分，剩下部分不得再含 ::
                t = s
                p = index(t, "::")
                t = substr(t, p + 2)
                if (t ~ /::/) exit 1
                if (cnt > 7) exit 1
                exit 0
            }
            if (cnt != 8) exit 1
            exit 0
        }'
}

valid_ip() {
    # 校验 IPv4：4 段数字，每段 0-255
    printf '%s\n' "$1" | awk -F. '
        NF==4 { ok=1; for(i=1;i<=4;i++){ if($i !~ /^[0-9]+$/ || length($i)>3 || $i+0 < 0 || $i+0 > 255) ok=0 } }
        END { exit (ok==1) ? 0 : 1 }
    '
}

measure_dns() {
    sum=0; valid=0; i=0
    # +notcp alone can silently retry truncated answers over TCP.
    if [ "$2" = +notcp ]; then set -- "$1" +notcp +ignore; fi
    while [ "$i" -lt "$COUNT" ]; do
        query_time=$(dig -r "@$1" "$TEST_DOMAIN" A "$2" ${3:+"$3"} +stats +time="$TIMEOUT" +tries=1 2>/dev/null |
            awk '/status: NOERROR,/{ok=1} /ANSWER: [1-9]/{answer=1}
                 /flags:.*[ ;]tc[ ;]/{truncated=1}
                 /Query time:/{if(ok && answer && !truncated) print $4}')
        case "$query_time" in ''|*[!0-9]*) ;; *) sum=$((sum+query_time)); valid=$((valid+1));; esac
        i=$((i+1))
    done
    if [ "$valid" -gt 0 ]; then printf '%d %d\n' "$valid" "$((sum/valid))"; else echo '0 0'; fi
}

rank_dns() {
    # Compare both protocols globally. Only break exact ties in favour of UDP.
    awk -v proto="${PROTOCOL:-auto}" '
        $2>0 && proto!="tcp" {print $2,$3,0,"udp",$1}
        $4>0 && proto!="udp" {print $4,$5,1,"tcp",$1}' "$1" |
        LC_ALL=C sort -k1,1nr -k2,2n -k3,3n -k5,5 > "$RUN_DIR/ranking" || return 1
    if ! read -r hits ms _tie CHOSEN_PROTO CHOSEN_SERVER < "$RUN_DIR/ranking"; then
        err '所选协议无可用节点'; return 1
    fi
    BACKUP_SERVERS=$(awk -v p="$CHOSEN_PROTO" -v c="$COUNT" -v first="$CHOSEN_SERVER" '
        $4==p && $5!=first && 2*$1>c && !seen[$5]++ {print $5; if(++n==3) exit}' "$RUN_DIR/ranking")
    ok "按成功率、延迟、同分优先 UDP：$CHOSEN_SERVER ($CHOSEN_PROTO) $hits/$COUNT ${ms}ms"
    if [ $((hits*2)) -le "$COUNT" ]; then warn '最佳节点成功率不超过一半，请检查网络。'; fi
}

scan_dns() {
    scan_file="$RUN_DIR/scan"
    : > "$scan_file" || return 1
    batch=0
    for dns in $DNS_LIST; do
        (
            udp=$(measure_dns "$dns" +notcp)
            tcp=$(measure_dns "$dns" +tcp)
            printf '%s %s %s\n' "$dns" "$udp" "$tcp" >> "$scan_file"
        ) &
        batch=$((batch+1))
        if [ "$batch" -ge "${SCAN_PARALLEL:-6}" ]; then wait; batch=0; fi
    done
    wait
    awk -v c="$COUNT" '{printf "%s  UDP %d/%d %dms  TCP %d/%d %dms\n",$1,$2,c,$3,$4,c,$5}' "$scan_file"
    rank_dns "$scan_file"
}

write_unbound_conf() {
    servers="$1"
    proto="$2"
    if [ "$DRY_RUN" = 1 ]; then
        tmp_conf="$RUN_DIR/preview.conf"
    else
        mkdir -p "$(dirname "$UNBOUND_CONF")" || return 1
        tmp_conf="${UNBOUND_CONF}.tmp.$$"
    fi
    LOGFILE_LINES='    use-syslog: no'
    if [ "$DRY_RUN" = 0 ] && [ "$UNBOUND_CONF" = /etc/unbound/unbound.conf ] && id unbound >/dev/null 2>&1; then
        if [ ! -e /var/log/unbound.log ] && [ -d /var/log ]; then
            (umask 027; touch /var/log/unbound.log && chown unbound:unbound /var/log/unbound.log) || :
        fi
        if [ "$(stat -c %U /var/log/unbound.log 2>/dev/null)" = unbound ]; then
            LOGFILE_LINES='    logfile: "/var/log/unbound.log"
    log-time-ascii: yes
    use-syslog: no'
        fi
    fi
    CLEANUP_TMP="$tmp_conf"
    {
        do_ip6_line=no
        if printf '%s\n' "$servers" | grep -q ':'; then do_ip6_line=yes; fi
        cat <<CONF
server:
    interface: 127.0.0.1
    port: 53
    do-ip4: yes
    do-ip6: $do_ip6_line
    do-udp: yes
    do-tcp: yes
    access-control: 127.0.0.0/8 allow
    hide-identity: yes
    hide-version: yes
    prefetch: yes
    cache-min-ttl: $CACHE_MIN_TTL
    cache-max-ttl: 86400
    msg-cache-size: ${MSG_MB}m
    rrset-cache-size: ${RR_MB}m
    outgoing-num-tcp: 8
    infra-cache-min-rtt: 50
    infra-cache-max-rtt: 1000
    # 日志：verbosity 0 只记错误，日常几乎无输出，断线时拿不到线索；
    # 1 为运行信息级，足够排查且不会像 2+ 那样刷爆磁盘。
    verbosity: 1
$LOGFILE_LINES
    # 强化：拒绝无效域名与私有地址回显，降低被当成开放解析器的滥用风险。
    do-not-query-localhost: yes

forward-zone:
    name: "."
CONF
        if [ "$proto" = "tcp" ]; then
            printf '    forward-tcp-upstream: yes\n'
        fi
        # 首选节点写在最前，其余可用节点作为备用一并写入：
        # 单个上游节点随时可能下线，只配一条会在节点失效时
        # 造成本机 DNS 全面中断（unbound 仍显示 started 但解析全失败）。
        seen_dns=" "
        for dns in $PRIMARY_SERVER $servers ${BACKUP_SERVERS:-}; do
            case "$seen_dns" in
                *" $dns "*) continue ;;
            esac
            seen_dns="$seen_dns$dns "
            printf '    forward-addr: %s@53\n' "$dns"
        done
    } > "$tmp_conf" || return 1

    if ! unbound-checkconf "$tmp_conf" >/dev/null 2>&1; then
        err "unbound 配置检查失败（已放弃写入，原配置未动）："
        unbound-checkconf "$tmp_conf"
        rm -f "$tmp_conf"
        return 1
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        info "[dry-run] 将写入 $UNBOUND_CONF："
        if [ "$SHOW_DIFF" = 1 ]; then
            show_diff "$UNBOUND_CONF" "$tmp_conf" || return 1
        else
            sed 's/^/    | /' "$tmp_conf"
        fi
        rm -f "$tmp_conf"
        CLEANUP_TMP=""
        return 0
    fi
    if ! mv -f "$tmp_conf" "$UNBOUND_CONF" 2>/dev/null; then
        err "无法写入 $UNBOUND_CONF（原配置未动）。"
        rm -f "$tmp_conf"
        return 1
    fi
    CLEANUP_TMP=""
    ok "unbound 配置已生成，协议：$proto，上游：$servers"
}

unbound_running() {
    if [ "$INIT" = "openrc" ]; then
        rc-service unbound status 2>/dev/null | grep -q 'status: started'
    elif [ "$INIT" = "systemd" ]; then
        systemctl is-active --quiet unbound
    else
        return 1
    fi
}

restart_unbound() {
    if [ "$INIT" = "openrc" ]; then
        rc-service unbound restart >/dev/null 2>&1 ||
            rc-service unbound start >/dev/null 2>&1
        # OpenRC stale 状态下 restart 可能返回 0 但进程没起来，必须实测端口
        if ! unbound_running; then
            rc-service unbound stop >/dev/null 2>&1
            sleep 1
            rc-service unbound start >/dev/null 2>&1
        fi
        rc-update add unbound default >/dev/null 2>&1 || return 1
    elif [ "$INIT" = "systemd" ]; then
        systemctl enable unbound >/dev/null 2>&1 || return 1
        systemctl restart unbound >/dev/null 2>&1 || return 1
        if ! unbound_running; then
            systemctl stop unbound >/dev/null 2>&1
            sleep 1
            systemctl start unbound >/dev/null 2>&1
        fi
    else
        err "无法识别 init 系统，不能自动启动 unbound。"
        return 1
    fi

    if ! unbound_running; then
        err "unbound 未能进入运行状态。"
        return 1
    fi
    ok "unbound 已运行。"
}

write_resolv() {
    if [ "$DRY_RUN" -eq 1 ]; then
        info "[dry-run] 将写入 /etc/resolv.conf：nameserver 127.0.0.1"
        if [ -L /etc/resolv.conf ]; then
            info "[dry-run] 将把符号链接 -> $(readlink /etc/resolv.conf) 替换为实体文件"
        fi
        return 0
    fi
    if immutable; then chattr -i /etc/resolv.conf || return 1; fi

    search_lines=$(grep -E '^[[:space:]]*(search|domain)[[:space:]]+' /etc/resolv.conf 2>/dev/null || :)
    CLEANUP_TMP=/etc/resolv.conf.new.$$
    {
        printf 'nameserver 127.0.0.1\n' &&
        if [ -n "$search_lines" ]; then printf '%s\n' "$search_lines"; fi &&
        printf 'options timeout:1 attempts:2\n'
    } > "$CLEANUP_TMP" && mv -f "$CLEANUP_TMP" /etc/resolv.conf || return 1
    CLEANUP_TMP=''
    touch "$MANAGED_MARKER" || return 1
    return 0
}

protect_dhcp() {
    if [ "$DRY_RUN" -eq 1 ]; then
        info "[dry-run] 将执行 DHCP 防覆盖：chattr +i /etc/resolv.conf（若支持）"
        [ -f /usr/share/udhcpc/default.script ] &&
            info "[dry-run] 将插桩 /usr/share/udhcpc/default.script"
        command -v dhcpcd >/dev/null 2>&1 &&
            info "[dry-run] 将追加 /etc/dhcpcd.enter-hook"
        return 0
    fi
    changed=0

    # 容器缺少 CAP_LINUX_IMMUTABLE 时，chattr +i 可能返回 0 却没真正
    # 设置标志，必须用 lsattr 复核，否则会误报「已锁定」。
    immutable_ok=0
    if chattr +i /etc/resolv.conf 2>/dev/null; then
        if lsattr /etc/resolv.conf 2>/dev/null |
            awk '{print $1}' | grep -q 'i'; then
            immutable_ok=1
            ok "已锁定 /etc/resolv.conf，防止 DHCP 覆盖。"
            changed=1
        fi
    fi
    if [ "$immutable_ok" -eq 0 ]; then
        warn "当前环境不支持 chattr +i（容器权限受限），改由 DHCP 脚本保护。"
    fi

    udhcpc_script="/usr/share/udhcpc/default.script"
    if [ -f "$udhcpc_script" ]; then
        if ! grep -q 'DNS-SETUP-MANAGED' "$udhcpc_script"; then
            cp -p "$udhcpc_script" "${udhcpc_script}.dns-setup-bak" || return 1
            tmp="${udhcpc_script}.tmp.$$"
            in_func=0
            # 用 `|| [ -n "$line" ]` 兜住文件末尾无换行的情况，
            # 否则 while read 会丢掉最后一行（如 exit 0）。
            while IFS= read -r line || [ -n "$line" ]; do
                printf '%s\n' "$line"
                if echo "$line" | grep -q '^resolv_conf()'; then
                    in_func=1
                fi
                if [ "$in_func" -eq 1 ] && echo "$line" | grep -q '{'; then
                    printf '\t# DNS-SETUP-MANAGED: 跳过 DHCP DNS 覆盖\n'
                    printf '\t[ -f "%s" ] && return 0\n' "$MANAGED_MARKER"
                    in_func=0
                fi
            done < "$udhcpc_script" > "$tmp"
            if [ ! -s "$tmp" ]; then
                rm -f "$tmp"
                warn "udhcpc 脚本保护写入异常，已放弃修改。"
            else
                mv "$tmp" "$udhcpc_script"
            fi
            chmod +x "$udhcpc_script"
            ok "已保护 udhcpc default.script，续租时不会覆写 DNS。"
            changed=1
        else
            ok "udhcpc default.script 已经受到保护。"
            changed=1
        fi
    fi

    if command -v dhcpcd >/dev/null 2>&1 ||
        [ -x /sbin/dhcpcd ] || [ -x /usr/sbin/dhcpcd ]; then
        # dhcpcd-run-hooks 只加载三个位置：/etc/dhcpcd.enter-hook、
        # /usr/lib/dhcpcd/dhcpcd-hooks/*、/etc/dhcpcd.exit-hook。
        # enter-hook 最先被 source，在此屏蔽 resolv.conf 钩子即可阻止覆写。
        hook_file="/etc/dhcpcd.enter-hook"
        if [ -f "$hook_file" ] &&
            grep -q 'DNS-SETUP-MANAGED' "$hook_file"; then
            ok "dhcpcd enter-hook 已受保护。"
            changed=1
        elif {
            # 旧实现用 cat > 无条件 truncate /etc/dhcpcd.enter-hook。
            # 这是系统级共享钩子，其他软件（NetworkManager/云厂商 agent/
            # 自定义 hook）写在这里的内容会被静默清空。改为追加。
            if [ -s "$hook_file" ] && [ -n "$(tail -c 1 "$hook_file" 2>/dev/null)" ]; then
                printf '\n' >> "$hook_file"
            fi
            cat >> "$hook_file" <<HOOK
# DNS-SETUP-MANAGED-BEGIN
if [ -f "$MANAGED_MARKER" ]; then
    skip_hooks="\${skip_hooks:-} resolv.conf"
    make_resolv_conf() { :; }
    build_resolv_conf() { :; }
fi
# DNS-SETUP-MANAGED-END
HOOK
        }
        then
            chmod 644 "$hook_file" 2>/dev/null || true
            ok "已写入 dhcpcd 保护钩子：$hook_file"
            changed=1
        else
            warn "无法写入 $hook_file，跳过该项保护。"
        fi
    fi

    # 清理旧版本写错位置的残留（不被 dhcpcd 加载）
    rm -f /etc/dhcpcd.enter-hooks.d/50-dns-setup-protect 2>/dev/null || true
    rm -f /usr/lib/dhcpcd/dhcpcd-hooks.d/50-dns-setup-protect 2>/dev/null || true

    if [ "$INIT" = "systemd" ] &&
        systemctl is-active systemd-resolved >/dev/null 2>&1; then
        systemctl disable --now systemd-resolved >/dev/null 2>&1 || return 1
        ok "已停用 systemd-resolved，避免它覆盖 DNS。"
        changed=1
    fi

    # --- NetworkManager：自行编写 resolv.conf 时会绕过 /etc/resolv.conf ---
    # 必须用 drop-in 把 dns 设为 none，否则 NM 会把 DHCP 下发的 DNS 写回去。
    nm_dir="/etc/NetworkManager/conf.d"
    if [ -d /etc/NetworkManager ] || [ -d "$nm_dir" ]; then
        if mkdir -p "$nm_dir" 2>/dev/null; then
            if [ "$DRY_RUN" -eq 1 ]; then
                info "[dry-run] 将写入 $nm_dir/99-dns-setup.conf（dns=none）"
            else
                if cat > "$nm_dir/99-dns-setup.conf" <<NMCONF
# DNS-SETUP-MANAGED
[main]
dns=none
rc-manager=unmanaged
NMCONF
                then
                    ok "已配置 NetworkManager 不接管 DNS。"
                    changed=1
                    if command -v nmcli >/dev/null 2>&1; then
                        systemctl reload NetworkManager >/dev/null 2>&1 ||
                            systemctl reload NetworkManager >/dev/null 2>&1 || true
                    fi
                else
                    warn "无法写入 $nm_dir/99-dns-setup.conf。"
                fi
            fi
        fi
    fi

    # --- systemd-networkd：可能自带 static resolv.conf 生成 ---
    # 创建 drop-in 关闭 DNS 下发，保留 DHCP 本身工作。
    nd_dir="/etc/systemd/network"
    if [ "$INIT" = "systemd" ] &&
        (systemctl list-unit-files 2>/dev/null | grep -q 'systemd-networkd.service'); then
        if [ "$DRY_RUN" -eq 1 ]; then
            info "[dry-run] 将为 systemd-networkd 写入 drop-in（UseDNS=no）"
        else
            nd_changed=0
            for f in "$nd_dir"/*.network; do
                [ -f "$f" ] || continue
                if grep -q 'DNS-SETUP-MANAGED' "$f" 2>/dev/null; then
                    nd_changed=1
                    continue
                fi
                base=$(basename "$f")
                drop="$nd_dir/$base.d"
                if mkdir -p "$drop" 2>/dev/null && cat > "$drop/99-dns-setup.conf" <<'NDCONF'
# DNS-SETUP-MANAGED
[DHCPv4]
UseDNS=no
[DHCPv6]
UseDNS=no
[IPv6AcceptRA]
UseDNS=no
NDCONF
                then
                    nd_changed=1
                fi
            done
            if [ "$nd_changed" -eq 1 ]; then
                ok "已配置 systemd-networkd 不接管 DNS。"
                changed=1
                networkctl reload >/dev/null 2>&1 || true
            fi
        fi
    fi

    # --- openresolv / resolvconf：Debian/Alpine 上常见的 resolv.conf 代理 ---
    # 它们会在网络事件时重建 resolv.conf，必须把本机 unbound 告知它。
    rc_conf="/etc/resolvconf.conf"
    if command -v resolvconf >/dev/null 2>&1 || [ -d /etc/resolvconf ]; then
        if [ "$DRY_RUN" -eq 1 ]; then
            info "[dry-run] 将写入 $rc_conf（name_servers=127.0.0.1）"
        else
            if [ -f "$rc_conf" ] && grep -q 'DNS-SETUP-MANAGED' "$rc_conf" 2>/dev/null; then
                ok "resolvconf 已受保护。"
                changed=1
            else
                mkdir -p /etc 2>/dev/null || true
                if {
                    [ -s "$rc_conf" ] &&
                        [ -n "$(tail -c 1 "$rc_conf" 2>/dev/null)" ] &&
                        printf '
' >> "$rc_conf"
                    cat >> "$rc_conf" <<RCCONF
# DNS-SETUP-MANAGED
name_servers="127.0.0.1"
RCCONF
                } 2>/dev/null; then
                    ok "已配置 resolvconf 指向本机 unbound。"
                    changed=1
                else
                    warn "无法写入 $rc_conf。"
                fi
            fi
        fi
    fi

    [ "$changed" -eq 0 ] &&
        warn "没有发现可修改的 DHCP/DNS 管理器，仅完成 resolv.conf 写入。"
    return 0
}

STATE=/var/lib/dns-setup
BASE=$STATE/original
LOCK=$STATE/lock
LOCKED=0
PENDING=''

lock_write() {
    (umask 077; mkdir -p "$STATE") && chmod 700 "$STATE" || return 1
    if ! mkdir "$LOCK" 2>/dev/null; then
        err "已有写操作或遗留锁：$LOCK；请核实 pid 和事务快照后再处理。"
        return 1
    fi
    LOCKED=1
    echo "$$" > "$LOCK/pid" || return 1
}

immutable() {
    [ ! -L /etc/resolv.conf ] && lsattr /etc/resolv.conf 2>/dev/null | awk '{print $1}' | grep -q i
}

paths() {
    printf '%s\n' /etc/resolv.conf "$UNBOUND_CONF" "$MANAGED_MARKER" "$RESOLV_LINK_SAVE" \
        /etc/dhcpcd.enter-hook /etc/resolvconf.conf /usr/share/udhcpc/default.script \
        /usr/share/udhcpc/default.script.dns-setup-bak /etc/NetworkManager/conf.d/99-dns-setup.conf \
        /etc/dhcpcd.enter-hooks.d/50-dns-setup-protect /usr/lib/dhcpcd/dhcpcd-hooks.d/50-dns-setup-protect
    for net in /etc/systemd/network/*.network; do
        [ ! -f "$net" ] || printf '%s\n' "$net.d/99-dns-setup.conf"
    done
    for net in /etc/systemd/network/*.network.d/99-dns-setup.conf; do
        [ ! -f "$net" ] || printf '%s\n' "$net"
    done
}

save_pre_state() {
    PRE_STATE_DIR=$(mktemp -d "$STATE/txn.XXXXXX") || return 1
    paths | sort -u > "$PRE_STATE_DIR/paths" || return 1
    while IFS= read -r item; do
        if [ -L "$item" ] && [ "$item" != /etc/resolv.conf ]; then err "请先检查托管路径的符号链接：$item"; return 1; fi
        if [ -L "$item" ] || [ -f "$item" ]; then
            mkdir -p "$PRE_STATE_DIR/files$(dirname "$item")" &&
                cp -a "$item" "$PRE_STATE_DIR/files$item" || return 1
        elif [ -e "$item" ]; then return 1; fi
    done < "$PRE_STATE_DIR/paths"
    if immutable; then touch "$PRE_STATE_DIR/immutable" || return 1; fi
    if [ "$INIT" = systemd ]; then
        for unit in unbound systemd-resolved; do
            enabled=$(systemctl is-enabled "$unit" 2>/dev/null || :)
            active=$(systemctl is-active "$unit" 2>/dev/null || :)
            case "$enabled:$active" in *masked*:active|*:activating|*:deactivating|:|*:unknown) err "服务状态不确定：$unit"; return 1;; esac
            printf '%s %s\n' "${enabled:-not-found}" "${active:-inactive}" > "$PRE_STATE_DIR/$unit" || return 1
        done
    elif [ "$INIT" = openrc ]; then
        enabled=disabled; active=inactive
        if rc-update show default 2>/dev/null | grep -Eq '^[[:space:]]*unbound[[:space:]]'; then enabled=enabled; fi
        if unbound_running; then active=active; fi
        echo "$enabled $active" > "$PRE_STATE_DIR/unbound" || return 1
    else return 1; fi
    echo "$INIT" > "$PRE_STATE_DIR/init" || return 1
    return 0
}

restore_units() {
    for unit in unbound systemd-resolved; do
        [ -f "$1/$unit" ] || continue
        read -r enabled active < "$1/$unit" || return 1
        if [ "$INIT" = systemd ]; then
            case "$enabled" in
                not-found)
                    if systemctl is-active --quiet "$unit"; then systemctl stop "$unit" || return 1; fi
                    if systemctl is-enabled --quiet "$unit"; then systemctl disable "$unit" || return 1; fi
                    continue ;;
                masked*) continue ;;
                enabled|disabled)
                    now=$(systemctl is-enabled "$unit" 2>/dev/null || :)
                    if [ "$now" != "$enabled" ]; then systemctl "${enabled%d}" "$unit" || return 1; fi ;;
            esac
            if [ "$active" = active ]; then
                systemctl restart "$unit" || return 1
            elif systemctl is-active --quiet "$unit"; then systemctl stop "$unit" || return 1; fi
        else
            if [ "$enabled" = enabled ]; then
                rc-update add unbound default || return 1
            elif rc-update show default | grep -Eq '^[[:space:]]*unbound[[:space:]]'; then
                rc-update del unbound default || return 1
            fi
            if [ "$active" = active ]; then
                rc-service unbound restart || return 1
            elif unbound_running; then rc-service unbound stop || return 1; fi
        fi
    done
    if [ "$INIT" = systemd ]; then
        systemctl reload NetworkManager >/dev/null 2>&1 || :
        networkctl reload >/dev/null 2>&1 || :
    fi
    return 0
}

restore_snapshot() {
    [ "$(cat "$1/init" 2>/dev/null)" = "$INIT" ] && [ -s "$1/paths" ] || return 1
    if immutable; then chattr -i /etc/resolv.conf || return 1; fi
    restore_err=0
    while IFS= read -r item; do
        src="$1/files$item"
        if [ -L "$src" ] || [ -f "$src" ]; then
            mkdir -p "$(dirname "$item")" && cp -a "$src" "$item.restore.$$" &&
                mv -f "$item.restore.$$" "$item" || restore_err=1
        else
            rm -f "$item" || restore_err=1
        fi
    done < "$1/paths"
    restore_units "$1" || restore_err=1
    if [ -f "$1/immutable" ]; then chattr +i /etc/resolv.conf && immutable || restore_err=1; fi
    [ "$restore_err" -eq 0 ]
}

rollback_changes() {
    trap '' INT TERM HUP
    if restore_snapshot "$PRE_STATE_DIR"; then
        warn '已恢复操作前配置及服务状态。'
        ROLLBACK_NEEDED=0
    else
        err "回滚未完成，保留快照和锁：$PRE_STATE_DIR"
        LOCKED=0
    fi
}

finish() {
    result=$?
    trap - EXIT
    if [ "$ROLLBACK_NEEDED" = 1 ]; then rollback_changes; [ "$result" != 0 ] || result=1; fi
    if [ -n "$PENDING" ] && [ -d "$PENDING" ]; then
        if mv "$PENDING" "$BACKUP_DIR/failed.$timestamp"; then
            prune_archive "$BACKUP_DIR/failed"
        else warn "请检查暂存目录：$PENDING"; fi
    fi
    if [ "$ROLLBACK_NEEDED" = 0 ] && [ -n "$PRE_STATE_DIR" ]; then rm -rf "$PRE_STATE_DIR"; fi
    if [ -n "$CLEANUP_TMP" ]; then rm -f "$CLEANUP_TMP"; fi
    if [ -n "${RUN_DIR:-}" ]; then rm -rf "$RUN_DIR"; fi
    if [ "$LOCKED" = 1 ]; then rm -rf "$STATE/.first.$$"; rm -f "$LOCK/pid"; rmdir "$LOCK"; fi
    exit "$result"
}

on_interrupt() { exit 130; }

list_backups() {
    for entry in "$BACKUP_DIR"/resolv.conf.* "$BACKUP_DIR"/state.*; do
        stamp=${entry##*.}
        printf '%s\n' "$stamp" | grep -Eq '^[0-9]{8}-[0-9]{6}$' || continue
        [ -f "$BACKUP_DIR/resolv.conf.$stamp" ] || [ -s "$BACKUP_DIR/state.$stamp/paths" ] || continue
        printf '%s/resolv.conf.%s\n' "$BACKUP_DIR" "$stamp"
    done | sort -ru
}

backup_current() {
    mkdir -p "$BACKUP_DIR" || return 1
    timestamp=$(date +%Y%m%d-%H%M%S)
    while [ -e "$BACKUP_DIR/failed.$timestamp" ] || [ -e "$STATE/original.$timestamp" ] || [ -e "$BACKUP_DIR/state.$timestamp" ] || [ -e "$BACKUP_DIR/resolv.conf.$timestamp" ] || [ -e "$BACKUP_DIR/unbound.conf.$timestamp" ]; do
        sleep 1; timestamp=$(date +%Y%m%d-%H%M%S)
    done
    PENDING=$(mktemp -d "$BACKUP_DIR/.stage.XXXXXX") || return 1
    cp -a "$PRE_STATE_DIR/." "$PENDING/" || return 1
    info "暂存快照：$timestamp"
}

# Publish history only after verification. The old baseline remains recoverable
# even if the final rename fails. Never replace it on managed -> managed edits.
commit_snapshot() {
    rotate=0
    if [ ! -f "$PRE_STATE_DIR/files$MANAGED_MARKER" ] && [ -f "$MANAGED_MARKER" ]; then
        cp -a "$PRE_STATE_DIR" "$STATE/.first.$$" || return 1
        rotate=1
    fi
    trap '' INT TERM HUP
    if [ "$rotate" = 1 ]; then
        if [ -d "$BASE" ]; then mv "$BASE" "$STATE/original.$timestamp" || return 1; fi
        if ! mv "$STATE/.first.$$" "$BASE"; then
            if [ -d "$STATE/original.$timestamp" ]; then mv "$STATE/original.$timestamp" "$BASE" || err '旧基线请从归档恢复'; fi
            return 1
        fi
    fi
    if ! mv "$PENDING" "$BACKUP_DIR/state.$timestamp"; then
        if [ "$rotate" = 1 ] && mv "$BASE" "$STATE/.first.$$" && [ -d "$STATE/original.$timestamp" ]; then
            mv "$STATE/original.$timestamp" "$BASE" || err '旧基线请从归档恢复'
        fi
        return 1
    fi
    PENDING=''; ROLLBACK_NEEDED=0
    ok "已提交备份：$timestamp"
    prune_backups
    return 0
}

prune_archive() {
    [ "$BACKUP_KEEP" -gt 0 ] || return 0
    n=0
    for suffix in $(for item in "$1".*; do echo "${item##*.}"; done | grep -E '^[0-9]{8}-[0-9]{6}$' | sort -r); do
        n=$((n+1)); [ "$n" -le "$BACKUP_KEEP" ] || rm -rf "$1.$suffix"
    done
    return 0
}

prune_backups() {
    [ "$BACKUP_KEEP" -gt 0 ] || return 0
    prune_archive "$STATE/original"
    n=0
    for b in $(list_backups); do
        n=$((n+1)); [ "$n" -gt "$BACKUP_KEEP" ] || continue
        stamp=${b##*.}
        rm -f "$b" "$BACKUP_DIR/unbound.conf.$stamp"
        rm -rf "$BACKUP_DIR/state.$stamp"
    done
}

backup_details() {
    for b in $(list_backups); do
        stamp=${b##*.}; snap=$BACKUP_DIR/state.$stamp
        if [ -d "$snap" ]; then
            conf=$snap/files$UNBOUND_CONF
            if [ -f "$snap/files$MANAGED_MARKER" ]; then mode=managed; else mode=original; fi
        else conf=$BACKUP_DIR/unbound.conf.$stamp; mode=legacy; fi
        proto=auto; upstream=-
        if [ -f "$conf" ] && [ ! -L "$conf" ]; then
            grep -Eq 'forward-tcp-upstream:[[:space:]]+yes' "$conf" && proto=tcp
            upstream=$(awk '$1=="forward-addr:" {printf "%s ",$2}' "$conf")
        fi
        printf '%s  %s  %s  %s\n' "$stamp" "$mode" "$proto" "${upstream:--}"
    done
}

restore_dhcp_guards() {
    # 撤销 protect_dhcp 做的全部改动：
    # 1) udhcpc default.script 用原始备份还原，并删掉备份文件
    # 2) dhcpcd enter-hook 只删除本脚本追加的标记段，保留别人的内容
    udhcpc_script="/usr/share/udhcpc/default.script"
    udhcpc_bak="${udhcpc_script}.dns-setup-bak"
    if [ -f "$udhcpc_bak" ]; then
        if cp -p "$udhcpc_bak" "$udhcpc_script" 2>/dev/null; then
            rm -f "$udhcpc_bak"
            info "已还原 udhcpc default.script。"
        else
            warn "还原 udhcpc default.script 失败（备份保留：$udhcpc_bak）。"
        fi
    fi

    # NetworkManager drop-in
    nm_conf="/etc/NetworkManager/conf.d/99-dns-setup.conf"
    if [ -f "$nm_conf" ] && grep -q 'DNS-SETUP-MANAGED' "$nm_conf" 2>/dev/null; then
        rm -f "$nm_conf" 2>/dev/null && info "已移除 NetworkManager DNS 保护。"
        systemctl reload NetworkManager >/dev/null 2>&1 || true
    fi

    # systemd-networkd drop-in（只读本脚本写入的那个文件名）
    for d in /etc/systemd/network/*.network.d; do
        [ -d "$d" ] || continue
        f="$d/99-dns-setup.conf"
        if [ -f "$f" ] && grep -q 'DNS-SETUP-MANAGED' "$f" 2>/dev/null; then
            rm -f "$f" 2>/dev/null
            rmdir "$d" 2>/dev/null || true
            info "已移除 systemd-networkd DNS 保护。"
        fi
    done

    # resolvconf.conf 是追加式，必须精确删除标记段而不是删整个文件
    rc_conf="/etc/resolvconf.conf"
    if [ -f "$rc_conf" ] && grep -q 'DNS-SETUP-MANAGED' "$rc_conf" 2>/dev/null; then
        tmp_rc="${rc_conf}.tmp.$$"
        awk '
            /^# DNS-SETUP-MANAGED$/ { skip = 1; next }
            skip == 1 && /^name_servers="127\.0\.0\.1"$/ { skip = 2; next }
            skip == 2 && /^$/ { skip = 0; next }
            skip == 2 { skip = 0 }
            { print }
        ' "$rc_conf" > "$tmp_rc" 2>/dev/null
        if [ -f "$tmp_rc" ]; then
            if [ -s "$tmp_rc" ]; then
                mv "$tmp_rc" "$rc_conf" 2>/dev/null && info "已移除 resolvconf DNS 保护。"
            else
                rm -f "$rc_conf" "$tmp_rc" 2>/dev/null
                info "已移除 resolvconf 配置文件。"
            fi
        fi
    fi

    hook_file="/etc/dhcpcd.enter-hook"
    if [ -f "$hook_file" ] && grep -q 'DNS-SETUP-MANAGED-BEGIN' "$hook_file" 2>/dev/null; then
        tmp_hook="${hook_file}.tmp.$$"
        awk '
            /^# DNS-SETUP-MANAGED-BEGIN$/ { skip = 1; next }
            /^# DNS-SETUP-MANAGED-END$/ { skip = 0; next }
            !skip { print }
        ' "$hook_file" > "$tmp_hook" 2>/dev/null
        if [ -f "$tmp_hook" ]; then
            if [ -s "$tmp_hook" ]; then
                mv "$tmp_hook" "$hook_file" 2>/dev/null && info "已移除 dhcpcd 保护钩子段。"
            else
                rm -f "$hook_file" "$tmp_hook" 2>/dev/null
                info "已移除 dhcpcd 保护钩子文件。"
            fi
        fi
    fi
}

dns_probe_ok() {
    # 只接受真正的解析结果行：dig 出错时（connection refused / no servers
    # could be reached）会把含数字的错误文本写到 stdout，必须过滤 ^; 注释行，
    # 并严格匹配整行 IP，否则会把失败误判为成功。
    dig @127.0.0.1 "$1" +short +time=2 +tries=1 2>/dev/null |
        grep -vE '^[[:space:]]*;' |
        grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$|^[0-9A-Fa-f:]*[0-9A-Fa-f:]+:[0-9A-Fa-f:]*$'
}

# The benchmark always uses the same name; verification allows fallback.
probe_any() {
    for domain in "$TEST_DOMAIN" www.cloudflare.com example.org; do
        if "$1" "$domain"; then PROBE_DOMAIN=$domain; return 0; fi
    done
    PROBE_DOMAIN=''; return 1
}

system_probe() {
    if command -v getent >/dev/null 2>&1; then
        getent hosts "$1" >/dev/null 2>&1
    else
        dig +short +time=3 +tries=1 "$1" 2>/dev/null | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$'
    fi
}

verify_system_dns() { probe_any system_probe; }

verify_dns() {
    info '正在分别验证本地和系统 DNS...'
    tries=0
    until probe_any dns_probe_ok; do
        tries=$((tries+1))
        if [ "$tries" -ge 3 ]; then err '所有测试域名本地解析失败'; return 1; fi
        sleep 1
    done
    local_domain=$PROBE_DOMAIN
    verify_system_dns || { err '所有测试域名系统解析失败'; return 1; }
    if [ "$local_domain" != "$TEST_DOMAIN" ] || [ "$PROBE_DOMAIN" != "$TEST_DOMAIN" ]; then
        warn '首选测试域名异常，已通过备用域名验证。'
    fi
    ok "验证通过：本地=$local_domain 系统=$PROBE_DOMAIN"
}

show_diff() {
    old=$1; [ -f "$old" ] || old=/dev/null
    diff -u "$old" "$2" || [ "$?" = 1 ]
}

report() {
    managed=false; local_ok=false; system_ok=false; locked=false; running=false; guarded=false; config_ok=false; healthy=true
    [ ! -f "$MANAGED_MARKER" ] || managed=true
    immutable && locked=true
    unbound_running >/dev/null 2>&1 && running=true
    probe_any dns_probe_ok && local_ok=true
    local_domain=$PROBE_DOMAIN
    verify_system_dns && system_ok=true
    fallback=false
    if [ "$system_ok" = true ] && [ "$PROBE_DOMAIN" != "$TEST_DOMAIN" ]; then fallback=true; fi
    if [ "$managed:$local_ok" = true:true ] && [ "$local_domain" != "$TEST_DOMAIN" ]; then fallback=true; fi
    if [ "$locked" = true ] || grep -qs 'DNS-SETUP-MANAGED' /etc/dhcpcd.enter-hook /usr/share/udhcpc/default.script /etc/NetworkManager/conf.d/99-dns-setup.conf /etc/resolvconf.conf /etc/systemd/network/*.network.d/99-dns-setup.conf; then guarded=true; fi
    if unbound-checkconf "$UNBOUND_CONF" >/dev/null 2>&1; then config_ok=true; fi
    [ "$system_ok" = true ] || healthy=false
    if [ "$managed" = true ]; then
        if [ "$local_ok:$running:$config_ok" != true:true:true ] || ! grep -Eq '^nameserver[[:space:]]+127\.0\.0\.1([[:space:]]|$)' /etc/resolv.conf; then healthy=false; fi
    fi
    total=$(list_backups | awk 'END{print NR+0}')
    if [ "${2:-}" = --json ]; then
        printf '{"version":"%s","init":"%s","managed":%s,"system_dns":%s,"local_dns":%s,"unbound":%s,"config_valid":%s,"immutable":%s,"guard_detected":%s,"backups":%s,"fallback_used":%s,"healthy":%s}\n' "$VERSION" "$INIT" "$managed" "$system_ok" "$local_ok" "$running" "$config_ok" "$locked" "$guarded" "$total" "$fallback" "$healthy"
    else
        printf 'DNS Setup %s | %s (%s)\n托管=%s 系统解析=%s 本地解析=%s\nUnbound=%s 配置校验=%s immutable=%s 保护标记或锁=%s 备份=%s\n' "$VERSION" "$OS" "$INIT" "$managed" "$system_ok" "$local_ok" "$running" "$config_ok" "$locked" "$guarded" "$total"
        printf '验证域名：系统=%s 本地=%s\n' "${PROBE_DOMAIN:--}" "${local_domain:--}"
        if [ "$fallback" = true ]; then warn '首选域名异常，备用域名解析正常。'; fi
        cat /etc/resolv.conf 2>/dev/null
        grep 'forward-' "$UNBOUND_CONF" 2>/dev/null || :
        if [ "$1" = --doctor ]; then
            if [ "$healthy" != true ]; then warn '请检查系统 nameserver、服务、依赖及上游，必要时 --list-backups 后还原。'; fi
            if [ "$managed:$guarded" = true:false ]; then warn '未检测到保护，请检查 DHCP 续租后的配置。'; fi
            if [ "$total" = 0 ]; then warn '未找到历史快照。'; fi
            if [ -d "$LOCK" ]; then warn "存在写锁：$LOCK"; fi
        fi
    fi
    [ "$healthy" = true ]
}

apply_dns() {
    if [ "$DRY_RUN" = 1 ]; then
        info '[dry-run] 仅预览，不改系统和持久缓存。'
        write_unbound_conf "$@" || return 1
        if [ "$SHOW_DIFF" = 1 ]; then
            { echo 'nameserver 127.0.0.1'; grep -E '^[[:space:]]*(search|domain)[[:space:]]+' /etc/resolv.conf || :; echo 'options timeout:1 attempts:2'; } > "$RUN_DIR/resolv.conf" || return 1
            show_diff /etc/resolv.conf "$RUN_DIR/resolv.conf" || return 1
        fi
        write_resolv && protect_dhcp
        return $?
    fi
    ROLLBACK_NEEDED=1
    backup_current && write_unbound_conf "$@" && restart_unbound && write_resolv && protect_dhcp && verify_dns || return 1
    commit_snapshot
}

restore_dns() {
    wanted=${1:-}
    if [ -z "$wanted" ]; then
        for newest in $(list_backups); do
            if [ -s "$newest" ] || [ -s "$BACKUP_DIR/state.${newest##*.}/paths" ]; then wanted=${newest##*.}; break; fi
        done
    fi
    case "$wanted" in *[!0-9-]*) err '无效备份时间戳'; return 1;; esac
    printf '%s\n' "$wanted" | grep -Eq '^[0-9]{8}-[0-9]{6}$' || { err '无有效备份时间戳'; return 1; }
    target_state=$BACKUP_DIR/state.$wanted
    legacy=$BACKUP_DIR/resolv.conf.$wanted
    if [ ! -d "$target_state" ] && [ ! -s "$legacy" ]; then err '未找到备份'; return 1; fi
    save_pre_state && ROLLBACK_NEEDED=1 && backup_current || return 1
    if [ -d "$target_state" ]; then
        restore_snapshot "$target_state" || return 1
    else
        warn '旧版备份只含配置，没有完整服务快照。'
        if immutable; then chattr -i /etc/resolv.conf || return 1; fi
        cp "$legacy" /etc/resolv.conf.new.$$ && mv -f /etc/resolv.conf.new.$$ /etc/resolv.conf || return 1
        if grep -Eq '^[[:space:]]*nameserver[[:space:]]+(127\.0\.0\.1|::1)([[:space:]]|$)' "$legacy"; then
            oldconf=$BACKUP_DIR/unbound.conf.$wanted
            if [ -s "$oldconf" ]; then unbound-checkconf "$oldconf" && cp "$oldconf" "$UNBOUND_CONF" || return 1; fi
            restart_unbound && touch "$MANAGED_MARKER" && protect_dhcp || return 1
        else
            rm -f "$MANAGED_MARKER" || return 1
            restore_dhcp_guards
        fi
    fi
    verify_system_dns || { err '还原后系统解析失败'; return 1; }
    commit_snapshot || return 1
    ok "已还原 $wanted"
}

uninstall_all() {
    [ -f "$MANAGED_MARKER" ] || { err '当前未托管，无需卸载。'; return 1; }
    if [ ! -d "$BASE" ] || [ -f "$BASE/files$MANAGED_MARKER" ]; then
        err '没有未托管的本周期原始快照（可能已由旧版本接管）。请用 --list-backups 和 --restore 时间戳 恢复，不猜测原有服务状态。'
        return 1
    fi
    save_pre_state && ROLLBACK_NEEDED=1 && backup_current && restore_snapshot "$BASE" && verify_system_dns || return 1
    commit_snapshot || return 1
    rm -f "$NODE_CACHE" "$RAW_IP_CACHE"
    ok '已恢复本周期原始快照并验证系统解析；保留软件包和备份。'
}

provider() {
    case "$1" in
        cloudflare) MANUAL='1.1.1.1 1.0.0.1' ;;
        google) MANUAL='8.8.8.8 8.8.4.4' ;;
        quad9) MANUAL='9.9.9.9 149.112.112.112' ;;
        *) err '服务商：cloudflare / google / quad9'; return 2 ;;
    esac
}

validate_servers() {
    case "$MANUAL" in *[!0-9a-fA-F:.' ']*) return 2;; esac
    normalized=''
    for addr in $MANUAL; do
        valid_ip "$addr" || valid_ip6 "$addr" || { err "无效 DNS：$addr"; return 2; }
        case " $normalized " in *" $addr "*) continue;; esac
        normalized=${normalized:+"$normalized "}$addr
    done
    [ -n "$normalized" ] || return 2
    MANUAL=$normalized
}

manual_input() {
    if [ "$1" = menu-provider ]; then
        printf '1 Cloudflare / 2 Google / 3 Quad9，回车取消：'
        read -r pick || return 1
        case "$pick" in 1) provider cloudflare;; 2) provider google;; 3) provider quad9;; *) return 1;; esac
    else
        printf '请输入 DNS（IPv4 / IPv6，空格分隔，回车取消）：\n> '
        read -r MANUAL && [ -n "$MANUAL" ] || return 1
        validate_servers || return 1
    fi
    printf '协议 [回车=默认 UDP / t=强制 TCP / a=测速选优]：'
    read -r choice || return 1
    case "$choice" in ''|u|n|udp) PROTOCOL=udp;; t|y|Y|tcp) PROTOCOL=tcp;; a|auto) PROTOCOL=auto;; *) return 1;; esac
}

configure() {
    if [ "$BENCH" = 1 ]; then
        command -v dig >/dev/null 2>&1 || { err '测速需要 dig'; return 1; }
    else
        ensure_deps || return 1
    fi
    if [ -z "$MANUAL" ] || [ "$PROTOCOL" = auto ] || [ "$BENCH" = 1 ]; then
        if [ -n "$MANUAL" ]; then DNS_LIST=$MANUAL; else load_akdns_nodes || return 1; fi
        scan_dns || return 1
        if [ "$BENCH" = 1 ]; then return 0; fi
        selected="$CHOSEN_SERVER ${BACKUP_SERVERS:-}"
    else
        selected=$MANUAL; CHOSEN_PROTO=$PROTOCOL
    fi
    case "$1" in
        menu-*)
            printf '将替换 Unbound 主配置、接管系统 DNS 并设置 DHCP 保护。\n上游：%s（%s）\n确认应用？[y/N] ' "$selected" "$CHOSEN_PROTO"
            ask_yes || { info '已取消。'; return 0; } ;;
    esac
    apply_dns "$selected" "$CHOSEN_PROTO"
}

run() {
    RUN_DIR=''; PRIMARY_SERVER=''; BACKUP_SERVERS=''
    trap finish EXIT
    trap 'on_interrupt' INT TERM HUP
    case "$1" in
        --doctor|--status) report "$@"; return $? ;;
        --list-backups) backup_details; return $? ;;
        --restore) lock_write && restore_dns "${2:-}"; return $? ;;
        --uninstall) lock_write && uninstall_all; return $? ;;
        menu-manual|menu-provider) manual_input "$1" || { info '已取消。'; return 1; } ;;
        --benchmark) BENCH=1; DRY_RUN=1 ;;
        --dry-run) DRY_RUN=1 ;;
    esac
    RUN_DIR=$(mktemp -d /tmp/dns-setup.XXXXXX) || return 1
    if [ "$DRY_RUN" = 0 ]; then lock_write && save_pre_state || return 1; fi
    configure "$1"
}

usage() {
    cat <<'HELP'
用法：sh dns-setup.sh [操作]；无参数打开菜单
  --auto | --manual IP [IP ...] | --provider cloudflare|google|quad9
    [--protocol auto|udp|tcp] [--dry-run | --diff | --benchmark | --yes]
  --benchmark  仅测速；--dry-run 校验预演；--diff 两份配置差异，不写入
  --yes/-y     允许安装依赖；单独使用即自动应用
  --status [--json] | --doctor [--json] | --list-backups
  --restore [时间戳] | --uninstall | --version | --help
手动和预设默认不强制 TCP；auto 会测速筛选。CLI 应用将替换主配置。
HELP
}

parse_config() {
    source_mode=''; action=''; explicit=''
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --manual|--provider|--auto)
                [ -z "$source_mode" ] || return 2
                source_mode=$1
                case "$1" in
                    --manual)
                        while [ "$#" -gt 1 ]; do
                            case "$2" in -*) break;; *[!0-9a-fA-F:.]*|'') return 2;; esac
                            shift; MANUAL="${MANUAL:+$MANUAL }$1"
                        done
                        validate_servers || return 2 ;;
                    --provider) [ "$#" -ge 2 ] && provider "$2" || return 2; shift ;;
                esac ;;
            --protocol)
                [ -z "$explicit" ] || return 2
                case "${2:-}" in auto|udp|tcp) PROTOCOL=$2; explicit=1; shift;; *) return 2;; esac ;;
            --dry-run|--diff|--benchmark|--yes|-y)
                [ -z "$action" ] || return 2; action=$1 ;;
            *) return 2 ;;
        esac
        shift
    done
    [ -n "$source_mode$action" ] || return 2
    case "$action" in
        --diff) SHOW_DIFF=1; action=--dry-run ;;
        --yes|-y) ASSUME_YES=1; action=--apply ;;
    esac
    if [ -n "$MANUAL" ] && [ -z "$explicit" ] && [ "$action" != --benchmark ]; then PROTOCOL=udp; fi
    return 0
}

menu() {
    require_tty
    while true; do
        printf "\033c"
        printf "========================================\n"
        printf "       通用 DNS 配置工具 v%s\n" "$VERSION"
        printf "========================================\n"
        printf "系统：%s（%s）\n" "$OS" "$INIT"
        if [ -f "$MANAGED_MARKER" ]; then
            printf '已托管 | 上游：'
            awk '$1=="forward-addr:"{printf "%s ",$2} END{print ""}' "$UNBOUND_CONF" 2>/dev/null || echo '未知'
        else
            printf '未托管\n'
        fi
        printf '可还原备份：%s | 当前测速并发：%s\n\n' "$(list_backups | awk 'END{print NR+0}')" "$SCAN_PARALLEL"
        printf "  1) 下载 AKDNS 官方脚本并自动测速配置\n"
        printf "  2) 手动输入 DNS 服务商地址\n"
        printf "  3) 查看当前 DNS 状态\n"
        printf "  4) 还原上一次备份的 DNS\n"
        printf '  5) 仅测速，不修改配置\n  6) DNS 健康诊断\n  7) 查看备份并按时间戳还原\n  8) 常用 DNS 服务商\n  9) 退出托管并恢复本周期原始配置\n'
        printf "  0) 退出\n\n"
        printf "请选择 [0-9]："
        read -r choice || {
            printf "\n输入结束，已退出。\n"
            return 0
        }
        case "$choice" in
            1) (run menu-auto); pause ;;
            2) (run menu-manual); pause ;;
            3) (run --status); pause ;;
            4) printf '覆盖当前配置并还原最近备份？[y/N] '; if ask_yes; then (run --restore); fi; pause ;;
            5) (run --benchmark); pause ;;
            6) (run --doctor); pause ;;
            7) (run --list-backups); printf '输入要还原的时间戳，回车取消：'
               if read -r target && [ -n "$target" ]; then
                   printf '确认覆盖当前配置？[y/N] '; if ask_yes; then (run --restore "$target"); fi
               fi; pause ;;
            8) (run menu-provider); pause ;;
            9) printf '确认恢复本周期接管前的配置？[y/N] '; if ask_yes; then (run --uninstall); fi; pause ;;
            0) printf "已退出。\n"; return 0 ;;
            *) warn "无效选择，请输入 0-4。"; sleep 1 ;;
        esac
    done
}

detect_system
case "$#:${1:-}" in 1:--help|1:-h) usage; exit 0;; 1:--version) echo "$VERSION"; exit 0;; esac
require_root
resource_profile "$(memory_mb)"

for number in "$COUNT" "$TIMEOUT" "$CACHE_MIN_TTL" "$BACKUP_KEEP" "$SCAN_PARALLEL"; do
    case "$number" in ''|*[!0-9]*|0?*|??????*) err '参数必须为十进制非负整数'; exit 2;; esac
done
[ "$COUNT" -gt 0 ] && [ "$COUNT" -le 20 ] && [ "$TIMEOUT" -gt 0 ] && [ "$TIMEOUT" -le 60 ] && [ "$CACHE_MIN_TTL" -le 86400 ] || exit 2
[ "$SCAN_PARALLEL" -ge 1 ] && [ "$SCAN_PARALLEL" -le 16 ] || exit 2
case "$TEST_DOMAIN" in ''|[-.]*|*[!a-zA-Z0-9.-]*) err '测试域名格式无效'; exit 2;; esac
case "$#:${1:-}:${2:-}" in
    0::) menu ;;
    1:--restore:|1:--uninstall:|1:--list-backups:|1:--status:|1:--doctor:|2:--doctor:--json|2:--status:--json) run "$@" ;;
    2:--restore:*) [ -n "$2" ] || exit 2; run "$@" ;;
    *) parse_config "$@" || { usage >&2; exit 2; }; run "${action:---apply}" ;;
esac
