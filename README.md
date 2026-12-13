<div align="center">

<a id="top"></a>

<h1>🛡 DNS Setup</h1>

<p><b>VPS 通用 DNS 自动配置与管理脚本</b></p>

<p>自动测速 · UDP/TCP 智能切换 · DHCP 防覆盖 · 一键回滚</p>

[![Version](https://img.shields.io/badge/version-v2.7.0-2ea44f?style=for-the-badge)](https://github.com/zhangweixy666/dns-setup)
[![Platform](https://img.shields.io/badge/platform-Alpine%20%7C%20Debian%20%7C%20Ubuntu-0078d7?style=for-the-badge)](#-系统要求)
[![Init](https://img.shields.io/badge/init-OpenRC%20%7C%20systemd-orange?style=for-the-badge)](#-系统要求)
[![Tests](https://img.shields.io/badge/tests-dash%20%2B%20ash-2ea44f?style=for-the-badge)](#-测试)
[![License](https://img.shields.io/badge/license-MIT-lightgrey?style=for-the-badge)](#-致谢与许可)

**DNS 断了也能自救 · 改坏了能一键还原**

[⚡ 30 秒上手](#-30-秒上手)　·　[🎯 解决什么问题](#-解决什么问题)　·　[✨ 核心特性](#-核心特性)　·　[🔧 可调参数](#-可调参数)　·　[❓ 常见问题](#-常见问题)　·　[📜 更新记录](#-更新记录)

</div>

---

## ⚡ 30 秒上手

以 root 运行。首次接管前请保留控制台访问方式；已有自定义 Unbound、内网解析或分域 VPN 的主机要先核对配置。脚本会替换整个 Unbound 主配置。

```sh
mkdir -p /root/dns-setup && cd /root/dns-setup && \
  base=https://raw.githubusercontent.com/zhangweixy666/dns-setup/main && \
  wget -qO dns-setup.sh "$base/dns-setup.sh" && \
  wget -qO SHA256SUMS "$base/SHA256SUMS" && \
  sha256sum -c SHA256SUMS && sh dns-setup.sh --dry-run
```

若预演报告缺依赖，请先按系统安装 `unbound`（含 `unbound-checkconf`）、`dig` 和 `curl`。普通下载也支持 wget。校验和用于检查文件一致性；固定版本请改用已发布的标签或提交。可在 [Releases](https://github.com/zhangweixy666/dns-setup/releases) 查看已发布版本。

```sh
# 确认预演内容后再应用
sh dns-setup.sh --auto && sh dns-setup.sh --doctor
```

## 🎯 解决什么问题

在 Alpine/OpenRC、Debian 或 Ubuntu/systemd VPS 上，以本地 Unbound 提供稳定入口，适配上游 UDP 不通而 TCP 可用的网络。容器需允许替换 resolv.conf；绑定挂载、缺失服务管理器或权限不足时不能保证可用。

## ✨ 核心特性

- 只解析 AKDNS 官方脚本中的 IPv4 列表，不执行远端代码。下载失败尝试 curl --resolve 保留 TLS 主机名；仍失败或列表无效时读取缓存，超过七天提示。无缓存可在交互菜单手动输入 IPv4 / IPv6。
- 并发测试节点，默认每协议两次。UDP 有有效样本则优先，否则强制 TCP；同协议先看成功次数，再看平均延迟。最多写入四个不同上游，实际调度由 Unbound 决定。
- 尝试 immutable 并复核，按环境处理 udhcpc、dhcpcd、systemd-resolved、NetworkManager、networkd 和 resolvconf。检测到标记不等于续租已实测。非托管系统配置不要与脚本同时编辑。
- 先快照再改配置。失败、INT/TERM/HUP 尝试恢复上次文件、符号链接、服务运行和自启状态；只对支持的普通服务状态生效。不是跨文件系统原子事务，不覆盖断电、SIGKILL、已安装软件包、日志及缓存。失败时检查输出和保留的快照。

## 🖥 菜单与命令行

| 参数 | 用途 |
|---|---|
| 无参数 | 交互菜单：自动、手动、状态、还原 |
| `--auto` | 测速并应用；缺依赖时先确认安装 |
| `--yes` / `-y` | 自动模式并同意安装依赖，不与其他选项组合 |
| `--dry-run` | 使用临时目录联网测速、校验预览，退出清理；不装包、不写持久缓存、不改系统 DNS；日志配置以应用时实际权限为准 |
| `--status [--json]` | 系统解析、本地解析、服务、配置有效性、保护和备份数量 |
| `--doctor [--json]` | 健康判断；文本包含操作建议；不健康返回非零，未托管时不要求本地 Unbound 在线 |
| `--list-backups` | 时间戳、托管模式、协议及可读的上游。auto 不是强制 UDP |
| `--restore [时间戳]` | 恢复指定或最新快照，随后验证系统解析。示例：`sh dns-setup.sh --restore 20261213-110530` |
| `--uninstall` | 恢复首次未托管快照并验证系统解析，保留软件包和历史备份 |
| `--version` | 查看版本 |

## 🔧 可调参数

| 变量 | 默认 | 说明 |
|---|---|---|
| `CACHE_MIN_TTL` | 3600 | 0–86400 秒；动态域名建议调小 |
| `SCAN_COUNT` | 2 | 1–20 次/协议 |
| `SCAN_TIMEOUT` | 1 | 1–60 秒/次 |
| `BACKUP_KEEP` | 10 | 成功提交后保留的历史份数；0 不裁剪 |
| `TEST_DOMAIN` | www.google.com | 应能正常解析的测试域名 |

## 📂 配置与备份位置

`/etc/unbound/unbound.conf`、`/etc/resolv.conf`、`/etc/dns-setup-managed`。状态目录 `/var/lib/dns-setup/` 包含 `backup/state.YYYYMMDD-HHMMSS`、首次 `original`、缓存 `nodes.cache`、写锁 `lock/pid` 和操作中的 `txn.*`。完整快照可能含系统配置，请勿公开。恢复会覆盖快照范围内后来对共享文件的编辑，请事先备份。

## 🧩 系统要求

root、POSIX sh、OpenRC 或 systemd。Alpine 可用 `apk add unbound bind-tools curl`；Debian/Ubuntu 可用 `apt-get install unbound dnsutils curl`。自动安装本身需要可用的软件源。

## 🧪 测试

```sh
sh test/run.sh                        # 默认离线，隔离 CLI 与服务
LIVE_DNS=1 sh test/run.sh             # 另测外部 DNS 与 GitHub 连通性
shellcheck -S warning dns-setup.sh
```

CI 在 dash 和 Alpine ash 下运行，事务测试用模拟服务，不能代替真机重启、断网或 DHCP 续租测试。

## ❓ 常见问题

**旧版已接管，为什么不能直接卸载？** 旧备份没有原始服务状态。先用 `--list-backups` 找到接管前的非本地 DNS 备份，核对后 `--restore 时间戳`，手工确认原服务。旧版还原只能尽力恢复文件，不能推断原服务。

**写锁残留？** 先检查 `lock/pid` 进程和 `txn.*`，核实没有其他写操作、已妥善恢复后才可清理遗留锁。不要在运行中删锁。

**为什么 dig 显示 UDP？** 本地程序到 Unbound 的协议与 Unbound 到上游的协议独立。检查 `forward-tcp-upstream`。

## 📜 更新记录

v2.7.0：预演、完整快照、缓存、诊断、稳定性排序与测试升级。详见 [CHANGELOG](CHANGELOG.md)。

## 🔗 相关项目

| 项目 | 定位 |
|:---|:---|
| [**suoha-plus**](https://github.com/zhangweixy666/suoha-plus) | Xray 多模式节点一键管理（Reality / Cloudflare Tunnel / ShadowQuic） |
| [**-singbox1.3.x-vless-anytls**](https://github.com/zhangweixy666/-singbox1.3.x-vless-anytls) | sing-box 六协议 + Cloudflare Tunnel 全流程管理 |
| [**warp-**](https://github.com/zhangweixy666/warp-) | Alpine 专用：warp-go + ShadowQuic + sing-box 一键部署 |

> 💡 建议先跑 DNS 配置再装节点脚本 —— 后续所有下载与证书签发都依赖解析正常。

---

## 🙏 致谢与许可

- DNS 节点与测速脚本来自 [akile-network/aktools](https://github.com/akile-network/aktools)（AKDNS）
- 转发与缓存由 [NLnet Labs Unbound](https://nlnetlabs.nl/projects/unbound/about/) 提供

**许可**：MIT

> ⚠️ **免责声明**：本项目仅供技术学习与研究使用。脚本会修改系统 DNS 管理行为，建议操作前创建 VPS / 容器快照。请在你拥有或获授权管理的服务器上使用，并遵守所在地法律法规及服务商条款。

<div align="center">

**[⬆ 回到顶部](#top)**

Made with 🛡 by [zhangweixy666](https://github.com/zhangweixy666)

</div>