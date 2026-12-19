# Changelog

## 2.8.0

- 合并原计划 2.7.1 的修复：接管周期轮换基线，验证成功才提交可还原快照；失败快照隔离，拒绝重复卸载。
- UDP / TCP 按成功次数、延迟排序，同分优先 UDP；排除截断样本与不稳定备用节点。采样默认 3 次。
- 最短 TTL 默认 0，按内存与可见 cgroup 限制分配缓存和并发；新增 SCAN_PARALLEL。健康检查支持备用域名。
- 新增手动、预设、协议、测速、差异及帮助参数。保留菜单 1–4，增加 5–9；交互覆盖前默认拒绝。
- 增加 OpenRC / systemd 隔离回归和可选真实 unbound-checkconf 测试；删除过时的模拟卸载选择逻辑。

## 2.7.0

- 将 v2.4.1 后计划的改进合并交付；无中间发布版本。预演与安装分离，预演不改持久缓存。
- 首次接管、滚动历史与事务快照分离。增加写锁、HUP/INT/TERM 和失败恢复，保留原符号链接、immutable、服务状态和防覆盖文件。无 search 行也能应用。
- --list-backups、--restore 时间戳、--doctor、--status --json、--version。恢复和卸载按系统解析路径验证。
- 节点列表下载或解析失败可读缓存。直连仅用 curl --resolve。按成功次数和延迟排序，拒绝无有效答案的 DNS 响应。
- 增加真实 CLI 隔离回归、dash/ash CI、版本标签发布工作流和 SHA256SUMS。

## 2.4.1 及以前

参见 [原版记录](https://github.com/zhangweixy666/dns-setup/blob/5212fb365a67dab6ff1a12356b621df398a69df2/README.md)。
