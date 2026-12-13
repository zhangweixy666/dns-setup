<div align="center">

<a id="top"></a>

<h1>🛡 DNS Setup</h1>

<p><b>VPS 通用 DNS 自动配置与管理脚本</b></p>

<p>手动指定 DNS · 自动测速 · UDP/TCP 智能切换 · DHCP 防覆盖 · 一键回滚</p>

[![Version](https://img.shields.io/badge/version-v2.7.0-2ea44f?style=for-the-badge)](https://github.com/zhangweixy666/dns-setup)
[![Platform](https://img.shields.io/badge/platform-Alpine%20%7C%20Debian%20%7C%20Ubuntu-0078d7?style=for-the-badge)](#-系统要求)
[![Init](https://img.shields.io/badge/init-OpenRC%20%7C%20systemd-orange?style=for-the-badge)](#-系统要求)
[![Tests](https://img.shields.io/badge/tests-dash%20%2B%20ash-2ea44f?style=for-the-badge)](#-测试)
[![License](https://img.shields.io/badge/license-MIT-lightgrey?style=for-the-badge)](#-致谢与许可)

**菜单 1 自动测速 · 菜单 2 手动修改 DNS · 菜单 3 查看状态 · 菜单 4 还原备份**

[⚡ 30 秒上手](#-30-秒上手)　·　[手动修改 DNS](#手动修改-dns)　·　[自动选择 DNS](#自动选择-dns)　·　[检查与还原](#检查与还原)　·　[🔧 可调参数](#-可调参数)　·　[❓ 常见问题](#-常见问题)　·　[📜 更新记录](#-更新记录)

</div>

---

## ⚡ 30 秒上手

**想自己填 DNS？打开菜单 → 输入 `2` → 输入 DNS 地址 → 选择是否强制 TCP。** 不要加 `--auto`，它会替你选节点并应用。

### 已经下载过脚本

在脚本所在目录，以 root 身份运行：

```sh
sh dns-setup.sh
```

### 第一次使用

在 VPS 的 SSH 终端里复制下面整段。它会下载 v2.7.0、校验文件并打开菜单。**打开菜单不会修改 DNS。**

```sh
mkdir -p /root/dns-setup && cd /root/dns-setup && \
  base=https://github.com/zhangweixy666/dns-setup/releases/download/v2.7.0 && \
  wget -O dns-setup.sh "$base/dns-setup.sh" && \
  wget -O SHA256SUMS "$base/SHA256SUMS" && \
  sha256sum -c SHA256SUMS && sh dns-setup.sh
```

以后重新登录，运行 `sh /root/dns-setup/dns-setup.sh` 就能再次打开菜单。也可以在 [发布页](https://github.com/zhangweixy666/dns-setup/releases/tag/v2.7.0) 下载脚本和校验文件。

### 交互菜单

以 Alpine 为例，系统名称会随机器变化：

```text
========================================
       通用 DNS 配置工具 v2.7.0
========================================
系统：Alpine Linux（openrc）

  1) 下载 AKDNS 官方脚本并自动测速配置
  2) 手动输入 DNS 服务商地址
  3) 查看当前 DNS 状态
  4) 还原上一次备份的 DNS
  0) 退出

请选择 [0-4]：
```

> **应用前请注意：** 选 `1` 或 `2` 应用配置会替换 Unbound 主配置，并让系统通过本机 Unbound 解析。如果已有自定义 Unbound、内网 DNS 或分域 VPN，请先备份，并保留 VPS 控制台访问方式。只想看当前设置就选 `3`。

## 手动修改 DNS

**第 1 步：输入 `2`，按回车。** 手动模式直接使用你填写的上游，不需要下载 AKDNS 节点列表。

**第 2 步：在地址提示处输入一行 IP。** 下面任选一行即可。多个地址用空格隔开，不要加逗号、端口或 `https://`。此时直接按回车可以取消。

| 想用的 DNS | 这一行怎么填 |
|---|---|
| Cloudflare，单个地址 | `1.1.1.1` |
| Cloudflare，两个地址 | `1.1.1.1 1.0.0.1` |
| Google，两个地址 | `8.8.8.8 8.8.4.4` |
| IPv6，需 VPS 有 IPv6 出口 | `2606:4700:4700::1111 2606:4700:4700::1001` |

**第 3 步：选择是否强制 TCP。** 依赖齐全时，回答后会直接应用，**没有第二次确认**。如果提示安装依赖，输入 `y` 同意安装，直接回车则取消安装。

- **一般情况：直接回车**，默认用 UDP，不强制 TCP。
- **已知 UDP/53 不通、TCP/53 可用：输入 `y` 后回车**，让 Unbound 强制使用 TCP 连接上游。

例如，手动使用 Cloudflare 的两个地址，保持默认协议。下面是终端对话，只输入 `2`、两个 IP 和 `n`，不要把提示文字一起粘贴：

```text
请选择 [0-4]：2
请输入 DNS 地址（IPv4 或 IPv6，以空格分隔）：
> 1.1.1.1 1.0.0.1
是否强制上游使用 TCP？[y/N] n
```

**第 4 步：返回菜单，选 `3` 检查。** 看「上游配置」里的 `forward-addr` 是否为刚填的 IP。看到 `nameserver 127.0.0.1` 是正常的：它是本机 Unbound 的入口，不是你填写的上游。

```text
系统程序 → 127.0.0.1（本机 Unbound）→ 1.1.1.1 / 1.0.0.1
```

## 自动选择 DNS

不想自己选地址就用菜单 `1`。脚本会下载节点、测速并显示推荐结果。确认后才应用；不想改就输入 `n`。

也可以退出菜单，在脚本目录运行下面的命令。**预演只针对自动模式，不会预演手动输入的地址。**

```sh
# 仅预演。缺依赖时会提示并退出，不会自动安装。
sh dns-setup.sh --dry-run
```

确认要自动选节点并立即应用时，才运行：

```sh
sh dns-setup.sh --auto && sh dns-setup.sh --doctor
```

## 检查与还原

| 你想做什么 | 菜单 | 在脚本目录执行 |
|---|---|---|
| 查看当前 DNS 和上游地址 | `3` | `sh dns-setup.sh --status` |
| 检查解析是否正常 | — | `sh dns-setup.sh --doctor` |
| 撤销上一次配置 | `4` | `sh dns-setup.sh --restore` |
| 查看可选备份 | — | `sh dns-setup.sh --list-backups` |
| 退出托管，恢复首次接管前的配置 | — | `sh dns-setup.sh --uninstall` |

想恢复更早的配置？先列出备份，再把示例时间戳换成列表里实际存在的时间戳。恢复会覆盖快照范围内后来手工修改的文件，操作前请先备份。

```sh
sh dns-setup.sh --restore 20261213-110530
```

> `--restore` 恢复某次操作前的状态，恢复后可能仍由 Unbound 托管。`--uninstall` 需要首次未托管快照；旧版用户请先看[常见问题](#-常见问题)。

## 🎯 解决什么问题

在 Alpine/OpenRC、Debian 或 Ubuntu/systemd VPS 上，以本地 Unbound 提供稳定入口，适配上游 UDP 不通而 TCP 可用的网络。容器需允许替换 resolv.conf；绑定挂载、缺失服务管理器或权限不足时不能保证可用。

## ✨ 核心特性

- 只解析 AKDNS 官方脚本中的 IPv4 列表，不执行远端代码。下载失败尝试 curl --resolve 保留 TLS 主机名；仍失败或列表无效时读取缓存，超过七天提示。无缓存可在交互菜单手动输入 IPv4 / IPv6。
- 并发测试节点，默认每协议两次。UDP 有有效样本则优先，否则强制 TCP；同协议先看成功次数，再看平均延迟。最多写入四个不同上游，实际调度由 Unbound 决定。
- 尝试 immutable 并复核，按环境处理 udhcpc、dhcpcd、systemd-resolved、NetworkManager、networkd 和 resolvconf。检测到标记不等于续租已实测。非托管系统配置不要与脚本同时编辑。
- 先快照再改配置。失败、INT/TERM/HUP 尝试恢复上次文件、符号链接、服务运行和自启状态；只对支持的普通服务状态生效。不是跨文件系统原子事务，不覆盖断电、SIGKILL、已安装软件包、日志及缓存。失败时检查输出和保留的快照。

## 🖥 命令行参数速查

| 参数 | 用途 |
|---|---|
| 无参数 | [打开菜单](#交互菜单)，选 `2` [手动输入 DNS](#手动修改-dns) |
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

**为什么没有看到菜单？** 请在交互式 SSH 终端运行 `sh dns-setup.sh`，不要加 `--auto` 或使用管道把脚本传给 `sh`。v2.7.0 手动入口是菜单 `2`，没有 `--manual` 参数。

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