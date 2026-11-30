# shellcheck shell=sh
ensure_inbound_section() {
  uci_cmd get "$app.inbound" >/dev/null 2>&1 || uci_cmd set "$app.inbound=inbound"
}

save_transparent_uci() {
  init_script="${STARGATE_INIT_SCRIPT:-/etc/init.d/stargate}"
  old_global_enabled="$(uci_get global enabled '')"
  old_transparent_proxy="$(uci_get inbound transparent_proxy '')"
  old_transparent_mode="$(uci_get inbound transparent_mode '')"
  old_transparent_listen="$(uci_get inbound transparent_listen '')"
  old_transparent_port="$(uci_get inbound transparent_port '')"
  old_service_running=0
  if [ -x "$init_script" ] && "$init_script" status >/dev/null 2>&1; then
    old_service_running=1
  fi
  old_init_enabled=0
  if [ -x "$init_script" ] && "$init_script" enabled >/dev/null 2>&1; then
    old_init_enabled=1
  fi
  old_config_snapshot=""
  if [ -f "$config_file" ]; then
    old_config_snapshot="$(mktemp "$tmp_prefix-prev-cfg.XXXXXX" 2>/dev/null || true)"
    if [ -n "$old_config_snapshot" ]; then
      cp -p "$config_file" "$old_config_snapshot" 2>/dev/null || {
        rm -f "$old_config_snapshot"
        old_config_snapshot=""
      }
    fi
  fi
}

cleanup_runtime_snapshot() {
  [ -z "${old_config_snapshot:-}" ] || rm -f "$old_config_snapshot"
  old_config_snapshot=""
}

restore_transparent_uci() {
  if [ -n "${old_global_enabled:-}" ]; then
    uci_cmd set "$app.global.enabled=$old_global_enabled"
  else
    uci_cmd delete "$app.global.enabled" 2>/dev/null || true
  fi
  ensure_inbound_section
  if [ -n "${old_transparent_proxy:-}" ]; then
    uci_cmd set "$app.inbound.transparent_proxy=$old_transparent_proxy"
  else
    uci_cmd delete "$app.inbound.transparent_proxy" 2>/dev/null || true
  fi
  if [ -n "${old_transparent_mode:-}" ]; then
    uci_cmd set "$app.inbound.transparent_mode=$old_transparent_mode"
  else
    uci_cmd delete "$app.inbound.transparent_mode" 2>/dev/null || true
  fi
  if [ -n "${old_transparent_listen:-}" ]; then
    uci_cmd set "$app.inbound.transparent_listen=$old_transparent_listen"
  else
    uci_cmd delete "$app.inbound.transparent_listen" 2>/dev/null || true
  fi
  if [ -n "${old_transparent_port:-}" ]; then
    uci_cmd set "$app.inbound.transparent_port=$old_transparent_port"
  else
    uci_cmd delete "$app.inbound.transparent_port" 2>/dev/null || true
  fi
  uci_commit
}

restore_previous_runtime() {
  init_script="${STARGATE_INIT_SCRIPT:-/etc/init.d/stargate}"
  restore_transparent_uci || true
  set_init_enabled "${old_init_enabled:-0}"
  if [ "${old_service_running:-0}" = "1" ]; then
    if [ -n "${old_config_snapshot:-}" ] && [ -f "$old_config_snapshot" ]; then
      if [ ! -f "$config_file" ] || ! cmp -s "$old_config_snapshot" "$config_file"; then
        cp -p "$old_config_snapshot" "$config_file" 2>/dev/null || true
        STARGATE_CONFIG_READY=1 STARGATE_SKIP_INIT_FIREWALL=1 "$init_script" restart >/dev/null 2>&1 || true
      elif ! "$init_script" status >/dev/null 2>&1; then
        STARGATE_CONFIG_READY=1 STARGATE_SKIP_INIT_FIREWALL=1 "$init_script" start >/dev/null 2>&1 || true
      fi
    elif ! "$init_script" status >/dev/null 2>&1; then
      STARGATE_CONFIG_READY=1 STARGATE_SKIP_INIT_FIREWALL=1 "$init_script" start >/dev/null 2>&1 || true
    fi
    if [ "$(bool_value "${old_transparent_proxy:-0}")" = "1" ]; then
      firewall_apply_rules >/dev/null 2>&1 || true
    else
      firewall_clean >/dev/null 2>&1 || true
    fi
  else
    [ -x "$init_script" ] && "$init_script" stop >/dev/null 2>&1 || true
    firewall_clean >/dev/null 2>&1 || true
  fi
  cleanup_runtime_snapshot
}

start_local_proxy() {
  load_config || return 1
  transparent_proxy=0
  validate_config || return 1
  save_transparent_uci
  uci_cmd set "$app.global.enabled=1"
  ensure_inbound_section
  uci_cmd set "$app.inbound.transparent_proxy=0"
  uci_commit
  if apply_config && STARGATE_SKIP_INIT_FIREWALL=1 restart_service_with_rollback; then
    cleanup_runtime_snapshot
    set_init_enabled 1
    firewall_clean >/dev/null 2>&1 || true
    echo "started local proxy mode"
  else
    rc=$?
    restore_previous_runtime
    return "$rc"
  fi
}

start_transparent_proxy() {
  mode="${1:-redirect}"
  case "$mode" in redirect|tproxy) ;; *) echo "unsupported transparent mode: $mode" >&2; return 1 ;; esac
  port="${2:-}"
  [ -n "$port" ] || port="$(uci_get inbound transparent_port 12345)"
  validate_port_value "$port" "transparent proxy port" || return 1
  load_config || return 1
  transparent_proxy=1
  transparent_mode="$mode"
  transparent_port="$port"
  validate_config || return 1
  firewall_require_no_proxy_conflict || return 1
  save_transparent_uci
  uci_cmd set "$app.global.enabled=1"
  ensure_inbound_section
  uci_cmd set "$app.inbound.transparent_proxy=1"
  uci_cmd set "$app.inbound.transparent_mode=$mode"
  uci_cmd set "$app.inbound.transparent_listen=$(uci_get inbound transparent_listen 0.0.0.0)"
  uci_cmd set "$app.inbound.transparent_port=$port"
  uci_commit
  if apply_config && STARGATE_SKIP_INIT_FIREWALL=1 restart_service_with_rollback && firewall_apply_rules; then
    cleanup_runtime_snapshot
    set_init_enabled 1
    echo "started transparent proxy mode: $mode"
  else
    rc=$?
    restore_previous_runtime
    return "$rc"
  fi
}

set_init_enabled() {
  init_script="${STARGATE_INIT_SCRIPT:-/etc/init.d/stargate}"
  [ -x "$init_script" ] || return 0
  if [ "${1:-0}" = "1" ]; then
    "$init_script" enable >/dev/null 2>&1 || true
  else
    "$init_script" disable >/dev/null 2>&1 || true
  fi
}

apply_runtime_state() {
  load_config || return 1
  app_enabled="$(bool_value "$(uci_get global enabled 0)")"

  if [ "$app_enabled" != "1" ]; then
    uci_cmd set "$app.global.enabled=0"
    ensure_inbound_section
    uci_cmd set "$app.inbound.transparent_proxy=0"
    uci_commit
    set_init_enabled 0
    stop_service
    echo "runtime disabled"
    return 0
  fi

  if [ "$transparent_proxy" = "1" ]; then
    start_transparent_proxy "$transparent_mode" "$transparent_port"
  else
    start_local_proxy
  fi
}

stop_service() {
  init_script="${STARGATE_INIT_SCRIPT:-/etc/init.d/stargate}"
  [ -x "$init_script" ] || {
    echo "service script missing: $init_script" >&2
    return 1
  }
  uci_cmd set "$app.global.enabled=0" 2>/dev/null || true
  ensure_inbound_section
  uci_cmd set "$app.inbound.transparent_proxy=0" 2>/dev/null || true
  uci_commit 2>/dev/null || true
  set_init_enabled 0
  if "$init_script" status >/dev/null 2>&1; then
    "$init_script" stop
  else
    "$init_script" stop >/dev/null 2>&1 || true
  fi
  firewall_clean >/dev/null 2>&1 || true
  echo "service stopped"
}

status_json() {
  init_script="${STARGATE_INIT_SCRIPT:-/etc/init.d/stargate}"
  load_config
  service_state="unknown"
  if [ -x "$init_script" ]; then
    service_state="$("$init_script" status 2>&1 || true)"
  fi
  singbox_version="$("$singbox_bin" version 2>/dev/null | head -n 1 || true)"
  printf '{'
  printf '"enabled":%s,' "$(json_string "$(uci_get global enabled 0)")"
  if [ -n "$node_server" ] && [ -n "$node_password" ]; then
    printf '"node_ready":true,'
  else
    printf '"node_ready":false,'
  fi
  printf '"node_server":%s,' "$(json_string "$node_server")"
  printf '"config_file":%s,' "$(json_string "$config_file")"
  printf '"backup_file":%s,' "$(json_string "$backup_file")"
  if [ -f "$backup_file" ]; then
    printf '"backup_ready":true,'
  else
    printf '"backup_ready":false,'
  fi
  printf '"transparent_proxy":%s,' "$(bool_json "$transparent_proxy")"
  printf '"netbird_proxy":%s,' "$(bool_json "$netbird_proxy")"
  printf '"netbird_interface":%s,' "$(json_string "$netbird_interface")"
  printf '"transparent_mode":%s,' "$(json_string "$transparent_mode")"
  printf '"transparent_listen":%s,' "$(json_string "$transparent_listen")"
  printf '"transparent_port":%s,' "$(json_string "$transparent_port")"
  printf '"dns_hijack":%s,' "$(bool_json "$dns_hijack")"
  printf '"dns_hijack_port":%s,' "$(json_string "$dns_hijack_port")"
  printf '"firewall":%s,' "$(firewall_status_json)"
  printf '"socks_listen":%s,' "$(json_string "$socks_listen")"
  printf '"socks_port":%s,' "$(json_string "$socks_port")"
  printf '"http_listen":%s,' "$(json_string "$http_listen")"
  printf '"http_port":%s,' "$(json_string "$http_port")"
  printf '"aux_nodes":['
  first_aux=1
  for aux_id in ${aux_node_ids:-}; do
    aux_key="$(aux_var_key "$aux_id")"
    eval "aux_label=\${aux_label_$aux_key:-$aux_id}"
    eval "aux_socks=\${aux_socks_port_$aux_key:-}"
    eval "aux_http=\${aux_http_port_$aux_key:-}"
    eval "aux_listen=\${aux_listen_$aux_key:-0.0.0.0}"
    eval "aux_outbound=\${aux_outbound_$aux_key:-out-node-$aux_id}"
    if [ "$first_aux" = "1" ]; then
      first_aux=0
    else
      printf ','
    fi
    aux_port_label="$(uci_get "$aux_id" port_label '')"
    printf '{"id":%s,"label":%s,"socks_port":%s,"http_port":%s,"listen":%s,"outbound":%s,"port_label":%s}' \
      "$(json_string "$aux_id")" \
      "$(json_string "$aux_label")" \
      "$(json_string "$aux_socks")" \
      "$(json_string "$aux_http")" \
      "$(json_string "$aux_listen")" \
      "$(json_string "$aux_outbound")" \
      "$(json_string "$aux_port_label")"
  done
  printf '],'
  printf '"service":%s,' "$(json_string "$service_state")"
  printf '"singbox":%s' "$(json_string "$singbox_version")"
  printf '}\n'
}

probe_url() {
  init_script="${STARGATE_INIT_SCRIPT:-/etc/init.d/stargate}"
  load_config
  target="${1:-}"
  case "$target" in
    baidu)
      name="Baidu"
      url="https://www.baidu.com/"
      ;;
    google)
      name="Google"
      url="https://www.google.com/generate_204"
      ;;
    github)
      name="GitHub"
      url="https://github.com/"
      ;;
    *)
      echo "unknown probe target: $target" >&2
      exit 2
      ;;
  esac

  if ! command -v curl >/dev/null 2>&1; then
    echo "$name curl missing"
    exit 1
  fi

  if ! "$init_script" status >/dev/null 2>&1; then
    echo "$name Stargate is not running"
    exit 1
  fi

  firewall_active=0
  if firewall_status_text 2>/dev/null | grep -q '^Active: yes$'; then
    firewall_active=1
  fi

  mode="Stargate local proxy path"
  proxy_host="$http_listen"
  case "$proxy_host" in
    ''|0.0.0.0|::) proxy_host="127.0.0.1" ;;
  esac
  case "$proxy_host" in
    *:*) proxy_url="http://[$proxy_host]:$http_port" ;;
    *) proxy_url="http://$proxy_host:$http_port" ;;
  esac
  if [ "$transparent_proxy" = "1" ] && [ "$firewall_active" = "1" ]; then
    mode="Stargate local proxy path (transparent forwarding active)"
  elif [ "$transparent_proxy" = "1" ]; then
    mode="Stargate local proxy path (forwarding inactive)"
  fi

  result="$(curl -L -sS -o /dev/null \
    --proxy "$proxy_url" \
    --connect-timeout 5 \
    --max-time 10 \
    -w '%{http_code} %{time_total}' \
    "$url" 2>&1)" || {
      echo "$name $mode failed: $result"
      exit 1
    }

  code="${result%% *}"
  total="${result##* }"
  ms="$(awk -v total="$total" 'BEGIN { if (total ~ /^[0-9]+(\.[0-9]+)?$/) printf "%d", total * 1000; else printf "?" }' 2>/dev/null || printf '?')"
  echo "$name $mode HTTP $code ${ms}ms"
}

strip_ansi() {
  awk 'BEGIN { esc = sprintf("%c", 27) } { gsub(esc "\\[[0-9;]*[A-Za-z]", ""); print }'
}

logs_text() {
  logread 2>/dev/null |
    grep -E 'stargate|sing-box' |
    strip_ansi |
    grep -v 'using outbound/direct\[direct\]: dial tcp .*: i/o timeout' |
    tail -n 160 || true
}

logs_raw() {
  logread 2>/dev/null |
    grep -E 'stargate|sing-box' |
    strip_ansi |
    tail -n 220 || true
}

logs_clear() {
  if ubus call log clear >/dev/null 2>&1; then
    echo "logs cleared"
    return 0
  fi
  if [ -x /etc/init.d/log ]; then
    /etc/init.d/log restart >/dev/null 2>&1 || true
    echo "log service restarted"
    return 0
  fi
  echo "log clear is not supported on this firmware" >&2
  return 1
}
