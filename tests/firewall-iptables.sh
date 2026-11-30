#!/bin/sh
# Exercise the fallback without touching the host firewall.
set -eu
repo_dir="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
. "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/firewall.sh"
test_dir="$(mktemp -d)"
trap 'rm -f "$test_dir/calls"; rmdir "$test_dir"' EXIT
calls="$test_dir/calls"
fail_rule=""
iptables() {
  printf '%s\n' "$*" >> "$calls"
  [ -z "$fail_rule" ] || [ "$*" != "$fail_rule" ] || return 1
  if [ "$*" = '-S FORWARD' ]; then
    printf '%s\n' \
      '-A FORWARD -i br-lan -p udp -m multiport --dports 3478:3481,5349:5350,19302:19309 -j STARGATE_STUN' \
      '-A FORWARD -i wt0 -p udp -m multiport --dports 3478:3481,5349:5350,19302:19309 -j STARGATE_STUN' \
      '-A FORWARD -i wan -j ACCEPT'
  fi
}
ipset() { return 1; }
firewall_lan_ifaces() { printf 'br-lan\n'; }
firewall_clean_ip6tables_dns() { :; }
firewall_apply_ip6tables_dns() { :; }
firewall_setup_direct_ipset() { return 1; }
firewall_direct_bypass_cidrs() { printf '192.168.0.0/16\n'; }
firewall_apply_ip6tables_guard() { printf 'ipv6-guard\n' >> "$calls"; }
transparent_mode=redirect
transparent_port=12345
netbird_proxy=1
netbird_interface=wt0
dns_hijack=1
dns_hijack_port=1053
rules_block_quic=1
rules_block_stun=1

: > "$calls"
firewall_apply_iptables
for iface in br-lan wt0; do
  grep -Fxq -- "-D FORWARD -i $iface -p udp -m multiport --dports $stun_ports_iptables -j STARGATE_STUN" "$calls"
  grep -Fxq -- "-I FORWARD 1 -i $iface -p udp -m multiport --dports $stun_ports_iptables -j STARGATE_STUN" "$calls"
  grep -Fxq -- "-I INPUT 1 -i $iface -p tcp --dport 12345 -j STARGATE_INPUT" "$calls"
done
# STARGATE_INPUT must use conntrack ! --ctstatus DNAT to protect all local router IPs (LAN/wt0/WAN).
grep -Fxq -- '-A STARGATE_INPUT -p tcp --dport 12345 -m conntrack ! --ctstatus DNAT -j REJECT' "$calls"
for cidr in 10.0.0.0/8 100.64.0.0/10 172.16.0.0/12 192.168.0.0/16; do
  grep -Fxq -- "-A STARGATE_STUN -i wt0 -d $cidr -j RETURN" "$calls"
done
grep -Fxq -- '-A STARGATE_STUN -o wt0 -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN' "$calls"
grep -Fxq -- "-A STARGATE_STUN -p udp -m multiport --dports $stun_ports_iptables -j REJECT" "$calls"
# All bypasses must precede the terminal reject; cleanup precedes recreation.
awk '/^-A STARGATE_STUN .*REJECT$/ { reject=1 } /^-A STARGATE_STUN .*RETURN$/ && reject { exit 1 }' "$calls"
awk '/^-X STARGATE_STUN$/ { cleaned=1 } /^-N STARGATE_STUN$/ && !cleaned { exit 1 }' "$calls"
if grep -Fq -- '-D FORWARD -i wan -j ACCEPT' "$calls"; then
  echo 'cleanup touched a non-Stargate rule' >&2; exit 1
fi

# STUN and QUIC switches are independent, including NetBird disabled.
for rules_block_stun in 0 1; do
  for rules_block_quic in 0 1; do
    netbird_proxy=0
    : > "$calls"
    firewall_apply_iptables
    grep -Fxq -- '-F STARGATE_STUN' "$calls"
    grep -Fxq -- '-X STARGATE_STUN' "$calls"
    if [ "$rules_block_stun" = 1 ]; then
      grep -Fxq -- '-N STARGATE_STUN' "$calls"
      grep -Fxq -- "-I FORWARD 1 -i br-lan -p udp -m multiport --dports $stun_ports_iptables -j STARGATE_STUN" "$calls"
    elif grep -Eq -- '^-(N STARGATE_STUN|A STARGATE_STUN|I .*STARGATE_STUN)' "$calls"; then
      echo 'disabled STUN generated active rules' >&2; exit 1
    fi
    if [ "$rules_block_quic" = 1 ]; then
      grep -Fxq -- '-N STARGATE_QUIC' "$calls"
    elif grep -Eq -- '^-(N STARGATE_QUIC|A STARGATE_QUIC|I .*STARGATE_QUIC)' "$calls"; then
      echo 'disabled QUIC generated active rules' >&2; exit 1
    fi
    if grep -Eq -- '^-A STARGATE_STUN .*RETURN$|^-I .*wt0' "$calls"; then
      echo 'disabled NetBird generated managed rules' >&2; exit 1
    fi
  done
done

# Any iptables failure (STUN, QUIC, TCP, DNS) must propagate even inside `if` and trigger cleanup.
netbird_proxy=1
rules_block_stun=1
rules_block_quic=1
for fail_rule in \
  '-t nat -N STARGATE_TCP' \
  '-A STARGATE_QUIC -p udp --dport 443 -j REJECT' \
  '-t nat -A STARGATE_TCP -p tcp -j REDIRECT --to-ports 12345' \
  '-N STARGATE_STUN' \
  '-A STARGATE_STUN -i wt0 -d 10.0.0.0/8 -j RETURN' \
  '-A STARGATE_STUN -o wt0 -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN' \
  "-A STARGATE_STUN -p udp -m multiport --dports $stun_ports_iptables -j REJECT" \
  "-I FORWARD 1 -i wt0 -p udp -m multiport --dports $stun_ports_iptables -j STARGATE_STUN"; do
  : > "$calls"
  if firewall_apply_iptables; then
    echo "iptables failure ignored: $fail_rule" >&2; exit 1
  fi
  if grep -Fxq 'ipv6-guard' "$calls"; then
    echo 'continued after failed iptables application' >&2; exit 1
  fi
  # Cleanup must run AFTER the failing rule so partial chains are removed.
  awk -v fail="$fail_rule" '
    $0 == fail { failed = 1; next }
    failed && $0 == "-t nat -X STARGATE_TCP" { cleaned = 1 }
    END { exit cleaned ? 0 : 1 }
  ' "$calls" || { echo "failed iptables apply did not clean up partial chains: $fail_rule" >&2; exit 1; }
done
printf 'iptables STUN regressions passed\n'
