# shellcheck shell=sh
json_escape() {
  awk '
    BEGIN {
      for (i = 1; i < 32; i++) {
        ctrl[sprintf("%c", i)] = sprintf("\\u%04x", i)
      }
      ctrl[sprintf("%c", 8)] = "\\b"
      ctrl[sprintf("%c", 9)] = "\\t"
      ctrl[sprintf("%c", 10)] = "\\n"
      ctrl[sprintf("%c", 12)] = "\\f"
      ctrl[sprintf("%c", 13)] = "\\r"
    }
    {
      if (NR > 1) printf "\\n"
      s = $0
      gsub(/\\/, "\\\\", s)
      gsub(/"/, "\\\"", s)
      n = length(s)
      out = ""
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (c in ctrl) out = out ctrl[c]
        else out = out c
      }
      printf "%s", out
    }
  '
}

json_string() {
  case "${1:-}" in
    "")
      printf '""'
      ;;
    *[!A-Za-z0-9_./:@\ -]*)
      printf '"'
      printf '%s' "$1" | json_escape
      printf '"'
      ;;
    *)
      printf '"%s"' "$1"
      ;;
  esac
}

bool_json() {
  case "${1:-0}" in
    1|true|TRUE|yes|on) printf true ;;
    *) printf false ;;
  esac
}

bool_value() {
  case "${1:-0}" in
    1|true|TRUE|yes|on) printf 1 ;;
    *) printf 0 ;;
  esac
}

is_supported_node_type() {
  case "${1:-}" in
    anytls|vless) return 0 ;;
    *) return 1 ;;
  esac
}

normalize_vless_transport() {
  _nvt="$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z')"
  case "$_nvt" in
    ''|tcp|raw) printf 'tcp' ;;
    splithttp|xhttp) printf 'xhttp' ;;
    ws|grpc|http|httpupgrade) printf '%s' "$_nvt" ;;
    *) printf '%s' "$_nvt" ;;
  esac
}

normalize_vless_security() {
  _nvs="$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z')"
  _nvs_pbk="${2:-}"
  if [ -z "$_nvs" ]; then
    if [ -n "$_nvs_pbk" ]; then
      printf 'reality'
    else
      printf 'tls'
    fi
    return 0
  fi
  printf '%s' "$_nvs"
}

# POSIX awk recursive-descent validator ensuring input is a single JSON object
# `{ ... }` with no trailing tokens or unescaped control characters.
validate_json_object() {
  printf '%s' "${1:-}" | awk '
    function skip_ws() {
      while (pos <= len) {
        c = substr(src, pos, 1)
        if (c == " " || c == "\t" || c == "\r" || c == "\n") pos++
        else break
      }
    }
    function parse_string(    c, h, k) {
      if (substr(src, pos, 1) != "\"") return 0
      pos++
      while (pos <= len) {
        c = substr(src, pos, 1)
        if (c == "\"") {
          pos++
          return 1
        }
        if (c == "\\") {
          pos++
          if (pos > len) return 0
          c = substr(src, pos, 1)
          if (c == "\"" || c == "\\" || c == "/" || c == "b" || c == "f" || c == "n" || c == "r" || c == "t") {
            pos++
          } else if (c == "u") {
            if (pos + 4 > len) return 0
            h = substr(src, pos + 1, 4)
            if (h !~ /^[0-9A-Fa-f]{4}$/) return 0
            pos += 5
          } else {
            return 0
          }
        } else {
          if (c in ctrl) return 0
          pos++
        }
      }
      return 0
    }
    function parse_number(    start, c, digits) {
      start = pos
      if (substr(src, pos, 1) == "-") pos++
      if (pos > len) return 0
      c = substr(src, pos, 1)
      if (c == "0") {
        pos++
      } else if (c ~ /[1-9]/) {
        pos++
        while (pos <= len && substr(src, pos, 1) ~ /[0-9]/) pos++
      } else {
        return 0
      }
      if (pos <= len && substr(src, pos, 1) == ".") {
        pos++
        digits = 0
        while (pos <= len && substr(src, pos, 1) ~ /[0-9]/) { pos++; digits++ }
        if (digits == 0) return 0
      }
      if (pos <= len && (substr(src, pos, 1) == "e" || substr(src, pos, 1) == "E")) {
        pos++
        if (pos <= len && (substr(src, pos, 1) == "+" || substr(src, pos, 1) == "-")) pos++
        digits = 0
        while (pos <= len && substr(src, pos, 1) ~ /[0-9]/) { pos++; digits++ }
        if (digits == 0) return 0
      }
      return pos > start
    }
    function parse_array(depth,    c) {
      if (depth > 32) return 0
      if (substr(src, pos, 1) != "[") return 0
      pos++
      skip_ws()
      if (pos <= len && substr(src, pos, 1) == "]") {
        pos++
        return 1
      }
      while (1) {
        skip_ws()
        if (!parse_value(depth + 1)) return 0
        skip_ws()
        if (pos > len) return 0
        c = substr(src, pos, 1)
        if (c == "]") {
          pos++
          return 1
        }
        if (c != ",") return 0
        pos++
      }
    }
    function parse_object(depth,    c) {
      if (depth > 32) return 0
      if (substr(src, pos, 1) != "{") return 0
      pos++
      skip_ws()
      if (pos <= len && substr(src, pos, 1) == "}") {
        pos++
        return 1
      }
      while (1) {
        skip_ws()
        if (!parse_string()) return 0
        skip_ws()
        if (pos > len || substr(src, pos, 1) != ":") return 0
        pos++
        skip_ws()
        if (!parse_value(depth + 1)) return 0
        skip_ws()
        if (pos > len) return 0
        c = substr(src, pos, 1)
        if (c == "}") {
          pos++
          return 1
        }
        if (c != ",") return 0
        pos++
      }
    }
    function parse_value(depth,    c) {
      if (depth > 32) return 0
      skip_ws()
      if (pos > len) return 0
      c = substr(src, pos, 1)
      if (c == "{") return parse_object(depth)
      if (c == "[") return parse_array(depth)
      if (c == "\"") return parse_string()
      if (c == "-" || c ~ /[0-9]/) return parse_number()
      if (substr(src, pos, 4) == "true") { pos += 4; return 1 }
      if (substr(src, pos, 5) == "false") { pos += 5; return 1 }
      if (substr(src, pos, 4) == "null") { pos += 4; return 1 }
      return 0
    }
    BEGIN {
      for (i = 1; i < 32; i++) ctrl[sprintf("%c", i)] = 1
      src = ""
    }
    {
      if (NR > 1) src = src "\n"
      src = src $0
    }
    END {
      len = length(src)
      pos = 1
      skip_ws()
      if (!parse_object(0)) exit 1
      skip_ws()
      if (pos <= len) exit 1
      exit 0
    }
  '
}

file_stat_sig() {
  _fss_path="$1"
  [ -e "$_fss_path" ] || return 1
  _fss_sig="$(stat -c '%s:%Y:%i' "$_fss_path" 2>/dev/null || true)"
  if [ -z "$_fss_sig" ]; then
    _fss_size="$(wc -c <"$_fss_path" 2>/dev/null | tr -d ' \t\n' || printf '0')"
    _fss_ls="$(ls -l "$_fss_path" 2>/dev/null | awk '{print $6"-"$7"-"$8}' || printf '0')"
    _fss_sig="${_fss_size}:${_fss_ls}"
  fi
  printf '%s|%s' "$_fss_path" "$_fss_sig"
}

# Encode a validated node/UCI identifier ([A-Za-z0-9_-]) into a collision-free
# POSIX shell variable suffix ([A-Za-z0-9_]).
aux_var_key() {
  case "$1" in
    *-*|*_*) printf '%s' "$1" | sed 's/_/_u/g; s/-/_d/g' ;;
    *) printf '%s' "$1" ;;
  esac
}

runtime_lock_path() {
  printf '%s' "${STARGATE_RUNTIME_LOCK:-/var/lock/stargate-runtime.lock}"
}

runtime_lock_release() {
  [ "${_stargate_lock_owned:-0}" = "1" ] || return 0
  _stargate_lock_owned=0
  _lock_dir="${_stargate_lock_dir:-$(runtime_lock_path)}"
  _holder="$(cat "$_lock_dir/pid" 2>/dev/null || true)"
  if [ -z "$_holder" ] || [ "$_holder" = "$$" ]; then
    rm -f "$_lock_dir/pid" 2>/dev/null || true
    rmdir "$_lock_dir" 2>/dev/null || true
  fi
}

runtime_lock_acquire() {
  _lock_dir="$(runtime_lock_path)"
  _lock_parent="$(dirname "$_lock_dir")"
  mkdir -p "$_lock_parent" 2>/dev/null || {
    echo "cannot create lock directory parent: $_lock_parent" >&2
    return 1
  }
  _timeout="${STARGATE_LOCK_TIMEOUT:-60}"
  case "$_timeout" in ''|*[!0-9]*) _timeout=60 ;; esac
  _waited=0
  _empty_seen=0
  while :; do
    if mkdir "$_lock_dir" 2>/dev/null; then
      printf '%s\n' "$$" >"$_lock_dir/pid"
      _stargate_lock_dir="$_lock_dir"
      _stargate_lock_owned=1
      return 0
    fi
    _holder="$(cat "$_lock_dir/pid" 2>/dev/null || true)"
    case "$_holder" in
      ''|*[!0-9]*)
        _empty_seen=$((_empty_seen + 1))
        if [ "$_empty_seen" -ge 3 ]; then
          rm -f "$_lock_dir/pid" 2>/dev/null || true
          rmdir "$_lock_dir" 2>/dev/null || true
          _empty_seen=0
          continue
        fi
        ;;
      *)
        _empty_seen=0
        if ! kill -0 "$_holder" 2>/dev/null; then
          rm -f "$_lock_dir/pid" 2>/dev/null || true
          rmdir "$_lock_dir" 2>/dev/null || true
          continue
        fi
        ;;
    esac
    if [ "$_waited" -ge "$_timeout" ]; then
      echo "timed out waiting for Stargate runtime lock ($_lock_dir, holder pid=${_holder:-unknown})" >&2
      return 1
    fi
    sleep 1
    _waited=$((_waited + 1))
  done
}

with_runtime_lock() {
  if [ "${STARGATE_LOCK_HELD:-0}" = "1" ]; then
    "$@"
    return $?
  fi
  runtime_lock_acquire || return 1
  trap 'runtime_lock_release; exit 130' INT
  trap 'runtime_lock_release; exit 143' TERM
  trap 'runtime_lock_release; exit 129' HUP
  trap 'runtime_lock_release' EXIT
  _lock_rc=0
  (
    STARGATE_LOCK_HELD=1
    export STARGATE_LOCK_HELD
    "$@"
  ) || _lock_rc=$?
  runtime_lock_release
  trap - EXIT INT TERM HUP
  return "$_lock_rc"
}

validate_port_value() {
  value="$1"
  label="$2"
  case "$value" in
    ''|*[!0-9]*)
      echo "$label must be numeric" >&2
      return 1
      ;;
    0[0-9]*)
      echo "$label must not contain leading zeros" >&2
      return 1
      ;;
  esac
  [ "$value" -gt 0 ] && [ "$value" -le 65535 ] || {
    echo "$label must be between 1 and 65535" >&2
    return 1
  }
}

validate_listen_address() {
  value="$1"
  label="$2"
  if [ -z "$value" ]; then
    echo "$label is required" >&2
    return 1
  fi
  if printf '%s\n' "$value" | awk '
    function valid_ipv4(ip, p, i, n) {
      if (ip !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) return 0
      n = split(ip, p, ".")
      if (n != 4) return 0
      for (i = 1; i <= 4; i++) {
        if (p[i] ~ /^0[0-9]+$/) return 0
        if (p[i] + 0 < 0 || p[i] + 0 > 255) return 0
      }
      return 1
    }
    function valid_ipv6(ip, halves, left_p, right_p, i, n_left, n_right, groups, has_dc, last_idx, v4part) {
      if (ip !~ /^[0-9A-Fa-f:.]+$/) return 0
      if (ip == ":" || ip ~ /:::/ || ip ~ /^:[^:]/ || ip ~ /[^:]:$/) return 0
      has_dc = 0
      if (index(ip, "::") > 0) {
        has_dc = 1
        left = substr(ip, 1, index(ip, "::") - 1)
        right = substr(ip, index(ip, "::") + 2)
        if (index(right, "::") > 0) return 0
      } else {
        left = ip
        right = ""
      }
      groups = 0
      if (left != "") {
        n_left = split(left, left_p, ":")
        for (i = 1; i <= n_left; i++) {
          if (i == n_left && right == "" && index(left_p[i], ".") > 0) {
            if (!valid_ipv4(left_p[i])) return 0
            groups += 2
          } else {
            if (left_p[i] !~ /^[0-9A-Fa-f]{1,4}$/) return 0
            groups++
          }
        }
      }
      if (right != "") {
        n_right = split(right, right_p, ":")
        for (i = 1; i <= n_right; i++) {
          if (i == n_right && index(right_p[i], ".") > 0) {
            if (!valid_ipv4(right_p[i])) return 0
            groups += 2
          } else {
            if (right_p[i] !~ /^[0-9A-Fa-f]{1,4}$/) return 0
            groups++
          }
        }
      }
      if (has_dc) return (groups <= 7)
      return (groups == 8)
    }
    NR == 1 {
      if (index($0, ":") > 0) ok = valid_ipv6($0)
      else ok = valid_ipv4($0)
    }
    END { exit (NR == 1 && ok) ? 0 : 1 }
  '; then
    return 0
  fi
  echo "$label must be an IPv4 or IPv6 address" >&2
  return 1
}

_uci_cache_valid=0
_uci_cache_keys=""
_uci_node_item_ids=""

uci_cache_clear() {
  if [ -n "${_uci_cache_keys:-}" ]; then
    for _k in $_uci_cache_keys; do
      unset "_uci_v_$_k" "_uci_s_$_k" 2>/dev/null || true
    done
  fi
  _uci_cache_keys=""
  _uci_node_item_ids=""
  _uci_cache_valid=0
}

# Load all options of $app with a single `uci -q show` invocation so repeated
# uci_get calls during load_config / node_list / node_next_ports do not fork.
# Automatically falls back to individual `uci get` calls if `uci show` returns
# no option lines (e.g. minimal test mocks).
uci_cache_load() {
  uci_cache_clear
  if [ -n "${UCI_CONFIG_DIR:-}" ]; then
    _uci_raw="$(uci -q -c "$UCI_CONFIG_DIR" show "$app" 2>/dev/null || true)"
  else
    _uci_raw="$(uci -q show "$app" 2>/dev/null || true)"
  fi
  [ -n "$_uci_raw" ] || return 0
  _uci_eval="$(printf '%s\n' "$_uci_raw" | awk -v app="$app" '
    function safe_key(s) {
      gsub(/_/, "_u", s)
      gsub(/-/, "_d", s)
      return s
    }
    function sh_quote(s) {
      gsub(/\047/, "\047\\\047\047", s)
      return "\047" s "\047"
    }
    function emit_opt(sec, opt, val, k, qv) {
      if (sec !~ /^[A-Za-z0-9_-]+$/ || opt !~ /^[A-Za-z0-9_-]+$/) return
      k = safe_key(sec) "__" safe_key(opt)
      qv = sh_quote(val)
      printf "_uci_v_%s=%s\n_uci_s_%s=1\n", k, qv, k
      if (!seen_key[k]++) {
        if (keys != "") keys = keys " "
        keys = keys k
      }
      opt_count++
    }
    function unquote_uci(raw, s) {
      if (substr(raw, 1, 1) == "\047" && substr(raw, length(raw), 1) == "\047") {
        s = substr(raw, 2, length(raw) - 2)
        gsub(/\047\\\047\047/, "\047", s)
        return s
      }
      return raw
    }
    function is_complete_single_quoted(raw, i, c, in_q, n) {
      if (substr(raw, 1, 1) != "\047") return 1
      n = length(raw)
      in_q = 0
      i = 1
      while (i <= n) {
        c = substr(raw, i, 1)
        if (!in_q) {
          if (c == "\047") { in_q = 1; i++ }
          else if (c == "\\" && i + 1 <= n) { i += 2 }
          else { i++ }
        } else {
          if (c == "\047") { in_q = 0; i++ }
          else { i++ }
        }
      }
      return !in_q
    }
    BEGIN {
      prefix = app "."
      plen = length(prefix)
      in_ml = 0
      opt_count = 0
      keys = ""
      node_ids = ""
    }
    {
      if (in_ml) {
        ml_raw = ml_raw "\n" $0
        if (is_complete_single_quoted(ml_raw)) {
          emit_opt(ml_sec, ml_opt, unquote_uci(ml_raw))
          in_ml = 0
        }
        next
      }
      if (substr($0, 1, plen) != prefix) next
      rest = substr($0, plen + 1)
      eq = index(rest, "=")
      if (eq <= 1) next
      lhs = substr(rest, 1, eq - 1)
      rhs = substr(rest, eq + 1)
      dot = index(lhs, ".")
      if (dot == 0) {
        if (rhs == "node_item" && lhs ~ /^[A-Za-z0-9_-]+$/) {
          if (node_ids != "") node_ids = node_ids "\n"
          node_ids = node_ids lhs
        }
        next
      }
      sec = substr(lhs, 1, dot - 1)
      opt = substr(lhs, dot + 1)
      if (index(opt, ".") > 0) next
      if (!is_complete_single_quoted(rhs)) {
        in_ml = 1
        ml_sec = sec
        ml_opt = opt
        ml_raw = rhs
        next
      }
      emit_opt(sec, opt, unquote_uci(rhs))
    }
    END {
      if (opt_count > 0) {
        printf "_uci_cache_keys=%s\n", sh_quote(keys)
        printf "_uci_node_item_ids=%s\n", sh_quote(node_ids)
        printf "_uci_cache_valid=1\n"
      }
    }
  ')"
  if [ -n "$_uci_eval" ]; then
    eval "$_uci_eval"
  fi
  return 0
}

# Print one named node_item section id per line. Anonymous sections and ids
# outside [A-Za-z0-9_-] are skipped.
list_node_item_ids() {
  if [ "${_uci_cache_valid:-0}" = "1" ]; then
    [ -z "${_uci_node_item_ids:-}" ] || printf '%s\n' "$_uci_node_item_ids"
    return 0
  fi
  if [ -n "${UCI_CONFIG_DIR:-}" ]; then
    node_raw="$(uci -q -c "$UCI_CONFIG_DIR" show "$app" 2>/dev/null || true)"
  else
    node_raw="$(uci -q show "$app" 2>/dev/null || true)"
  fi
  printf '%s\n' "$node_raw" | sed -n "s/^$app\\.\\([^.=]*\\)=node_item$/\\1/p" | while IFS= read -r node_id; do
    case "$node_id" in
      ''|*[!A-Za-z0-9_-]*) continue ;;
    esac
    printf '%s\n' "$node_id"
  done
}

uci_get() {
  if [ "${_uci_cache_valid:-0}" = "1" ]; then
    case "$1.$2" in
      *[!A-Za-z0-9_.-]*) ;;
      *)
        _ug_k="$(aux_var_key "$1")__$(aux_var_key "$2")"
        eval "_ug_set=\${_uci_s_${_ug_k}:-0}"
        if [ "$_ug_set" = "1" ]; then
          eval "printf '%s' \"\${_uci_v_${_ug_k}}\""
          return 0
        fi
        printf '%s' "$3"
        return 0
        ;;
    esac
  fi
  if [ -n "${UCI_CONFIG_DIR:-}" ]; then
    uci -q -c "$UCI_CONFIG_DIR" get "$app.$1.$2" 2>/dev/null || printf '%s' "$3"
  else
    uci -q get "$app.$1.$2" 2>/dev/null || printf '%s' "$3"
  fi
}

uci_cmd() {
  case "${1:-}" in
    set|delete|add|add_list|del_list|rename|reorder|revert) uci_cache_clear ;;
  esac
  if [ -n "${UCI_CONFIG_DIR:-}" ]; then
    uci -q -c "$UCI_CONFIG_DIR" "$@"
  else
    uci -q "$@"
  fi
}

uci_commit() {
  uci_cache_clear
  if [ -n "${UCI_CONFIG_DIR:-}" ]; then
    uci -q -c "$UCI_CONFIG_DIR" commit "$app"
  else
    uci -q commit "$app"
  fi
}

load_config() {
  uci_cache_load
  work_dir="$(uci_get global work_dir "$work_dir")"
  config_file="$(uci_get global config_file "$config_file")"
  next_file="$config_file.next"
  backup_file="$config_file.bak"
  xray_config_file="$work_dir/xray.json"
  xray_next_file="${xray_config_file%.json}.next.json"
  xray_backup_file="$xray_config_file.bak"
  singbox_bin="$(uci_get global singbox_bin "$singbox_bin")"
  if [ -n "${XRAY_BIN:-}" ]; then
    xray_bin="$XRAY_BIN"
  else
    xray_bin="$(uci_get global xray_bin /usr/bin/xray)"
  fi

  auto_start="$(bool_value "$(uci_get global auto_start 0)")"
  log_level="$(uci_get global log_level warn)"
  socks_listen="$(uci_get inbound socks_listen 127.0.0.1)"
  socks_port="$(uci_get inbound socks_port 10808)"
  http_listen="$(uci_get inbound http_listen 127.0.0.1)"
  http_port="$(uci_get inbound http_port 10809)"
  transparent_proxy="$(uci_get inbound transparent_proxy '')"
  if [ -z "$transparent_proxy" ]; then
    transparent_proxy="$(uci_get safety transparent_proxy 0)"
  fi
  transparent_proxy="$(bool_value "$transparent_proxy")"
  transparent_mode="$(uci_get inbound transparent_mode redirect)"
  transparent_listen="$(uci_get inbound transparent_listen 0.0.0.0)"
  transparent_port="$(uci_get inbound transparent_port 12345)"
  netbird_proxy="$(bool_value "$(uci_get inbound netbird_proxy 1)")"
  netbird_interface="$(uci_get inbound netbird_interface wt0)"

  node_type="$(uci_get node type anytls)"
  node_server="$(uci_get node server '')"
  node_port="$(uci_get node server_port 443)"
  node_password="$(uci_get node password '')"
  node_sni="$(uci_get node sni '')"
  if [ "$node_type" = "vless" ]; then
    node_insecure="$(uci_get node insecure 0)"
    node_uuid="$(uci_get node uuid '')"
    node_encryption="$(uci_get node encryption none)"
    [ -n "$node_encryption" ] || node_encryption="none"
    node_pbk="$(uci_get node pbk '')"
    node_security="$(normalize_vless_security "$(uci_get node security '')" "$node_pbk")"
    node_fp="$(uci_get node fp '')"
    node_sid="$(uci_get node sid '')"
    node_flow="$(uci_get node flow '')"
    node_transport="$(normalize_vless_transport "$(uci_get node transport tcp)")"
    node_path="$(uci_get node path '')"
    node_host="$(uci_get node host '')"
    node_service_name="$(uci_get node service_name '')"
    node_xhttp_mode="$(uci_get node xhttp_mode auto)"
    [ -n "$node_xhttp_mode" ] || node_xhttp_mode="auto"
    node_xhttp_extra="$(uci_get node xhttp_extra '')"
  else
    node_insecure="$(uci_get node insecure 1)"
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
  node_insecure_bool="$(bool_value "$node_insecure")"

  xray_required=0
  if [ "$node_type" = "vless" ] && [ "$node_transport" = "xhttp" ]; then
    xray_required=1
  fi

  # Dedicated-port nodes: aux_node_ids only holds node_item sections with
  # enable_port=1. A node identical to the active node (including protocol,
  # credentials, TLS and transport settings) reuses anytls-out instead of
  # opening a second outbound.
  aux_node_ids=""
  for aux_id in $(list_node_item_ids); do
    aux_enable="$(bool_value "$(uci_get "$aux_id" enable_port 0)")"
    [ "$aux_enable" = "1" ] || continue
    aux_node_ids="$aux_node_ids $aux_id"
    aux_key="$(aux_var_key "$aux_id")"
    aux_type="$(uci_get "$aux_id" type anytls)"
    aux_server="$(uci_get "$aux_id" server '')"
    aux_port="$(uci_get "$aux_id" server_port 443)"
    aux_password="$(uci_get "$aux_id" password '')"
    aux_sni="$(uci_get "$aux_id" sni '')"
    if [ "$aux_type" = "vless" ]; then
      aux_insecure="$(uci_get "$aux_id" insecure 0)"
      aux_uuid="$(uci_get "$aux_id" uuid '')"
      aux_encryption="$(uci_get "$aux_id" encryption none)"
      [ -n "$aux_encryption" ] || aux_encryption="none"
      aux_pbk="$(uci_get "$aux_id" pbk '')"
      aux_security="$(normalize_vless_security "$(uci_get "$aux_id" security '')" "$aux_pbk")"
      aux_fp="$(uci_get "$aux_id" fp '')"
      aux_sid="$(uci_get "$aux_id" sid '')"
      aux_flow="$(uci_get "$aux_id" flow '')"
      aux_transport="$(normalize_vless_transport "$(uci_get "$aux_id" transport tcp)")"
      aux_path="$(uci_get "$aux_id" path '')"
      aux_host="$(uci_get "$aux_id" host '')"
      aux_service_name="$(uci_get "$aux_id" service_name '')"
      aux_xhttp_mode="$(uci_get "$aux_id" xhttp_mode auto)"
      [ -n "$aux_xhttp_mode" ] || aux_xhttp_mode="auto"
      aux_xhttp_extra="$(uci_get "$aux_id" xhttp_extra '')"
    else
      aux_insecure="$(uci_get "$aux_id" insecure 1)"
      aux_uuid=""
      aux_encryption=""
      aux_security=""
      aux_fp=""
      aux_pbk=""
      aux_sid=""
      aux_flow=""
      aux_transport=""
      aux_path=""
      aux_host=""
      aux_service_name=""
      aux_xhttp_mode=""
      aux_xhttp_extra=""
    fi
    aux_insecure_bool="$(bool_value "$aux_insecure")"
    if [ "$aux_type" = "vless" ] && [ "$aux_transport" = "xhttp" ]; then
      xray_required=1
    fi
    aux_outbound="out-node-$aux_id"
    if [ "$aux_type" = "$node_type" ] && [ "$aux_server" = "$node_server" ] &&
       [ "$aux_port" = "$node_port" ] && [ "$aux_sni" = "$node_sni" ] &&
       [ "$aux_insecure_bool" = "$node_insecure_bool" ]; then
      if [ "$aux_type" = "anytls" ] && [ "$aux_password" = "$node_password" ]; then
        aux_outbound="anytls-out"
      elif [ "$aux_type" = "vless" ] && [ "$aux_uuid" = "$node_uuid" ] &&
           [ "$aux_encryption" = "$node_encryption" ] && [ "$aux_security" = "$node_security" ] &&
           [ "$aux_fp" = "$node_fp" ] && [ "$aux_pbk" = "$node_pbk" ] &&
           [ "$aux_sid" = "$node_sid" ] && [ "$aux_flow" = "$node_flow" ] &&
           [ "$aux_transport" = "$node_transport" ] && [ "$aux_path" = "$node_path" ] &&
           [ "$aux_host" = "$node_host" ] && [ "$aux_service_name" = "$node_service_name" ] &&
           [ "$aux_xhttp_mode" = "$node_xhttp_mode" ] && [ "$aux_xhttp_extra" = "$node_xhttp_extra" ]; then
        aux_outbound="anytls-out"
      fi
    fi
    eval "aux_enable_port_$aux_key=\"\$aux_enable\""
    eval "aux_type_$aux_key=\"\$aux_type\""
    eval "aux_label_$aux_key=\"\$(uci_get \"\$aux_id\" label \"\$aux_id\")\""
    eval "aux_server_$aux_key=\"\$aux_server\""
    eval "aux_port_$aux_key=\"\$aux_port\""
    eval "aux_password_$aux_key=\"\$aux_password\""
    eval "aux_uuid_$aux_key=\"\$aux_uuid\""
    eval "aux_encryption_$aux_key=\"\$aux_encryption\""
    eval "aux_security_$aux_key=\"\$aux_security\""
    eval "aux_fp_$aux_key=\"\$aux_fp\""
    eval "aux_pbk_$aux_key=\"\$aux_pbk\""
    eval "aux_sid_$aux_key=\"\$aux_sid\""
    eval "aux_flow_$aux_key=\"\$aux_flow\""
    eval "aux_transport_$aux_key=\"\$aux_transport\""
    eval "aux_path_$aux_key=\"\$aux_path\""
    eval "aux_host_$aux_key=\"\$aux_host\""
    eval "aux_service_name_$aux_key=\"\$aux_service_name\""
    eval "aux_xhttp_mode_$aux_key=\"\$aux_xhttp_mode\""
    eval "aux_xhttp_extra_$aux_key=\"\$aux_xhttp_extra\""
    eval "aux_sni_$aux_key=\"\$aux_sni\""
    eval "aux_insecure_$aux_key=\"\$aux_insecure\""
    eval "aux_socks_port_$aux_key=\"\$(uci_get \"\$aux_id\" socks_port '')\""
    eval "aux_http_port_$aux_key=\"\$(uci_get \"\$aux_id\" http_port '')\""
    eval "aux_listen_$aux_key=\"\$(uci_get \"\$aux_id\" listen 0.0.0.0)\""
    eval "aux_outbound_$aux_key=\"\$aux_outbound\""
  done

  dns_mode="$(uci_get dns mode tcp_doh)"
  dns_final="$(uci_get dns final direct-dns)"
  dns_strategy="$(uci_get dns strategy prefer_ipv4)"
  dns_local_preset="$(uci_get dns local_preset alidns_tcp)"
  dns_local_server="$(uci_get dns local_server 223.5.5.5)"
  dns_local_type="$(uci_get dns local_type tcp)"
  dns_local_path="$(uci_get dns local_path /dns-query)"
  dns_remote_preset="$(uci_get dns remote_preset google_doh)"
  dns_remote_server="$(uci_get dns remote_server dns.google)"
  dns_remote_type="$(uci_get dns remote_type https)"
  dns_remote_path="$(uci_get dns remote_path /dns-query)"
  dns_remote_detour="$(uci_get dns remote_detour anytls-out)"
  dns_hijack="$(bool_value "$(uci_get dns hijack_dns 1)")"
  dns_hijack_port="$(uci_get dns hijack_port 1053)"
  dns_lan_port="$(uci -q get 'dhcp.@dnsmasq[0].port' 2>/dev/null || true)"
  dns_lan_port="${dns_lan_port:-53}"
  dns_ipv6_address="$(firewall_dns_ipv6_address)"

  rules_mode="$(uci_get rules mode blacklist)"
  # Resolver fallback follows the routing mode; old dns.final values are ignored.
  case "$rules_mode" in
    whitelist|global_proxy) dns_final=remote-doh ;;
    *) dns_final=direct-dns ;;
  esac
  rules_default_outbound="direct"
  rules_source="$(uci_get rules source loyalsoldier)"
  rules_source_base_url="$(uci_get rules source_base_url https://cdn.jsdelivr.net/gh/Loyalsoldier/clash-rules@release)"
  rules_geoip_base_url="$(uci_get rules geoip_base_url https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geoip)"
  rules_direct_rule_set="$(uci_get rules direct_rule_set /usr/share/stargate/rules/direct.json)"
  rules_proxy_rule_set="$(uci_get rules proxy_rule_set /usr/share/stargate/rules/proxy.json)"
  rules_geoip_direct_rule_set="$(uci_get rules geoip_direct_rule_set /usr/share/stargate/rules/geoip-cn.srs)"
  rules_geoip_proxy_rule_sets="$(uci_get rules geoip_proxy_rule_sets '/usr/share/stargate/rules/geoip-google.srs /usr/share/stargate/rules/geoip-facebook.srs /usr/share/stargate/rules/geoip-twitter.srs /usr/share/stargate/rules/geoip-telegram.srs')"
  rules_geoip_proxy_extra_cidrs="$(uci_get rules geoip_proxy_extra_cidrs '104.244.43.0/24 175.41.128.0/18')"
  rules_custom_direct_domains="$(uci_get rules custom_direct_domains '')"
  rules_custom_proxy_domains="$(uci_get rules custom_proxy_domains '')"
  rules_custom_direct_ips="$(uci_get rules custom_direct_ips '')"
  rules_custom_proxy_ips="$(uci_get rules custom_proxy_ips '')"
  rules_private_direct="$(uci_get rules private_direct 1)"
  rules_block_quic="$(uci_get rules block_quic 1)"
  rules_block_stun="$(uci_get rules block_stun 1)"
  backup_on_apply="$(uci_get safety backup_on_apply 1)"
  allow_proxy_conflict="$(bool_value "$(uci_get safety allow_proxy_conflict 0)")"
  lan_ipv6_policy="$(uci_get safety lan_ipv6_policy keep)"
}

validate_vless_params() {
  _vv_ctx="$1"
  _vv_uuid="$2"
  _vv_security="$3"
  _vv_pbk="$4"
  _vv_transport="$5"
  _vv_xhttp_extra="$6"
  [ -n "$_vv_uuid" ] || {
    echo "$_vv_ctx uuid is required" >&2
    return 1
  }
  case "$_vv_security" in
    none|tls|reality) ;;
    *)
      echo "$_vv_ctx unsupported security: $_vv_security" >&2
      return 1
      ;;
  esac
  if [ "$_vv_security" = "reality" ] && [ -z "$_vv_pbk" ]; then
    echo "$_vv_ctx reality public key (pbk) is required" >&2
    return 1
  fi
  case "$_vv_transport" in
    tcp|ws|grpc|http|httpupgrade|xhttp) ;;
    *)
      echo "$_vv_ctx unsupported transport: $_vv_transport" >&2
      return 1
      ;;
  esac
  if [ -n "$_vv_xhttp_extra" ]; then
    validate_json_object "$_vv_xhttp_extra" || {
      echo "$_vv_ctx xhttp_extra must be a valid JSON object" >&2
      return 1
    }
  fi
}

validate_config() {
  is_supported_node_type "$node_type" || {
    echo "unsupported node type: $node_type (expected anytls or vless)" >&2
    return 1
  }
  [ -n "$node_server" ] || {
    echo "active node is required: add a node and choose Use this node before generating or starting Stargate" >&2
    return 1
  }
  if [ "$node_type" = "vless" ]; then
    validate_vless_params "active node" "${node_uuid:-}" "${node_security:-tls}" "${node_pbk:-}" "${node_transport:-tcp}" "${node_xhttp_extra:-}" || return 1
  else
    [ -n "$node_password" ] || {
      echo "active node password is required: edit the node or choose another node" >&2
      return 1
    }
  fi
  validate_port_value "$node_port" "active node port" || return 1
  case "$log_level" in
    trace|debug|info|warn|error|fatal|panic) ;;
    *) echo "unsupported log level: $log_level" >&2; return 1 ;;
  esac
  case "$dns_strategy" in
    prefer_ipv4|prefer_ipv6|ipv4_only|ipv6_only) ;;
    *) echo "unsupported dns strategy: $dns_strategy" >&2; return 1 ;;
  esac
  apply_dns_presets || return 1
  case "$dns_final" in remote-doh|direct-dns|local) ;; *) echo "unsupported final resolver: $dns_final" >&2; return 1 ;; esac
  case "$dns_local_type" in tcp|udp|tls|https) ;; *) echo "unsupported local dns type: $dns_local_type" >&2; return 1 ;; esac
  case "$dns_remote_type" in https|tls|tcp|udp) ;; *) echo "unsupported remote dns type: $dns_remote_type" >&2; return 1 ;; esac
  validate_port_value "$dns_hijack_port" "DNS hijack port" || return 1
  validate_port_value "$dns_lan_port" "dnsmasq port (local DNS is required)" || return 1
  [ "$dns_hijack_port" != "$dns_lan_port" ] || {
    echo "DNS hijack port must differ from dnsmasq port" >&2
    return 1
  }
  if [ "$transparent_proxy" = "1" ] && [ "$dns_hijack" = "1" ] &&
     [ -s /proc/net/if_inet6 ] && [ -z "$dns_ipv6_address" ]; then
    echo "IPv6 DNS redirect requires a global-scope LAN address (ULA preferred); retry after LAN is ready" >&2
    return 1
  fi
  case "$rules_mode" in blacklist|whitelist|global_proxy|direct) ;; *) echo "unsupported rules mode: $rules_mode" >&2; return 1 ;; esac
  case "$transparent_mode" in redirect|tproxy) ;; *) echo "unsupported transparent mode: $transparent_mode" >&2; return 1 ;; esac
  if [ "$transparent_proxy" = "1" ] && [ "$transparent_mode" != "redirect" ]; then
    echo "transparent forwarding currently supports redirect mode only" >&2
    return 1
  fi
  if [ "$netbird_proxy" = "1" ]; then
    case "$netbird_interface" in
      ''|*[!a-zA-Z0-9_.-]*) echo "invalid NetBird interface name" >&2; return 1 ;;
    esac
    [ "${#netbird_interface}" -le 15 ] || { echo "NetBird interface name is too long" >&2; return 1; }
  fi
  case "$lan_ipv6_policy" in keep|disable_on_transparent) ;; *) echo "unsupported LAN IPv6 policy: $lan_ipv6_policy" >&2; return 1 ;; esac
  validate_listen_address "$socks_listen" "SOCKS listen address" || return 1
  validate_listen_address "$http_listen" "HTTP listen address" || return 1
  validate_listen_address "$transparent_listen" "transparent listen address" || return 1
  validate_port_value "$socks_port" "SOCKS port" || return 1
  validate_port_value "$http_port" "HTTP port" || return 1
  validate_port_value "$transparent_port" "transparent proxy port" || return 1

  used_ports="$socks_port $http_port"
  if [ "$transparent_proxy" = "1" ]; then
    used_ports="$used_ports $transparent_port"
    if [ "$dns_hijack" = "1" ]; then
      used_ports="$used_ports $dns_hijack_port"
    fi
  fi

  _vc_need_xray=0
  if [ "$node_type" = "vless" ] && [ "${node_transport:-}" = "xhttp" ]; then
    _vc_need_xray=1
  fi

  if [ -n "${aux_node_ids:-}" ]; then
    for aux_id in $aux_node_ids; do
      aux_key="$(aux_var_key "$aux_id")"
      eval "aux_type=\${aux_type_$aux_key:-anytls}"
      eval "aux_server=\${aux_server_$aux_key:-}"
      eval "aux_port=\${aux_port_$aux_key:-443}"
      eval "aux_password=\${aux_password_$aux_key:-}"
      eval "aux_uuid=\${aux_uuid_$aux_key:-}"
      eval "aux_security=\${aux_security_$aux_key:-tls}"
      eval "aux_pbk=\${aux_pbk_$aux_key:-}"
      eval "aux_transport=\${aux_transport_$aux_key:-tcp}"
      eval "aux_xhttp_extra=\${aux_xhttp_extra_$aux_key:-}"
      eval "aux_socks=\${aux_socks_port_$aux_key:-}"
      eval "aux_http=\${aux_http_port_$aux_key:-}"
      eval "aux_listen=\${aux_listen_$aux_key:-0.0.0.0}"
      is_supported_node_type "$aux_type" || { echo "unsupported node type for dedicated port node $aux_id: $aux_type" >&2; return 1; }
      [ -n "$aux_server" ] || { echo "node server is required for dedicated port node $aux_id" >&2; return 1; }
      if [ "$aux_type" = "vless" ]; then
        validate_vless_params "dedicated port node $aux_id" "$aux_uuid" "$aux_security" "$aux_pbk" "$aux_transport" "$aux_xhttp_extra" || return 1
        [ "$aux_transport" != "xhttp" ] || _vc_need_xray=1
      else
        [ -n "$aux_password" ] || { echo "node password is required for dedicated port node $aux_id" >&2; return 1; }
      fi
      validate_port_value "$aux_port" "node server port ($aux_id)" || return 1
      validate_listen_address "$aux_listen" "dedicated listen address ($aux_id)" || return 1
      if [ -z "$aux_socks" ] && [ -z "$aux_http" ]; then
        echo "at least one port (SOCKS or HTTP) is required for dedicated port node $aux_id" >&2
        return 1
      fi
      if [ -n "$aux_socks" ]; then
        validate_port_value "$aux_socks" "auxiliary SOCKS port ($aux_id)" || return 1
        for p in $used_ports; do
          if [ "$p" = "$aux_socks" ]; then
            echo "dedicated SOCKS port $aux_socks of node $aux_id conflicts with another Stargate port" >&2
            return 1
          fi
        done
        used_ports="$used_ports $aux_socks"
      fi
      if [ -n "$aux_http" ]; then
        validate_port_value "$aux_http" "auxiliary HTTP port ($aux_id)" || return 1
        for p in $used_ports; do
          if [ "$p" = "$aux_http" ]; then
            echo "dedicated HTTP port $aux_http of node $aux_id conflicts with another Stargate port" >&2
            return 1
          fi
        done
        used_ports="$used_ports $aux_http"
      fi
    done
  fi
  if [ "$_vc_need_xray" = "1" ]; then
    _vc_xray="${XRAY_BIN:-${xray_bin:-/usr/bin/xray}}"
    [ -x "$_vc_xray" ] || {
      echo "VLESS xhttp transport requires xray-core binary at $_vc_xray (please install /usr/bin/xray)" >&2
      return 1
    }
  fi
  if [ "$rules_mode" = "blacklist" ] || [ "$rules_mode" = "whitelist" ]; then
    direct_runtime_rule_set="$(rule_set_runtime_path "$rules_direct_rule_set")"
    proxy_runtime_rule_set="$(rule_set_runtime_path "$rules_proxy_rule_set")"
    [ -f "$rules_direct_rule_set" ] || {
      echo "direct rule-set missing: run Rules -> Update base rules first ($rules_direct_rule_set)" >&2
      return 1
    }
    [ -f "$rules_proxy_rule_set" ] || {
      echo "proxy rule-set missing: run Rules -> Update base rules first ($rules_proxy_rule_set)" >&2
      return 1
    }
    [ -f "$direct_runtime_rule_set" ] || {
      echo "compiled direct rule-set missing: run Rules -> Update base rules first ($direct_runtime_rule_set)" >&2
      return 1
    }
    [ -f "$proxy_runtime_rule_set" ] || {
      echo "compiled proxy rule-set missing: run Rules -> Update base rules first ($proxy_runtime_rule_set)" >&2
      return 1
    }
    if [ -n "$rules_geoip_direct_rule_set" ]; then
      [ -f "$rules_geoip_direct_rule_set" ] || {
        echo "GeoIP direct rule-set missing: run Rules -> Update base rules first ($rules_geoip_direct_rule_set)" >&2
        return 1
      }
    fi
    printf '%s\n' "$rules_geoip_proxy_rule_sets" | tr ', \t' '\n\n\n' | while IFS= read -r geoip_rule_set; do
      [ -n "$geoip_rule_set" ] || continue
      [ -f "$geoip_rule_set" ] || {
        echo "GeoIP proxy rule-set missing: run Rules -> Update base rules first ($geoip_rule_set)" >&2
        exit 1
      }
    done || return 1
  fi
}

rule_set_runtime_path() {
  case "$1" in
    *.json) printf '%s.srs' "${1%.json}" ;;
    *) printf '%s' "$1" ;;
  esac
}

rule_set_runtime_format() {
  case "$1" in
    *.json) printf binary ;;
    *.srs) printf binary ;;
    *) printf source ;;
  esac
}

apply_dns_presets() {
  case "$dns_local_preset" in
    alidns_tcp)
      dns_local_type="tcp"
      dns_local_server="223.5.5.5"
      dns_local_path="/dns-query"
      ;;
    dnspod_tcp)
      dns_local_type="tcp"
      dns_local_server="119.29.29.29"
      dns_local_path="/dns-query"
      ;;
    onedns_tcp)
      dns_local_type="tcp"
      dns_local_server="114.114.114.114"
      dns_local_path="/dns-query"
      ;;
    custom) ;;
    *) echo "unsupported direct dns preset: $dns_local_preset" >&2; return 1 ;;
  esac

  case "$dns_remote_preset" in
    cloudflare_doh)
      dns_remote_type="https"
      dns_remote_server="1.1.1.1"
      dns_remote_path="/dns-query"
      ;;
    cloudflare_security_doh)
      dns_remote_type="https"
      dns_remote_server="1.1.1.2"
      dns_remote_path="/dns-query"
      ;;
    google_doh)
      dns_remote_type="https"
      dns_remote_server="dns.google"
      dns_remote_path="/dns-query"
      ;;
    quad9_doh)
      dns_remote_type="https"
      dns_remote_server="9.9.9.9"
      dns_remote_path="/dns-query"
      ;;
    custom) ;;
    *) echo "unsupported remote dns preset: $dns_remote_preset" >&2; return 1 ;;
  esac
}

uri_decode() {
  raw="$1"
  if command -v lua >/dev/null 2>&1; then
    lua - "$raw" <<'LUA'
local s = arg[1] or ""
s = s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
io.write(s)
LUA
  else
    printf '%s' "$raw" | awk '
      BEGIN { hex = "0123456789ABCDEF" }
      {
        if (NR > 1) printf "\n"
        s = $0
        out = ""
        n = length(s)
        i = 1
        while (i <= n) {
          if (substr(s, i, 1) == "%" && i + 2 <= n) {
            h1 = index(hex, toupper(substr(s, i + 1, 1))) - 1
            h2 = index(hex, toupper(substr(s, i + 2, 1))) - 1
            if (h1 >= 0 && h2 >= 0) {
              out = out sprintf("%c", h1 * 16 + h2)
              i += 3
              continue
            }
          }
          out = out substr(s, i, 1)
          i++
        }
        printf "%s", out
      }
    '
  fi
}

query_value() {
  query="$1"
  key="$2"
  printf '%s\n' "$query" | tr '&' '\n' | sed -n "s/^$key=//p" | tail -n 1
}

split_host_port() {
  hp="$1"
  default_port="$2"
  case "$hp" in
    \[*\]:*)
      host="${hp#\[}"
      host="${host%%\]*}"
      port="${hp##*:}"
      ;;
    \[*\])
      host="${hp#\[}"
      host="${host%%\]*}"
      port="$default_port"
      ;;
    *:*)
      host="${hp%:*}"
      port="${hp##*:}"
      ;;
    *)
      host="$hp"
      port="$default_port"
      ;;
  esac
  [ -n "$port" ] || port="$default_port"
}
