# Changelog

## 2.7.0

- 将 v2.4.1 后计划的改进合并交付；无中间发布版本。预演与安装分离，预演不改持久缓存。
- 首次接管、滚动历史与事务快照分离。增加写锁、HUP/INT/TERM 和失败恢复，保留原符号链接、immutable、服务状态和防覆盖文件。无 search 行也能应用。
- --list-backups、--restore 时间戳、--doctor、--status --json、--version。恢复和卸载按系统解析路径验证。
- 节点列表下载或解析失败可读缓存。直连仅用 curl --resolve。按成功次数和延迟排序，拒绝无有效答案的 DNS 响应。
- 增加真实 CLI 隔离回归、dash/ash CI、版本标签发布工作流和 SHA256SUMS。

## 2.4.1 及以前

参见 [原版记录](https://github.com/zhangweixy666/dns-setup/blob/5212fb365a67dab6ff1a12356b621df398a69df2/README.md)。
