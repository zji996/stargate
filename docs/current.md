# 当前状态

## 当前目标

优先打磨当前实际使用的 AnyTLS 协议体验，覆盖节点导入、连接稳定性、诊断和恢复。多出口分流与独立代理入站端口已完成解耦及可用端口自动推荐，并已部署实机验证；IPv6 DNS 与分流优先级保持既有保障。NetBird exit node 发布和远端验收仍待完成，保持其他路由器和组网服务边界。

用户额外授权 AnyTLS 远程访问组件：路由器提供内网端口，macOS 作为访问端，经既有 DMIT AnyTLS 中转。组件独立安装与配置，主代理保持 sing-box；frp 只承担明确授权的 STCP 映射。

## 2026-11-12 更新

- 用户反馈 WebRTC 可能泄露，排查确认属实：Stargate 只做 IPv4 TCP redirect + DNS 劫持 + IPv6/QUIC guard，普通 UDP 全部按直连转发。在一台受管设备上向 `stun.l.google.com:19302` 发绑定请求，`XOR-MAPPED-ADDRESS` 直接返回家宽公网地址，说明 STUN 没有经过代理。
- 新增 `rules.block_stun`（默认 `1`，LuCI “分流与规则 → Block WebRTC STUN/TURN”）：nft guard 与 iptables `STARGATE_STUN` 链拒绝受管 LAN/NetBird 接口发往 STUN/TURN 常见端口（`3478-3481`、`5349-5350`、`19302-19309`）的 UDP，阻止通过这些端口的直连 STUN 获取 srflx 候选。网页使用 HTTP/SOCKS 代理不代表 WebRTC UDP 走远端出口，SOCKS5 UDP 入站也仍按分流选择出站；本规则不拦路由器自身 OUTPUT，包括代理进程和 NetBird。
- 边界：端口级阻断，自建 STUN 换非标准端口仍可拿到地址；host 候选（局域网地址）不受影响，Chrome 默认用随机 `.local` 掩盖。Chrome `WebRtcIPHandlingPolicy=disable_non_proxied_udp` 限制非代理 UDP，但不等于禁用 WebRTC；Firefox 可单独关闭 WebRTC。
- 验证：`sh manage.sh check`、`sh tests/firewall.sh`、`sh tests/firewall-iptables.sh` 通过；覆盖 STUN/QUIC 开关独立组合、nft 预检失败保留旧表、iptables 旧跳转清理、NetBird 私网/回复绕过及链创建/规则插入失败的错误传播。iptables 后端仍仅 mock 验证，未在设备上切换后端。
- 已按用户授权部署到 `192.168.6.1`（北京时间 21:40）：更新 common/firewall、JS/CBI 规则页及中文 `.lmo` 共 5 个文件，先核对旧版 SHA-256、备份、暂存和 nft 预检，再仅调用 `firewall-apply-rules`。备份 `/root/stargate-stun-backup-20261112-134015/` 含原文件、nft 表、哈希与 `rollback.sh`；验收后已确认部署并取消 300 秒自动回滚。没有重启 sing-box；两个进程 PID/启动时间及 UCI/运行配置哈希均保持不变，没有修改其他路由器或浏览器策略。
- 实机验收：同一 LAN 设备部署前 Google UDP/19302 与 Cloudflare UDP/3478 都返回家宽映射，部署后同一目标均被拒绝；三个区间共 14 个端口逐一探测均无有效回复，STUN 阻断计数增加。Chromium ICE 完成收集后有 2 个 host、0 个 srflx 候选，两个 STUN 服务器报 701。当前 CBI 页桌面/390px 手机宽度的中文标题、说明、默认勾选、无横向溢出/JS 错误通过；只读浏览，没有提交配置，临时会话已销毁。LAN 透明百度 200/Google 204、路由器本机代理检测、IPv4 UDP/TCP DNS、普通 UDP/123 NTP 与 NetBird 私网对端 ping 均通过，实机 `sing-box check` 和状态 JSON 通过。

## 2026-10-28 更新

- 10-27 的去重扩域按用户逐步执行完成：8.12 同时信任新旧 CA 并重启 Sub2API（00:11）；edge-gateway 隧道化随 NetBird 迁移的 `apply` 发布并换了 public3 编码端（01:22，api2.ai 隧道约 83×）；DMIT 解码端放行 9 个域名（02:19，anytls-server 未重启）；8.1 前端换为 `f466007` 并写入目标、换用新 CA（02:20，Stargate 重启一次）。
- 现状：8.1 `domains` 9 个、`targets` 为 `chatgpt.com api.openai.com api.commandcode.ai cloudcode-pa.googleapis.com daily-cloudcode-pa.googleapis.com`；8.12 对 chatgpt/commandcode（透明）与两个 cloudcode-pa（经 `192.168.8.1:10819`）均看到受信任的 `anytls-dedup CA`，Sub2API 无 TLS 报错；前端重启后 20 分钟约 9×（缓存预热中）。暂停/出错账号与切换前基线一致（另有 105 于 23:30 触发周额度限流，早于本次改动）。旧 CA 由每小时同步移除，不再重启 Sub2API。
- 第一次执行第 1 步失败并自动回滚：新旧 CA 同名且无 AKI，OpenSSL 3.0 `verify` 只认 bundle 里的第一张，属检查误报；过渡脚本改为按指纹检查并用真实拦截连接校验后通过。
- NetBird 控制面从 egress-nat 迁到 public2（edge-gateway 记录）。原因是 NAT 机 STUN 不通，6.1↔8.1 一直走 relay，NAT 机被服务商当成中转停机；现在下发公共 STUN，两端 P2P（srflx/srflx，5 ms）。Stargate 侧无改动；8.1 的 netbird 0.69.0 在服务端消失后卡死，需本地 `/etc/init.d/netbird restart`。

## 2026-10-27 更新

- 用户同意把去重做成"加一条流量更简单"：anytls-go `f466007` 新增 `cmd/dedup encode|decode`（反向代理版，按 Host 分发、SIGHUP 热加载路由），edge-gateway 的 frp 去重改用它并按出口共用隧道，服务写 `dedup: true` 即接入（edge-gateway 提交在 8.6 分支 `dedup-tunnel`，未发布）。`tools/dedup/build.sh` 固定到同一提交，前端代码未变。
- 用户要求加 command_code（`api.commandcode.ai`）与 antigravity（`cloudcode-pa`/`daily-cloudcode-pa.googleapis.com`，经 `dmit-69` HTTP 端口）。两者现已经 DMIT 出口，加入目标不改变出口。一次把 CA 域名扩到常用大模型 API 主机（另含 `api.anthropic.com`、`generativelanguage.googleapis.com`、`api.x.ai`、`cli-chat-proxy.grok.com`），以后加目标不再换 CA。过程见 [去重加速](reference/dedup.md#加目标域名)。
- 设备侧 CA 同步脚本收进仓库 `tools/dedup/ca-sync.sh`，支持新旧 CA 过渡，`tests/dedup-ca-sync.sh` 用真实带名称约束的 CA 覆盖。
- 已做且不影响运行：8.1 在 `/etc/stargate/dedup.next/` 生成新 CA（SHA-256 `CF:B4:A5:E6…E1:EA`），8.12 `/var/tmp/stargate-dedup-widen/` 暂存过渡脚本。待用户确认窗口后执行，闪断点见当日记录。

## 2026-10-23 更新

- 按用户要求在 `root@192.168.6.1` 关闭去重编解码，清空设备和目标（UCI `enabled=0`、`targets=none`），同时排除 `chatgpt.com` 与 `api.openai.com`；保留 CA，后续再自行设置目标。前端已停止且禁用自启，运行配置仅移除了去重入站、出站和导流规则，普通代理与透明转发继续运行。两个域名均从 `192.168.6.229` 实测拿到 Google Trust Services 原站证书且 TLS 校验通过，百度 200、Google 204。
- 新增 LuCI **去重编解码** 页及 `dedup.sh configure` 事务入口，支持开关、设备和目标；目标可在现有 CA 域名范围内收窄，无需更换证书，空目标显式持久化。只更新 Stargate 的页面和相关脚本，没有升级固件或系统 LuCI 包。备份为 `/root/stargate-dedup-ui-backup-20261023-033258/`。
- 实机浏览器覆盖桌面/手机布局、空目标保存、非法设备、缺少目标时回滚与 CSRF 拒绝；验证期间配置哈希和 sing-box PID 保持一致。统一检查 `sh manage.sh check` 通过。

## 2026-10-22 更新

- 用户授权在生产路由器 `192.168.8.1` 启用去重，只选择 Sub2API 主机 `192.168.8.12`，域名默认、`compress=auto`。DMIT `69.63.200.32` 的解码端由用户先行部署，前端发现其 epoch `b5f0e9f9…`。记录见 [去重加速](reference/dedup.md)。
- 8.1 只增量部署去重所需文件，未动 LuCI 与远控；部署前备份 `/root/stargate-dedup-backup-20261021-180656/`。8.12 新增 CA 自动同步定时器。
- 按生产观测优化前端并推送 anytls-go `2bb41fe`（`build.sh` 已固定）：并发/丢失帧不再触发整包重发，在途预算 3 倍正文降为 2 倍并可等待 3 秒；Stargate 新增 `index_mib`。新增 `tools/dedup/upgrade.sh`，用户于 02:53 `--apply`：DMIT 解码端缓存 640 MiB、MemoryMax 1024 MiB，8.1 `index_mib=576`，sing-box 与 anytls-server 未重启。
- 切换时新旧前端共处 300 MiB cgroup，新前端冷启动（索引为空、正文全为字面量）时被 cgroup OOM 杀掉一次，procd 1 秒拉起；Sub2API 约 10 个在途请求被切断，多数自动换号重试，1 个失败，无账号停调度。交接期内存上限已在 init 脚本修复并有测试。
- 对账发现前端新通道的首个连接总被透传：Sub2API 长期复用的 HTTP/2 连接因此整条绕过去重，02:54 后 459 个 `/responses` 中仅 194 个经前端（约 58% 绕过）。anytls-go `169a009` 改为首个连接等待首次探测（≤3s），已发现解码端的通道在其暂时不可达时继续拦截。用户同意后 03:27 用 `upgrade.sh --router`（新增的仅路由器模式，不动 DMIT 与解码端缓存）部署到 8.1，连同交接内存修复：交接时上限临时 352 MiB，旧前端 03:28:04 退出后恢复 300 MiB，无新 OOM；`passed_conns` 为 0，新前端覆盖全部请求。旧前端 30 秒排空截断 1 个长流式回复，sing-box 未重启。
- 部署后观察（至 10:00）：去重持续生效，无新 OOM、无整包重发、无透传连接。偶发事件均只影响单个请求：03:41 8.1 PPPoE 重拨（期间 Sub2API 约 24 次失败）；09:40 DMIT 方向十几秒不可达（截断 1 个流式回复）；09:28、10:33 各一次无 epoch 的 400（`misdelivered`，已按原文重发，来源未定）。
- `decoder request: EOF`（03:43、09:43、10:00、10:19、10:49）不是"1 秒恢复"：Sub2API 记录显示对应请求卡了约 16 分钟（如 10:00 那次首 token 977 秒）才改发原文完成。原因是 8.1→DMIT 的个别 TCP 连接只丢大包：抓包见 DMIT 的 SACK 收到小段而 1440 字节满载段连续重传 7 次未达，保活等小包双向正常；8.1 `tcp_mtu_probing=0`，内核按原大小重传直到 `tcp_retries2=15` 约 15 分钟后放弃，而前端到解码端的 HTTP/1 连接没有存活检测。监控已加"到 DMIT 的连接重传 ≥5 次"告警，11:13 起 15 分钟内出现 6 条。
- 修复（用户选定方案 1）：anytls-go `f239e43` 前端到解码端改用带 ping 的 HTTP/2，链路静默约 30 秒内失败并改发原文；解码端兼容 HTTP/1，`/health` 声明 HTTP/2 后前端才切换。`upgrade.sh` 新增 `--decoder` 在同一步替换出口解码端程序；用户批准后 12:37 用 `upgrade.sh --router … --server … --decoder --apply` 部署：DMIT 解码端换程序并重启（新 epoch `c7458db393eed717`，缓存清空一次，anytls-server 未重启，备份 `/root/anytls-dedup-resize-20261022-043704`），8.1 新前端 12:37:41 切到 HTTP/2，旧前端 29 秒排空，sing-box 未重启（备份 `/root/stargate-dedup-upgrade-20261022-043704`），切换期间 Sub2API 无失败。同时 12:36 在 8.1 运行时设 `net.ipv4.tcp_mtu_probing=1`（原为 0）；观察有效后经用户批准写入 8.1 `/etc/sysctl.conf` 持久化（在 sysupgrade 备份清单内，原文件备份 `/etc/sysctl.conf.bak-20261022`）。部署后观察至 13:38：Sub2API 635 个 OpenAI 请求 0 失败、无超过 5 分钟的请求（最长 242 秒）；前端 709 帧、6.6 GB 原文实发 151 MB，fallback、misdelivered、retries 均为 0；到 DMIT 的重传卡住连接 0 条（开启前约 1 小时内 9 条）。首 token 慢（最长 33 秒）不触发 ping 判死，anytls-go `3aff65d` 以测试覆盖。图片请求 20–48 秒主要是 OpenAI 生成耗时（2K、quality auto），与去重上线前相同，网络约占 1–2 秒。
- 仍待随下次必要前端更新处理：误投时记录响应 `Server` 头与正文片段。
- 开启时 Stargate 重启，Sub2API 恰有在途请求，4 个 OpenAI 账号被临时停调度约 10 分钟，期间该模型请求报无可用账号；用户手动恢复后无新错误。以后切换开关需避开高峰或先暂停相应账号。

## 2026-10-21 更新

- `dedup-switch` 已合并到 `zji-dev`。去重前端不再复制 anytls-go 源码，`tools/dedup/build.sh` 从固定上游提交 `879f8803e731` 构建；上游比原复制版多了 unix socket 属主检查，命令行参数一致。LuCI 去重开关尚未实现。
- 去重 CLI 已在 `192.168.6.1` 实测 `on`/`off`，关闭配置逐字节回到基线；实验专用端口完成 HTTPS 正文去重与还原，三次重复约 1 MiB 上传的帧计数 ratio 为 3.95。单前端同时支持有解码端/无解码端的两个实验通道；删除节点无需重启前端。
- 补齐开关事务恢复：启停失败都恢复 UCI 和前端自启/运行状态；已尝试应用路由时强制同步旧运行态，避免配置相同但进程或防火墙已停。实际注入 `on`/`off` 停服务失败后，原开关、配置、服务与 nft 表均恢复。
- 首轮验收后曾保留 CLI 关闭。用户随后要求启用并扩展实测：当前 6.1 去重开关为 **on**，只选择 `192.168.6.229`，域名为默认 `chatgpt.com api.openai.com`；前端与路由正常，CA 保留。实验节点/进程、loopback 地址、hosts/DNS 及临时服务环境已撤销，Stargate 与透明代理继续运行。
- 扩展验收覆盖真实 LAN 透明入口到隔离解码端的三次正文还原（临时将合成域名绑定实验通道，ratio 3.95）、设备排除、HTTP/1.1/2、SOCKS、并发、完整流式回复、解码端冷重启及前端崩溃约 1.53 秒恢复。启停前后主节点和专用端口出口地址一致；清理后关闭配置仍与初始基线逐字节相同。
- 当前真实主出口/专用出口无解码端，OpenAI 流量仍原样转发；实验收益不能视为生产收益。生产出口/CA/业务灰度和 LuCI 开关尚未验收。记录见 [去重加速](reference/dedup.md)，本轮没有修改生产服务或主仓工作区。

## 2026-10-04 更新

- Mac 七页原型已纳入 [公共预览](../tools/macos-preview/README.md)，完整设计在 [DESIGN.md](../tools/macos-preview/DESIGN.md)。个人凭据、截图与预览包继续留在被忽略的 `.local/`，公共版本仅用示例数据。
- 补齐导入脱敏预览/确认/取消、导入端口显示、节点展示信息编辑/删除、远控入口删除确认、端口推荐与冲突检查；概览和连接记录跟随入口/模式更新，本地域名优先直连。新增节点不自动选择，普通代理与固定远控独立控制。
- 浏览器回归覆盖七页桌面/窄屏、独立启停、导入与删除取消、非法链接、转义、模式同步、内网保护、键盘焦点、脱敏导出与无 HTTP 请求。统一入口 `sh manage.sh check macos-preview`，安装验证依赖见预览 README；默认检查只增加脚本语法，不下载依赖。
- 当前仍是内存中的交互原型；Mac 原生进程、系统代理、Keychain、TUN、签名与公证未实现。设计补充了原生第一阶段 1A–1D 的交付和退出标准，本轮没有操作设备服务。

## 2026-10-03 更新

- 用户要求设计完整 Mac 代理应用并将个人资料留在 `.local/`：已提供 `.local/macos-app/` 七页交互原型（概览、节点、分流、远控、连接、诊断、设置）与完整 `DESIGN.md`；主线覆盖本地代理、系统代理、菜单栏、凭据、恢复和更新，远控固定通道独立。当前是示例数据原型，尚未实现 Mac 原生运行后端、系统代理设置、Keychain、TUN、签名或公证。已有凭据按 `.local/secure/` 的 DMIT、路由器与 Mac 目录整理，包含私密身份/配置快照、普通 AnyTLS 链接及标注已兑换的历史开通链接；没有新签发令牌或更改设备服务、授权。原型七页交互、深浅色、桌面/窄屏布局和独立启停流程通过 Playwright 检查。

- 远控第二版已部署并完成版本与链路复验：普通 AnyTLS 代理与固定端口通道独立，服务发布、访客授权、本地入口拆分；保留旧链接、旧身份与已有 Windows 入口。路由器新增三个页签、链接开通和显式可选普通节点导入，安装支持未开通待命。Mac GUI 当前提供本地交互原型与设计，命令行组件与启动包继续提供，Mac 原生应用及实际桌面登录仍待验收。

- 收尾核查（北京时间 22:55–22:58）：从当前源码重新构建，DMIT 控制端文件及运行进程 SHA-256 均为 `bb34380d8b5e…`，路由器客户端文件及运行进程均为 `41111bf0eca2…`，与重新构建产物一致；路由器远控 init、LuCI 页面和主代理维护脚本、服务器 systemd 单元均与本地一致，两端服务运行并已设自启。路由器正式服务仅 `router/windows`，授权 `mac`，revision 64；使用现有 mac 身份临时启动本机访问端，经完整 AnyTLS/STCP 链路再次通过 RDP 协商（protocol 2），退出后清理验证进程。主代理 UCI/运行配置哈希仍与基线一致，百度 200、Google 204；服务器内层 TLS 健康检查通过，附加端口仍只监听环回。发现旧 Mac 包早于第二版程序，已重新生成两个架构启动包，更新为第二版程序及 revision 64 本地入口快照，并校验包内容、架构、私密文件权限和 SHA-256。`sh manage.sh check` 全部通过，隔离安装回归 74 场景、0 失败。本次没有部署或重启设备服务；确认的是当前 Stargate 远控组件版本，原 AnyTLS 服务仍为既有部署，不代表已升级到上游最新版。

- 安装/升级脚本复审修复：完整备份验证后才能停止或删除组件；损坏 init 不再阻断恢复；安装、回滚和主代理二进制维护统一互斥。升级保持启用/运行状态，重新生成运行配置，路由器允许带旧配置离线升级，必须确认三个本地实例均启动。LuCI 模板与菜单在发布前校验，服务器健康检查读取实际监听地址并验证固定信任。
- 主代理 sing-box 升级/回滚补齐可选远控配置校验、受影响服务重启和失败恢复。新增 bubblewrap 隔离安装回归测试，纳入 `manage.sh check remote`；当前远控组件和维护脚本已核对实机版本，主代理 sing-box 二进制升级/回滚未在本轮实机执行。安装与恢复脚本需要一并提供 `installer-common.sh`，新版回滚器拒绝没有完成标记/校验和的旧备份。

- 实现 `tools/remote-access/` 独立 Go 控制端与同步程序，以及 Linux/OpenWrt 安装、备份回滚和 macOS 启动脚本。原 `anytls://` 链接不变，新增一次性 `stargate://enroll/` 开通格式；没有修改 `third_party/anytls-go` 或其安装器，当前通过独立入口补装。详见 [AnyTLS 远程访问](reference/remote-access.md)。
- 已部署 DMIT `69.63.200.32` 与路由器 `192.168.6.1`。服务器控制 API、授权插件和 frps 仅监听环回地址；两端 frpc 与控制访问走专用 sing-box AnyTLS 出站，无直连回退，不新增公网 RDP 端口。新增连接的内层 TLS 独立固定信任，凭据与私钥保存在私密目录。
- provider `router` 仅授权 visitor `mac`。正式映射 `windows` 指向 `192.168.6.229:3389`，访问端入口为 `127.0.0.1:13389`。LuCI Stargate 的远程访问页已部署，支持查看、添加、删除及手动同步；桌面和手机布局及实际添加/删除通过浏览器验证。
- 映射默认每 60 秒自动同步，离线保留旧配置；候选校验后替换正式 frpc 文件并 reload，失败恢复旧配置。provider 以 frpc 实际运行状态确认应用，visitor 的配置成功不等于目标连通。设备授权、精确访客名单、保留端口和每设备 128 条限额均有后端验证。
- 实机通过完整 AnyTLS/STCP 链路完成 Windows RDP 协商；保持测试 TCP 连接时新增、删除另一映射，原连接保持不断。服务器附加组件更新、重启后自动重连并再次通过 RDP 协商。已生成 Apple Silicon 与 Intel 的 macOS 预开通包，保存于忽略目录 `.local/releases/`；未完成 macOS 上实际 Windows 桌面登录、画面与剪贴板验收。修改/删除当前使用的映射、升级组件或更换节点可能断开会话；撤销访问者也不保证即时终止已建立流。
- 主 Stargate UCI 与运行配置哈希保持不变，百度 HTTP 200、Google HTTP 204 回归通过；原 DMIT AnyTLS 进程未重启。本地 Go 测试、竞态检查和 vet 通过，新增脚本纳入 `sh manage.sh check`。自动同步仅覆盖远控映射，网站分流规则自动更新尚未实现。
- 初装回滚备份：服务器 `/root/stargate-remote-backup-20261002-163314`，路由器 `/root/stargate-remote-backup-20261002-163826`，LuCI `/root/stargate-remote-ui-backup-20261002-164400`。设备按 UTC 命名备份；本地 SSH 私钥权限已改为 `0600`，`.local/` 整体忽略，不提交部署凭据。

## 2026-10-02 更新

- 用户确认近期主要打磨实际使用的 AnyTLS 代理协议体验，多协议扩展不作为当前重点。
- 新增 `third_party/anytls-go` 参考 submodule，来源为 `https://github.com/zji996/anytls-go.git`，跟踪 `zji-dev`，当前固定提交为 `4fd4b878c12df9e2de7cae5dc14f7315107f87fe`。
- anytls-go 仅供协议实现和客户端/服务端行为对照，不参与 Stargate 构建、安装或运行；受管核心仍只有 sing-box。
## 2026-09-22 更新

- 完成独立端口改动复审并修复换绑失败时可能污染 UCI 暂存状态的问题：现在先校验目标节点、原节点、端口和监听地址，再一次性清理旧绑定并写入新绑定；允许换绑时沿用原端口。
- 节点端口测试补充失败换绑不改动原节点及沿用原端口用例；公共端口校验与浏览器端校验拒绝非数字后缀和前导零，避免生成非法 JSON 数字或绕过冲突比较。
- CBI 弹窗将节点下拉框纳入表单归属、标签关联和焦点循环；脚本内嵌节点信息增加安全转义。维护页与节点弹窗颜色改为跟随 LuCI 主题，并修正移动端备份区选择器。
- 修复节点切换/删除提交时重复追加 `node_id`，导致 LuCI 将字段解析为数组并在 Lua `:match()` 处抛出运行时异常的问题；前端改为复用隐藏字段，CBI 后端同时归一化重复表单值。热修前备份为 `/root/stargate-node-form-fix-20260922-005706/backup-files.tar.gz`。
- 修复 `node-use` 只更新 UCI、不生成配置也不重启服务的问题。启用状态下选择节点现在立即执行 `apply-runtime`；失败时恢复原主节点 UCI，并再次同步旧运行态，避免页面选择与 sing-box 实际出口分裂。修复前实机 UCI 已选择 `179.255.98.231`，但 `/etc/stargate/config.json` 仍运行 `69.63.200.32`；部署前备份为 `/root/stargate-node-runtime-fix-20260922-011026/backup-files.tar.gz`。重新应用后 UCI、状态接口和 `anytls-out` 均为 `179.255.98.231`，服务及 nft 防火墙正常，`check` 通过，Baidu 为 HTTP 200（165ms），Google 为 HTTP 204（360ms）。
- 完成 `192.168.6.1` 的分流、DNS、NetBird 私网和防护边界复验，并修复 nft 后端允许直接连接透明端口的问题：直连 `12345` 原本会让 redirect 入站递归连接自身并耗尽 `4096` 个文件描述符；现在只放行带 DNAT 状态的真实透明连接，直接访问立即拒绝，同时按系统 sing-box 服务的既有配置把进程 `nofile` 提升至 `1000000`。部署前备份为 `/root/stargate-transparent-guard-20260922-015409/backup-files.tar.gz` 和同目录 `stargate.nft`。修复后直连 guard 命中且 FD 不增长，隔离 LAN 的 Baidu 200、Google 204、IPv4 UDP/IPv6 TCP DNS、到 `192.168.8.16` 的私网路由均通过；主节点和辅助节点出口分别核对为 `179.255.98.231`、`69.63.200.32`，各 5 轮 Baidu/Google 回归全部成功。没有修改 `192.168.8.1`；其自身会提前接管客户端 53 端口，因此当前机器不能代替外部 NetBird exit client 完成 DNS/默认路由控制面验收。
- 已重新同步至 `192.168.6.1`。本轮部署前备份为 `/root/stargate-review-20260922-003957/backup-files.tar.gz`；13 组部署文件 MD5 与本地一致，Shell/Lua 加载、`node-next-ports`、13 列 `node-list`、`check`、JSON 状态解析和 UCI 暂存检查均通过。服务保持 `running`（sing-box 1.12.25），Baidu 为 HTTP 200（175ms），Google 为 HTTP 204（375ms）。

## 2026-09-21 更新

- 完成多出口分流与节点入站/出站解耦、独立分流端口（Dedicated Port）自动错开推荐与实机部署：
  - 核心分流架构遵循“直连规则全局共用，代理规则按入站映射到对应出口”。
  - 端口防冲突与自动错开：新增 `node-next-ports` 自动扫描主入站、透明代理、DNS 劫持、其他节点独立端口以及系统监听端口（`/proc/net/tcp`），自动推荐连续可用的端口对（如 `10818/10819`、`10820/10821`）；前端表单提供实时冲突比对校验与保存拦截。
  - 出站与入站彻底解耦：节点卡片仅作为出站池（增删改查出口凭据），节点编辑弹窗剥离端口字段；节点下方新增“分流与入站端口”（Inbound Ports）独立卡片，上部整合主入站配置与当前激活节点绑定说明，下部提供独立分流端口表格与“+ 添加独立端口”弹窗，支持按端口设置用途/备注，并可随时切换绑定的出口节点而自动解绑旧节点。
  - 节点编辑保护：`node_update` 在无端口参数传入时自动保留已有独立端口配置，避免编辑节点属性时误清空独立端口。
  - LuCI CBI / JS view 同步支持：`node.lua`、`node.js`、`overview.lua`、`overview.js`、`stargate.po` / `stargate.pot` 同步更新，概览页显示独立端口与端口用途。
  - 验证：本地测试集增加 `tests/nodes.sh`，`manage.sh check` 全套（Shell、Docs、JSON、JS、i18n、Routing、Firewall、Nodes）通过。已部署至实机 `192.168.6.1`，部署前备份位于 `/root/stargate-deploy-20260921-235021/backup-files.tar.gz`；实机验证 `node-next-ports`、`node-list`、`check`、`status`、Lua 语法及 Baidu (HTTP 200) / Google (HTTP 204) 探测均正常。

## 2026-09-14 更新

- 用户授权修复 IPv6 DNS、统一分流优先级，同步仓库/设备，并设计通过 NetBird exit node 使用 Stargate。已部署 `192.168.6.1`，没有修改 `192.168.8.1` 的服务或路由，没有发布新的 NetBird exit route。
- IPv4/IPv6 TCP/UDP 53 均接管。IPv6 DNS 必须绑定具体 LAN 地址（优先 ULA），并 DNAT 到同一地址；多地址 LAN 上通配 `::` + REDIRECT 会选错 UDP 回复源地址。LAN 接口变化有 procd reload trigger，缺可绑定地址时预检失败。
- `.lan`、dnsmasq 配置域、单标签主机名和私网反向解析显式交回 `127.0.0.1` 的 dnsmasq TCP 端口，避免经过 NetBird 管理的系统 resolver。
- DNS 采用用户直连 → 用户代理 → 基础 proxy → 基础 direct；模式自动决定兜底。路由用户域名优先于基础 IP 补充，解析后重查用户 IP 和补充 CIDR。全局代理/仅直连跳过隐藏的旧覆盖和基础规则。旧 UCI `dns.final` 不再决定结果，LuCI 已改为显示自动策略。
- 公网 CIDR 不再加入防火墙 direct4 绕过集合；国内公网 TCP 也进入 sing-box 后分流。Rules 域名测试标明检查范围，未知域名需要解析后才能判定 IP 策略。
- 设备 NetBird 为 0.72.4，会自动向其他 INPUT/FORWARD 链插入接受规则。nft guard 已改到 DNS NAT 之后的 PREROUTING -10，避免被自动放行覆盖。NetBird 到其他私网目标仍保持原路径，到本路由器的 DNS 也按新策略接管。
- 验证：`sh manage.sh check`；四种模式实机配置校验；nft dry-run；正式 DNS 32 组查询通过，覆盖 IPv4、ULA、GUA、手填公网 IPv6 DNS 及 TCP/UDP；回归确认 UDP 反向 NAT。LAN 无应用代理：百度/Facebook/GitHub 200，Google/gstatic 204，ChatGPT TLS 成功但站点返回 403；不能据此宣称 ChatGPT 业务访问已通过。
- 本机 Windows DNS 缓存已清理。LAN UDP/443 和公网 IPv6 TCP 探测均立即拒绝；原 NetBird 私网对端 ICMP 正常。隔离验证进程和临时 nft 表已移除。
- 最终部署前备份：`/root/stargate-fix-20260914-114242/files.tar.gz`、`stargate.nft`、`firewall.nft`；目录内 `rollback.sh` 可恢复本次文件和 Stargate 表。已实际执行过回滚。最终部署已通过首轮回归并取消自动回滚计时。
- [NetBird 出口设计](reference/netbird-exit-node.md) 区分已部署数据面、尚未执行的控制台配置和远端验收。普通 UDP 仍不经代理，公网 IPv6 仍拒绝；iptables 新增 IPv6 DNS 路径尚未实机验收，当前出口方案基于 S20M nft。

## 2026-09-07 更新（历史记录）

2026-09-08 概览精简：主页只保留运行状态、版本、连接检测和服务/流量开关，不显示节点地址或节点名称；端口与 NetBird 接口移至高级页。共用独立概览样式，重置主题浮动字段布局，移除冗余说明并修正深色主题操作栏背景。已部署 S20M，Playwright 验证深浅色主题下 390/1440/2048 像素布局、控件无重叠、连接检测及主页 HTML 无节点 IP。

- 用户授权透明代理启用时默认接管 NetBird 接口 `wt0`；`inbound.netbird_proxy=0` 可关闭，`inbound.netbird_interface` 可配置接口名。透明代理总开关仍默认关闭，不修改 NetBird 服务、控制面、出口选择或发布路由。
- IPv4 TCP、公网 DNS、QUIC 阻断及公网 IPv6 guard 覆盖 LAN 和受管 NetBird 接口；NetBird 到私有网段的访问（包含内网 DNS）保持原路径。当前仍不代理一般 UDP 或公网 IPv6。
- nftables 规则先完整校验，再以同一事务替换 Stargate 表。后端状态显示受管接口。
- LuCI CBI 共用提交动作、上传反馈及弹窗层级实现。维护页移除嵌套表单，修改动作使用带会话 token 的 POST，节点删除/回滚/重置有确认；移动端文件控件与节点弹窗已修正。
- 概览移除提前执行的运行态提交钩子，使用 LuCI 正常提交和既有 procd reload trigger；JS 概览也取消重复应用。页面移除未支持的 TProxy 选项，后端在改动配置前拒绝该透明转发模式。
- 已部署 `192.168.6.1`，未修改 `192.168.8.1`。部署前备份为 `/root/stargate-upgrade-20260907/files.tar.gz` 和 `firewall.nft`。
- 验证：`sh manage.sh check`；实机 sing-box 校验；Google 本机代理和 LAN 客户端显式 IPv4 无应用代理请求均 HTTP 204；NetBird 对端 ICMP 正常；Playwright 桌面/手机六页面截图、弹窗遮挡/退出、空上传提示、临时节点添加删除、NetBird 开关保存后的规则撤销与恢复均通过。
- 验证边界：当前控制面提供的 exit node 仍是 GL-MT6000，S20M 未新增出口路由；尚未使用出差客户端完成选择 S20M 出口后的端到端实测。不能把本机 HTTP 检测等同于 NetBird 出口验证。

## 项目定位

Stargate 是面向 OpenWrt 24 的 sing-box 管理平台。长期目标是参考 PassWall2 的优秀经验，覆盖节点管理、DNS、透明代理、分流、诊断、备份回滚和前端控制台，但默认行为更保守、状态更可解释、配置切换更可验证。

第一阶段只解决一个窄问题：让 AnyTLS 节点通过 `sing-box` 在路由器上稳定跑起来，并默认只提供本机 `127.0.0.1` SOCKS/HTTP 入站。

## 已确认方向

- 主代理只管理 `sing-box` 一个核心；用户显式授权的可选远程访问组件另有独立 STCP 服务边界。
- 第一阶段优先支持 AnyTLS URI。
- 配置生成后必须先执行 `sing-box check`，通过后再切换。
- 新配置先写入 `.next`，正式替换前备份上一份配置。
- 生成结果与当前配置相同时不重复替换或覆盖备份；脚本已经准备好配置后重启 init 时不会再次生成，避免把上一份可回滚配置覆盖成当前配置。
- 启动失败时尝试回滚上一份配置。
- DNS 优先写 sing-box 内部 DNS；DNS 重定向默认开启，但只有透明代理防火墙规则应用时才接管受管设备的 53 端口。
- 默认不接管全局网络，不启用透明代理。
- 配置和状态尽量结构化，便于脚本、前端和 AI 共同读写。
- `third_party/` 只放参考仓库，Stargate 代码不能引用或依赖其中内容。

## 当前实现

- `scripts/stargate.sh` 提供 `install`、`configure`、`status`、`start`、`stop`、`restart`、`check`、`uninstall`。
- `luci-app-stargate/` 提供第一版 OpenWrt LuCI 管理前端包，包括 UCI 配置、procd 服务、LuCI JS 页面、Lua CBI fallback 页面和配置生成后端。LuCI 后端以 `/usr/share/stargate/stargate.sh` 为统一入口，具体能力拆在 `/usr/share/stargate/lib/*.sh`。
- LuCI 页面源码默认英文，`po/zh-cn/stargate.po` 提供简体中文翻译，跟随 OpenWrt LuCI 语言切换。
- `configure` 交互式读取 AnyTLS URI，生成 `/etc/stargate/config.json`。
- `/etc/init.d/stargate` 使用 procd 启动 `/usr/bin/sing-box run -c /etc/stargate/config.json`。
- `third_party/openwrt-passwall2`、`third_party/sing-box` 和 `third_party/anytls-go` 已作为 submodule 添加，仅供参考。
- 默认监听：
  - SOCKS: `127.0.0.1:10808`
  - HTTP: `127.0.0.1:10809`
- `examples/anytls.json` 是结构化输入方向示例，不是当前脚本直接读取的完整 sing-box 配置。
- LuCI 第一版设计见 `docs/reference/luci-platform.md`。
- 2026-05-10 测试路由器上系统已有 `/usr/bin/sing-box`，PassWall2 也配置使用该路径。Stargate 应共用系统 sing-box 二进制，但保持独立配置和服务。
- 2026-05-10 在测试路由器上做过隔离测试：`sing-box check` 通过，短时运行只监听临时本机端口，没有接管透明代理、DNS 或防火墙。
- 2026-05-11 在路由器上部署 LuCI 时发现该固件不支持 Lua controller 的 `view()` 入口，已改用 `cbi()` + `luasrc/model/cbi/stargate/client/*.lua`。服务菜单已正常出现。
- Overview 状态面板参考 PassWall2 的点击式检测体验；未运行时检测会明确显示 Stargate 未运行。Stargate 运行时连接检测走本地 HTTP 入站，只验证节点和本机代理可达性，不再把“防火墙表存在”误标为已经走过透明代理。透明转发是否真正承载 LAN 流量应结合 firewall status 中的 DNS、transparent 和 direct-bypass 规则计数判断。
- Overview 保留状态、连接检测和勾选式启用入口：先勾选本机代理，之后才允许勾选透明代理，并通过 LuCI 右下角保存应用提交。透明代理默认仍关闭，不会在未显式勾选时接管网络。
- Overview 保存后会调用统一的运行态同步入口：`global.enabled=0` 时停止 Stargate、禁用 init 自启并清理 Stargate 防火墙规则；`global.enabled=1` 时按当前本机/透明代理配置生成配置、校验并启动。init 脚本本身也会尊重 `global.enabled`，避免重启后绕过 LuCI 重新拉起代理。
- 日志独立为 Logs 页；Maintenance（维护）页分为 `sing-box 设置` 和 `备份还原` 两块。备份包含 UCI、生成配置、direct/proxy 源文件与编译规则以及全部 GeoIP `.srs`；恢复前校验 manifest、归档路径、文件类型和 UCI 语法，恢复后通过 `apply-runtime` 同步服务与防火墙。sing-box 升级使用压缩回滚副本，写入前检查 overlay 空间，新文件在同目录完成版本和配置检查后原子替换；运行中替换失败时自动恢复旧二进制。
- Logs 页默认过滤 sing-box 直连出站超时噪声并移除 ANSI 颜色码，同时保留原始日志视图和清理系统日志入口。
- 未配置当前节点时，Overview 会显示阻塞提示；init 脚本启动前会再次检查当前节点，防止绕过 LuCI 启动。
- Node 页开始提供轻量节点列表，支持手动添加 AnyTLS、通过 `anytls://` 链接添加、编辑节点、使用节点和删除节点。新增和链接添加入口位于节点列表上方，节点编辑和“使用此节点”跟随列表行。第一版不做订阅和多协议导入。
- 节点和入站端口在后端统一校验为 `1..65535`；AnyTLS URI 的密码、SNI 和标签按 URI 百分号编码解码，字面量 `+` 不会被错误转换为空格。
- DNS 页使用预设下拉加自定义兜底：直连 TCP DNS + 代理域名 DoH；模式决定默认解析器。IPv4/IPv6 DNS 同时接管，用户覆盖优先，基础 proxy 优先于 direct，本地域名交回 dnsmasq。详见架构中的 DNS 策略。
- Advanced 页提供“转发配置”，会自动优先使用 nftables，缺失时回退 iptables，并提供能力检测、应用透明代理转发和清理 Stargate 转发；工具只管理 Stargate 自己的规则，不修改 PassWall2/OpenClash 规则。某些固件可能只有 iptables 或缺少 `kmod-nft-*`，此时会自动回退。
- Stargate 透明转发会只读检测 PassWall2、PassWall、OpenClash 等已启用或运行状态；默认发现冲突即拒绝应用，除非操作者明确设置 `safety.allow_proxy_conflict=1` 或临时环境变量 `STARGATE_ALLOW_PROXY_CONFLICT=1`。
- Rules 页改为 Loyalsoldier clash-rules + sing-box GeoIP rule-set 基础规则体系，不随包内置规则数据，也不内置去广告规则。用户需要显式更新规则，后端将 `direct/private/cncidr/lancidr` 合成为直连域名/CIDR rule-set，将 `proxy/gfw/tld-not-cn/telegramcidr` 合成为代理域名/CIDR rule-set，并额外下载 MetaCubeX 的 `geoip-cn/google/facebook/twitter/telegram` `.srs` 供裸 IP 分流使用；页面只暴露黑名单/白名单模式和少量用户覆盖规则，默认出站与代理出站由模式自动决定。
- 黑名单模式保持“命中 Proxy 才代理，命中 Direct 或未命中则直连”。透明代理不会因为目标是 TCP/443 就默认代理；HTTPS 代理判断依赖 DNS 劫持带来的域名、TLS/HTTP sniff、基础域名规则和 GeoIP rule-set 命中。用户手写直连仍最高优先级；上游基础规则同时命中 direct 和 proxy 时，proxy 优先，避免 `gstatic.com`、`gvt1.com` 等 Google 相关域名被直连规则提前截走。域名规则未命中时，会先用直连 DNS 解析一次，再用 GeoIP rule-set 对解析出的地址复判，避免 Google/Meta 等裸 IP 被落到默认直连。
- Rules 页提供域名/IP 策略测试。域名结果明确不包含目标 IP 复判或真实连接验证；未命中域名规则时返回需要解析，不把兜底猜测显示成已验证结果。
- Rules 页支持用户直连/代理 IPv4 IP/CIDR，由 sing-box 统一判定；防火墙仅绕过私网/保留地址。基础 GeoIP 补充仍包含 `104.244.43.0/24`、`175.41.128.0/18`，并在域名解析后重新检查。
- 阻断 QUIC 默认开启，在防火墙转发层拒绝受管 LAN 设备的 `UDP/443`，使浏览器或应用回退到 TCP/TLS。该选项只处理 `UDP/443`，不会影响其他 UDP 端口或把普通直连 IP 改成代理。
- 阻断 WebRTC STUN/TURN 默认开启，在同一 guard 层拒绝受管 LAN 设备发往 `UDP/3478-3481`、`5349-5350`、`19302-19309` 的流量。redirect 模式不代理普通 UDP，不拦这些端口时页面里的 STUN 会拿到设备家宽公网 IP；本规则不拦代理进程 OUTPUT，实际出站由分流决定，不能保证本机代理入站一定使用远端出口。端口级阻断，不覆盖自建 STUN 的非标准端口。
- nft NAT PREROUTING 为 -110，DNS 在通用 TCP 重定向前；IPv6/QUIC guard 为 PREROUTING -10，避免 NetBird 的外部 FORWARD 自动放行。iptables fallback 仍使用既有链前插逻辑，NetBird guard 兼容性未验收。
- `docs/reference/deployment-notes.md` 记录当前实机部署、分流验证、DNS、QUIC、防火墙和日志排障经验，便于换机器部署时按清单复核。

## 当前实机状态

- 当前 S20M 测试路由器运行 ImmortalWrt `25.12-SNAPSHOT r38139-45f7c116ea`、kernel `6.12.91`、board `clx,s20m`，防火墙为 fw4/nftables，LAN 为 `192.168.6.1/24`，WAN 从上级 `192.168.1.1` 获取地址。
- 该固件使用 `apk`，不是 `opkg`。LuCI 软件包页面已适配 apk；后续缺包用 `apk add`，不要混装 opkg，也不要做全量包升级。
- Stargate LuCI 版已部署到实机；`sing-box` 由系统 apk 安装到 `/usr/bin/sing-box`，当前版本 `1.12.25-r1`。LuCI 服务菜单应出现 Stargate，后端 `/usr/share/stargate/stargate.sh status` 正常返回。
- 当前已配置 AnyTLS 节点，并已更新基础规则。Stargate 处于 enabled/running，透明代理为 redirect 模式，nftables 表 `inet stargate` 已应用；Baidu、Google、GitHub 本机 HTTP 代理检测通过，LAN 透明路径另以规则计数和局域网设备实测确认。
- 防火墙后端识别为 `nft`。nft 规则生成使用 `meta l4proto tcp redirect to :PORT`，直连 CIDR 使用 interval set + `auto-merge`。Stargate 的 PREROUTING 使用 `dstnat - 10`，早于固件常见的 dnsmasq DNS 劫持和其他代理入口；关键规则带计数器，状态以 `/usr/share/stargate/stargate.sh firewall-status` 和 `nft list table inet stargate` 共同确认。
- 实机已做低风险精简：停用文件共享、Docker、OpenClash、Cloudflared、EasyTier、HAProxy、NFS 等非基础服务；保留 network、firewall、dnsmasq、odhcpd、dropbear、uhttpd、rpcd、时间同步和 MTK/系统服务。
- 路由器本机 DNS 已固定补充 dnsmasq 上游 `223.5.5.5` 和 `119.29.29.29`，避免新镜像只写入 IPv6 link-local resolver 时解析失败。
- 近期备份位置：优化前 `/root/stargate-preopt-20260614-002212`，Stargate 安装前 `/root/stargate-install-pre-20260614-003106`。S20M nftables 镜像构建资料见 `tools/s20m-nftables/` 和 `docs/reference/s20m-nftables-build.md`。

## 当前边界

- 不移动或删除 `scripts/stargate.sh`，它仍是当前稳定命令实现。
- 不把项目强行拆成 monorepo；可选远程访问组件保持独立目录、配置、安装和回滚入口。
- 不新增空的 `apps/`、`packages/` 或复杂工程目录。
- 不从 `third_party/` import、source、复制运行时路径或建立构建依赖。
- LuCI 前端和 IPv4 TCP 透明代理已实现；订阅、多协议导入仍属于未来阶段。

## 验收标准

本阶段完成时应满足：

- 文档入口清晰，下一轮先读 `AGENTS.md`、`docs/current.md`、`docs/reference/architecture.md` 即可接上。
- README 指向当前真实结构和统一验证入口。
- 未来方向放在 `docs/roadmap.md`，当前事实放在 `docs/reference/`。
- 本地检查命令可执行。

## 验证命令

```sh
sh manage.sh check
```

OpenWrt 设备上的功能验证：

```sh
sh scripts/stargate.sh install
sh scripts/stargate.sh configure
sh scripts/stargate.sh check
sh scripts/stargate.sh start
sh scripts/stargate.sh status
```

连通性测试示例：

```sh
curl --socks5-hostname 127.0.0.1:10808 https://www.cloudflare.com/cdn-cgi/trace
```

## 下一步

近期优先对照 `third_party/anytls-go` 的 `zji-dev` 实现梳理 AnyTLS 节点导入、连接稳定性、诊断和恢复体验，结合实际节点确定改进项并逐项验证。

NetBird 待办保留：按 [NetBird 出口设计](reference/netbird-exit-node.md) 配置测试组、默认路由和专用 DNS；先由远端测试客户端手动选择 S20M，验证入口权限、出口分流、IPv6/QUIC、私网互通及重连后行为，再决定是否扩大启用范围。PassWall2 等其他透明代理仍在运行时，Stargate 透明转发应被拒绝。
