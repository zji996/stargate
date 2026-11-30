#!/bin/sh
set -eu

service_name="stargate"
config_dir="/etc/stargate"
config_file="$config_dir/config.json"
env_file="$config_dir/env"
init_file="/etc/init.d/$service_name"
singbox_bin="${SINGBOX_BIN:-/usr/bin/sing-box}"
default_socks="127.0.0.1:10808"
default_http="127.0.0.1:10809"

usage() {
  cat <<'USAGE'
Usage:
  stargate.sh install [--force]
  stargate.sh configure
  stargate.sh status
  stargate.sh start
  stargate.sh stop
  stargate.sh restart
  stargate.sh check
  stargate.sh uninstall

Environment:
  SINGBOX_BIN=/usr/bin/sing-box
USAGE
}

require_root() {
  if [ "$(id -u)" != "0" ]; then
    echo "please run as root" >&2
    exit 1
  fi
}

require_singbox() {
  if [ ! -x "$singbox_bin" ]; then
    echo "sing-box not found: $singbox_bin" >&2
    echo "install sing-box first, or set SINGBOX_BIN=/path/to/sing-box" >&2
    exit 1
  fi
}

validate_port() {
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

validate_listen_ip() {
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
    function valid_ipv6(ip, left_p, right_p, i, n_left, n_right, groups, has_dc) {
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
}

parse_listen_host_port() {
  addr="$1"
  label="$2"
  case "$addr" in
    \[*\]:*)
      parsed_host="${addr#\[}"
      parsed_host="${parsed_host%%\]*}"
      parsed_port="${addr##*:}"
      [ "[$parsed_host]:$parsed_port" = "$addr" ] || {
        echo "$label must be host:port or [ipv6]:port" >&2
        return 1
      }
      ;;
    *:*)
      parsed_host="${addr%:*}"
      parsed_port="${addr##*:}"
      case "$parsed_host" in
        *:*)
          echo "$label IPv6 address must be bracketed as [addr]:port" >&2
          return 1
          ;;
      esac
      ;;
    *)
      echo "$label must be host:port or [ipv6]:port" >&2
      return 1
      ;;
  esac
  validate_listen_ip "$parsed_host" "$label address" || return 1
  validate_port "$parsed_port" "$label port" || return 1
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
    awk -v s="$raw" 'BEGIN {
      hex = "0123456789ABCDEF"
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
    }'
  fi
}

query_value() {
  query="$1"
  key="$2"
  printf '%s' "$query" | tr '&' '\n' | sed -n "s/^$key=//p" | tail -n 1
}

parse_anytls_uri() {
  uri="$1"
  case "$uri" in
    anytls://*) ;;
    *)
      echo "only anytls:// URI is supported now" >&2
      exit 1
      ;;
  esac

  rest="${uri#anytls://}"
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

  password="$(uri_decode "$userinfo")"
  split_host_port "$hostport" "443"
  host="$(uri_decode "$host")"
  [ -n "$host" ] || { echo "AnyTLS host is required" >&2; exit 1; }
  [ -n "$password" ] || { echo "AnyTLS password is required" >&2; exit 1; }
  validate_port "$port" "AnyTLS port" || exit 1
  sni="$(uri_decode "$(query_value "$query" sni)")"
  [ -n "$sni" ] || sni="$(uri_decode "$(query_value "$query" peer)")"
  insecure="$(query_value "$query" insecure)"
  [ -n "$insecure" ] || insecure="$(query_value "$query" allowInsecure)"
  case "$insecure" in
    1|true|TRUE|True) insecure="true" ;;
    0|false|FALSE|False) insecure="false" ;;
    "") insecure="true" ;;
    *) insecure="true" ;;
  esac
}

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

load_env_file() {
  [ -f "$1" ] || return 0
  while IFS= read -r env_line || [ -n "$env_line" ]; do
    case "$env_line" in
      SOCKS=*) socks="${env_line#SOCKS=}" ;;
      HTTP=*) http="${env_line#HTTP=}" ;;
    esac
  done <"$1"
}

write_config() {
  out="$1"
  socks_addr="$2"
  http_addr="$3"
  server="$4"
  server_port="$5"
  password="$6"
  insecure="$7"
  sni="$8"

  parse_listen_host_port "$socks_addr" "SOCKS listen" || return 1
  socks_host="$parsed_host"
  socks_port="$parsed_port"
  parse_listen_host_port "$http_addr" "HTTP listen" || return 1
  http_host="$parsed_host"
  http_port="$parsed_port"
  validate_port "$server_port" "AnyTLS server port" || return 1
  esc_socks_host="$(printf '%s' "$socks_host" | json_escape)"
  esc_http_host="$(printf '%s' "$http_host" | json_escape)"
  esc_server="$(printf '%s' "$server" | json_escape)"
  esc_password="$(printf '%s' "$password" | json_escape)"
  esc_sni="$(printf '%s' "$sni" | json_escape)"

  tls_server_name=""
  if [ -n "$sni" ]; then
    tls_server_name=", \"server_name\": \"$esc_sni\""
  fi

  (umask 077 && cat >"$out" <<EOF
{
  "log": {
    "level": "warn",
    "timestamp": true
  },
  "dns": {
    "servers": [
      { "tag": "local", "type": "local" },
      { "tag": "direct", "type": "udp", "server": "223.5.5.5" },
      { "tag": "remote", "type": "tls", "server": "1.1.1.1", "detour": "anytls-out" }
    ],
    "final": "remote",
    "strategy": "prefer_ipv4"
  },
  "inbounds": [
    {
      "type": "socks",
      "tag": "socks-in",
      "listen": "$esc_socks_host",
      "listen_port": $socks_port
    },
    {
      "type": "http",
      "tag": "http-in",
      "listen": "$esc_http_host",
      "listen_port": $http_port
    }
  ],
  "outbounds": [
    {
      "type": "anytls",
      "tag": "anytls-out",
      "server": "$esc_server",
      "server_port": $server_port,
      "password": "$esc_password",
      "idle_session_check_interval": "30s",
      "idle_session_timeout": "30s",
      "min_idle_session": 5,
      "tls": {
        "enabled": true,
        "insecure": $insecure$tls_server_name
      }
    },
    { "type": "direct", "tag": "direct" },
    { "type": "block", "tag": "block" }
  ],
  "route": {
    "rules": [
      { "ip_is_private": true, "outbound": "direct" }
    ],
    "final": "anytls-out"
  }
}
EOF
  )
}

check_config_file() {
  require_singbox
  "$singbox_bin" check -c "$1"
}

install_init() {
  force_install="${1:-0}"
  if [ -f "$init_file" ] && [ "$force_install" != "1" ]; then
    if grep -Eq '/usr/share/stargate/stargate\.sh|config_load stargate' "$init_file" 2>/dev/null; then
      echo "refusing to overwrite LuCI-managed $init_file; pass --force to replace it" >&2
      return 1
    fi
  fi
  cat >"$init_file" <<'EOF'
#!/bin/sh /etc/rc.common

START=95
STOP=20
USE_PROCD=1

name="stargate"
command="/usr/bin/sing-box"
config="/etc/stargate/config.json"

start_service() {
  [ -x "$command" ] || {
    echo "sing-box missing: $command" >&2
    return 1
  }
  [ -f "$config" ] || {
    echo "config missing: $config" >&2
    return 1
  }
  "$command" check -c "$config" || return 1
  procd_open_instance
  procd_set_param command "$command" run -c "$config"
  procd_set_param limits nofile="1000000 1000000"
  procd_set_param respawn 3600 5 5
  procd_set_param stdout 1
  procd_set_param stderr 1
  procd_close_instance
}
EOF
  chmod +x "$init_file"
}

install_service() {
  force_install=0
  if [ "${1:-}" = "--force" ]; then
    force_install=1
  fi
  require_root
  require_singbox
  mkdir -p "$config_dir"
  install_init "$force_install"
  [ -f "$env_file" ] || {
    {
      echo "SOCKS=$default_socks"
      echo "HTTP=$default_http"
    } >"$env_file"
  }
  echo "installed $init_file"
  echo "run: sh scripts/stargate.sh configure"
}

configure() {
  require_root
  require_singbox
  mkdir -p "$config_dir"
  socks="$default_socks"
  http="$default_http"
  load_env_file "$env_file"

  printf "AnyTLS URI: "
  read -r uri
  printf "SOCKS listen [%s]: " "$socks"
  read -r input_socks
  [ -n "$input_socks" ] && socks="$input_socks"
  printf "HTTP listen [%s]: " "$http"
  read -r input_http
  [ -n "$input_http" ] && http="$input_http"

  parse_anytls_uri "$uri"
  parse_listen_host_port "$socks" "SOCKS listen" || exit 1
  parse_listen_host_port "$http" "HTTP listen" || exit 1
  next="$config_file.next"
  write_config "$next" "$socks" "$http" "$host" "$port" "$password" "$insecure" "$sni" || {
    rm -f "$next"
    exit 1
  }
  check_config_file "$next" || {
    rm -f "$next"
    exit 1
  }
  [ -f "$config_file" ] && cp -a "$config_file" "$config_file.bak"
  mv "$next" "$config_file"
  {
    echo "SOCKS=$socks"
    echo "HTTP=$http"
  } >"$env_file"
  echo "config written: $config_file"
}

start_service_cmd() {
  require_root
  "$init_file" enable
  "$init_file" start || {
    echo "start failed" >&2
    if [ -f "$config_file.bak" ]; then
      echo "rolling back config" >&2
      cp -a "$config_file.bak" "$config_file"
      "$init_file" restart || true
    fi
    exit 1
  }
}

status_cmd() {
  echo "Service:"
  "$init_file" status 2>&1 || true
  echo
  echo "Config:"
  [ -f "$config_file" ] && ls -lh "$config_file" || echo "missing $config_file"
  echo
  echo "Listeners:"
  netstat -lntp 2>/dev/null | grep -E '10808|10809|sing-box' || true
  echo
  echo "sing-box:"
  "$singbox_bin" version 2>&1 | head -n 8 || true
}

action="${1:-}"
case "$action" in
  install) install_service "${2:-}" ;;
  configure) configure ;;
  check) check_config_file "$config_file" ;;
  start) start_service_cmd ;;
  stop) require_root; "$init_file" stop ;;
  restart) require_root; "$init_file" restart ;;
  status) status_cmd ;;
  uninstall)
    require_root
    "$init_file" stop 2>/dev/null || true
    "$init_file" disable 2>/dev/null || true
    rm -f "$init_file"
    echo "removed service; config kept at $config_dir"
    ;;
  -h|--help|help|"") usage ;;
  *) usage >&2; exit 2 ;;
esac
