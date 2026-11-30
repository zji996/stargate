#!/bin/sh
set -eu

repo_dir="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
. "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/common.sh"

validate_port_value 1 "test port"
validate_port_value 65535 "test port"

for invalid in 0 65536 text '' 01080; do
  if validate_port_value "$invalid" "test port" 2>/dev/null; then
    echo "invalid port accepted: $invalid" >&2
    exit 1
  fi
done

for valid_ip in 0.0.0.0 127.0.0.1 10.0.0.1 255.255.255.255 :: ::1 fd00::1 fe80::1 2001:db8::1 ::ffff:192.0.2.1; do
  validate_listen_address "$valid_ip" "listen" || {
    echo "valid IP rejected: $valid_ip" >&2
    exit 1
  }
done

for invalid_ip in '' lan '1.2.3.4.' '.1.2.3.4' '1..2.3' '01.2.3.4' '256.0.0.1' '...:.' ':' '123456::1' '1::2::3' '1:2:3' '1:2:3:4:5:6:7:8:9' ':1::' '::1:' '::ffff:999.0.0.1'; do
  if validate_listen_address "$invalid_ip" "listen" 2>/dev/null; then
    echo "invalid listen address accepted: $invalid_ip" >&2
    exit 1
  fi
done

[ "$(uri_decode 'pass+word')" = 'pass+word' ] || {
  echo "URI decoder changed a literal plus" >&2
  exit 1
}
[ "$(uri_decode 'a%40b%2Fc%20d')" = 'a@b/c d' ] || {
  echo "URI decoder failed percent decoding" >&2
  exit 1
}

# json_string must always produce valid JSON for empty, multiline and control-char inputs.
python3 - "$(json_string '')" "$(json_string 'a"b\c')" "$(json_string "$(printf 'line1\nline2\t\r')")" <<'PY'
import json, sys
assert json.loads(sys.argv[1]) == ""
assert json.loads(sys.argv[2]) == 'a"b\\c'
assert json.loads(sys.argv[3]) == "line1\nline2\t\r"
PY

# Runtime mutex lock: stale-PID recovery and re-entrancy via STARGATE_LOCK_HELD=1.
lock_lab="$(mktemp -d)"
trap 'rm -rf "$lock_lab"' EXIT
STARGATE_RUNTIME_LOCK="$lock_lab/runtime.lock"
export STARGATE_RUNTIME_LOCK
mkdir -p "$STARGATE_RUNTIME_LOCK"
printf '999999\n' >"$STARGATE_RUNTIME_LOCK/pid"
inner_ran="$lock_lab/ran"
with_runtime_lock sh -c '
  [ "${STARGATE_LOCK_HELD:-0}" = "1" ] || exit 1
  . "$1"
  with_runtime_lock touch "$2"
' sh "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/common.sh" "$inner_ran"
[ -f "$inner_ran" ] || { echo "with_runtime_lock failed to recover stale lock or re-enter" >&2; exit 1; }
[ ! -e "$STARGATE_RUNTIME_LOCK" ] || { echo "with_runtime_lock leaked lock directory" >&2; exit 1; }

# UCI single-show cache parses quotes, embedded single quotes, and multiline options.
app="stargate"
uci() {
  if [ "$1" = "-q" ] && [ "$2" = "show" ] && [ "$3" = "stargate" ]; then
    printf "stargate.global=global\n"
    printf "stargate.global.enabled='1'\n"
    printf "stargate.node=node\n"
    printf "stargate.node.password='p'\\''\$(echo injected)\\\\x'\n"
    printf "stargate.rules=rules\n"
    printf "stargate.rules.custom_direct_domains='a.example\nb.example'\n"
    printf "stargate.node-jp=node_item\n"
    printf "stargate.node-jp.server='jp.example.com'\n"
    return 0
  fi
  return 1
}
uci_cache_load
[ "$(uci_get global enabled 0)" = "1" ] || exit 1
[ "$(uci_get node password '')" = "p'\$(echo injected)\\x" ] || { echo "uci cache mangled quoted password" >&2; exit 1; }
[ "$(uci_get rules custom_direct_domains '')" = "$(printf 'a.example\nb.example')" ] || { echo "uci cache mangled multiline option" >&2; exit 1; }
[ "$(list_node_item_ids)" = "node-jp" ] || { echo "list_node_item_ids dropped hyphenated node id" >&2; exit 1; }
[ "$(uci_get node-jp server '')" = "jp.example.com" ] || exit 1
[ "$(uci_get missing opt fallback)" = "fallback" ] || exit 1

echo "shell helper tests passed"
