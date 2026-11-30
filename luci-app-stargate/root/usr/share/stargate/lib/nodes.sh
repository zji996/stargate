# shellcheck shell=sh
new_node_id() {
  if [ -r /proc/sys/kernel/random/uuid ]; then
    id="$(cat /proc/sys/kernel/random/uuid | tr -d '-' | cut -c1-10)"
  else
    id="$(date +%s)"
  fi
  printf 'node_%s' "$id"
}

tsv_sanitize() {
  printf '%s' "${1:-}" | tr '\t\r\n' '   '
}

validate_node_fields() {
  is_supported_node_type "${node_type:-anytls}" || {
    echo "unsupported node type: ${node_type:-}" >&2
    exit 1
  }
  [ -n "${node_server:-}" ] || {
    echo "node server is required" >&2
    exit 1
  }
  if [ "${node_type:-anytls}" = "vless" ]; then
    validate_vless_params "node" "${node_uuid:-}" "${node_security:-tls}" "${node_pbk:-}" "${node_transport:-tcp}" "${node_xhttp_extra:-}" || exit 1
  else
    [ -n "${node_password:-}" ] || {
      echo "node password is required" >&2
      exit 1
    }
  fi
  validate_port_value "${node_port:-443}" "node port" || exit 1
  if [ "${node_enable_port:-0}" = "1" ]; then
    if [ -n "${node_socks_port:-}" ]; then
      validate_port_value "$node_socks_port" "node SOCKS port" || exit 1
    fi
    if [ -n "${node_http_port:-}" ]; then
      validate_port_value "$node_http_port" "node HTTP port" || exit 1
    fi
    if [ -z "${node_socks_port:-}" ] && [ -z "${node_http_port:-}" ]; then
      echo "at least one port (SOCKS or HTTP) is required when dedicated port is enabled" >&2
      exit 1
    fi
    if [ -n "${node_socks_port:-}" ] && [ -n "${node_http_port:-}" ] && [ "$node_socks_port" = "$node_http_port" ]; then
      echo "node SOCKS port and HTTP port cannot be the same" >&2
      exit 1
    fi
    validate_listen_address "${node_listen:-0.0.0.0}" "node listen address" || exit 1
    check_dedicated_port_conflicts "${node_self_id:-}" "${node_socks_port:-}" "${node_http_port:-}"
  fi
}

# Fail early when a dedicated port collides with the main inbounds, the
# transparent/DNS ports or another node's dedicated ports. Report the same
# thing here that validate_config would report at apply time.
# check_dedicated_port_conflicts <self id or empty> <socks port> <http port> [replaced id]
check_dedicated_port_conflicts() {
  self_id="$1"
  candidate_socks="$2"
  candidate_http="$3"
  replaced_id="${4:-}"
  uci_cache_load
  nl='
'
  # One "port|label" entry per line; labels may contain spaces.
  reserved="$(uci_get inbound socks_port 10808)|main SOCKS port"
  reserved="$reserved$nl$(uci_get inbound http_port 10809)|main HTTP port"
  if [ "$(bool_value "$(uci_get inbound transparent_proxy 0)")" = "1" ]; then
    reserved="$reserved$nl$(uci_get inbound transparent_port 12345)|transparent proxy port"
    if [ "$(bool_value "$(uci_get dns hijack_dns 1)")" = "1" ]; then
      reserved="$reserved$nl$(uci_get dns hijack_port 1053)|DNS hijack port"
    fi
  fi
  for other_id in $(list_node_item_ids); do
    [ "$other_id" != "$self_id" ] || continue
    [ "$other_id" != "$replaced_id" ] || continue
    [ "$(bool_value "$(uci_get "$other_id" enable_port 0)")" = "1" ] || continue
    other_socks="$(uci_get "$other_id" socks_port '')"
    other_http="$(uci_get "$other_id" http_port '')"
    [ -z "$other_socks" ] || reserved="$reserved$nl$other_socks|node $other_id SOCKS port"
    [ -z "$other_http" ] || reserved="$reserved$nl$other_http|node $other_id HTTP port"
  done
  old_ifs="$IFS"
  IFS="$nl"
  for entry in $reserved; do
    IFS="$old_ifs"
    used_port="${entry%%|*}"
    used_label="${entry#*|}"
    [ -n "$used_port" ] || continue
    if [ -n "$candidate_socks" ] && [ "$candidate_socks" = "$used_port" ]; then
      echo "dedicated SOCKS port $candidate_socks conflicts with $used_label" >&2
      exit 1
    fi
    if [ -n "$candidate_http" ] && [ "$candidate_http" = "$used_port" ]; then
      echo "dedicated HTTP port $candidate_http conflicts with $used_label" >&2
      exit 1
    fi
    IFS="$nl"
  done
  IFS="$old_ifs"
}

node_add_values() {
  node_label="${1:-}"
  node_server="${2:-}"
  node_port="${3:-443}"
  node_password="${4:-}"
  node_sni="${5:-}"
  node_insecure="${6:-1}"
  node_enable_port="${7:-0}"
  node_socks_port="${8:-}"
  node_http_port="${9:-}"
  node_listen="${10:-0.0.0.0}"
  node_type="anytls"
  [ -n "$node_label" ] || node_label="$node_server"
  [ -n "$node_port" ] || node_port="443"
  case "$node_insecure" in 1|true|TRUE|yes|on) node_insecure="1" ;; *) node_insecure="0" ;; esac
  case "$node_enable_port" in 1|true|TRUE|yes|on) node_enable_port="1" ;; *) node_enable_port="0" ;; esac
  node_self_id=""
  validate_node_fields

  id="$(new_node_id)"
  uci_cmd set "$app.$id=node_item"
  uci_cmd set "$app.$id.type=$node_type"
  uci_cmd set "$app.$id.label=$node_label"
  uci_cmd set "$app.$id.server=$node_server"
  uci_cmd set "$app.$id.server_port=$node_port"
  uci_cmd set "$app.$id.password=$node_password"
  uci_cmd set "$app.$id.sni=$node_sni"
  uci_cmd set "$app.$id.insecure=$node_insecure"
  uci_cmd set "$app.$id.enable_port=$node_enable_port"
  uci_cmd set "$app.$id.socks_port=$node_socks_port"
  uci_cmd set "$app.$id.http_port=$node_http_port"
  uci_cmd set "$app.$id.listen=$node_listen"
  uci_commit
  echo "node added: $node_label ($id)"
}

node_add_vless() {
  node_label="${1:-}"
  node_server="${2:-}"
  node_port="${3:-}"
  node_uuid="${4:-}"
  node_security="${5:-}"
  node_sni="${6:-}"
  node_fp="${7:-}"
  node_pbk="${8:-}"
  node_sid="${9:-}"
  node_flow="${10:-}"
  node_transport="${11:-}"
  node_path="${12:-}"
  node_host="${13:-}"
  node_service_name="${14:-}"
  node_xhttp_mode="${15:-}"
  node_xhttp_extra="${16:-}"
  node_insecure="${17:-}"
  node_encryption="${18:-none}"
  node_type="vless"
  node_enable_port="0"
  node_socks_port=""
  node_http_port=""
  node_listen="0.0.0.0"

  [ -n "$node_label" ] || node_label="$node_server"
  [ -n "$node_port" ] || node_port="443"
  [ -n "$node_encryption" ] || node_encryption="none"
  node_security="$(normalize_vless_security "$node_security" "$node_pbk")"
  node_transport="$(normalize_vless_transport "$node_transport")"
  [ -n "$node_xhttp_mode" ] || node_xhttp_mode="auto"
  [ -n "$node_insecure" ] || node_insecure="0"
  node_insecure="$(bool_value "$node_insecure")"
  node_self_id=""
  validate_node_fields

  id="$(new_node_id)"
  uci_cmd set "$app.$id=node_item"
  uci_cmd set "$app.$id.type=vless"
  uci_cmd set "$app.$id.label=$node_label"
  uci_cmd set "$app.$id.server=$node_server"
  uci_cmd set "$app.$id.server_port=$node_port"
  uci_cmd set "$app.$id.uuid=$node_uuid"
  uci_cmd set "$app.$id.encryption=$node_encryption"
  uci_cmd set "$app.$id.security=$node_security"
  uci_cmd set "$app.$id.sni=$node_sni"
  uci_cmd set "$app.$id.fp=$node_fp"
  uci_cmd set "$app.$id.pbk=$node_pbk"
  uci_cmd set "$app.$id.sid=$node_sid"
  uci_cmd set "$app.$id.flow=$node_flow"
  uci_cmd set "$app.$id.transport=$node_transport"
  uci_cmd set "$app.$id.path=$node_path"
  uci_cmd set "$app.$id.host=$node_host"
  uci_cmd set "$app.$id.service_name=$node_service_name"
  uci_cmd set "$app.$id.xhttp_mode=$node_xhttp_mode"
  uci_cmd set "$app.$id.xhttp_extra=$node_xhttp_extra"
  uci_cmd set "$app.$id.insecure=$node_insecure"
  uci_cmd set "$app.$id.enable_port=0"
  uci_cmd set "$app.$id.socks_port="
  uci_cmd set "$app.$id.http_port="
  uci_cmd set "$app.$id.listen=0.0.0.0"
  uci_commit
  echo "node added: $node_label ($id)"
}

parse_node_link() {
  uri="$(printf '%s' "${1:-}" | tr -d '\r\n')"
  node_type=""
  node_label=""
  node_server=""
  node_port="443"
  node_password=""
  node_uuid=""
  node_encryption="none"
  node_security=""
  node_sni=""
  node_fp=""
  node_pbk=""
  node_sid=""
  node_flow=""
  node_transport=""
  node_path=""
  node_host=""
  node_service_name=""
  node_xhttp_mode=""
  node_xhttp_extra=""
  node_insecure="0"

  case "$uri" in
    anytls://*)
      node_type="anytls"
      rest="${uri#anytls://}"
      ;;
    vless://*)
      node_type="vless"
      rest="${uri#vless://}"
      ;;
    *)
      echo "only anytls:// and vless:// links are supported" >&2
      exit 1
      ;;
  esac

  fragment=""
  case "$rest" in
    *#*)
      fragment="${rest#*#}"
      rest="${rest%%#*}"
      ;;
  esac
  query=""
  case "$rest" in
    *\?*)
      query="${rest#*\?}"
      rest="${rest%%\?*}"
      ;;
  esac
  userinfo=""
  hostport="${rest%%/*}"
  case "$rest" in
    *@*)
      userinfo="${rest%@*}"
      hostport="${rest##*@}"
      hostport="${hostport%%/*}"
      ;;
  esac

  split_host_port "$hostport" "443"
  node_label="$(uri_decode "$fragment")"
  node_server="$(uri_decode "$host")"
  node_port="$port"
  node_sni="$(uri_decode "$(query_value "$query" sni)")"
  [ -n "$node_sni" ] || node_sni="$(uri_decode "$(query_value "$query" peer)")"
  [ -n "$node_label" ] || node_label="$node_server"

  if [ "$node_type" = "anytls" ]; then
    node_password="$(uri_decode "$userinfo")"
    node_insecure="$(query_value "$query" insecure)"
    [ -n "$node_insecure" ] || node_insecure="$(query_value "$query" allowInsecure)"
    [ -n "$node_insecure" ] || node_insecure="1"
    return 0
  fi

  node_uuid="$(uri_decode "$userinfo")"
  node_encryption="$(uri_decode "$(query_value "$query" encryption)")"
  [ -n "$node_encryption" ] || node_encryption="none"
  node_pbk="$(uri_decode "$(query_value "$query" pbk)")"
  node_sid="$(uri_decode "$(query_value "$query" sid)")"
  node_fp="$(uri_decode "$(query_value "$query" fp)")"
  node_flow="$(uri_decode "$(query_value "$query" flow)")"
  node_security="$(normalize_vless_security "$(uri_decode "$(query_value "$query" security)")" "$node_pbk")"
  node_insecure="$(query_value "$query" insecure)"
  [ -n "$node_insecure" ] || node_insecure="$(query_value "$query" allowInsecure)"
  [ -n "$node_insecure" ] || node_insecure="0"
  node_insecure="$(bool_value "$node_insecure")"
  node_transport="$(normalize_vless_transport "$(uri_decode "$(query_value "$query" type)")")"
  node_path="$(uri_decode "$(query_value "$query" path)")"
  node_host="$(uri_decode "$(query_value "$query" host)")"
  node_service_name="$(uri_decode "$(query_value "$query" serviceName)")"
  [ -n "$node_service_name" ] || node_service_name="$(uri_decode "$(query_value "$query" service_name)")"
  node_xhttp_mode="$(uri_decode "$(query_value "$query" mode)")"
  [ -n "$node_xhttp_mode" ] || node_xhttp_mode="auto"
  node_xhttp_extra="$(uri_decode "$(query_value "$query" extra)")"
}

parse_anytls_link() {
  parse_node_link "$@"
}

node_add_link() {
  parse_node_link "${1:-}"
  if [ "$node_type" = "vless" ]; then
    node_add_vless "$node_label" "$node_server" "$node_port" "$node_uuid" "$node_security" \
      "$node_sni" "$node_fp" "$node_pbk" "$node_sid" "$node_flow" "$node_transport" \
      "$node_path" "$node_host" "$node_service_name" "$node_xhttp_mode" "$node_xhttp_extra" \
      "$node_insecure" "$node_encryption"
  else
    node_add_values "$node_label" "$node_server" "$node_port" "$node_password" "$node_sni" "$node_insecure"
  fi
}

node_update() {
  id="${1:-}"
  case "$id" in ''|*[!A-Za-z0-9_-]*) echo "invalid node id" >&2; exit 1 ;; esac
  [ "$(uci_get "$id" type '')" = "anytls" ] || {
    echo "node not found or unsupported: $id" >&2
    exit 1
  }

  node_label="${2:-}"
  node_server="${3:-}"
  node_port="${4:-443}"
  node_password="${5:-}"
  node_sni="${6:-}"
  node_insecure="${7:-1}"
  if [ "$#" -ge 8 ]; then
    node_enable_port="${8:-0}"
    node_socks_port="${9:-}"
    node_http_port="${10:-}"
    node_listen="${11:-0.0.0.0}"
  else
    node_enable_port="$(uci_get "$id" enable_port 0)"
    node_socks_port="$(uci_get "$id" socks_port '')"
    node_http_port="$(uci_get "$id" http_port '')"
    node_listen="$(uci_get "$id" listen '0.0.0.0')"
  fi
  node_type="anytls"
  [ -n "$node_label" ] || node_label="$node_server"
  [ -n "$node_port" ] || node_port="443"
  [ -n "$node_password" ] || node_password="$(uci_get "$id" password '')"
  case "$node_insecure" in 1|true|TRUE|yes|on) node_insecure="1" ;; *) node_insecure="0" ;; esac
  case "$node_enable_port" in 1|true|TRUE|yes|on) node_enable_port="1" ;; *) node_enable_port="0" ;; esac
  node_self_id="$id"
  validate_node_fields

  uci_cmd set "$app.$id.type=anytls"
  uci_cmd set "$app.$id.label=$node_label"
  uci_cmd set "$app.$id.server=$node_server"
  uci_cmd set "$app.$id.server_port=$node_port"
  uci_cmd set "$app.$id.password=$node_password"
  uci_cmd set "$app.$id.sni=$node_sni"
  uci_cmd set "$app.$id.insecure=$node_insecure"
  uci_cmd set "$app.$id.enable_port=$node_enable_port"
  uci_cmd set "$app.$id.socks_port=$node_socks_port"
  uci_cmd set "$app.$id.http_port=$node_http_port"
  uci_cmd set "$app.$id.listen=$node_listen"
  uci_commit
  echo "node updated: $node_label"
}

node_update_vless() {
  id="${1:-}"
  case "$id" in ''|*[!A-Za-z0-9_-]*) echo "invalid node id" >&2; exit 1 ;; esac
  [ "$(uci_get "$id" type '')" = "vless" ] || {
    echo "node not found or unsupported: $id" >&2
    exit 1
  }

  node_label="${2:-}"
  node_server="${3:-}"
  node_port="${4:-}"
  node_uuid="${5:-}"
  node_security="${6:-}"
  node_sni="${7:-}"
  node_fp="${8:-}"
  node_pbk="${9:-}"
  node_sid="${10:-}"
  node_flow="${11:-}"
  node_transport="${12:-}"
  node_path="${13:-}"
  node_host="${14:-}"
  node_service_name="${15:-}"
  node_xhttp_mode="${16:-}"
  node_xhttp_extra="${17:-}"
  node_insecure="${18:-}"

  node_enable_port="$(uci_get "$id" enable_port 0)"
  node_socks_port="$(uci_get "$id" socks_port '')"
  node_http_port="$(uci_get "$id" http_port '')"
  node_listen="$(uci_get "$id" listen '0.0.0.0')"
  node_encryption="$(uci_get "$id" encryption none)"
  [ -n "$node_encryption" ] || node_encryption="none"

  node_type="vless"
  [ -n "$node_label" ] || node_label="$node_server"
  [ -n "$node_port" ] || node_port="443"
  [ -n "$node_uuid" ] || node_uuid="$(uci_get "$id" uuid '')"
  node_security="$(normalize_vless_security "$node_security" "$node_pbk")"
  node_transport="$(normalize_vless_transport "$node_transport")"
  [ -n "$node_xhttp_mode" ] || node_xhttp_mode="auto"
  [ -n "$node_insecure" ] || node_insecure="0"
  node_insecure="$(bool_value "$node_insecure")"
  node_enable_port="$(bool_value "$node_enable_port")"
  node_self_id="$id"
  validate_node_fields

  uci_cmd set "$app.$id.type=vless"
  uci_cmd set "$app.$id.label=$node_label"
  uci_cmd set "$app.$id.server=$node_server"
  uci_cmd set "$app.$id.server_port=$node_port"
  uci_cmd set "$app.$id.uuid=$node_uuid"
  uci_cmd set "$app.$id.encryption=$node_encryption"
  uci_cmd set "$app.$id.security=$node_security"
  uci_cmd set "$app.$id.sni=$node_sni"
  uci_cmd set "$app.$id.fp=$node_fp"
  uci_cmd set "$app.$id.pbk=$node_pbk"
  uci_cmd set "$app.$id.sid=$node_sid"
  uci_cmd set "$app.$id.flow=$node_flow"
  uci_cmd set "$app.$id.transport=$node_transport"
  uci_cmd set "$app.$id.path=$node_path"
  uci_cmd set "$app.$id.host=$node_host"
  uci_cmd set "$app.$id.service_name=$node_service_name"
  uci_cmd set "$app.$id.xhttp_mode=$node_xhttp_mode"
  uci_cmd set "$app.$id.xhttp_extra=$node_xhttp_extra"
  uci_cmd set "$app.$id.insecure=$node_insecure"
  uci_cmd set "$app.$id.enable_port=$node_enable_port"
  uci_cmd set "$app.$id.socks_port=$node_socks_port"
  uci_cmd set "$app.$id.http_port=$node_http_port"
  uci_cmd set "$app.$id.listen=$node_listen"
  uci_commit
  echo "node updated: $node_label"
}

node_detail() {
  id="${1:-}"
  case "$id" in ''|*[!A-Za-z0-9_-]*) echo "invalid node id" >&2; exit 1 ;; esac
  uci_cache_load
  type="$(uci_get "$id" type '')"
  is_supported_node_type "$type" || {
    echo "node not found or unsupported: $id" >&2
    exit 1
  }
  label="$(uci_get "$id" label "$id")"
  server="$(uci_get "$id" server '')"
  port="$(uci_get "$id" server_port 443)"
  sni="$(uci_get "$id" sni '')"
  if [ "$type" = "vless" ]; then
    insecure="$(bool_value "$(uci_get "$id" insecure 0)")"
    secret="$(uci_get "$id" uuid '')"
    pbk="$(uci_get "$id" pbk '')"
    security="$(normalize_vless_security "$(uci_get "$id" security '')" "$pbk")"
    fp="$(uci_get "$id" fp '')"
    sid="$(uci_get "$id" sid '')"
    flow="$(uci_get "$id" flow '')"
    transport="$(normalize_vless_transport "$(uci_get "$id" transport tcp)")"
    path="$(uci_get "$id" path '')"
    host="$(uci_get "$id" host '')"
    service_name="$(uci_get "$id" service_name '')"
    xhttp_mode="$(uci_get "$id" xhttp_mode auto)"
    [ -n "$xhttp_mode" ] || xhttp_mode="auto"
    xhttp_extra="$(uci_get "$id" xhttp_extra '')"
  else
    insecure="$(bool_value "$(uci_get "$id" insecure 1)")"
    secret="$(uci_get "$id" password '')"
    security=""
    fp=""
    pbk=""
    sid=""
    flow=""
    transport=""
    path=""
    host=""
    service_name=""
    xhttp_mode=""
    xhttp_extra=""
  fi
  has_secret=0
  [ -n "$secret" ] && has_secret=1

  printf '{'
  printf '"id":%s,' "$(json_string "$id")"
  printf '"type":%s,' "$(json_string "$type")"
  printf '"label":%s,' "$(json_string "$label")"
  printf '"server":%s,' "$(json_string "$server")"
  printf '"port":%s,' "$(json_string "$port")"
  printf '"sni":%s,' "$(json_string "$sni")"
  printf '"insecure":%s,' "$(json_string "$insecure")"
  printf '"has_secret":%s,' "$(bool_json "$has_secret")"
  printf '"security":%s,' "$(json_string "$security")"
  printf '"fp":%s,' "$(json_string "$fp")"
  printf '"pbk":%s,' "$(json_string "$pbk")"
  printf '"sid":%s,' "$(json_string "$sid")"
  printf '"flow":%s,' "$(json_string "$flow")"
  printf '"transport":%s,' "$(json_string "$transport")"
  printf '"path":%s,' "$(json_string "$path")"
  printf '"host":%s,' "$(json_string "$host")"
  printf '"service_name":%s,' "$(json_string "$service_name")"
  printf '"xhttp_mode":%s,' "$(json_string "$xhttp_mode")"
  printf '"xhttp_extra":%s' "$(json_string "$xhttp_extra")"
  printf '}\n'
}

node_list() {
  uci_cache_load
  active_type="$(uci_get node type anytls)"
  active_server="$(uci_get node server '')"
  active_port="$(uci_get node server_port '')"
  active_password="$(uci_get node password '')"
  active_uuid="$(uci_get node uuid '')"
  active_sni="$(uci_get node sni '')"
  active_pbk="$(uci_get node pbk '')"
  active_transport=""
  active_security=""
  if [ "$active_type" = "vless" ]; then
    active_transport="$(normalize_vless_transport "$(uci_get node transport tcp)")"
    active_security="$(normalize_vless_security "$(uci_get node security '')" "$active_pbk")"
  fi
  for id in $(list_node_item_ids); do
    type="$(uci_get "$id" type anytls)"
    label="$(uci_get "$id" label "$id")"
    server="$(uci_get "$id" server '')"
    port="$(uci_get "$id" server_port 443)"
    password="$(uci_get "$id" password '')"
    uuid="$(uci_get "$id" uuid '')"
    sni="$(uci_get "$id" sni '')"
    enable_port="$(uci_get "$id" enable_port 0)"
    socks_port="$(uci_get "$id" socks_port '')"
    http_port="$(uci_get "$id" http_port '')"
    listen="$(uci_get "$id" listen '0.0.0.0')"
    port_label="$(uci_get "$id" port_label '')"
    if [ "$type" = "vless" ]; then
      insecure="$(uci_get "$id" insecure 0)"
      pbk="$(uci_get "$id" pbk '')"
      transport="$(normalize_vless_transport "$(uci_get "$id" transport tcp)")"
      security="$(normalize_vless_security "$(uci_get "$id" security '')" "$pbk")"
      flow="$(uci_get "$id" flow '')"
    else
      insecure="$(uci_get "$id" insecure 1)"
      pbk=""
      transport=""
      security=""
      flow=""
    fi
    active=0
    if [ -n "$active_server" ] && [ "$type" = "$active_type" ] &&
       [ "$server" = "$active_server" ] && [ "$port" = "$active_port" ] &&
       [ "$sni" = "$active_sni" ]; then
      if [ "$type" = "vless" ]; then
        if [ "$uuid" = "$active_uuid" ] && [ "$transport" = "$active_transport" ] &&
           [ "$security" = "$active_security" ] && [ "$pbk" = "$active_pbk" ]; then
          active=1
        fi
      elif [ "$password" = "$active_password" ]; then
        active=1
      fi
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$(tsv_sanitize "$id")" \
      "$active" \
      "$(tsv_sanitize "$type")" \
      "$(tsv_sanitize "$label")" \
      "$(tsv_sanitize "$server")" \
      "$(tsv_sanitize "$port")" \
      "$(tsv_sanitize "$sni")" \
      "$(tsv_sanitize "$insecure")" \
      "$(tsv_sanitize "$enable_port")" \
      "$(tsv_sanitize "$socks_port")" \
      "$(tsv_sanitize "$http_port")" \
      "$(tsv_sanitize "$listen")" \
      "$(tsv_sanitize "$port_label")" \
      "$(tsv_sanitize "$transport")" \
      "$(tsv_sanitize "$security")" \
      "$(tsv_sanitize "$flow")"
  done
}

write_active_node_uci() {
  uci_cmd set "$app.node.type=$1"
  uci_cmd set "$app.node.label=$2"
  uci_cmd set "$app.node.server=$3"
  uci_cmd set "$app.node.server_port=$4"
  uci_cmd set "$app.node.password=$5"
  uci_cmd set "$app.node.sni=$6"
  uci_cmd set "$app.node.insecure=$7"
  uci_cmd set "$app.node.uuid=$8"
  uci_cmd set "$app.node.encryption=$9"
  uci_cmd set "$app.node.security=${10}"
  uci_cmd set "$app.node.fp=${11}"
  uci_cmd set "$app.node.pbk=${12}"
  uci_cmd set "$app.node.sid=${13}"
  uci_cmd set "$app.node.flow=${14}"
  uci_cmd set "$app.node.transport=${15}"
  uci_cmd set "$app.node.path=${16}"
  uci_cmd set "$app.node.host=${17}"
  uci_cmd set "$app.node.service_name=${18}"
  uci_cmd set "$app.node.xhttp_mode=${19}"
  uci_cmd set "$app.node.xhttp_extra=${20}"
}

node_use() {
  id="${1:-}"
  case "$id" in ''|*[!A-Za-z0-9_-]*) echo "invalid node id" >&2; exit 1 ;; esac
  target_type="$(uci_get "$id" type '')"
  is_supported_node_type "$target_type" || {
    echo "node not found or unsupported: $id" >&2
    exit 1
  }

  old_active_type="$(uci_get node type anytls)"
  old_active_label="$(uci_get node label '')"
  old_active_server="$(uci_get node server '')"
  old_active_port="$(uci_get node server_port 443)"
  old_active_password="$(uci_get node password '')"
  old_active_sni="$(uci_get node sni '')"
  old_active_insecure="$(uci_get node insecure 1)"
  old_active_uuid="$(uci_get node uuid '')"
  old_active_encryption="$(uci_get node encryption '')"
  old_active_security="$(uci_get node security '')"
  old_active_fp="$(uci_get node fp '')"
  old_active_pbk="$(uci_get node pbk '')"
  old_active_sid="$(uci_get node sid '')"
  old_active_flow="$(uci_get node flow '')"
  old_active_transport="$(uci_get node transport '')"
  old_active_path="$(uci_get node path '')"
  old_active_host="$(uci_get node host '')"
  old_active_service_name="$(uci_get node service_name '')"
  old_active_xhttp_mode="$(uci_get node xhttp_mode '')"
  old_active_xhttp_extra="$(uci_get node xhttp_extra '')"

  node_type="$target_type"
  node_label="$(uci_get "$id" label "$id")"
  node_server="$(uci_get "$id" server '')"
  node_port="$(uci_get "$id" server_port 443)"
  node_sni="$(uci_get "$id" sni '')"
  node_enable_port=0
  if [ "$node_type" = "vless" ]; then
    node_password=""
    node_insecure="$(bool_value "$(uci_get "$id" insecure 0)")"
    node_uuid="$(uci_get "$id" uuid '')"
    node_encryption="$(uci_get "$id" encryption none)"
    [ -n "$node_encryption" ] || node_encryption="none"
    node_pbk="$(uci_get "$id" pbk '')"
    node_security="$(normalize_vless_security "$(uci_get "$id" security '')" "$node_pbk")"
    node_fp="$(uci_get "$id" fp '')"
    node_sid="$(uci_get "$id" sid '')"
    node_flow="$(uci_get "$id" flow '')"
    node_transport="$(normalize_vless_transport "$(uci_get "$id" transport tcp)")"
    node_path="$(uci_get "$id" path '')"
    node_host="$(uci_get "$id" host '')"
    node_service_name="$(uci_get "$id" service_name '')"
    node_xhttp_mode="$(uci_get "$id" xhttp_mode auto)"
    [ -n "$node_xhttp_mode" ] || node_xhttp_mode="auto"
    node_xhttp_extra="$(uci_get "$id" xhttp_extra '')"
  else
    node_password="$(uci_get "$id" password '')"
    node_insecure="$(bool_value "$(uci_get "$id" insecure 1)")"
    node_uuid=""
    node_encryption=""
    node_security=""
    node_fp=""
    node_pbk=""
    node_sid=""
    node_flow=""
    node_transport=""
    node_path=""
    node_host=""
    node_service_name=""
    node_xhttp_mode=""
    node_xhttp_extra=""
  fi
  validate_node_fields

  write_active_node_uci \
    "$node_type" "$node_label" "$node_server" "$node_port" "$node_password" "$node_sni" "$node_insecure" \
    "$node_uuid" "$node_encryption" "$node_security" "$node_fp" "$node_pbk" "$node_sid" "$node_flow" \
    "$node_transport" "$node_path" "$node_host" "$node_service_name" "$node_xhttp_mode" "$node_xhttp_extra"
  uci_commit

  if [ "$(bool_value "$(uci_get global enabled 0)")" != "1" ]; then
    echo "active node saved (runtime disabled): $node_label"
    return 0
  fi

  if runtime_output="$( (apply_runtime_state) 2>&1)"; then
    [ -z "$runtime_output" ] || printf '%s\n' "$runtime_output"
    echo "active node applied: $node_label"
    return 0
  else
    runtime_rc=$?
  fi

  write_active_node_uci \
    "$old_active_type" "$old_active_label" "$old_active_server" "$old_active_port" "$old_active_password" "$old_active_sni" "$old_active_insecure" \
    "$old_active_uuid" "$old_active_encryption" "$old_active_security" "$old_active_fp" "$old_active_pbk" "$old_active_sid" "$old_active_flow" \
    "$old_active_transport" "$old_active_path" "$old_active_host" "$old_active_service_name" "$old_active_xhttp_mode" "$old_active_xhttp_extra"
  uci_commit

  printf '%s\n' "$runtime_output" >&2
  echo "node switch failed; restored previous active node" >&2
  if recovery_output="$( (apply_runtime_state) 2>&1)"; then
    [ -z "$recovery_output" ] || printf '%s\n' "$recovery_output" >&2
  else
    [ -z "$recovery_output" ] || printf '%s\n' "$recovery_output" >&2
    echo "failed to restore previous runtime state" >&2
  fi
  return "$runtime_rc"
}

node_delete() {
  id="${1:-}"
  case "$id" in ''|*[!A-Za-z0-9_-]*) echo "invalid node id" >&2; exit 1 ;; esac
  is_supported_node_type "$(uci_get "$id" type '')" || {
    echo "node not found: $id" >&2
    exit 1
  }
  uci_cmd delete "$app.$id"
  uci_commit
  echo "node deleted: $id"
}

node_port_set() {
  id="${1:-}"
  case "$id" in ''|*[!A-Za-z0-9_-]*) echo "invalid node id" >&2; exit 1 ;; esac
  is_supported_node_type "$(uci_get "$id" type '')" || {
    echo "node not found or unsupported: $id" >&2
    exit 1
  }
  socks_port="${2:-}"
  http_port="${3:-}"
  listen="${4:-0.0.0.0}"
  port_label="${5:-}"
  old_node_id="${6:-}"

  replaced_id=""
  if [ -n "$old_node_id" ] && [ "$old_node_id" != "$id" ]; then
    case "$old_node_id" in
      *[!A-Za-z0-9_-]*) echo "invalid original node id" >&2; exit 1 ;;
    esac
    is_supported_node_type "$(uci_get "$old_node_id" type '')" || {
      echo "original node not found or unsupported: $old_node_id" >&2
      exit 1
    }
    [ "$(bool_value "$(uci_get "$old_node_id" enable_port 0)")" = "1" ] || {
      echo "original node has no dedicated port: $old_node_id" >&2
      exit 1
    }
    replaced_id="$old_node_id"
  fi

  if [ -n "$socks_port" ]; then
    validate_port_value "$socks_port" "node SOCKS port" || exit 1
  fi
  if [ -n "$http_port" ]; then
    validate_port_value "$http_port" "node HTTP port" || exit 1
  fi
  if [ -z "$socks_port" ] && [ -z "$http_port" ]; then
    echo "at least one port (SOCKS or HTTP) is required" >&2
    exit 1
  fi
  if [ -n "$socks_port" ] && [ -n "$http_port" ] && [ "$socks_port" = "$http_port" ]; then
    echo "node SOCKS port and HTTP port cannot be the same" >&2
    exit 1
  fi
  validate_listen_address "$listen" "node listen address" || exit 1
  check_dedicated_port_conflicts "$id" "$socks_port" "$http_port" "$replaced_id"

  if [ -n "$replaced_id" ]; then
    uci_cmd set "$app.$replaced_id.enable_port=0"
    uci_cmd set "$app.$replaced_id.socks_port="
    uci_cmd set "$app.$replaced_id.http_port="
    uci_cmd set "$app.$replaced_id.port_label="
  fi

  uci_cmd set "$app.$id.enable_port=1"
  uci_cmd set "$app.$id.socks_port=$socks_port"
  uci_cmd set "$app.$id.http_port=$http_port"
  uci_cmd set "$app.$id.listen=$listen"
  uci_cmd set "$app.$id.port_label=$port_label"
  uci_commit
  echo "dedicated port updated for node: $id"
}

node_port_remove() {
  id="${1:-}"
  case "$id" in ''|*[!A-Za-z0-9_-]*) echo "invalid node id" >&2; exit 1 ;; esac
  is_supported_node_type "$(uci_get "$id" type '')" || {
    echo "node not found or unsupported: $id" >&2
    exit 1
  }
  uci_cmd set "$app.$id.enable_port=0"
  uci_cmd set "$app.$id.socks_port="
  uci_cmd set "$app.$id.http_port="
  uci_cmd set "$app.$id.port_label="
  uci_commit
  echo "dedicated port removed for node: $id"
}

node_next_ports() {
  uci_cache_load
  base_socks=10818
  base_http=10819
  candidate_socks=$base_socks
  candidate_http=$base_http

  main_socks="$(uci_get inbound socks_port 10808)"
  main_http="$(uci_get inbound http_port 10809)"
  trans_port="$(uci_get inbound transparent_port 12345)"
  dns_port="$(uci_get dns hijack_port 1053)"
  used_ports_set=" $main_socks $main_http $trans_port $dns_port "

  for other_id in $(list_node_item_ids); do
    if [ "$(bool_value "$(uci_get "$other_id" enable_port 0)")" = "1" ]; then
      o_socks="$(uci_get "$other_id" socks_port '')"
      o_http="$(uci_get "$other_id" http_port '')"
      [ -z "$o_socks" ] || used_ports_set="$used_ports_set$o_socks "
      [ -z "$o_http" ] || used_ports_set="$used_ports_set$o_http "
    fi
  done

  listening_hex_ports=""
  if [ -r /proc/net/tcp ] || [ -r /proc/net/tcp6 ]; then
    listening_hex_ports="$(awk '$4 == "0A" { p = substr($2, index($2, ":") + 1); if (p != "") print toupper(p) }' /proc/net/tcp /proc/net/tcp6 2>/dev/null | tr '\n' ' ')"
    listening_hex_ports=" $listening_hex_ports "
  fi

  while :; do
    conflict=0
    case "$used_ports_set" in
      *" $candidate_socks "*|*" $candidate_http "*) conflict=1 ;;
    esac
    if [ "$conflict" = "0" ] && [ -n "$listening_hex_ports" ]; then
      hex_socks="$(printf '%04X' "$candidate_socks")"
      hex_http="$(printf '%04X' "$candidate_http")"
      case "$listening_hex_ports" in
        *" $hex_socks "*|*" $hex_http "*) conflict=1 ;;
      esac
    fi
    if [ "$conflict" = "0" ]; then
      printf '%s\t%s\n' "$candidate_socks" "$candidate_http"
      return 0
    fi
    candidate_socks=$((candidate_socks + 2))
    candidate_http=$((candidate_http + 2))
    if [ "$candidate_socks" -ge 65534 ]; then
      printf '10818\t10819\n'
      return 0
    fi
  done
}
