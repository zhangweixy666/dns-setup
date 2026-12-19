<div align="center">

<a id="top"></a>

<h1>🛡 DNS Setup</h1>

<p><b>VPS 通用 DNS 自动配置与管理脚本</b></p>

<p>手动指定 DNS · 自动测速 · UDP/TCP 智能切换 · DHCP 防覆盖 · 一键回滚</p>

[![Version](https://img.shields.io/badge/version-v2.8.0-2ea44f?style=for-the-badge)](https://github.com/zhangweixy666/dns-setup)
[![Platform](https://img.shields.io/badge/platform-Alpine%20%7C%20Debian%20%7C%20Ubuntu-0078d7?style=for-the-badge)](#-系统要求)
[![Init](https://img.shields.io/badge/init-OpenRC%20%7C%20systemd-orange?style=for-the-badge)](#-系统要求)
[![Tests](https://img.shields.io/badge/tests-dash%20%2B%20ash-2ea44f?style=for-the-badge)](#-测试)
[![License](https://img.shields.io/badge/license-MIT-lightgrey?style=for-the-badge)](#-致谢与许可)

**菜单 1 自动测速 · 菜单 2 手动修改 DNS · 菜单 3 查看状态 · 菜单 4 还原备份**

[⚡ 30 秒上手](#-30-秒上手)　·　[手动修改 DNS](#手动修改-dns)　·　[自动选择 DNS](#自动选择-dns)　·　[检查与还原](#检查与还原)　·　[🔧 可调参数](#-可调参数)　·　[❓ 常见问题](#-常见问题)　·　[📜 更新记录](#-更新记录)

</div>

---

## ⚡ 30 秒上手

**想自己填 DNS？打开菜单 → 输入 `2` → 输入 DNS 地址 → 选择协议 → 输入 `y` 确认。** 不要加 `--auto`，它会替你选节点并应用。

### 已经下载过脚本

在脚本所在目录，以 root 身份运行：

```sh
sh dns-setup.sh
```

### 第一次使用

以下下载 **main 开发版**（本文对应 v2.8.0），校验后打开菜单，不会直接改 DNS。需要固定版本请使用[已发布版本](https://github.com/zhangweixy666/dns-setup/releases)，旧版可能不支持下文的新参数。

```sh
mkdir -p /root/dns-setup && cd /root/dns-setup && \
  base=https://raw.githubusercontent.com/zhangweixy666/dns-setup/main && \
  wget -O dns-setup.sh "$base/dns-setup.sh" && \
  wget -O SHA256SUMS "$base/SHA256SUMS" && \
  sha256sum -c SHA256SUMS && sh dns-setup.sh
```

同源校验可发现文件损坏或版本不匹配，不等于独立签名。之后运行 `sh /root/dns-setup/dns-setup.sh` 即可。

### 交互菜单

以 Alpine 为例，系统名称会随机器变化：

```text
========================================
       通用 DNS 配置工具 v2.8.0
========================================
系统：Alpine Linux（openrc）
未托管
可还原备份：0 | 当前测速并发：6

  1) 下载 AKDNS 官方脚本并自动测速配置
  2) 手动输入 DNS 服务商地址
  3) 查看当前 DNS 状态
  4) 还原上一次备份的 DNS
  5) 仅测速，不修改配置
  6) DNS 健康诊断
  7) 查看备份并按时间戳还原
  8) 常用 DNS 服务商
  9) 退出托管并恢复本周期原始配置
  0) 退出

请选择 [0-9]：
```

> **应用前请注意：** 选 `1`、`2` 或 `8` 应用配置会替换 Unbound 主配置，并让系统通过本机 Unbound 解析。如果已有自定义 Unbound、内网 DNS 或分域 VPN，请先备份，并保留 VPS 控制台访问方式。只想看当前设置就选 `3`。

## 手动修改 DNS

**第 1 步：输入 `2`，按回车。** 手动模式直接使用你填写的上游，不需要下载 AKDNS 节点列表。

**第 2 步：在地址提示处输入一行 IP。** 下面任选一行即可。多个地址用空格隔开，不要加逗号、端口或 `https://`。此时直接按回车可以取消。

| 想用的 DNS | 这一行怎么填 |
|---|---|
| Cloudflare，单个地址 | `1.1.1.1` |
| Cloudflare，两个地址 | `1.1.1.1 1.0.0.1` |
| Google，两个地址 | `8.8.8.8 8.8.4.4` |
| IPv6，需 VPS 有 IPv6 出口 | `2606:4700:4700::1111 2606:4700:4700::1001` |

**第 3 步：选择协议，核对上游后输入 `y` 确认。** 回车使用默认 UDP（不强制 TCP）；`t` 强制 TCP；`a` 对手填地址测速筛选。缺软件时会先询问安装，取消应用不会卸载软件。

```text
请选择 [0-9]：2
请输入 DNS（IPv4 / IPv6，空格分隔，回车取消）：
> 1.1.1.1 1.0.0.1
协议 [回车=默认 UDP / t=强制 TCP / a=测速选优]：
将替换 Unbound 主配置、接管系统 DNS 并设置 DHCP 保护。
上游：1.1.1.1 1.0.0.1（udp）
确认应用？[y/N] y
```

**第 4 步：返回菜单，选 `3` 检查。** 看「上游配置」里的 `forward-addr` 是否为刚填的 IP。看到 `nameserver 127.0.0.1` 是正常的：它是本机 Unbound 的入口，不是你填写的上游。

```text
系统程序 → 127.0.0.1（本机 Unbound）→ 1.1.1.1 / 1.0.0.1
```

### 手动命令行与预设

以下示例只读，不安装依赖、不修改 DNS 或持久缓存：

```sh
sh dns-setup.sh --manual 1.1.1.1 1.0.0.1 --protocol tcp --dry-run
sh dns-setup.sh --provider quad9 --diff
sh dns-setup.sh --provider google --benchmark
```

**确认后再应用**：CLI 不会重复询问是否覆盖配置。以下示例保留两个上游，强制 TCP。

```sh
sh dns-setup.sh --manual 1.1.1.1 1.0.0.1 --protocol tcp && sh dns-setup.sh --doctor
```

## 自动选择 DNS

不想自己选地址就用菜单 `1`。脚本会下载节点、测速并显示推荐结果。确认后才应用；不想改就输入 `n`。

也可以退出菜单执行下列命令。不指定地址时，预演使用自动模式。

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
| 检查解析是否正常 | `6` | `sh dns-setup.sh --doctor` |
| 撤销上一次配置 | `4` | `sh dns-setup.sh --restore` |
| 查看可选备份 | `7` | `sh dns-setup.sh --list-backups` |
| 退出托管，恢复本周期接管前的配置 | `9` | `sh dns-setup.sh --uninstall` |

想恢复更早的配置？先列出备份，再把示例时间戳换成列表里实际存在的时间戳。恢复会覆盖快照范围内后来手工修改的文件，操作前请先备份。

```sh
sh dns-setup.sh --restore 20261213-110530
```

> `--restore` 恢复某次操作前的状态，恢复后可能仍由 Unbound 托管。`--uninstall` 需要本周期未托管快照；旧版用户请先看[常见问题](#-常见问题)。

## 🎯 解决什么问题

在 Alpine/OpenRC、Debian 或 Ubuntu/systemd VPS 上，以本地 Unbound 提供稳定入口，适配上游 UDP 不通而 TCP 可用的网络。容器需允许替换 resolv.conf；绑定挂载、缺失服务管理器或权限不足时不能保证可用。

## ✨ 核心特性

- 只解析 AKDNS 官方脚本中的 IPv4 列表，不执行远端代码。下载失败尝试 curl --resolve 保留 TLS 主机名；仍失败或列表无效时读取缓存，超过七天提示。无缓存可在交互菜单手动输入 IPv4 / IPv6。
- 每节点每协议默认三次。先比成功次数，再比平均延迟，完全相同优先 UDP。UDP 不自动重试 TCP，排除截断样本。测速最多选四个上游，备用要求同协议且成功率超过一半。首选不超过一半时会警告。实际调度由 Unbound 决定。
- 应用与诊断分别验证本地、系统解析；首选域名失败时尝试 `www.cloudflare.com`、`example.org`，JSON 用 `fallback_used` 标识降级。还原和卸载只要求系统解析可用。
- 尝试 immutable 并复核，按环境处理 udhcpc、dhcpcd、systemd-resolved、NetworkManager、networkd 和 resolvconf。检测到标记不等于续租已实测。非托管系统配置不要与脚本同时编辑。
- 先快照再改配置。失败、INT/TERM/HUP 尝试恢复上次文件、符号链接、服务运行和自启状态；只对支持的普通服务状态生效。不是跨文件系统原子事务，不覆盖断电、SIGKILL、已安装软件包、日志及缓存。失败时检查输出和保留的快照。

## 🖥 命令行参数速查

| 参数 | 用途 |
|---|---|
| 无参数 | [打开菜单](#交互菜单)，选 `2` [手动输入 DNS](#手动修改-dns) |
| `--auto` | 测速并应用；缺依赖时先确认安装 |
| `--manual IP [IP ...]` | 手动指定 IPv4/IPv6，地址用独立参数 |
| `--provider 名称` | cloudflare、google 或 quad9，与手动、自动模式互斥 |
| `--protocol auto/udp/tcp` | `auto` 测速筛选；`udp` 不强制 TCP；`tcp` 强制 TCP。手动和预设默认 `udp`，自动模式默认 `auto` |
| `--benchmark` | 仅测速，需 dig。未指定上游时下载列表或读取缓存。指定协议限制排名，不减少采样 |
| `--diff` | 预览 Unbound 主配置与 resolv.conf 差异，需 diff；不包括 DHCP 钩子差异 |
| `--dry-run` | 在临时目录校验预览，自动选优时联网测速；日志路径以应用时为准 |
| `--yes` / `-y` | 同意装包并应用；单独使用即自动应用。与三个只读选项四选一 |
| `--help` | 查看用法 |
| `--status [--json]` | 系统解析、本地解析、服务、配置有效性、保护和备份数量 |
| `--doctor [--json]` | 健康判断；文本包含操作建议；不健康返回非零，未托管时不要求本地 Unbound 在线 |
| `--list-backups` | 时间戳、托管模式、协议及可读的上游。auto 不是强制 UDP |
| `--restore [时间戳]` | 恢复指定或最新快照，随后验证系统解析。示例：`sh dns-setup.sh --restore 20261213-110530` |
| `--uninstall` | 恢复本周期未托管快照并验证系统解析，保留软件包和历史备份 |
| `--version` | 查看版本 |

## 🔧 可调参数

| 变量 | 默认 | 说明 |
|---|---|---|
| `CACHE_MIN_TTL` | 0 | 0–86400 秒；默认不延长权威 TTL |
| `SCAN_COUNT` | 3 | 1–20 次/协议 |
| `SCAN_PARALLEL` | 自动 | 每批 1–16 个节点 |
| `SCAN_TIMEOUT` | 1 | 1–60 秒/次 |
| `BACKUP_KEEP` | 10 | 成功提交后保留的历史份数；0 不裁剪 |
| `TEST_DOMAIN` | www.google.com | 固定测速域名和首选验证域名 |

取宿主内存和可见标准 cgroup v1/v2 限制的较小值；无法读取时按 256 MiB 处理。缓存额度不是进程内存上限。

| 内存 MiB | 消息 / RRset 缓存 MiB | 并发 |
|---|---|---|
| ≤256 | 2 / 4 | 4 |
| 257–512 | 4 / 8 | 6 |
| 513–1024 | 8 / 16 | 6 |
| >1024 | 16 / 32 | 8 |

## 📂 配置与备份位置

系统文件：`/etc/unbound/unbound.conf`、`/etc/resolv.conf`、`/etc/dns-setup-managed`。状态目录 `/var/lib/dns-setup/` 内：

- `original`：本周期基线。未托管转为托管时更新，旧基线归档到 `original.时间戳`。连续改上游不会替换基线。
- `backup/state.时间戳`：成功操作前的快照；`backup/failed.时间戳` 仅用于诊断，不参与还原。旧版历史无法追溯区分成败。历史、失败、旧基线分别按 `BACKUP_KEEP` 裁剪。
- `nodes.cache` 为节点缓存，`lock/pid` 为写锁，`txn.*` 为进行中的事务。快照与差异输出可能含私有配置，请勿公开。还原会覆盖相应文件后续的人工修改。

## 🧩 系统要求

root、POSIX sh、OpenRC 或 systemd。Alpine 可用 `apk add unbound bind-tools curl`；Debian/Ubuntu 可用 `apt-get install unbound dnsutils curl`。自动安装本身需要可用的软件源。

## 🧪 测试

```sh
sh test/run.sh                        # 默认离线，隔离 CLI 与服务
LIVE_DNS=1 sh test/run.sh             # 另测外部 DNS 与 GitHub 连通性
shellcheck -S warning dns-setup.sh
```

安装 `unbound-checkconf` 时还会在隔离的账号、目录设置下检查生成配置。缺少工具时该组跳过。CI 使用 dash 和 Alpine ash，模拟服务不代表真机重启、断网或 DHCP 续租验收。

## ❓ 常见问题

**为什么没有看到菜单？** 请在交互式 SSH 终端运行 `sh dns-setup.sh`，不要加 `--auto` 或使用管道把脚本传给 `sh`。手动入口是菜单 `2` 或 `--manual`。

**旧版已接管，为什么不能直接卸载？** 旧备份没有原始服务状态。先用 `--list-backups` 找到接管前的非本地 DNS 备份，核对后 `--restore 时间戳`，手工确认原服务。旧版还原只能尽力恢复文件，不能推断原服务。

**写锁残留？** 先检查 `lock/pid` 进程和 `txn.*`，核实没有其他写操作、已妥善恢复后才可清理遗留锁。不要在运行中删锁。

**为什么 dig 显示 UDP？** 本地程序到 Unbound 的协议与 Unbound 到上游的协议独立。检查 `forward-tcp-upstream`。

## 📜 更新记录

v2.8.0：按接管周期还原、隔离失败快照、跨协议选优、资源分档、手动预演与扩展菜单。详见 [CHANGELOG](CHANGELOG.md)。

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
