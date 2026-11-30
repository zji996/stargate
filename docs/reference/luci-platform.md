# LuCI 平台设计

## 第一版目标

第一版 LuCI 前端只做“能稳定生成、检查、应用 sing-box 配置”的最小平台，不复刻 PassWall2 的完整复杂度。

当前包含 9 个页面：

- Overview：精简状态面板、运行中走本地 HTTP 代理的连通性测试与勾选式启用入口。本机代理启用 SOCKS/HTTP；透明代理必须先勾选本机代理后才能勾选，并额外启用 sing-box `redirect` 入站（不支持且后端会拒绝 `tproxy`）。保存配置通过 `ucitrack/luci-app-stargate.json` 走标准 `/etc/init.d/stargate reload` → `apply-runtime` 单一路径。
- Node：出站节点池（手动添加 AnyTLS、通过 `anytls://` 链接添加、行内使用节点、弹窗编辑/删除）与解耦的“分流与入站端口”（主入站配置与辅助节点独立分流端口、自动端口推荐与冲突拦截）。
- DNS：直连 TCP DNS + 远端 DoH 的基础组合，按分流模式自动决定兜底，本地域名显式交回 dnsmasq。
- Rules：基于 Loyalsoldier clash-rules + MetaCubeX GeoIP `.srs` 的黑名单/白名单分流、少量用户直连/代理域名与 IP 覆盖、QUIC/WebRTC STUN 阻断开关及策略测试。
- Advanced：透明代理转发配置（nftables 优先、iptables 回退）与受管 NetBird 接口设置，集中放置转发应用、状态查看与清理动作。
- Deduplication：去重编解码开关、设备（IP/网段）、目标域名和运行状态；收窄目标保留现有 CA，通过独立事务入口应用。二进制仍须单独安装，详见 [去重加速](dedup.md)。
- Remote access：可选 AnyTLS 远程访问页面，管理固定通道、发布服务、访客授权与本地入口，详见 [AnyTLS 远程访问](remote-access.md)。
- Maintenance：分为 `sing-box 设置` 和 `备份还原` 两块；前者支持执行文件路径设置与 `sing-box` 二进制原子升级/回滚（校验 overlay 空间、压缩回滚副本、可选远控配置检查、失败自动恢复旧二进制），后者提供配置与规则备份还原（严检 manifest/路径/UCI 语法与失败回滚）、恢复默认配置和生成配置回滚。
- Logs：最近的 Stargate 和 sing-box 日志（默认过滤直连超时噪声并清理 ANSI 颜色码，保留原始日志视图）。

未配置当前节点时，Overview 会提示先配置当前节点。回滚动作不依赖当前节点，因为它恢复的是上一份已校验过的正式配置。init 脚本也会在启动前检查当前节点，避免通过 LuCI 之外的路径启动一个没有节点的 sing-box 服务。

## 多语言

LuCI 页面使用英文作为源码默认语言，并通过 LuCI gettext 机制提供翻译：

- `po/templates/stargate.pot`：翻译模板。
- `po/zh-cn/stargate.po`：简体中文翻译（另提供 `po/zh_Hans` 符号链接以兼容新版 OpenWrt LuCI 构建体系）。

页面语言跟随 OpenWrt 的 LuCI 语言设置。当前目标是原生支持中英文切换，后续增加其他语言时只需补对应 `po/<lang>/stargate.po`。

## LuCI 兼容性

Stargate 同时保留两套 LuCI 页面入口：

- 现代 LuCI JS view：`htdocs/luci-static/resources/view/stargate/*.js`
- 旧式 Lua CBI fallback：`luasrc/controller/stargate.lua` 和 `luasrc/model/cbi/stargate/client/*.lua`

原因是不同 OpenWrt 固件的 LuCI 形态差异很大。2026-05-11 在一台 OpenWrt 24 系列测试路由器上实测：

- 设备有 `/usr/share/luci/menu.d/`，但现有服务菜单主要来自 `/usr/lib/lua/luci/controller/*.lua`。
- Lua controller 中调用 `view("stargate/overview")` 会报错：

```text
/usr/lib/lua/luci/controller/stargate.lua:12: attempt to call global 'view' (a nil value)
```

- 该固件需要使用 `cbi("stargate/client/overview")` 这类旧式 CBI 入口。
- 修正后部署到：
  - `/usr/lib/lua/luci/controller/stargate.lua`
  - `/usr/lib/lua/luci/model/cbi/stargate/client/*.lua`
- 清理 `/tmp/luci-indexcache`、`/tmp/luci-modulecache` 并重启 `rpcd`、`uhttpd` 后，LuCI 索引中出现 `luci.controller.stargate` 和 `Stargate`。

因此第一版不要删除 Lua CBI fallback。现代 JS view 可以继续保留，用于支持新版 LuCI；旧固件使用 CBI 页面确保菜单能稳定出现。

### 部署排错顺序

如果 LuCI “服务”菜单里看不到 Stargate：

1. 确认 `/etc/config/stargate` 存在。
2. 确认 `/usr/lib/lua/luci/controller/stargate.lua` 存在，且里面使用 `cbi()`，不是 `view()`。
3. 确认 `/usr/lib/lua/luci/model/cbi/stargate/client/*.lua` 已部署。
4. 清理缓存：

```sh
rm -rf /tmp/luci-indexcache /tmp/luci-modulecache
/etc/init.d/rpcd restart
/etc/init.d/uhttpd restart
```

5. 访问 LuCI 后检查索引：

```sh
grep -R "stargate\\|Stargate" /tmp/luci-indexcache /tmp/luci-modulecache 2>/dev/null
```

如果仍然失败，先看 `logread` 中的 `uhttpd` / `luci.dispatcher` 错误，不要直接改业务脚本。

## 从 PassWall2 吸收的经验

PassWall2 的强项是 OpenWrt 集成完整，覆盖节点、订阅、DNS、透明代理、规则、服务状态和日志。但第一版 Stargate 不直接照搬它的复杂菜单和多核心编排。

当前吸收的经验：

- LuCI 作为主要管理入口。
- 服务配置进入 UCI，运行配置由后端生成。
- 用户操作必须经过生成、校验、应用的步骤。
- DNS、规则、透明代理、安全策略分页面表达。
- 系统级接管能力必须显式开关，不作为默认行为。

### 节点列表

Node 页参考 PassWall2 的节点列表体验，但第一版范围更窄：

- 支持手动添加 AnyTLS 节点。
- 支持通过 `anytls://password@host:port/?insecure=1&sni=example.com#name` 链接添加节点。
- 支持在节点列表行中打开弹窗编辑节点。
- 支持通过列表行的单选状态和“使用此节点”按钮把节点设为当前使用节点。
- 支持删除节点。
- “使用”节点会复制到 `config node 'node'`；当 `global.enabled=1` 时后端 `node-use` 会立即执行 `apply-runtime` 同步运行配置与服务，失败时恢复原主节点 UCI 并重新同步旧运行态，避免页面选择与 sing-box 实际出口分裂；当服务未启用（`global.enabled=0`）时仅保存 UCI。
- 节点卡片与独立入站端口已解耦：节点编辑弹窗仅维护出口凭据，节点下方提供独立的“分流与入站端口”卡片管理主入站及辅助节点独立端口（`enable_port`、`socks_port`、`http_port`、`listen`、`port_label`），支持 `node-next-ports` 自动错开推荐端口对与实时冲突校验；后端 `node-list` 输出 13 列（依次追加 `enable_port`、`socks_port`、`http_port`、`listen`、`port_label`），`status` JSON 包含 `aux_nodes`（含 `outbound`，复用主节点时为 `anytls-out`）。

暂不支持订阅、批量导入、多协议转换、分组拖拽、自动测速排序。VLESS、Trojan、VMess 等协议应等后端生成器真正支持后再开放，避免 UI 看起来支持但运行层不可用。

## 后端结构

`luci-app-stargate/root/usr/share/stargate/stargate.sh` 是 LuCI 版后端统一入口，只负责加载模块和分发命令。具体实现拆在 `root/usr/share/stargate/lib/`：

- `common.sh`：UCI 读取、通用校验、DNS 预设和基础解析工具。
- `nodes.sh`：节点添加、链接解析、编辑、启用和删除。
- `rules.sh`：规则状态、规则测试和路由匹配辅助。
- `rules_update.sh`：clash-rules 下载、转换和 rule-set 编译。
- `config.sh`：sing-box 配置生成、校验、应用和回滚。
- `service.sh`：服务启停、状态、连通性探测和日志。
- `firewall.sh`：iptables/nftables 转发规则应用、清理和状态。
- `maintenance.sh`：备份还原、默认配置恢复和 sing-box 二进制升级/回滚。

LuCI 后端整体负责：

- 从 `/etc/config/stargate` 读取 UCI 配置。
- 生成 `/etc/stargate/config.json.next`。
- 调用 `sing-box check` 校验。
- 校验通过后替换 `/etc/stargate/config.json`。
- 应用前备份上一份配置。

它不引用 `third_party/`，也不依赖 PassWall2 的 Lua 工具。

## sing-box 二进制

Stargate 默认使用 `/usr/bin/sing-box`，也就是 OpenWrt 系统已安装的 sing-box。路由器实测中 PassWall2 的 `sing_box_file` 也是 `/usr/bin/sing-box`，因此第一版应共用这个系统二进制。

不建议复制 PassWall2 私有文件或另放一份 sing-box：

- 共用系统二进制可以避免版本漂移和重复占用存储。
- Stargate 使用独立配置 `/etc/stargate/config.json`。
- Stargate 使用独立服务 `/etc/init.d/stargate`。
- 不读取或修改 `/etc/config/passwall2`，只在诊断时可只读参考。

## 路由器测试记录

2026-05-10 到 2026-05-11 在测试路由器上做过非接管测试和 LuCI 部署测试：

- OpenWrt: 24 系列，aarch64 路由器
- sing-box: `/usr/bin/sing-box`, 1.13.11-r1
- PassWall2: 已安装，`enabled=0`，配置中的 `sing_box_file=/usr/bin/sing-box`
- 空闲测试端口：临时本机 SOCKS/HTTP 端口
- 隔离 UCI：临时 UCI 配置目录
- 生成配置通过 `sing-box check`
- 短时运行只监听临时本机端口
- 测试后已停止进程并清理临时目录
- LuCI 服务菜单在该固件上需要 Lua controller + CBI 页面，不能只依赖 `menu.d` + JS view。

本次测试发现 sing-box 1.13.11 对缺失 `route.default_domain_resolver` 会报废弃错误，因此生成器已固定写入：

```json
"default_domain_resolver": "direct-dns"
```

Overview 的 Baidu / Google / GitHub 连通性检测采用保守且明确语义的实现：

- Stargate 未运行时直接返回未运行提示，不冒充代理连通。
- Stargate 运行时通过本地 HTTP 入站（`--proxy http://<http_listen>:<http_port>`，监听 `0.0.0.0`/`::` 时自动回落到 `127.0.0.1`）发起探测，只验证节点与本机代理可达性，不把“防火墙表存在”误标为已经过 LAN 透明代理；透明转发是否真正承载 LAN 流量应结合 `firewall-status` 规则计数与局域网设备实测确认。
- 页面只传固定目标 `baidu`、`google`、`github`，后端映射 URL，不接受任意 URL。
- 使用 GET 请求和跳转跟随，不依赖部分站点可能不稳定的 HEAD 行为。
- 返回 HTTP 状态、总耗时、DNS/TCP/TLS 阶段耗时，以及 `ip route get` 看到的 `dev` / `src`，便于排查路由与出口变化。

## DNS 设计

第一版默认组合：

- `local`：系统本地解析器，作为兜底。
- `direct-dns`：直连 DNS，默认阿里 DNS TCP 预设 `tcp://223.5.5.5`。
- `remote-doh`：远端 DoH，默认 Google 域名 DoH 预设 `https://dns.google/dns-query`，通过 `anytls-out` 出站。
- DNS 兜底跟随分流模式：黑名单/仅直连为 `direct-dns`，白名单/全局代理为 `remote-doh`；本地域名使用显式 dnsmasq resolver。DNS 与路由均按用户覆盖、基础 proxy、基础 direct 的顺序判断，旧 UCI `dns.final` 不再控制生成结果。
- `route.default_domain_resolver`：默认 `direct-dns`，用于解析出站服务器域名，避免依赖 sing-box 1.12 后的废弃行为。

这对应用户希望的“tcp doh 的 dns”：直连侧优先 TCP，代理侧优先 DoH。DNS 重定向默认开启，但只有透明代理防火墙规则应用后才会接管受管设备的 IPv4/IPv6 TCP/UDP 53；后续可以继续扩展 DoT、HTTP/3 和 FakeIP。

LuCI 页面不再要求用户手工拼协议、服务器和 DoH path。直连 DNS 与远端 DNS 均提供预设下拉，预设会完整写入 sing-box 所需的 type/server/path；选择 `Custom` 时才显示自定义传输、服务器和 path。这个设计吸收 PassWall2 的服务商预设经验，但减少高级选项默认暴露，降低 DNS 配置失效概率。

## 规则分流设计

第一版使用 sing-box `rule_set`，规则来源改为 `Loyalsoldier/clash-rules` 的 release 文本列表，并配合 MetaCubeX 的 sing-box GeoIP `.srs`：

- 上游直连列表：`direct.txt`、`private.txt`、`cncidr.txt`、`lancidr.txt`，合成为 `/usr/share/stargate/rules/direct.json` 并编译为 `direct.srs`
- 上游代理列表：`proxy.txt`、`gfw.txt`、`tld-not-cn.txt`、`telegramcidr.txt`，合成为 `/usr/share/stargate/rules/proxy.json` 并编译为 `proxy.srs`
- 直连 GeoIP：`geoip-cn.srs`
- 代理 GeoIP：`geoip-google.srs`、`geoip-facebook.srs`、`geoip-twitter.srs`、`geoip-telegram.srs`
- 内置代理 GeoIP 补丁：默认包含 `104.244.43.0/24` 和 `175.41.128.0/18`，用于覆盖当前已观测的上游 GeoIP 漏段，不在 Rules 页暴露为常规用户选项
- 运行时格式：`binary`
- 用户自定义直连域名：生成优先 route rule，出站为 `direct`
- 用户自定义代理域名：生成优先 route rule，出站为 `anytls-out`
- 用户自定义直连/代理 IP：作为少量例外覆盖；基础 CIDR 与 GeoIP 规则已经覆盖常见直连和代理 IP 段
- 匹配顺序（与 [架构](architecture.md#规则策略) 一致）：私网 IP 与本地域名直连 → 用户直连域名/IP → 用户代理域名/IP（按入站分派）→ 内置代理补丁、上游代理与 GeoIP 代理（按入站分派，上游与直连冲突时 proxy 优先）→ 上游直连与 GeoIP 直连（全局直连）→ 未命中域名时按模式 DNS 兜底解析后复判私网/用户 IP/基础及 GeoIP IP → 模式兜底
- 黑名单模式：未命中默认 `direct`
- 白名单模式：未命中默认 `anytls-out`

Stargate 不再内置离线 fallback 规则文件，也不随包携带 clash-rules、GeoIP 或去广告列表。Rules 页提供显式“更新基础规则”入口，后端下载文本列表并转换、编译为 sing-box binary rule-set，同时下载 GeoIP `.srs`。生成配置时如果规则文件缺失会直接失败并提示先更新规则，避免悄悄使用旧规则或空规则。

Rules 页刻意不暴露默认出站和代理出站这类实现细节。用户只选择黑名单或白名单模式：黑名单表示默认直连、代理列表命中走节点；白名单表示默认走节点、直连列表命中直连。自定义域名入口保持简单：每行一个域名，分别放入“用户直连域名”和“用户代理域名”。这吸收 PassWall2 允许用户覆盖分流的经验，但不引入设备 ACL、端口矩阵、复杂 DNS hosts 等第一版暂不需要的配置面。

## 暂不启用的能力

第一版已经提供透明代理入站开关和 Stargate 自己的转发配置：

- Advanced 页的转发配置只管理 Stargate 自己的规则，支持应用、状态查看和清理。
- 不接管 dnsmasq。
- 不修改 DHCP 下发 DNS。

后续实现这些能力时，必须先做 dry-run、环境探测和失败回滚。
