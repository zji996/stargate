# Roadmap

## 第一阶段：AnyTLS 本机代理

Status: Completed

- 交互式与非交互式导入 AnyTLS URI。
- 生成 `/etc/stargate/config.json`，先写 `.next` 并执行 `sing-box check`。
- 安装 `/etc/init.d/stargate`（procd 管理）。
- 默认只监听 `127.0.0.1` SOCKS/HTTP。
- 启动失败回滚上一份配置（`.bak`）。

## 第二阶段：配置和诊断增强

Status: In Progress

- 已实现：非交互式后端 API（`/usr/share/stargate/stargate.sh` 及 `lib/*.sh`）、AnyTLS URI 解析单元测试（`tests/shell_helpers.sh`、`tests/nodes.sh`）、结构化状态 JSON、过滤/原始日志视图、配置与规则备份还原。
- 未实现：一键诊断包导出（自动汇总 sing-box 版本、服务状态、监听端口、脱敏配置、最近日志、磁盘与内存快照）。

## 第三阶段：更多节点类型与订阅

Status: Not Implemented

当前优先打磨实际使用的 AnyTLS 协议体验，多协议与订阅管理延后评估：

- 添加 VLESS / Vision 等其他协议 URI 支持。
- 抽象统一节点解析结构，供脚本、前端与 AI 复用。
- 保存前提供配置预览与 `sing-box check` 校验展示。
- 仅参考 `third_party/sing-box` 上游配置模型，不直接依赖参考仓库。

## 第四阶段：PassWall2 经验吸收

Status: Completed

- 已完成 OpenWrt 包结构、procd/ucitrack 服务编排、DNS、规则分流、防火墙预检与事务替换、备份还原与二进制升级等核心边界提炼。
- 保持 Stargate 自身的单一核心配置模型、状态 JSON 与模块化操作 API，不复制 PassWall2 的多核心与强耦合编排。

## 第五阶段：前端与客户端体验

Status: In Progress

- 已实现（OpenWrt LuCI 9 页面）：Overview、Node（含多出口独立入站端口）、DNS、Rules（含策略测试）、Advanced、Deduplication、Remote access、Maintenance（备份还原、恢复默认、配置回滚与 sing-box 原子升级/回滚，取代早期规划的 Safety 页）、Logs。
- 已实现（Mac 原型）：`tools/macos-preview/` 七页离线交互原型与完整设计文档。
- 未实现：Mac 原生运行后端（系统代理、Keychain、菜单栏、TUN、签名与公证）；更丰富的节点连通性/延迟诊断。

## 待办：去重反向入口的 LuCI 页面

Status: Not Implemented

后端已具备：UCI `dedup.reverse_listen` / `dedup.reverse_origins`，`dedup.sh reverse add|remove|list` 只发 SIGHUP，`status` 输出 `reverse_requests` 等计数。页面尚未制作，见 [去重加速](reference/dedup.md#反向入口)。

- 去重编解码页增加反向入口：监听地址、允许的主机和当前名单。
- 开启/关闭要明确提示“一次前端交接”；增删主机走 `reverse add/remove`，不能为了改名单而重写 `reverse_listen`。
- 展示 `/stats` 的 `reverse_requests`、`reverse_direct`、`reverse_refused`。
- 校验复用后端 `validate_dedup_config` 的规则，不要在页面另立一套。

## 第六阶段：显式网络接管能力

Status: In Progress

- 已实现：IPv4 TCP `redirect` 透明代理、IPv4/IPv6 DNS 接管与分流、公网 IPv6 guard、QUIC（UDP/443）与 WebRTC STUN/TURN 端口阻断；透明代理默认关闭。
- 已实现：nftables 预检与单事务替换（S20M 已实机验证）；对 PassWall2/OpenClash 的只读冲突拒绝。
- 待完成：
  - iptables fallback 的 IPv6 DNS 与 NetBird guard 兼容性实机验收。
  - NetBird exit node 控制台发布与远端客户端端到端验收，见 [NetBird 出口设计](reference/netbird-exit-node.md)。
  - 完整 UDP / 公网 IPv6 代理，以及 LAN 与 NetBird 按入口独立分流策略。

这些能力必须默认关闭，不能在没有明确确认时停止、替换或接管其他网络服务。
