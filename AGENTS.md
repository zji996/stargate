# AGENTS

本仓库默认使用中文协作。每轮修改前先读：

1. `docs/current.md`
2. `docs/reference/architecture.md`
3. 当前任务明确提到的文件

必要时再读：

- `docs/changelog.md`（历史实机与排障记录）
- `docs/roadmap.md`
- `docs/reference/luci-platform.md`
- `docs/reference/deployment-notes.md`
- `docs/reference/naming.md`
- `third_party/openwrt-passwall2`
- `third_party/sing-box`
- `third_party/anytls-go`

## 项目边界

Stargate 是面向 OpenWrt 24 的 sing-box 管理平台。长期目标是吸收 PassWall2 在 OpenWrt 集成、DNS、透明代理、规则、服务编排和 UI 体验上的优秀经验，但保持更清晰的结构、更强的可验证性和更保守的默认行为。

主代理只管理 `sing-box` 一个核心（可选远程访问组件的 frp 仅承担显式授权的 STCP 端口映射）。AnyTLS 是当前实际使用的代理协议，近期优先打磨节点导入、连接稳定性、诊断和恢复体验；多协议与订阅扩展不作为当前重点。

默认不要做这些事：

- 不默认启用透明代理。
- 不默认接管局域网 DNS、dnsmasq、DHCP 下发 DNS 或防火墙规则。
- 不管理 NetBird、PassWall2、OpenClash 等其他服务；长期最多只读展示或迁移导入。
- 不把未来计划写成当前已实现事实。
- 不为了目录规范创建空目录或拆出没有真实运行单元的 `apps/`。
- 不在公开代码与文档中写入真实内网/公网 IP、个人本机路径、私钥或凭据（私密部署文件只放 `.local/`）。

## 第三方参考

`third_party/` 只放参考仓库：

- `third_party/openwrt-passwall2`：参考 PassWall2 的 OpenWrt 集成、功能边界和交互经验。
- `third_party/sing-box`：参考 sing-box `dev-next` 的配置、协议和上游实现。
- `third_party/anytls-go`：参考实际使用的 AnyTLS 协议实现，跟踪 `zji996/anytls-go` 的 `zji-dev` 分支。

硬性规则：

- Stargate 代码不允许 import、source、复制运行时路径或直接依赖 `third_party/`。
- `third_party/` 不参与构建、安装、发布、CI 和运行。
- 可以阅读和对照实现思路，但新代码必须在 Stargate 自己的结构中实现。
- 不要修改 third-party submodule 内容；需要更新时只更新 submodule 指针。

## 当前结构

- `luci-app-stargate/`：OpenWrt LuCI 管理前端与模块化后端包，包含 9 个 LuCI 页面（JS view + Lua CBI fallback）、`ucitrack` 保存触发、procd 服务（`stargate`、`stargate-dedup`）、统一后端 `/usr/share/stargate/stargate.sh` 及 `lib/*.sh`、`dedup.sh`、`remote-control.sh` 与中英文翻译。
- `scripts/stargate.sh`：独立最小 CLI 与 OpenWrt 基础服务安装/配置脚本（保留用于无 LuCI 场景的最小闭环）。
- `tools/remote-access/`：显式安装的独立 AnyTLS 远程访问组件（Go 控制端与同步程序、frp STCP 集成、安装/回滚脚本及 bubblewrap 隔离测试）。
- `tools/dedup/`：去重加速前端构建、滚动升级与设备侧 CA 同步脚本。
- `tools/macos-preview/`：Mac 七页离线 Web 交互原型、设计与 Playwright 回归脚本。
- `tools/s20m-nftables/`：S20M/S20L nftables 固件适配、配置片段与刷后校验脚本。
- `tools/po2lmo.py`：LuCI `.po` 到 `.lmo` 编译脚本。
- `tests/`：本地自动化回归测试套件（防火墙、路由、节点、服务、去重、Shell 辅助）。
- `manage.sh`：本地与 CI 统一验证门禁入口。
- `examples/`：历史参考配置示例。
- `docs/`：协作文档（`current.md`、`changelog.md`、`roadmap.md`、`reference/`）。
- `third_party/`：只读参考，不是项目依赖。

## 验证入口

优先使用统一入口：

```sh
sh manage.sh check          # 本地常规检查（缺可选工具时提示跳过）
sh manage.sh check --strict # 严格模式（CI 默认，缺少依赖即失败）
```

检查涵盖 Shell 语法与 `shellcheck -S error`、Python/Lua/JS 语法、全仓测试套件、Markdown 相对链接校验、全仓 JSON 校验、i18n 编译、敏感信息扫描与 `remote-access` Go/bubblewrap 测试。OpenWrt 设备上的功能验证仍以 `sing-box check`、`/etc/init.d/stargate`、`/usr/share/stargate/stargate.sh firewall-status` 和本机 SOCKS/HTTP 连通性测试为准。
