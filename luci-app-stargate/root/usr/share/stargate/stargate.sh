#!/bin/sh
set -eu

app="stargate"
work_dir="/etc/stargate"
config_file="$work_dir/config.json"
next_file="$config_file.next"
backup_file="$config_file.bak"
xray_config_file="$work_dir/xray.json"
xray_next_file="${xray_config_file%.json}.next.json"
xray_backup_file="$xray_config_file.bak"
singbox_bin="/usr/bin/sing-box"
xray_bin="${XRAY_BIN:-/usr/bin/xray}"
tmp_prefix="/tmp/stargate"

usage() {
  cat <<'USAGE'
Usage:
  /usr/share/stargate/stargate.sh generate
  /usr/share/stargate/stargate.sh check
  /usr/share/stargate/stargate.sh apply
  /usr/share/stargate/stargate.sh rollback
  /usr/share/stargate/stargate.sh apply-runtime
  /usr/share/stargate/stargate.sh start
  /usr/share/stargate/stargate.sh start-transparent [redirect|tproxy] [port]
  /usr/share/stargate/stargate.sh stop
  /usr/share/stargate/stargate.sh status
  /usr/share/stargate/stargate.sh firewall-apply
  /usr/share/stargate/stargate.sh firewall-clean
  /usr/share/stargate/stargate.sh firewall-status
  /usr/share/stargate/stargate.sh firewall-apply-rules
  /usr/share/stargate/stargate.sh probe baidu|google|github
  /usr/share/stargate/stargate.sh probe-port http|socks port [url]
  /usr/share/stargate/stargate.sh node-add label server port password sni insecure [enable_port socks_port http_port listen]
  /usr/share/stargate/stargate.sh node-add-vless label server port uuid security sni fp pbk sid flow transport path host service_name xhttp_mode xhttp_extra insecure
  /usr/share/stargate/stargate.sh node-add-link anytls://...|vless://...
  /usr/share/stargate/stargate.sh node-update id label server port password sni insecure [enable_port socks_port http_port listen]
  /usr/share/stargate/stargate.sh node-update-vless id label server port uuid security sni fp pbk sid flow transport path host service_name xhttp_mode xhttp_extra insecure
  /usr/share/stargate/stargate.sh node-detail id
  /usr/share/stargate/stargate.sh node-list
  /usr/share/stargate/stargate.sh node-use id
  /usr/share/stargate/stargate.sh node-delete id
  /usr/share/stargate/stargate.sh node-port-set id socks_port http_port listen label [old_id]
  /usr/share/stargate/stargate.sh node-port-remove id
  /usr/share/stargate/stargate.sh node-next-ports
  /usr/share/stargate/stargate.sh rules-update
  /usr/share/stargate/stargate.sh rules-update-start
  /usr/share/stargate/stargate.sh rules-status
  /usr/share/stargate/stargate.sh rules-test domain-or-ip
  /usr/share/stargate/stargate.sh backup-create [output.tar.gz]
  /usr/share/stargate/stargate.sh backup-restore input.tar.gz
  /usr/share/stargate/stargate.sh reset-defaults
  /usr/share/stargate/stargate.sh singbox-upgrade uploaded-binary
  /usr/share/stargate/stargate.sh singbox-rollback
  /usr/share/stargate/stargate.sh logs
  /usr/share/stargate/stargate.sh logs-raw
  /usr/share/stargate/stargate.sh logs-clear
USAGE
}

rules_update_pid_file="$tmp_prefix-rules-update.pid"
rules_update_status_file="$tmp_prefix-rules-update.status"
rules_update_log_file="$tmp_prefix-rules-update.log"

script_dir="$(CDPATH= cd "$(dirname "$0")" && pwd)"
for module in common nodes rules rules_update config service firewall maintenance; do
  # shellcheck source=/dev/null
  . "$script_dir/lib/$module.sh"
done

action="${1:-}"
case "$action" in
  generate) generate_config ;;
  check) load_config; generated="$(generate_config)"; next_file="$generated"; check_next ;;
  apply) with_runtime_lock apply_config ;;
  rollback) with_runtime_lock rollback_config ;;
  apply-runtime) with_runtime_lock apply_runtime_state ;;
  start) with_runtime_lock start_local_proxy ;;
  start-transparent) with_runtime_lock start_transparent_proxy "${2:-redirect}" "${3:-}" ;;
  stop) with_runtime_lock stop_service ;;
  status) status_json "${2:-}" ;;
  firewall-apply) with_runtime_lock firewall_apply ;;
  firewall-apply-rules) with_runtime_lock firewall_apply_rules ;;
  firewall-clean) with_runtime_lock firewall_clean ;;
  firewall-status) firewall_status_text ;;
  probe) probe_url "${2:-}" ;;
  probe-port) probe_port "${2:-}" "${3:-}" "${4:-}" ;;
  node-add) node_add_values "${2:-}" "${3:-}" "${4:-443}" "${5:-}" "${6:-}" "${7:-1}" "${8:-0}" "${9:-}" "${10:-}" "${11:-0.0.0.0}" ;;
  node-add-vless) node_add_vless "${2:-}" "${3:-}" "${4:-}" "${5:-}" "${6:-}" "${7:-}" "${8:-}" "${9:-}" "${10:-}" "${11:-}" "${12:-}" "${13:-}" "${14:-}" "${15:-}" "${16:-}" "${17:-}" "${18:-}" ;;
  node-add-link) node_add_link "${2:-}" ;;
  node-add-link-file)
    [ -f "${2:-}" ] && [ ! -L "$2" ] || exit 1
    node_add_link "$(cat "$2")"
    ;;
  node-update) if [ "$#" -ge 9 ]; then node_update "${2:-}" "${3:-}" "${4:-}" "${5:-443}" "${6:-}" "${7:-}" "${8:-1}" "${9:-0}" "${10:-}" "${11:-}" "${12:-0.0.0.0}"; else node_update "${2:-}" "${3:-}" "${4:-}" "${5:-443}" "${6:-}" "${7:-}" "${8:-1}"; fi ;;
  node-update-vless) node_update_vless "${2:-}" "${3:-}" "${4:-}" "${5:-}" "${6:-}" "${7:-}" "${8:-}" "${9:-}" "${10:-}" "${11:-}" "${12:-}" "${13:-}" "${14:-}" "${15:-}" "${16:-}" "${17:-}" "${18:-}" "${19:-}" ;;
  node-detail) node_detail "${2:-}" ;;
  node-list) node_list ;;
  node-use) with_runtime_lock node_use "${2:-}" ;;
  node-delete) node_delete "${2:-}" ;;
  node-port-set) node_port_set "${2:-}" "${3:-}" "${4:-}" "${5:-0.0.0.0}" "${6:-}" "${7:-}" ;;
  node-port-remove) node_port_remove "${2:-}" ;;
  node-next-ports) node_next_ports ;;
  rules-update) rules_update ;;
  rules-update-start) rules_update_start ;;
  rules-status) rules_status ;;
  rules-test) rules_test "${2:-}" ;;
  backup-create) backup_create "${2:-}" ;;
  backup-restore) with_runtime_lock backup_restore "${2:-}" ;;
  reset-defaults) with_runtime_lock reset_defaults ;;
  singbox-upgrade) singbox_upgrade "${2:-}" ;;
  singbox-rollback) singbox_rollback ;;
  logs) logs_text ;;
  logs-raw) logs_raw ;;
  logs-clear) logs_clear ;;
  -h|--help|help|"") usage ;;
  *) usage >&2; exit 2 ;;
esac
