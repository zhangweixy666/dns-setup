#!/bin/sh
# 自动定位待测脚本：优先参数，次选脚本所在目录的上一级。
# 这样任何人 clone 下来都能直接跑，不依赖作者机器上的绝对路径。
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/.." && pwd)

S="${1:-$REPO/dns-setup.sh}"
if [ ! -f "$S" ]; then
    echo "找不到待测脚本：$S" >&2
    exit 2
fi

# 沙箱验证 uninstall 的备份选择逻辑（不碰真实系统）
W=$(mktemp -d /tmp/unsb.XXXXXX)
PASS=0; FAIL=0
okc() { PASS=$((PASS+1)); printf '  [PASS] %s\n' "$1"; }
ng()  { FAIL=$((FAIL+1)); printf '  [FAIL] %s\n' "$1"; }

# 生成沙箱脚本：所有路径重定向到 $W
sed -e "s|/etc/resolv.conf|$W/resolv.conf|g" \
    -e "s|/var/lib/dns-setup|$W/lib|g" \
    -e "s|/etc/dns-setup-managed|$W/marker|g" \
    -e "s|/var/log|$W/log|g" \
    "$S" > "$W/sb.sh"

# 提取函数库
last=$(grep -n '^detect_system$' "$W/sb.sh" | head -1 | cut -d: -f1)
sed -n "1,$((last-1))p" "$W/sb.sh" > "$W/lib.sh"

mkdir -p "$W/lib/backup" "$W/bin"
echo 'nameserver 10.9.9.9' > "$W/resolv.conf"

# 制造多份备份：旧的静态、新的指向本地、空文件、非时间戳
printf 'nameserver 10.1.1.1\n' > "$W/lib/backup/resolv.conf.20260102-000002"
printf 'nameserver 127.0.0.1\n' > "$W/lib/backup/resolv.conf.20260105-000005"
: > "$W/lib/backup/resolv.conf.20260106-000006"
printf 'junk\n' > "$W/lib/backup/resolv.conf.unknown"

. "$W/lib.sh"
BACKUP_DIR="$W/lib/backup"
RESOLV_LINK_SAVE="$W/lib/resolink"
export BACKUP_DIR RESOLV_LINK_SAVE

printf '\n=== A. list_backups 严格过滤 ===\n'
n=$(list_backups resolv.conf | wc -l)
if [ "$n" = "3" ]; then okc "只返回 3 个合法时间戳（排除 unknown）"; else ng "返回 $n 个，预期 3"; fi
first=$(list_backups resolv.conf | head -1)
case "$first" in
    *20260106*) okc "倒序首项是最新备份" ;;
    *) ng "首项错误：$first" ;;
esac

printf '\n=== B. 调用生产逻辑，缺少可信基线必须拒绝卸载 ===\n'
BASE="$W/missing"
touch "$MANAGED_MARKER"
if uninstall_all > "$W/log"; then ng '意外卸载'; else okc '缺基线拒绝卸载'; fi
if grep -qx 'nameserver 10.9.9.9' "$W/resolv.conf"; then okc '不擅自换成公共 DNS'; else ng '误改 DNS'; fi
mkdir -p "$BASE/files$(dirname "$MANAGED_MARKER")"
touch "$BASE/files$MANAGED_MARKER"
if uninstall_all > "$W/log"; then ng '托管快照当作基线'; else okc '拒绝托管快照'; fi
printf '\n----------------------------------------\n'
printf 'PASS=%d  FAIL=%d\n' "$PASS" "$FAIL"
rm -rf "$W"
[ "$FAIL" -eq 0 ] && exit 0 || exit 1
