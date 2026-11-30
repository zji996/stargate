# 文档入口

建议阅读顺序：

1. [current.md](current.md)：当前目标、能力基线、边界和验收入口。
2. [reference/architecture.md](reference/architecture.md)：当前真实架构和运行策略。
3. [reference/luci-platform.md](reference/luci-platform.md)：LuCI 管理前端和平台设计。
4. [reference/deployment-notes.md](reference/deployment-notes.md)：OpenWrt 实机部署、验证和排障经验。
5. [reference/dedup.md](reference/dedup.md)：可选去重加速前端、CA 同步与反向入口。
6. [reference/remote-access.md](reference/remote-access.md)：可选 AnyTLS 远程访问控制端、frp STCP 映射与安装回滚。
7. [reference/netbird-exit-node.md](reference/netbird-exit-node.md)：NetBird 出口数据面基础、控制台配置设计与待验收项。
8. [reference/s20m-nftables-build.md](reference/s20m-nftables-build.md)：S20M/S20L nftables 固件编译适配和刷后验证。
9. [roadmap.md](roadmap.md)：未来阶段规划与待办项。
10. [changelog.md](changelog.md)：2026-09 至 2026-11 历史实机部署与排障归档（按需查阅）。
11. [reference/naming.md](reference/naming.md)：命名来源与路径规范。

独立预览文档：[Mac 应用设计与交互预览](../tools/macos-preview/README.md)（七页离线原型与完整设计；原生后端尚未实现）。

`reference/` 只记录当前真实系统。未实现的内容应放在 [roadmap.md](roadmap.md)，或在文中明确标注 `Status: Not Implemented`。
