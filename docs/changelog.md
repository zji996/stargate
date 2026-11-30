# 历史实机记录（2026-09 至 2026-11）

本文档归档从 [当前状态](current.md) 迁出的历史实机部署、排障与验收记录（已脱敏，不含具体内网/公网 IP 与个人账号信息）。日常协作请优先阅读 [current.md](current.md) 和 [architecture.md](reference/architecture.md)。

## 2026-11-12：WebRTC STUN/TURN 阻断

- 排查确认 WebRTC 泄露风险：Stargate 透明代理仅处理 IPv4 TCP redirect、DNS 劫持与 IPv6/QUIC guard，普通 UDP 直连转发时受管设备对 `stun.l.google.com:19302` 的绑定请求会返回真实公网地址。
- 新增 `rules.block_stun`（默认 `1`，LuCI“分流与规则 → Block WebRTC STUN/TURN”）：在 nft guard 与 iptables `STARGATE_STUN` 链拒绝受管 LAN/NetBird 接口发往 STUN/TURN 常见端口（`3478-3481`、`5349-5350`、`19302-19309`）的 UDP；不拦路由器自身 OUTPUT。
- 边界说明：端口级阻断，非标准端口自建 STUN 仍可获取地址；host 候选不受影响；浏览器侧策略需单独配置。
- 实机验证（S20M 测试路由器，仅调用 `firewall-apply-rules` 未重启 sing-box）：部署后 14 个 STUN 端口均被拒绝、阻断计数增长、Chromium 仅收集 host 候选（0 个 srflx 候选），透明代理、DNS、NTP 与 NetBird 私网互通回归通过；iptables 后端通过 mock 测试。

## 2026-10-28：去重扩域与 CA 平滑过渡

- 完成去重 CA 扩域切换：目标设备先行同时信任新旧 CA，出口解码端放行扩展后的 9 个常用大模型 API 域名，路由器前端同步升级至 `anytls-go` `f466007` 并切换新 CA，旧 CA 由每小时同步脚本自动清理。
- 排障经验：新旧 CA 同名且无 AKI 时，OpenSSL 3.0 `verify` 只检查 bundle 中第一张证书会导致误报，过渡脚本改为按证书指纹核对并结合真实拦截连接验证。
- 同期 NetBird 控制面迁移并恢复公共 STUN 后，路由器间恢复 P2P 直连（约 5 ms）；Stargate 侧无改动。

## 2026-10-27：去重反向代理与 CA 同步收仓

- `anytls-go` `f466007` 新增 `cmd/dedup encode|decode` 反向代理模式（按 Host 分发、SIGHUP 热加载路由），`tools/dedup/build.sh` 固定到同一提交。
- 将 CA 名称约束一次扩展至常用大模型 API 域名，后续收窄或新增目标只需更新 `targets` 而无需更换 CA；过程见 [去重加速](reference/dedup.md#加目标域名)。
- 将设备侧 CA 同步脚本收仓至 `tools/dedup/ca-sync.sh`，支持新旧 CA 过渡，并补齐 `tests/dedup-ca-sync.sh`。

## 2026-10-23：LuCI 去重编解码页上线

- 新增 LuCI **去重编解码** 页及 `dedup.sh configure` 事务入口，支持开关、设备列表与目标域名配置；目标可在 CA 域名范围内收窄而无需换证，空目标显式持久化为 `targets=none`。
- 在 S20M 测试路由器实机验证关闭去重、清空设备与目标后，受管终端恢复获取原站证书且普通代理与透明转发正常；浏览器验证桌面/移动端布局、非法输入拦截、缺目标回滚与 CSRF 保护。

## 2026-10-22：去重生产灰度与 HTTP/2 存活修复

- 在生产路由器（GL-MT6000）与已部署解码端的出口服务器启用去重（仅针对目标主机），设备侧接入 `stargate-dedup-ca-sync.timer` 自动同步 CA，详见 [去重加速](reference/dedup.md)。
- 针对生产观测完成三项关键修复并经 `tools/dedup/upgrade.sh` 滚动部署：
  1. **交接期 cgroup 内存上限**：修复新旧前端交接时共享单份 `memory_mib` 导致冷启动 OOM 的问题，交接期临时抬高上限并在旧进程退出后恢复。
  2. **首连透传修复（`anytls-go` `169a009`）**：首个连接等待首次解码端探测（≤ 3s），避免长期复用的 HTTP/2 连接整条绕过去重。
  3. **解码连接存活检测（`anytls-go` `f239e43`）**：前端与解码端支持带 ping 的 HTTP/2（约 30 秒检出链路静默并回退原文），同时路由器启用 `net.ipv4.tcp_mtu_probing=1`，消除此前仅丢大包导致的约 15 分钟卡死。
- 运维教训：开启/关闭去重会重启 sing-box，需避开业务高峰以免在途连接中断。

## 2026-10-21：去重 CLI 事务恢复与隔离实机验收

- `tools/dedup/build.sh` 改为从固定上游提交拉取构建，不再在仓库内复制 `anytls-go` 源码。
- 在 S20M 测试路由器验证 `dedup.sh on/off`：关闭后生成的 sing-box 配置与基线逐字节一致；隔离实验通道验证正文去重与还原、无解码端出口原样转发、设备排除、HTTP/1.1/2、并发、流式回复、解码端冷重启及前端崩溃约 1.5s 由 procd 拉起。
- 补齐启停失败事务恢复与注入故障实测，并新增 `tests/dedup-switch.sh`。

## 2026-10-03 至 2026-10-04：AnyTLS 远程访问与 Mac 交互预览

- 实现 `tools/remote-access/` 独立 Go 控制端、同步程序、Linux/OpenWrt 安装与回滚脚本及 macOS 启动脚本；分离 Transport / Service / Grant / Binding 模型，原 `anytls://` 链接不变，新增一次性 `stargate://enroll/` 开通格式，详见 [AnyTLS 远程访问](reference/remote-access.md)。
- 服务端控制 API、授权插件和 frps 仅监听环回地址，两端经专用 sing-box AnyTLS 出站互联，无直连回退且不新增公网映射端口；实机经完整 AnyTLS/STCP 链路完成 RDP 协商与增量映射更新验证（未完成 macOS 实际桌面交互验收）。
- 安装/升级/回滚脚本补齐统一互斥锁、备份完整性校验、共用 sing-box 维护保护与 bubblewrap 隔离安装回归测试（`manage.sh check remote`）。
- 纳入公共 [Mac 七页交互预览](../tools/macos-preview/README.md) 与 [应用设计](../tools/macos-preview/DESIGN.md)（仅离线原型，无 Mac 原生后端），新增 `manage.sh check macos-preview` 浏览器回归入口。

## 2026-10-02：明确 AnyTLS 协议优先与引入参考仓库

- 确定近期优先打磨 AnyTLS 协议的节点导入、连接稳定性、诊断和恢复体验，多协议扩展延后。
- 引入 `third_party/anytls-go` 只读参考 submodule（跟踪 `zji996/anytls-go` 的 `zji-dev` 分支），不参与构建、安装或运行。

## 2026-09-21 至 2026-09-22：多出口独立端口与透明端口防护

- 完成节点出站池与入站端口解耦：遵循“直连规则全局共用，代理规则按入站映射到对应出口”，新增 `node-next-ports` 自动错开推荐可用端口对、独立端口冲突校验与用途备注、`node-list` 扩展为 13 列，新增 `tests/nodes.sh`。
- 修复 `node-use`：启用状态下切换主节点立即执行 `apply-runtime`，失败时回滚原主节点 UCI 并重新同步旧运行态，避免页面选择与运行配置分裂；修复换绑独立端口失败污染暂存状态及重复提交 `node_id` 问题。
- 修复 nft 透明端口直连递归风险：仅放行带 DNAT 状态的真实透明连接，拒绝直连透明端口，并将 procd 进程 `nofile` 限额提升至 `1000000`。

## 2026-09-14：IPv6 DNS、统一分流优先级与 NetBird 数据面

- IPv4/IPv6 TCP/UDP 53 均由透明代理 DNS 规则接管；IPv6 DNS 绑定具体 LAN 地址（优先 ULA）并 DNAT 到同一地址，配合 procd LAN 接口 reload trigger，避免多地址 LAN 下通配监听选错 UDP 回复源地址。
- 统一 DNS 与路由优先级：本地域名（`.lan`、dnsmasq 配置域、单标签主机名、私网反向解析）显式交回 `127.0.0.1` 的 dnsmasq TCP 端口；用户直连 → 用户代理 → 基础 proxy → 基础 direct，模式自动决定兜底（旧 UCI `dns.final` 不再生效）。
- 防火墙 `direct4` 仅绕过私网与保留地址，公网 CIDR 统一交由 sing-box 判定。
- nft guard 迁至 PREROUTING `-10`（DNS NAT 之后），规避 NetBird 自动向 FORWARD 插入放行规则的覆盖问题；沉淀 [NetBird 出口设计](reference/netbird-exit-node.md)（控制台发布与远端验收仍待完成）。

## 2026-09-07 至 2026-09-08：概览精简、NetBird 接口接管与 TProxy 移除

- 透明代理启用时默认同时接管受管 NetBird 接口（`inbound.netbird_proxy=1`，默认 `wt0`），保留 NetBird 到其他私网目标的原路径；nftables 规则改为预检通过后单事务替换。
- 精简 Overview 页面（隐藏节点地址与名称，端口与 NetBird 选项移至高级页），统一 LuCI CBI POST/上传/弹窗交互与深浅色主题适配；页面与后端同步移除未支持的 TProxy 模式。
- 实机测试路由（S20M，ImmortalWrt 25.12-SNAPSHOT，fw4/nftables，`apk` 包管理）完成全量回归。
