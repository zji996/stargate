#!/bin/sh
set -eu
repo_dir="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
. "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/common.sh"
. "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/nodes.sh"

test_dir="$(mktemp -d)"
trap 'rm -rf "$test_dir"' EXIT
app="stargate"

# Mock in-memory UCI state
state_file="$test_dir/uci.state"
: > "$state_file"

uci_get() {
  sec="$1"
  opt="$2"
  def="${3:-}"
  val="$(grep "^$sec\.$opt=" "$state_file" 2>/dev/null | cut -d= -f2- || true)"
  if [ -n "$val" ]; then
    printf '%s' "$val"
  else
    printf '%s' "$def"
  fi
}

uci_cmd() {
  cmd="$1"
  arg="$2"
  if [ "$cmd" = "set" ]; then
    key="${arg%%=*}"
    val="${arg#*=}"
    # strip app prefix if present
    key="${key#$app.}"
    grep -v "^$key=" "$state_file" > "$state_file.tmp" 2>/dev/null || true
    printf '%s=%s\n' "$key" "$val" >> "$state_file.tmp"
    mv "$state_file.tmp" "$state_file"
  elif [ "$cmd" = "delete" ]; then
    key="${arg#$app.}"
    grep -v "^$key\." "$state_file" > "$state_file.tmp" 2>/dev/null || true
    mv "$state_file.tmp" "$state_file"
  fi
}

uci_commit() {
  :
}

# Mock `uci -q show stargate` so the REAL list_node_item_ids (with hyphen support) is tested.
uci() {
  if [ "$1" = "-q" ] && [ "$2" = "show" ] && [ "$3" = "stargate" ]; then
    grep '=node_item$' "$state_file" 2>/dev/null | sed "s/^/$app./" || true
    return 0
  fi
  return 1
}

runtime_calls="$test_dir/runtime.calls"
runtime_result=success
apply_runtime_state() {
  printf '%s\n' "$(uci_get node server '')" >> "$runtime_calls"
  [ "$runtime_result" = success ]
}

# Initial setup: main inbounds and nodes (including hyphenated id and same-host multi-account)
uci_cmd set "$app.global.enabled=1"
uci_cmd set "$app.inbound.socks_port=10808"
uci_cmd set "$app.inbound.http_port=10809"
uci_cmd set "$app.inbound.transparent_port=12345"
uci_cmd set "$app.dns.hijack_port=1053"

uci_cmd set "$app.node_a=node_item"
uci_cmd set "$app.node_a.type=anytls"
uci_cmd set "$app.node_a.label=Node-A"
uci_cmd set "$app.node_a.server=a.example.com"
uci_cmd set "$app.node_a.server_port=443"
uci_cmd set "$app.node_a.password=pass-a"
uci_cmd set "$app.node_a.sni=sni-a.example.com"
uci_cmd set "$app.node_a.enable_port=0"

uci_cmd set "$app.node-b=node_item"
uci_cmd set "$app.node-b.type=anytls"
uci_cmd set "$app.node-b.label=Node-B"
uci_cmd set "$app.node-b.server=b.example.com"
uci_cmd set "$app.node-b.server_port=443"
uci_cmd set "$app.node-b.password=pass-b"
uci_cmd set "$app.node-b.sni="
uci_cmd set "$app.node-b.enable_port=0"

uci_cmd set "$app.node_b2=node_item"
uci_cmd set "$app.node_b2.type=anytls"
uci_cmd set "$app.node_b2.label=Node-B-Alt"
uci_cmd set "$app.node_b2.server=b.example.com"
uci_cmd set "$app.node_b2.server_port=443"
uci_cmd set "$app.node_b2.password=pass-b-other"
uci_cmd set "$app.node_b2.sni="
uci_cmd set "$app.node_b2.enable_port=0"

uci_cmd set "$app.node=node"
uci_cmd set "$app.node.type=anytls"
uci_cmd set "$app.node.label=Node-A"
uci_cmd set "$app.node.server=a.example.com"
uci_cmd set "$app.node.server_port=443"
uci_cmd set "$app.node.password=pass-a"
uci_cmd set "$app.node.sni=sni-a.example.com"
uci_cmd set "$app.node.insecure=1"

# Switching an enabled runtime applies the selected node immediately (including hyphenated id).
node_use "node-b"
[ "$(uci_get node server '')" = "b.example.com" ] || {
  echo "node_use did not save the selected node" >&2
  exit 1
}
[ "$(tail -n 1 "$runtime_calls")" = "b.example.com" ] || {
  echo "node_use did not apply the selected node at runtime" >&2
  exit 1
}

# node_list must distinguish active node by password/sni, not only server+port, and sanitize tabs.
uci_cmd set "$app.node_b2.label=$(printf 'Alt\tName')"
list_out="$(node_list)"
active_ids="$(printf '%s\n' "$list_out" | awk -F '\t' '$2 == 1 { print $1 }')"
[ "$active_ids" = "node-b" ] || {
  echo "expected only node-b active, got: $active_ids" >&2
  exit 1
}
printf '%s\n' "$list_out" | awk -F '\t' 'NF != 13 { exit 1 }' || {
  echo "node_list TSV column count corrupted by tab in label" >&2
  exit 1
}

# A failed runtime apply restores both the previous UCI selection and runtime.
runtime_result=fail
if (node_use "node_a" >/dev/null 2>&1); then
  echo "expected failed runtime apply to reject node switch" >&2
  exit 1
fi
[ "$(uci_get node server '')" = "b.example.com" ] || {
  echo "failed node switch did not restore the previous UCI node" >&2
  exit 1
}
[ "$(tail -n 1 "$runtime_calls")" = "b.example.com" ] || {
  echo "failed node switch did not attempt to restore the previous runtime" >&2
  exit 1
}
runtime_result=success

# 1. Test node_next_ports with no ports allocated
ports="$(node_next_ports)"
[ "$ports" = "$(printf '10818\t10819')" ] || {
  echo "expected initial ports 10818 10819, got: $ports" >&2
  exit 1
}

# 2. Test node_port_set on node_a
node_port_set "node_a" "10818" "10819" "0.0.0.0" "Living Room TV"
[ "$(uci_get node_a enable_port 0)" = "1" ] || exit 1
[ "$(uci_get node_a socks_port '')" = "10818" ] || exit 1
[ "$(uci_get node_a http_port '')" = "10819" ] || exit 1
[ "$(uci_get node_a listen '')" = "0.0.0.0" ] || exit 1
[ "$(uci_get node_a port_label '')" = "Living Room TV" ] || exit 1

# 3. Test node_next_ports automatically advances to 10820 10821
ports="$(node_next_ports)"
[ "$ports" = "$(printf '10820\t10821')" ] || {
  echo "expected next ports 10820 10821, got: $ports" >&2
  exit 1
}

# 4. Test port conflict detection on node-b
if (node_port_set "node-b" "10818" "10821" "0.0.0.0" 2>/dev/null); then
  echo "expected conflict with node_a to fail" >&2
  exit 1
fi
if (node_port_set "node-b" "10808" "10821" "0.0.0.0" 2>/dev/null); then
  echo "expected conflict with main socks to fail" >&2
  exit 1
fi
if (node_port_set "node-b" "010820" "" "0.0.0.0" 2>/dev/null); then
  echo "expected a port with leading zeros to fail" >&2
  exit 1
fi

# A failed rebind must not leave the original node disabled in UCI staging.
if (node_port_set "node-b" "invalid" "10821" "0.0.0.0" "Broken" "node_a" 2>/dev/null); then
  echo "expected invalid rebind to fail" >&2
  exit 1
fi
[ "$(uci_get node_a enable_port 0)" = "1" ] || {
  echo "failed rebind changed the original node" >&2
  exit 1
}
[ "$(uci_get node_a socks_port '')" = "10818" ] || exit 1

# 5. Test switching port from node_a to node-b while retaining the same ports
node_port_set "node-b" "10818" "10819" "0.0.0.0" "Workstation" "node_a"
[ "$(uci_get node_a enable_port 0)" = "0" ] || {
  echo "expected node_a enable_port to be cleared after switch" >&2
  exit 1
}
[ "$(uci_get node_a socks_port '')" = "" ] || exit 1
[ "$(uci_get node-b enable_port 0)" = "1" ] || exit 1
[ "$(uci_get node-b socks_port '')" = "10818" ] || exit 1
[ "$(uci_get node-b port_label '')" = "Workstation" ] || exit 1

# 6. Test node_update does NOT erase dedicated port when called without port arguments
node_update "node-b" "Node-B-Renamed" "b2.example.com" "8443" "newpass" "sni.example" "1"
[ "$(uci_get node-b label '')" = "Node-B-Renamed" ] || exit 1
[ "$(uci_get node-b server '')" = "b2.example.com" ] || exit 1
[ "$(uci_get node-b enable_port 0)" = "1" ] || {
  echo "node_update without port args wiped enable_port" >&2
  exit 1
}
[ "$(uci_get node-b socks_port '')" = "10818" ] || {
  echo "node_update without port args wiped socks_port" >&2
  exit 1
}

# 7. Test node_port_remove
node_port_remove "node-b"
[ "$(uci_get node-b enable_port 0)" = "0" ] || exit 1
[ "$(uci_get node-b socks_port '')" = "" ] || exit 1
[ "$(uci_get node-b port_label '')" = "" ] || exit 1

# 8. Test parse_anytls_link edge cases: @ in password, + literal, #fragment, IPv6, peer/allowInsecure
parse_anytls_link 'anytls://p@ss+word@example.com:8443/?sni=tls.example.com&insecure=0#My%20Node+1'
[ "$node_password" = "p@ss+word" ] || { echo "wrong password: $node_password" >&2; exit 1; }
[ "$node_server" = "example.com" ] || { echo "wrong server: $node_server" >&2; exit 1; }
[ "$node_port" = "8443" ] || { echo "wrong port: $node_port" >&2; exit 1; }
[ "$node_sni" = "tls.example.com" ] || { echo "wrong sni: $node_sni" >&2; exit 1; }
[ "$node_insecure" = "0" ] || { echo "wrong insecure: $node_insecure" >&2; exit 1; }
[ "$node_label" = "My Node+1" ] || { echo "wrong label: $node_label" >&2; exit 1; }

parse_anytls_link 'anytls://sec%40ret@[2001:db8::1]:9443?peer=v6.example.com&allowInsecure=1#IPv6Node'
[ "$node_password" = "sec@ret" ] || { echo "wrong v6 password: $node_password" >&2; exit 1; }
[ "$node_server" = "2001:db8::1" ] || { echo "wrong v6 server: $node_server" >&2; exit 1; }
[ "$node_port" = "9443" ] || { echo "wrong v6 port: $node_port" >&2; exit 1; }
[ "$node_sni" = "v6.example.com" ] || { echo "wrong v6 sni: $node_sni" >&2; exit 1; }
[ "$node_insecure" = "1" ] || { echo "wrong v6 insecure: $node_insecure" >&2; exit 1; }
[ "$node_label" = "IPv6Node" ] || { echo "wrong v6 label: $node_label" >&2; exit 1; }

echo "node port management tests passed"
