#!/bin/sh
set -eu
repo_dir="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
. "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/common.sh"
. "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/rules.sh"
. "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/config.sh"
test_dir="$(mktemp -d)"
trap 'rm -rf "$test_dir"' EXIT
app="stargate"
work_dir="$test_dir"
config_file="$test_dir/config.json"
singbox_bin=/nonexistent
for name in direct proxy; do
  printf '{"version":3,"rules":[]}\n' > "$test_dir/$name.json"
  : > "$test_dir/$name.srs"
done
v6_addr_case="fd00::1"
firewall_dns_ipv6_address() { printf '%s' "$v6_addr_case"; }
uci_get() {
  case "$1.$2" in
    global.log_level) printf '%s' "${log_level_case:-warn}" ;;
    dns.strategy) printf '%s' "${dns_strategy_case:-prefer_ipv4}" ;;
    rules.mode) printf '%s' "$test_mode" ;;
    node.type) printf '%s' "${node_type_case:-anytls}" ;;
    node.server) printf node.example ;;
    node.server_port) printf '%s' "${node_port_case:-443}" ;;
    node.password) printf test-only ;;
    node.uuid) printf '%s' "${node_uuid_case:-}" ;;
    node.security) printf '%s' "${node_security_case:-}" ;;
    node.sni) printf '%s' "${node_sni_case:-}" ;;
    node.fp) printf '%s' "${node_fp_case:-}" ;;
    node.pbk) printf '%s' "${node_pbk_case:-}" ;;
    node.sid) printf '%s' "${node_sid_case:-}" ;;
    node.flow) printf '%s' "${node_flow_case:-}" ;;
    node.transport) printf '%s' "${node_transport_case:-}" ;;
    node.path) printf '%s' "${node_path_case:-}" ;;
    node.host) printf '%s' "${node_host_case:-}" ;;
    node.xhttp_mode) printf '%s' "${node_xhttp_mode_case:-}" ;;
    node.xhttp_extra) printf '%s' "${node_xhttp_extra_case:-}" ;;
    node.insecure) printf '%s' "${node_insecure_case:-1}" ;;
    inbound.socks_listen) printf '%s' "${socks_listen_case:-127.0.0.1}" ;;
    inbound.transparent_proxy) printf 1 ;;
    inbound.netbird_proxy) printf '%s' "${netbird_proxy_case:-1}" ;;
    inbound.netbird_interface) printf '%s' "${netbird_iface_case-wt0}" ;;
    rules.direct_rule_set) printf '%s/direct.json' "$test_dir" ;;
    rules.proxy_rule_set) printf '%s/proxy.json' "$test_dir" ;;
    rules.geoip_direct_rule_set|rules.geoip_proxy_rule_sets) printf '' ;;
    rules.custom_direct_domains) printf 'both.example\nFORCE-DIRECT.EXAMPLE' ;;
    rules.custom_proxy_domains) printf 'both.example\nforce-proxy.example' ;;
    rules.custom_direct_ips) printf 198.51.100.7 ;;
    rules.custom_proxy_ips) printf 203.0.113.7 ;;
    node_jp.type) printf anytls ;;
    node_jp.server) printf jp.example.com ;;
    node_jp.server_port) printf 443 ;;
    node_jp.password) printf jp-pass ;;
    node_jp.sni) printf '' ;;
    node_jp.insecure) printf 1 ;;
    node_jp.enable_port) printf 1 ;;
    node_jp.socks_port) printf 10818 ;;
    node_jp.http_port) printf 10819 ;;
    node_jp.listen) printf 0.0.0.0 ;;
    node_us.type) printf anytls ;;
    node_us.server) printf us.example.com ;;
    node_us.server_port) printf 443 ;;
    node_us.password) printf us-pass ;;
    node_us.sni) printf '' ;;
    node_us.insecure) printf 1 ;;
    node_us.enable_port) printf 1 ;;
    node_us.socks_port) printf 10828 ;;
    node_us.http_port) printf 10829 ;;
    node_us.listen) printf '%s' "${listen_case:-0.0.0.0}" ;;
    # Same server/port/password/sni/insecure as the active node: must reuse anytls-out.
    node_main.type) printf anytls ;;
    node_main.server) printf node.example ;;
    node_main.server_port) printf 443 ;;
    node_main.password) printf test-only ;;
    node_main.enable_port) printf 1 ;;
    node_main.socks_port) printf '%s' "${conflict_case:-10838}" ;;
    # Hyphenated id + same server/port/password as active node but different SNI: must get its own outbound.
    node-tls.type) printf anytls ;;
    node-tls.server) printf node.example ;;
    node-tls.server_port) printf 443 ;;
    node-tls.password) printf test-only ;;
    node-tls.sni) printf custom-sni.example ;;
    node-tls.insecure) printf 0 ;;
    node-tls.enable_port) printf '%s' "${tls_aux_case:-0}" ;;
    node-tls.socks_port) printf 10848 ;;
    # Dedicated port disabled: no inbound, no outbound, no rules.
    node_off.type) printf anytls ;;
    node_off.server) printf off.example.com ;;
    node_off.password) printf off-pass ;;
    node_off.enable_port) printf 0 ;;
    node_off.socks_port) printf 10848 ;;
    # Native VLESS dedicated nodes (enabled via vless_aux_case=1).
    node_vl_real.type) printf vless ;;
    node_vl_real.server) printf reality.example.com ;;
    node_vl_real.server_port) printf 443 ;;
    node_vl_real.uuid) printf 11111111-1111-1111-1111-111111111111 ;;
    node_vl_real.security) printf reality ;;
    node_vl_real.sni) printf cdn.example.com ;;
    node_vl_real.fp) printf '' ;;
    node_vl_real.pbk) printf SYNTHETIC_PBK_REALITY ;;
    node_vl_real.sid) printf a1b2 ;;
    node_vl_real.flow) printf xtls-rprx-vision ;;
    node_vl_real.transport) printf tcp ;;
    node_vl_real.enable_port) printf '%s' "${vless_aux_case:-0}" ;;
    node_vl_real.socks_port) printf 10860 ;;
    node_vl_ws.type) printf vless ;;
    node_vl_ws.server) printf ws.example.com ;;
    node_vl_ws.server_port) printf 8443 ;;
    node_vl_ws.uuid) printf 22222222-2222-2222-2222-222222222222 ;;
    node_vl_ws.security) printf tls ;;
    node_vl_ws.sni) printf ws-sni.example.com ;;
    node_vl_ws.fp) printf firefox ;;
    node_vl_ws.transport) printf ws ;;
    node_vl_ws.path) printf /vless-ws ;;
    node_vl_ws.host) printf ws-host.example.com ;;
    node_vl_ws.insecure) printf 0 ;;
    node_vl_ws.enable_port) printf '%s' "${vless_aux_case:-0}" ;;
    node_vl_ws.socks_port) printf 10862 ;;
    node_vl_grpc.type) printf vless ;;
    node_vl_grpc.server) printf grpc.example.com ;;
    node_vl_grpc.server_port) printf 443 ;;
    node_vl_grpc.uuid) printf 33333333-3333-3333-3333-333333333333 ;;
    node_vl_grpc.security) printf tls ;;
    node_vl_grpc.sni) printf grpc.example.com ;;
    node_vl_grpc.transport) printf grpc ;;
    node_vl_grpc.service_name) printf my.grpc.service ;;
    node_vl_grpc.enable_port) printf '%s' "${vless_aux_case:-0}" ;;
    node_vl_grpc.socks_port) printf 10864 ;;
    node_vl_http.type) printf vless ;;
    node_vl_http.server) printf http.example.com ;;
    node_vl_http.server_port) printf 443 ;;
    node_vl_http.uuid) printf 44444444-4444-4444-4444-444444444444 ;;
    node_vl_http.security) printf tls ;;
    node_vl_http.transport) printf http ;;
    node_vl_http.path) printf /h2path ;;
    node_vl_http.host) printf 'h1.example.com,h2.example.com' ;;
    node_vl_http.enable_port) printf '%s' "${vless_aux_case:-0}" ;;
    node_vl_http.socks_port) printf 10866 ;;
    node_vl_hu.type) printf vless ;;
    node_vl_hu.server) printf hu.example.com ;;
    node_vl_hu.server_port) printf 80 ;;
    node_vl_hu.uuid) printf 55555555-5555-5555-5555-555555555555 ;;
    node_vl_hu.security) printf none ;;
    node_vl_hu.transport) printf httpupgrade ;;
    node_vl_hu.path) printf /upgrade ;;
    node_vl_hu.host) printf hu.example.com ;;
    node_vl_hu.enable_port) printf '%s' "${vless_aux_case:-0}" ;;
    node_vl_hu.socks_port) printf 10868 ;;
    # VLESS + XHTTP dedicated node (enabled via xhttp_aux_case=1).
    node_xhttp.type) printf vless ;;
    node_xhttp.server) printf xhttp.example.com ;;
    node_xhttp.server_port) printf 443 ;;
    node_xhttp.uuid) printf 66666666-6666-6666-6666-666666666666 ;;
    node_xhttp.encryption) printf none ;;
    node_xhttp.security) printf reality ;;
    node_xhttp.sni) printf xhttp-sni.example.com ;;
    node_xhttp.fp) printf chrome ;;
    node_xhttp.pbk) printf SYNTHETIC_PBK_XHTTP ;;
    node_xhttp.sid) printf 99aa ;;
    node_xhttp.transport) printf xhttp ;;
    node_xhttp.path) printf /xhttp-path ;;
    node_xhttp.host) printf xhttp-host.example.com ;;
    node_xhttp.xhttp_mode) printf packet-up ;;
    node_xhttp.xhttp_extra) printf '%s' "${xhttp_extra_case:-{\"xmux\":{\"maxConcurrency\":\"16-32\"}}}" ;;
    node_xhttp.enable_port) printf '%s' "${xhttp_aux_case:-0}" ;;
    node_xhttp.socks_port) printf 10890 ;;
    node_xhttp.http_port) printf 10891 ;;
    # VLESS dedup check aux node (same or different pbk than main VLESS node).
    node_vl_dup.type) printf vless ;;
    node_vl_dup.server) printf node.example ;;
    node_vl_dup.server_port) printf 443 ;;
    node_vl_dup.uuid) printf 11111111-1111-1111-1111-111111111111 ;;
    node_vl_dup.security) printf reality ;;
    node_vl_dup.sni) printf main-sni.example.com ;;
    node_vl_dup.fp) printf chrome ;;
    node_vl_dup.pbk) printf '%s' "${vless_dup_pbk_case:-MAIN_PBK}" ;;
    node_vl_dup.sid) printf 1234 ;;
    node_vl_dup.transport) printf tcp ;;
    node_vl_dup.insecure) printf 0 ;;
    node_vl_dup.enable_port) printf '%s' "${vless_dup_case:-0}" ;;
    node_vl_dup.socks_port) printf 10870 ;;
    # Anonymous section ids are not valid shell identifiers and must be skipped.
    "@node_item[0].enable_port") printf 1 ;;
    "@node_item[0].socks_port") printf 10858 ;;
    *) printf '%s' "$3" ;;
  esac
}
uci() {
  if [ "$1" = "-q" ] && [ "$2" = "show" ] && [ "$3" = "stargate" ]; then
    printf 'stargate.node_jp=node_item\nstargate.node_jp.server=jp.example.com\nstargate.node_us=node_item\nstargate.node_main=node_item\nstargate.node-tls=node_item\nstargate.node_off=node_item\nstargate.node_vl_real=node_item\nstargate.node_vl_ws=node_item\nstargate.node_vl_grpc=node_item\nstargate.node_vl_http=node_item\nstargate.node_vl_hu=node_item\nstargate.node_xhttp=node_item\nstargate.node_vl_dup=node_item\nstargate.@node_item[0]=node_item\n'
    return 0
  fi
  return 1
}
for test_mode in blacklist whitelist global_proxy direct; do
  generated="$(generate_config)"
  cp "$generated" "$test_dir/$test_mode.json"
  # The policy inspector must not consult stale base files in fixed modes.
  rules_test 104.244.43.7 > "$test_dir/$test_mode.ip.txt"
  rules_test printer.lan > "$test_dir/$test_mode.local.txt"
done
test_mode=blacklist
# A dedicated port equal to the main SOCKS port must be rejected before sing-box check.
if (conflict_case=10808 generate_config >/dev/null 2>"$test_dir/conflict.err"); then
  echo "expected dedicated port conflict to fail" >&2
  exit 1
fi
grep -q "conflicts with another Stargate port" "$test_dir/conflict.err"
# Two dedicated nodes sharing a port must be rejected as well.
if (conflict_case=10818 generate_config >/dev/null 2>"$test_dir/conflict2.err"); then
  echo "expected duplicate dedicated port to fail" >&2
  exit 1
fi
# A listen address that is not an IP must be rejected.
if (listen_case=lan generate_config >/dev/null 2>"$test_dir/listen.err"); then
  echo "expected invalid listen address to fail" >&2
  exit 1
fi
grep -q "IPv4 or IPv6" "$test_dir/listen.err"
# IPv6 listen addresses are accepted.
listen_case=:: generate_config >/dev/null

# Main node port, listen addresses, log_level, and dns_strategy must be validated.
if (node_port_case=0 generate_config >/dev/null 2>&1); then echo "accepted node_port=0" >&2; exit 1; fi
if (socks_listen_case='1.2.3.4.' generate_config >/dev/null 2>&1); then echo "accepted invalid socks_listen" >&2; exit 1; fi
if (log_level_case='verbose' generate_config >/dev/null 2>&1); then echo "accepted invalid log_level" >&2; exit 1; fi
if (dns_strategy_case='bad' generate_config >/dev/null 2>&1); then echo "accepted invalid dns_strategy" >&2; exit 1; fi

# netbird_proxy=0 must not require a non-empty netbird_interface.
netbird_proxy_case=0 netbird_iface_case='' generate_config >/dev/null

# Hyphenated aux node with different SNI/insecure must get its own outbound and not reuse anytls-out.
tls_aux_json="$(tls_aux_case=1 generate_config)"
python3 - "$tls_aux_json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
inbounds = {i["tag"] for i in cfg["inbounds"]}
outbounds = {o["tag"]: o for o in cfg["outbounds"]}
assert "in-socks-node-tls" in inbounds, inbounds
assert "out-node-node-tls" in outbounds, outbounds
assert outbounds["out-node-node-tls"]["tls"]["server_name"] == "custom-sni.example"
assert outbounds["out-node-node-tls"]["tls"]["insecure"] is False
PY

# Pure IPv4 environment (no dns_ipv6_address): must NOT emit dangling dns6-in reference in route rules.
v4_only_json="$(
  load_config() {
    work_dir="$test_dir"
    config_file="$test_dir/config.json"
    next_file="$config_file.next"
    backup_file="$config_file.bak"
    singbox_bin=/nonexistent
    log_level=warn
    socks_listen=127.0.0.1; socks_port=10808
    http_listen=127.0.0.1; http_port=10809
    transparent_proxy=1; transparent_mode=redirect; transparent_listen=0.0.0.0; transparent_port=12345
    netbird_proxy=0; netbird_interface=''
    node_type=anytls; node_server=node.example; node_port=443; node_password=test-only; node_sni=''; node_insecure=1
    aux_node_ids=''
    dns_mode=tcp_doh; dns_final=direct-dns; dns_strategy=prefer_ipv4
    dns_local_preset=alidns_tcp; dns_local_server=223.5.5.5; dns_local_type=tcp; dns_local_path=/dns-query
    dns_remote_preset=google_doh; dns_remote_server=dns.google; dns_remote_type=https; dns_remote_path=/dns-query; dns_remote_detour=anytls-out
    dns_hijack=1; dns_hijack_port=1053; dns_lan_port=53
    dns_ipv6_address=''
    rules_mode=blacklist; rules_default_outbound=direct; rules_source=loyalsoldier
    rules_direct_rule_set="$test_dir/direct.json"; rules_proxy_rule_set="$test_dir/proxy.json"
    rules_geoip_direct_rule_set=''; rules_geoip_proxy_rule_sets=''; rules_geoip_proxy_extra_cidrs=''
    rules_custom_direct_domains=''; rules_custom_proxy_domains=''; rules_custom_direct_ips=''; rules_custom_proxy_ips=''
    rules_private_direct=1; rules_block_quic=1; rules_block_stun=1
    backup_on_apply=1; allow_proxy_conflict=0; lan_ipv6_policy=keep
  }
  validate_config() { return 0; }
  generate_config
)"
python3 - "$v4_only_json" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1]))
inbound_tags = {i["tag"] for i in cfg["inbounds"]}
assert "dns-in" in inbound_tags
assert "dns6-in" not in inbound_tags
hijack = [r for r in cfg["route"]["rules"] if r.get("action") == "hijack-dns"]
assert hijack == [{"inbound": ["dns-in"], "action": "hijack-dns"}], hijack
for r in cfg["route"]["rules"]:
    for tag in r.get("inbound", []):
        assert tag in inbound_tags, tag
PY

# rules.sh: field-accurate rule_set_domain_match and IPv6 private range coverage.
cat >"$test_dir/field-match.json" <<'EOF'
{
  "version": 3,
  "rules": [
    {
      "domain": ["exact.example.com"],
      "domain_suffix": ["suffix.example.org"],
      "domain_keyword": ["kwtoken"],
      "ip_cidr": ["198.51.100.0/24"]
    }
  ]
}
EOF
[ "$(rule_set_domain_match "$test_dir/field-match.json" "exact.example.com")" = "domain:exact.example.com" ]
if rule_set_domain_match "$test_dir/field-match.json" "sub.exact.example.com" >/dev/null 2>&1; then
  echo "exact domain matched subdomain" >&2; exit 1
fi
[ "$(rule_set_domain_match "$test_dir/field-match.json" "a.suffix.example.org")" = "domain_suffix:suffix.example.org" ]
[ "$(rule_set_domain_match "$test_dir/field-match.json" "my-kwtoken-site.net")" = "domain_keyword:kwtoken" ]
if rule_set_domain_match "$test_dir/field-match.json" "198.51.100.0/24" >/dev/null 2>&1; then
  echo "domain matcher matched ip_cidr field" >&2; exit 1
fi
for priv6 in '::' '::1' 'fc00::1' 'fd12::1' 'fe80::1' 'fe90::1' 'fea0::1' 'febf::1' 'ff02::1'; do
  is_private_address "$priv6" || { echo "IPv6 private address not detected: $priv6" >&2; exit 1; }
done
if is_private_address "2001:4860:4860::8888"; then
  echo "public IPv6 misclassified as private" >&2; exit 1
fi

# Native VLESS outbounds (TCP+Reality+Vision, WS+TLS, gRPC, HTTP, HTTPUpgrade).
vless_native_json="$(vless_aux_case=1 generate_config)"
cp "$vless_native_json" "$test_dir/vless-native.json"
[ ! -f "$test_dir/xray.json.next" ] || { echo "unexpected xray.json.next for native VLESS" >&2; exit 1; }

# VLESS aux-node deduplication: identical VLESS reuses anytls-out, different pbk gets its own outbound.
vless_dup_same="$(
  node_type_case=vless node_uuid_case=11111111-1111-1111-1111-111111111111 \
  node_security_case=reality node_sni_case=main-sni.example.com node_fp_case=chrome \
  node_pbk_case=MAIN_PBK node_sid_case=1234 node_transport_case=tcp node_insecure_case=0 \
  vless_dup_case=1 vless_dup_pbk_case=MAIN_PBK generate_config
)"
cp "$vless_dup_same" "$test_dir/vless-dup-same.json"
vless_dup_diff="$(
  node_type_case=vless node_uuid_case=11111111-1111-1111-1111-111111111111 \
  node_security_case=reality node_sni_case=main-sni.example.com node_fp_case=chrome \
  node_pbk_case=MAIN_PBK node_sid_case=1234 node_transport_case=tcp node_insecure_case=0 \
  vless_dup_case=1 vless_dup_pbk_case=OTHER_PBK generate_config
)"
cp "$vless_dup_diff" "$test_dir/vless-dup-diff.json"

# VLESS + XHTTP must fail validate_config cleanly when XRAY_BIN is missing or xhttp_extra is invalid.
if (XRAY_BIN="$test_dir/missing-xray" xhttp_aux_case=1 generate_config >/dev/null 2>"$test_dir/xray-missing.err"); then
  echo "expected xhttp without executable xray binary to fail" >&2
  exit 1
fi
grep -Fq "/usr/bin/xray" "$test_dir/xray-missing.err" || {
  echo "missing xray hint in error: $(cat "$test_dir/xray-missing.err")" >&2
  exit 1
}

fake_xray="$test_dir/fake-xray"
printf '#!/bin/sh\nexit 0\n' >"$fake_xray"
chmod +x "$fake_xray"
if (XRAY_BIN="$fake_xray" xhttp_aux_case=1 xhttp_extra_case='{"bad":1},"inj":2' generate_config >/dev/null 2>"$test_dir/xhttp-bad.err"); then
  echo "expected invalid xhttp_extra JSON to fail" >&2
  exit 1
fi
grep -Fq "xhttp_extra" "$test_dir/xhttp-bad.err"

# Valid VLESS + XHTTP dedicated port (note: node_xhttp uses 10890/10891 so bridge port skips to 10892!).
xhttp_cfg="$(XRAY_BIN="$fake_xray" xhttp_aux_case=1 generate_config)"
cp "$xhttp_cfg" "$test_dir/vless-xhttp-sb.json"
cp "$test_dir/xray.json.next" "$test_dir/vless-xhttp-xray.json"

python3 "$repo_dir/tests/routing.py" "$test_dir"
