# 当前状态

> 2026-09 至 2026-11 的脱敏历史实机记录已归档至 [docs/changelog.md](changelog.md)。

## 当前目标

Stargate 是面向 OpenWrt 24 的 `sing-box` 管理平台，目标是提供清晰、可验证、可回滚的代理管理体验。当前以 **AnyTLS** 协议为核心，持续打磨节点导入、连接稳定性、诊断恢复、工程门禁与文档一致性；多协议与订阅扩展暂不作为重点。

## 当前能力基线

- **单一主代理核心**：共用系统 `/usr/bin/sing-box`，独立维护 `/etc/stargate/config.json` 与 `/etc/init.d/stargate`；每次切换均写入 `.next`、`sing-box check` 预检、备份 `.bak`，启动失败自动回滚。
- **LuCI 管理前端（`luci-app-stargate/`）**：提供 9 个页面（Overview、Node、DNS、Rules、Advanced、Deduplication、Remote access、Maintenance、Logs），兼容现代 JS view 与 Lua CBI fallback，支持 `po/zh-cn` 与 `po/zh_Hans` 中文翻译，打包 `Makefile` 含 `prerm` 清理钩子。
- **统一保存触发路径**：通过 `ucitrack/luci-app-stargate.json` 走标准 `/etc/init.d/stargate reload` → `apply-runtime` 单路径同步运行态（已移除 Overview 页面重复钩子）；后端与远控维护均带互斥锁保护。
- **多出口与规则/DNS/防火墙**：
  - 节点出站池与独立代理入站端口解耦，支持 `node-next-ports` 自动错开推荐、13 列 `node-list`、`node-use` 启用态立即同步与失败回滚。
  - 直连 TCP DNS + 远端 DoH，IPv4/IPv6 53 端口接管（IPv6 绑定具体 LAN 地址），本地域名交回 dnsmasq；路由与 DNS 遵循“用户直连 → 用户代理 → 基础 proxy → 基础 direct → 模式兜底”。
  - IPv4 TCP `redirect` 透明代理（已移除并拒绝 `tproxy`），优先 nftables 单事务预检替换、缺失时回退 iptables；含公网 IPv6 guard、QUIC（UDP/443）与 WebRTC STUN/TURN 端口阻断、受管 NetBird 接口数据面支持，以及对 PassWall2/OpenClash 的只读冲突拒绝。
- **维护与安全加固**：Maintenance 页支持配置/规则备份还原（严检与失败回滚）及 `sing-box` 原子升级/回滚；LuCI 端点具前置 CSRF 校验、上传大小与路径校验、XSS 转义及收紧后的 rpcd ACL。
- **独立可选组件**：
  - `tools/dedup/`：去重加速前端构建、升级（带回滚闭环）与设备侧 CA 同步（全量 Name Constraints 校验），详见 [去重加速](reference/dedup.md)。
  - `tools/remote-access/`：独立 Go 控制端与 frp STCP 远控组件（`flock` 锁、撤销清理、BusyBox 兼容安装/回滚），详见 [AnyTLS 远程访问](reference/remote-access.md)。
  - `tools/macos-preview/`：七页离线交互原型（尚无 Mac 原生后端）。

## 当前边界

- 不默认启用透明代理，不修改 dnsmasq 上游、DHCP 或系统防火墙授权。
- 不管理 PassWall2、OpenClash、NetBird 等其他服务（最多只读检测冲突）。
- 保留 `scripts/stargate.sh` 作为独立最小 CLI 入口；不拆出空 `apps/` 或无运行单元的 monorepo 目录。
- 严格遵守 `third_party/` 只读参考边界：Stargate 代码、构建、CI 与运行均不依赖 `third_party/`。
- 公开文档与仓库中禁止提交真实内网/公网 IP、个人路径、私钥或凭据（私密部署资料仅放 `.local/`）。

## 验收与验证入口

本地及 CI 统一验证入口：

```sh
sh manage.sh check          # 本地全套检查（缺可选工具时降级提示）
sh manage.sh check --strict # 严格模式（CI 默认，缺依赖即失败）
```

覆盖范围：Shell 语法与 `shellcheck -S error`、Python `py_compile`、Lua 语法、全仓测试套件、Markdown 死链检查、全仓 JSON 校验、JS 语法、i18n 编译、敏感信息扫描及 `remote-access` Go/bubblewrap 隔离测试。

OpenWrt 设备实机验证仍以以下为准：

```sh
/usr/share/stargate/stargate.sh check
/usr/share/stargate/stargate.sh status
/usr/share/stargate/stargate.sh firewall-status
/etc/init.d/stargate status
curl --socks5-hostname 127.0.0.1:10808 https://www.cloudflare.com/cdn-cgi/trace
```

## 下一步待办

1. **AnyTLS 体验打磨**：对照 `third_party/anytls-go`（`zji-dev`）持续梳理节点导入、连接稳定性、诊断与恢复体验。
2. **NetBird 出口远端验收**：按 [NetBird 出口设计](reference/netbird-exit-node.md) 完成控制台测试组配置、远端客户端端到端分流/DNS/重连验收。
3. **去重反向入口 LuCI 页**：将已就绪的 `dedup.sh reverse` 能力接入 LuCI 页面，详见 [路线图](roadmap.md)。
