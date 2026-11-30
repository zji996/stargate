# shellcheck shell=sh
xray_init_script_path() {
  printf '%s' "${STARGATE_XRAY_INIT_SCRIPT:-/etc/init.d/stargate-xray}"
}

stop_xray_service() {
  xray_init="$(xray_init_script_path)"
  if [ -x "$xray_init" ]; then
    "$xray_init" stop >/dev/null 2>&1 || true
    "$xray_init" disable >/dev/null 2>&1 || true
  fi
  _sxs_cfg="${xray_config_file:-$work_dir/xray.json}"
  rm -f "$_sxs_cfg" "$_sxs_cfg.next"
}

sync_xray_service() {
  xray_init="$(xray_init_script_path)"
  if [ "${xray_required:-0}" = "1" ]; then
    [ -x "$xray_init" ] || return 0
    "$xray_init" enable >/dev/null 2>&1 || true
    "$xray_init" restart || return 1
  else
    stop_xray_service
  fi
}

ensure_inbound_section() {
  uci_cmd get "$app.inbound" >/dev/null 2>&1 || uci_cmd set "$app.inbound=inbound"
}

save_transparent_uci() {
  init_script="${STARGATE_INIT_SCRIPT:-/etc/init.d/stargate}"
  xray_init="$(xray_init_script_path)"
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
  old_xray_running=0
  if [ -x "$xray_init" ] && "$xray_init" status >/dev/null 2>&1; then
    old_xray_running=1
  fi
  old_xray_enabled=0
  if [ -x "$xray_init" ] && "$xray_init" enabled >/dev/null 2>&1; then
    old_xray_enabled=1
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
  old_xray_config_snapshot=""
  _prev_xray_cfg="${xray_config_file:-$work_dir/xray.json}"
  if [ -f "$_prev_xray_cfg" ]; then
    old_xray_config_snapshot="$(mktemp "$tmp_prefix-prev-xray.XXXXXX" 2>/dev/null || true)"
    if [ -n "$old_xray_config_snapshot" ]; then
      cp -p "$_prev_xray_cfg" "$old_xray_config_snapshot" 2>/dev/null || {
        rm -f "$old_xray_config_snapshot"
        old_xray_config_snapshot=""
      }
    fi
  fi
}

cleanup_runtime_snapshot() {
  [ -z "${old_config_snapshot:-}" ] || rm -f "$old_config_snapshot"
  old_config_snapshot=""
  [ -z "${old_xray_config_snapshot:-}" ] || rm -f "$old_xray_config_snapshot"
  old_xray_config_snapshot=""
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
  xray_init="$(xray_init_script_path)"
  _rpr_xray_cfg="${xray_config_file:-$work_dir/xray.json}"
  restore_transparent_uci || true
  set_init_enabled "${old_init_enabled:-0}"
  if [ -n "${old_xray_config_snapshot:-}" ] && [ -f "$old_xray_config_snapshot" ]; then
    cp -p "$old_xray_config_snapshot" "$_rpr_xray_cfg" 2>/dev/null || true
  else
    rm -f "$_rpr_xray_cfg" "${_rpr_xray_cfg%.json}.next.json" "$_rpr_xray_cfg.next"
  fi
  if [ -x "$xray_init" ]; then
    if [ "${old_xray_enabled:-0}" = "1" ]; then
      "$xray_init" enable >/dev/null 2>&1 || true
    else
      "$xray_init" disable >/dev/null 2>&1 || true
    fi
    if [ "${old_xray_running:-0}" = "1" ]; then
      "$xray_init" restart >/dev/null 2>&1 || true
    else
      "$xray_init" stop >/dev/null 2>&1 || true
    fi
  fi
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
  if apply_config && sync_xray_service && STARGATE_SKIP_INIT_FIREWALL=1 restart_service_with_rollback; then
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
  if apply_config && sync_xray_service && STARGATE_SKIP_INIT_FIREWALL=1 restart_service_with_rollback && firewall_apply_rules; then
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
  stop_xray_service
  firewall_clean >/dev/null 2>&1 || true
  echo "service stopped"
}

cached_singbox_version() {
  _csv_bin="$1"
  [ -x "$_csv_bin" ] || return 0
  _csv_cache="${tmp_prefix:-/tmp/stargate}-sb-ver.cache"
  _csv_key="$(file_stat_sig "$_csv_bin" 2>/dev/null || true)"
  if [ -n "$_csv_key" ] && [ -r "$_csv_cache" ]; then
    _csv_ckey=""
    _csv_cval=""
    {
      IFS= read -r _csv_ckey || true
      IFS= read -r _csv_cval || true
    } <"$_csv_cache"
    if [ "$_csv_ckey" = "$_csv_key" ] && [ -n "$_csv_cval" ]; then
      printf '%s' "$_csv_cval"
      return 0
    fi
  fi
  _csv_ver="$("$_csv_bin" version 2>/dev/null | head -n 1 || true)"
  if [ -n "$_csv_ver" ] && [ -n "$_csv_key" ]; then
    _csv_tmp="${_csv_cache}.tmp.$$"
    mkdir -p "$(dirname "$_csv_cache")" 2>/dev/null || true
    if printf '%s\n%s\n' "$_csv_key" "$_csv_ver" >"$_csv_tmp" 2>/dev/null; then
      mv -f "$_csv_tmp" "$_csv_cache" 2>/dev/null || rm -f "$_csv_tmp"
    else
      rm -f "$_csv_tmp" 2>/dev/null || true
    fi
  fi
  printf '%s' "$_csv_ver"
}

status_json() {
  _st_brief=0
  [ "${1:-}" = "--brief" ] && _st_brief=1
  init_script="${STARGATE_INIT_SCRIPT:-/etc/init.d/stargate}"
  xray_init="$(xray_init_script_path)"
  load_config
  service_state="unknown"
  if [ -x "$init_script" ]; then
    service_state="$("$init_script" status 2>&1 || true)"
  fi
  singbox_version="$(cached_singbox_version "$singbox_bin")"
  _st_xray_bin="${XRAY_BIN:-${xray_bin:-/usr/bin/xray}}"
  xray_bin_ok=0
  [ -x "$_st_xray_bin" ] && xray_bin_ok=1
  if [ "$xray_bin_ok" != "1" ] || [ ! -x "$xray_init" ]; then
    xray_service_state="not_installed"
  elif "$xray_init" status >/dev/null 2>&1; then
    xray_service_state="running"
  else
    xray_service_state="stopped"
  fi
  _st_secret="$node_password"
  [ "$node_type" != "vless" ] || _st_secret="${node_uuid:-}"

  printf '{'
  printf '"enabled":%s,' "$(json_string "$(uci_get global enabled 0)")"
  if [ -n "$node_server" ] && [ -n "$_st_secret" ]; then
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
  if [ "$_st_brief" = "1" ]; then
    printf '"firewall":null,'
  else
    printf '"firewall":%s,' "$(firewall_status_json)"
  fi
  printf '"socks_listen":%s,' "$(json_string "$socks_listen")"
  printf '"socks_port":%s,' "$(json_string "$socks_port")"
  printf '"http_listen":%s,' "$(json_string "$http_listen")"
  printf '"http_port":%s,' "$(json_string "$http_port")"
  printf '"aux_nodes":['
  first_aux=1
  for aux_id in ${aux_node_ids:-}; do
    aux_key="$(aux_var_key "$aux_id")"
    eval "aux_label=\${aux_label_$aux_key:-$aux_id}"
    eval "aux_type=\${aux_type_$aux_key:-anytls}"
    eval "aux_transport=\${aux_transport_$aux_key:-}"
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
    printf '{"id":%s,"label":%s,"type":%s,"transport":%s,"socks_port":%s,"http_port":%s,"listen":%s,"outbound":%s,"port_label":%s}' \
      "$(json_string "$aux_id")" \
      "$(json_string "$aux_label")" \
      "$(json_string "$aux_type")" \
      "$(json_string "$aux_transport")" \
      "$(json_string "$aux_socks")" \
      "$(json_string "$aux_http")" \
      "$(json_string "$aux_listen")" \
      "$(json_string "$aux_outbound")" \
      "$(json_string "$aux_port_label")"
  done
  printf '],'
  printf '"xray_bin":%s,' "$(bool_json "$xray_bin_ok")"
  printf '"xray_required":%s,' "$(bool_json "${xray_required:-0}")"
  printf '"xray_service":%s,' "$(json_string "$xray_service_state")"
  printf '"service":%s,' "$(json_string "$service_state")"
  printf '"singbox":%s' "$(json_string "$singbox_version")"
  printf '}\n'
}

probe_port() {
  proto="${1:-}"
  port="${2:-}"
  url="${3:-https://www.gstatic.com/generate_204}"
  case "$proto" in
    http) proxy_url="http://127.0.0.1:$port" ;;
    socks) proxy_url="socks5h://127.0.0.1:$port" ;;
    *)
      echo "FAIL unsupported protocol: ${proto:-empty}"
      return 1
      ;;
  esac
  if ! port_err="$(validate_port_value "$port" "probe port" 2>&1)"; then
    echo "FAIL $port_err"
    return 1
  fi
  case "$url" in
    http://*|https://*) ;;
    *)
      echo "FAIL unsupported url scheme"
      return 1
      ;;
  esac
  if ! command -v curl >/dev/null 2>&1; then
    echo "FAIL curl missing"
    return 1
  fi
  if ! result="$(curl -sS --max-time 8 --connect-timeout 5 --proxy "$proxy_url" -o /dev/null -w '%{http_code} %{time_total}' "$url" 2>&1)"; then
    reason="$(printf '%s\n' "$result" | head -n 1 | tr '\r\n' '  ')"
    echo "FAIL ${reason:-curl failed}"
    return 1
  fi
  code="${result%% *}"
  total="${result##* }"
  case "$code" in
    [0-9][0-9][0-9]) ;;
    *)
      echo "FAIL invalid http code: $result"
      return 1
      ;;
  esac
  if [ "$code" -ge 200 ] && [ "$code" -le 399 ]; then
    ms="$(awk -v total="$total" 'BEGIN { if (total ~ /^[0-9]+(\.[0-9]+)?$/) printf "%d", total * 1000 + 0.5; else printf "0" }' 2>/dev/null || printf '0')"
    echo "OK $code ${ms}ms"
    return 0
  fi
  echo "FAIL HTTP $code"
  return 1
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
