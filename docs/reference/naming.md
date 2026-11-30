# 命名规范

项目名确定为 `Stargate`，含义是“稳定、可控、可观测的网络入口”。

## 命名原则

- 不绑定个人前缀，也不绑定单一协议（如 `anytls-*`），便于作为长期 sing-box 管理平台演进。
- 简短易读，适合作为仓库名、LuCI 包名、服务名和命令名。
- 不承诺“绝对隐蔽”或“绝对安全”，强调可验证、可回滚、低耦合的工程目标。
- 早期曾评估过 `ClearWall`、`FluxGate`、`RouteForge`、`VeilGate`、`SingPilot` 等候选名，最终选择辨识度更高且不绑定单一核心或协议的 `Stargate`。

## 命名约定与路径

项目展示名使用 `Stargate`，系统路径、包名、服务名与配置键使用小写 `stargate`：

- OpenWrt LuCI 包名：`luci-app-stargate`
- UCI 配置文件：`/etc/config/stargate`
- 运行配置目录：`/etc/stargate/`
- 主服务脚本：`/etc/init.d/stargate`（可选去重服务 `/etc/init.d/stargate-dedup`，可选远控服务 `/etc/init.d/stargate-remote`）
- 后端脚本目录：`/usr/share/stargate/`
- 防火墙表/链前缀：`inet stargate`（nftables）与 `STARGATE_*`（iptables）
- 独立最小 CLI：`scripts/stargate.sh`
