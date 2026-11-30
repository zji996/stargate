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
printf '%s\n' "$list_out" | awk -F '\t' 'NF != 16 { exit 1 }' || {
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

# 9. Test VLESS URI parsing (TCP+Reality+Vision, WS+TLS, gRPC, XHTTP+Reality+extra)
parse_node_link 'vless://11111111-2222-3333-4444-555555555555@vless.example.com:443?encryption=none&flow=xtls-rprx-vision&security=reality&sni=cdn.example.com&fp=chrome&pbk=TEST_PUBLIC_KEY_SAMPLE&sid=01ab&type=raw#VLESS%20Reality'
[ "$node_type" = "vless" ] || exit 1
[ "$node_uuid" = "11111111-2222-3333-4444-555555555555" ] || exit 1
[ "$node_server" = "vless.example.com" ] || exit 1
[ "$node_port" = "443" ] || exit 1
[ "$node_encryption" = "none" ] || exit 1
[ "$node_security" = "reality" ] || exit 1
[ "$node_flow" = "xtls-rprx-vision" ] || exit 1
[ "$node_sni" = "cdn.example.com" ] || exit 1
[ "$node_fp" = "chrome" ] || exit 1
[ "$node_pbk" = "TEST_PUBLIC_KEY_SAMPLE" ] || exit 1
[ "$node_sid" = "01ab" ] || exit 1
[ "$node_transport" = "tcp" ] || exit 1
[ "$node_insecure" = "0" ] || exit 1
[ "$node_label" = "VLESS Reality" ] || exit 1

parse_node_link 'vless://22222222-2222-3333-4444-555555555555@[2001:db8::9]:8443?type=ws&path=%2Fws%2Fvless&host=ws.example.com&peer=tls.example.com&allowInsecure=1#WS-IPv6'
[ "$node_type" = "vless" ] || exit 1
[ "$node_server" = "2001:db8::9" ] || exit 1
[ "$node_port" = "8443" ] || exit 1
[ "$node_security" = "tls" ] || exit 1
[ "$node_transport" = "ws" ] || exit 1
[ "$node_path" = "/ws/vless" ] || exit 1
[ "$node_host" = "ws.example.com" ] || exit 1
[ "$node_sni" = "tls.example.com" ] || exit 1
[ "$node_insecure" = "1" ] || exit 1

parse_node_link 'vless://33333333-2222-3333-4444-555555555555@grpc.example.com?type=grpc&serviceName=my.grpc.svc&security=tls'
[ "$node_port" = "443" ] || exit 1
[ "$node_label" = "grpc.example.com" ] || exit 1
[ "$node_transport" = "grpc" ] || exit 1
[ "$node_service_name" = "my.grpc.svc" ] || exit 1

parse_node_link 'vless://44444444-2222-3333-4444-555555555555@xhttp.example.com:443?type=splithttp&path=%2Fxhttp&host=edge.example.com&mode=packet-up&pbk=XHTTP_PBK_SAMPLE&sid=ff00&fp=firefox&sni=sni.example.com&extra=%7B%22xmux%22%3A%7B%22maxConcurrency%22%3A%2216-32%22%7D%7D#XHTTP-Node'
[ "$node_type" = "vless" ] || exit 1
[ "$node_security" = "reality" ] || exit 1
[ "$node_transport" = "xhttp" ] || exit 1
[ "$node_path" = "/xhttp" ] || exit 1
[ "$node_host" = "edge.example.com" ] || exit 1
[ "$node_xhttp_mode" = "packet-up" ] || exit 1
[ "$node_xhttp_extra" = '{"xmux":{"maxConcurrency":"16-32"}}' ] || { echo "wrong xhttp_extra: $node_xhttp_extra" >&2; exit 1; }
[ "$node_label" = "XHTTP-Node" ] || exit 1

# 10. Test node_add_link (vless://), node_add_vless, node_update_vless, node_detail, 16-col node_list, and node_use
add_out="$(node_add_link 'vless://44444444-2222-3333-4444-555555555555@xhttp.example.com:443?type=xhttp&path=%2Fxhttp&host=edge.example.com&mode=packet-up&pbk=XHTTP_PBK_SAMPLE&sid=ff00&fp=firefox&sni=sni.example.com&extra=%7B%22xmux%22%3A%7B%22maxConcurrency%22%3A%2216-32%22%7D%7D#XHTTP-Node')"
vless_id="$(printf '%s' "$add_out" | sed -n 's/.*(\(node_[^)]*\))$/\1/p')"
[ -n "$vless_id" ] || { echo "failed to capture vless node id: $add_out" >&2; exit 1; }

# Invalid xhttp_extra JSON and reality-without-pbk must be rejected.
if (node_add_vless "BadExtra" "bad.example.com" "443" "uuid-1" "tls" "bad.example.com" "" "" "" "" "xhttp" "/" "" "" "auto" '{broken' "0" >/dev/null 2>&1); then
  echo "expected invalid xhttp_extra JSON to fail" >&2
  exit 1
fi
if (node_add_vless "NoPbk" "bad.example.com" "443" "uuid-1" "reality" "bad.example.com" "chrome" "" "" "" "tcp" "" "" "" "" "" "0" >/dev/null 2>&1); then
  echo "expected reality without pbk to fail" >&2
  exit 1
fi

# Dedicated port on VLESS node must work and be preserved across node_update_vless.
node_port_set "$vless_id" "10828" "10829" "0.0.0.0" "Studio"
node_update_vless "$vless_id" "XHTTP-Edited" "xhttp2.example.com" "8443" "" "reality" "sni2.example.com" "safari" "XHTTP_PBK_2" "aabb" "" "xhttp" "/x2" "edge2.example.com" "" "stream-up" '{"xmux":{"cMaxReuseTimes":0}}' "0" >/dev/null
[ "$(uci_get "$vless_id" label '')" = "XHTTP-Edited" ] || exit 1
[ "$(uci_get "$vless_id" uuid '')" = "44444444-2222-3333-4444-555555555555" ] || { echo "node_update_vless wiped uuid when empty" >&2; exit 1; }
[ "$(uci_get "$vless_id" enable_port 0)" = "1" ] || { echo "node_update_vless wiped enable_port" >&2; exit 1; }
[ "$(uci_get "$vless_id" socks_port '')" = "10828" ] || { echo "node_update_vless wiped socks_port" >&2; exit 1; }
[ "$(uci_get "$vless_id" http_port '')" = "10829" ] || { echo "node_update_vless wiped http_port" >&2; exit 1; }
[ "$(uci_get "$vless_id" port_label '')" = "Studio" ] || { echo "node_update_vless wiped port_label" >&2; exit 1; }

# node_detail must return safe JSON with has_secret and NO raw uuid/password.
detail_vless="$(node_detail "$vless_id")"
detail_anytls="$(node_detail "node_a")"
python3 - "$detail_vless" "$detail_anytls" <<'PY'
import json, sys
dv = json.loads(sys.argv[1])
da = json.loads(sys.argv[2])
for key in ("id", "type", "label", "server", "port", "sni", "insecure", "has_secret",
            "security", "fp", "pbk", "sid", "flow", "transport", "path", "host",
            "service_name", "xhttp_mode", "xhttp_extra"):
    assert key in dv, (key, dv)
    assert key in da, (key, da)
assert "uuid" not in dv and "password" not in dv, dv
assert "uuid" not in da and "password" not in da, da
assert "44444444-2222-3333-4444-555555555555" not in sys.argv[1]
assert "pass-a" not in sys.argv[2]
assert dv["type"] == "vless" and dv["has_secret"] is True
assert dv["transport"] == "xhttp" and dv["security"] == "reality"
assert dv["pbk"] == "XHTTP_PBK_2" and dv["xhttp_mode"] == "stream-up"
assert dv["xhttp_extra"] == '{"xmux":{"cMaxReuseTimes":0}}'
assert da["type"] == "anytls" and da["has_secret"] is True and da["transport"] == ""
PY

# node_use switching to VLESS syncs all VLESS fields, updates 16-col node_list active marker, and rolls back on failure.
node_use "$vless_id" >/dev/null
[ "$(uci_get node type '')" = "vless" ] || exit 1
[ "$(uci_get node server '')" = "xhttp2.example.com" ] || exit 1
[ "$(uci_get node uuid '')" = "44444444-2222-3333-4444-555555555555" ] || exit 1
[ "$(uci_get node password '')" = "" ] || { echo "node_use to vless left stale password" >&2; exit 1; }
[ "$(uci_get node transport '')" = "xhttp" ] || exit 1
[ "$(uci_get node pbk '')" = "XHTTP_PBK_2" ] || exit 1

list_vless="$(node_list)"
python3 - "$list_vless" "$vless_id" <<'PY'
import sys
rows = [line.split("\t") for line in sys.argv[1].splitlines() if line]
vless_id = sys.argv[2]
assert all(len(r) == 16 for r in rows), [len(r) for r in rows]
by_id = {r[0]: r for r in rows}
assert by_id[vless_id][1] == "1"
assert by_id[vless_id][2] == "vless"
assert by_id[vless_id][13] == "xhttp"
assert by_id[vless_id][14] == "reality"
assert by_id[vless_id][15] == ""
assert by_id["node_a"][1] == "0"
assert by_id["node_a"][13:16] == ["", "", ""]
PY

# Failed switch from VLESS back to AnyTLS restores all VLESS fields.
runtime_result=fail
if (node_use "node_a" >/dev/null 2>&1); then
  echo "expected failed node_use from vless to fail" >&2
  exit 1
fi
runtime_result=success
[ "$(uci_get node type '')" = "vless" ] || exit 1
[ "$(uci_get node uuid '')" = "44444444-2222-3333-4444-555555555555" ] || exit 1
[ "$(uci_get node pbk '')" = "XHTTP_PBK_2" ] || exit 1
[ "$(uci_get node xhttp_extra '')" = '{"xmux":{"cMaxReuseTimes":0}}' ] || exit 1

# Delete VLESS node works.
node_delete "$vless_id" >/dev/null
[ "$(uci_get "$vless_id" type '')" = "" ] || exit 1

echo "node port management tests passed"
