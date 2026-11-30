#!/bin/sh
set -eu
repo_dir="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
. "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/common.sh"
. "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/firewall.sh"
. "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/rules.sh"
test_dir="$(mktemp -d)"
trap 'rm -f "$test_dir/batch" "$test_dir/calls"; rmdir "$test_dir"' EXIT
firewall_lan_ifaces() { printf 'br-lan\n'; }
rules_custom_direct_ips=203.0.113.0/24
rules_direct_rule_set="$test_dir/direct.json"
printf '{ "ip_cidr": ["198.51.100.0/24"] }\n' > "$rules_direct_rule_set"
if firewall_direct_bypass_cidrs all | grep -Eq '203\.0\.113|198\.51\.100'; then
  echo 'public IP bypass would override domain policy' >&2; exit 1
fi
rm "$rules_direct_rule_set"
netbird_proxy=1
netbird_interface=wt0
[ "$(firewall_managed_ifaces)" = "$(printf 'br-lan\nwt0')" ]
netbird_proxy=0
[ "$(firewall_managed_ifaces)" = br-lan ]
netbird_proxy=1
netbird_interface=br-lan
[ "$(firewall_managed_ifaces)" = br-lan ]
netbird_interface=wt0
transparent_proxy=1
transparent_mode=redirect
transparent_port=12345
dns_hijack=1
dns_hijack_port=1053
dns_ipv6_address=fd00::1
rules_block_quic=1
rules_block_stun=1
lan_ipv6_policy=keep
tmp_prefix="$test_dir/stargate"
reject_batch=0
nft() {
  printf '%s\n' "$*" >> "$test_dir/calls"
  case "$1" in
    list)
      cat <<'NFT'
table inet stargate {
  chain prerouting {
    iifname { "br-lan", "wt0" } meta nfproto ipv4 udp dport 53 counter packets 12 bytes 840 redirect to :1053 comment "Stargate DNS redirect"
    iifname { "br-lan", "wt0" } ip daddr @direct4 counter packets 5 bytes 300 return comment "Stargate direct bypass"
    iifname { "br-lan", "wt0" } meta nfproto ipv4 meta l4proto tcp counter packets 20 bytes 1200 redirect to :12345 comment "Stargate transparent redirect"
  }
  chain guard {
    iifname { "br-lan", "wt0" } meta nfproto ipv4 fib daddr type local tcp dport 12345 counter packets 2 bytes 120 reject comment "Stargate transparent input guard"
    iifname { "br-lan", "wt0" } meta nfproto ipv6 counter packets 3 bytes 180 reject comment "Stargate IPv6 guard"
    iifname { "br-lan", "wt0" } udp dport 443 counter packets 4 bytes 240 reject comment "Stargate QUIC block"
    iifname { "br-lan", "wt0" } udp dport { 3478-3481, 5349-5350, 19302-19309 } counter packets 7 bytes 420 reject comment "Stargate STUN block"
  }
}
NFT
      return 0
      ;;
    -c) cp "$3" "$test_dir/batch"; return "$reject_batch" ;;
    -f) return 0 ;;
    *) echo "unexpected nft mutation: $*" >&2; return 1 ;;
  esac
}
firewall_apply_nft
grep -q '^delete table inet stargate$' "$test_dir/batch"
grep -q '"br-lan", "wt0".*meta nfproto ipv4.*redirect' "$test_dir/batch"
grep -q 'meta nfproto ipv6 udp dport 53.*dnat ip6 to \[fd00::1\]:1053' "$test_dir/batch"
grep -q 'meta nfproto ipv6 tcp dport 53.*dnat ip6 to \[fd00::1\]:1053' "$test_dir/batch"
grep -q 'fib daddr type != local.*overlay private bypass' "$test_dir/batch"
grep -q 'type filter hook prerouting priority filter - 10' "$test_dir/batch"
grep -q 'tcp dport 12345 ct status dnat.*return.*Stargate transparent redirected input' "$test_dir/batch"
# Guard rule must restrict to local destinations so traffic to other hosts on port 12345 is not killed.
grep -q 'fib daddr type local tcp dport 12345 counter reject comment "Stargate transparent input guard"' "$test_dir/batch"
grep -q 'fib daddr type local.*Stargate local input' "$test_dir/batch"
if grep -q 'hook forward' "$test_dir/batch"; then
  echo 'NetBird can override a forward guard' >&2; exit 1
fi
grep -q 'Stargate overlay private bypass' "$test_dir/batch"
grep -q '"br-lan", "wt0".*meta nfproto ipv6.*reject' "$test_dir/batch"
grep -q 'udp dport 443 counter reject comment "Stargate QUIC block"' "$test_dir/batch"
grep -q 'udp dport { 3478-3481, 5349-5350, 19302-19309 } counter reject comment "Stargate STUN block"' "$test_dir/batch"

# firewall_status_json caches a single `nft list` call and emits valid JSON with all counters.
: > "$test_dir/calls"
firewall_conflicting_proxy() { return 1; }
fw_json="$(firewall_status_json)"
list_calls="$(grep -c '^list table inet stargate$' "$test_dir/calls")"
[ "$list_calls" -eq 1 ] || { echo "expected 1 nft list call in firewall_status_json, got $list_calls" >&2; exit 1; }
python3 - "$fw_json" <<'PY'
import json, sys
data = json.loads(sys.argv[1])
assert data["backend"] == "nft"
assert data["active"] is True
assert data["ipv6_guard"] is True
assert data["dns_packets"] == 12
assert data["transparent_packets"] == 20
assert data["direct_bypass_packets"] == 5
assert data["quic_packets"] == 4
assert data["stun_packets"] == 7
assert data["ipv6_guard_packets"] == 3
assert data["input_guard_packets"] == 2
PY

reject_batch=1
: > "$test_dir/calls"
if firewall_apply_nft; then echo 'invalid nft batch accepted' >&2; exit 1; fi
if grep -q '^-f\|^delete' "$test_dir/calls"; then echo 'modified nft on failed validation' >&2; exit 1; fi
reject_batch=0
# Test each switch independently so one feature cannot accidentally control both.
for rules_block_stun in 0 1; do
  for rules_block_quic in 0 1; do
    firewall_apply_nft
    if [ "$rules_block_stun" = 1 ]; then
      grep -q 'Stargate STUN block' "$test_dir/batch"
    elif grep -q 'Stargate STUN block' "$test_dir/batch"; then
      echo 'disabled STUN generated nft rule' >&2; exit 1
    fi
    if [ "$rules_block_quic" = 1 ]; then
      grep -q 'Stargate QUIC block' "$test_dir/batch"
    elif grep -q 'Stargate QUIC block' "$test_dir/batch"; then
      echo 'disabled QUIC generated nft rule' >&2; exit 1
    fi
    awk '/chain guard/ { guard=1 } guard && /Stargate overlay private bypass/ { bypass=1 } /Stargate STUN block/ && !bypass { exit 1 }' "$test_dir/batch"
  done
done
netbird_proxy=0
dns_hijack=0
rules_block_quic=0
rules_block_stun=0
firewall_apply_nft
if grep -q 'wt0\|dport 53\|QUIC block\|STUN block' "$test_dir/batch"; then echo 'disabled feature generated rules' >&2; exit 1; fi
allow_proxy_conflict=0
STARGATE_ALLOW_PROXY_CONFLICT=0
firewall_conflicting_proxy() { printf 'passwall2 enabled'; return 0; }
if firewall_require_no_proxy_conflict >/dev/null 2>&1; then
  echo 'conflicting proxy was not rejected' >&2; exit 1
fi
allow_proxy_conflict=1
firewall_require_no_proxy_conflict
allow_proxy_conflict=0
STARGATE_ALLOW_PROXY_CONFLICT=1
firewall_require_no_proxy_conflict
echo "firewall nft tests passed"
