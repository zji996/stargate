# Stargate

一个面向 OpenWrt 24 的 `sing-box` 管理平台。目标是吸收 PassWall2 在 OpenWrt 集成、DNS、透明代理、规则与 UI 体验上的优秀经验，同时保持更清晰的结构、更强的预检校验、可回滚切换与保守的默认行为。

项目名为 `Stargate`，本地服务名和配置路径使用小写 `stargate`。

## 核心特点

- 以 `sing-box` 为唯一主代理核心，共用系统 `/usr/bin/sing-box`，独立维护 `/etc/stargate/config.json` 与 `/etc/init.d/stargate`。
- 当前聚焦 **AnyTLS** 协议的节点导入、多出口独立入站端口、连接稳定性、诊断与恢复体验。
- 配置生成先写入 `.next` 并执行 `sing-box check`，通过后再备份 `.bak` 并切换；启动失败自动回滚。
- 默认只启用本机 SOCKS/HTTP 入站，透明代理与 DNS 接管默认关闭，不自动修改 dnsmasq 上游或 DHCP。
- 透明转发应用前只读检测 PassWall2、PassWall、OpenClash 等冲突代理，默认拒绝共存；不管理或停用其他服务。
- 配置与状态结构化，便于脚本、LuCI 前端与 AI 共同读写和校验。

## 边界与非目标

- 不做多代理核心选择。
- 暂不做订阅管理与多协议批量导入（后续按需评估）。
- 不默认接管全局网络、不替换 OpenWrt 固件包管理。
- 不在没有明确确认时停止或接管其他网络服务。

## 快速安装（独立最小 CLI）

无 LuCI 场景下可直接把仓库复制到 OpenWrt 后使用最小 CLI：

```sh
sh scripts/stargate.sh install
sh scripts/stargate.sh configure
sh scripts/stargate.sh status
```

默认本机监听：

- SOCKS: `127.0.0.1:10808`
- HTTP: `127.0.0.1:10809`

## LuCI 管理前端

OpenWrt LuCI 管理包位于 `luci-app-stargate/`，包含：

- UCI 配置：`/etc/config/stargate`
- 保存触发：`/usr/share/ucitrack/luci-app-stargate.json`（走标准 `/etc/init.d/stargate reload` → `apply-runtime`）
- procd 服务：`/etc/init.d/stargate`（及可选 `/etc/init.d/stargate-dedup`）
- 9 个 LuCI 页面：Overview、Node、DNS、Rules、Advanced、Deduplication、Remote access、Maintenance、Logs
- 兼容入口：现代 LuCI JS view + 旧式 Lua CBI / form fallback
- 模块化后端：`/usr/share/stargate/stargate.sh` 及 `lib/*.sh`、`dedup.sh`、`remote-control.sh`
- 基础规则：显式更新后生成 `/usr/share/stargate/rules/direct.srs`、`proxy.srs` 与 GeoIP `.srs`
- 多语言：源码默认英文，`po/zh-cn/stargate.po`（含 `po/zh_Hans` 兼容链接）提供简体中文
- 打包清理：`Makefile` 包含 `prerm` 卸载前停服与清理规则钩子

Stargate 共用系统 `/usr/bin/sing-box`，不复制 PassWall2 私有文件。设备上验证重点：

```sh
/usr/share/stargate/stargate.sh generate
/usr/share/stargate/stargate.sh check
/usr/share/stargate/stargate.sh apply
/etc/init.d/stargate restart
```

## AnyTLS URI 示例

```text
anytls://password@host:8443/?insecure=1&sni=example.com#label
```

当前支持解析 `host`、`port`、`password`、`insecure=1|true`、`sni` 与 `#label`。

## 可选独立组件

- **去重加速（`tools/dedup/`）**：针对重复长上下文请求的上行正文去重前端、滚动升级与设备侧 CA 自动同步，默认关闭。详见 [去重加速](docs/reference/dedup.md)。
- **AnyTLS 远程访问（`tools/remote-access/`）**：使用 AnyTLS 承载公网链路、frp STCP 中转指定内网端口，提供一次性设备开通链接、映射自动同步与 LuCI 管理页；需显式安装与授权，默认不启用。详见 [AnyTLS 远程访问](docs/reference/remote-access.md)。
- **Mac 交互预览（`tools/macos-preview/`）**：[Mac 七页交互预览](tools/macos-preview/README.md) 与 [完整应用设计](tools/macos-preview/DESIGN.md)，当前为离线交互原型，尚无 Mac 原生运行后端。

## 文档索引

- [docs/current.md](docs/current.md)：当前目标、能力基线、边界与验证入口。
- [docs/changelog.md](docs/changelog.md)：历史实机部署与排障记录（已脱敏）。
- [docs/reference/architecture.md](docs/reference/architecture.md)：当前真实架构和设计原则。
- [docs/reference/luci-platform.md](docs/reference/luci-platform.md)：LuCI 管理前端与平台设计。
- [docs/reference/deployment-notes.md](docs/reference/deployment-notes.md)：OpenWrt 实机部署与排障清单。
- [docs/reference/dedup.md](docs/reference/dedup.md)：去重加速设计与运维。
- [docs/reference/remote-access.md](docs/reference/remote-access.md)：AnyTLS 远程访问组件。
- [docs/reference/s20m-nftables-build.md](docs/reference/s20m-nftables-build.md)：S20M/S20L nftables 固件编译适配和刷后验证。
- [docs/roadmap.md](docs/roadmap.md)：后续阶段规划。

## 本地与 CI 验证

```sh
sh manage.sh check          # 常规检查（缺少可选工具时提示跳过）
sh manage.sh check --strict # 严格检查（CI 默认，缺少依赖即失败）
```

## 第三方参考

`third_party/` 中的仓库只作为只读参考资料：

- `third_party/openwrt-passwall2`：参考 PassWall2 的 OpenWrt 集成、DNS、透明代理、规则和 UI 经验。
- `third_party/sing-box`：参考 sing-box `dev-next` 的上游配置和实现。
- `third_party/anytls-go`：参考实际使用的 AnyTLS 协议实现，跟踪 `zji996/anytls-go` 的 `zji-dev` 分支。

Stargate 的代码、构建、安装、CI 和运行都不能直接依赖 `third_party/`。
