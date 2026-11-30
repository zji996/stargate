#!/bin/sh
set -eu

repo_dir="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
limit='procd_set_param limits nofile="1000000 1000000"'

for file in \
  "$repo_dir/luci-app-stargate/root/etc/init.d/stargate" \
  "$repo_dir/luci-app-stargate/root/etc/init.d/stargate-xray" \
  "$repo_dir/scripts/stargate.sh"
do
  grep -Fq "$limit" "$file" || {
    echo "missing open-file limit: $file" >&2
    exit 1
  }
done
grep -Fq 'START=94' "$repo_dir/luci-app-stargate/root/etc/init.d/stargate-xray" || {
  echo "missing START=94 in stargate-xray init" >&2
  exit 1
}
grep -Fq 'GOGC=30' "$repo_dir/luci-app-stargate/root/etc/init.d/stargate-xray" || {
  echo "missing GOGC=30 in stargate-xray init" >&2
  exit 1
}
sh -n "$repo_dir/luci-app-stargate/root/etc/init.d/stargate-xray"

# Ensure default config and reset_defaults stay in sync (block_stun, netbird, dedup, no dns.final).
grep -Fq "option block_stun '1'" "$repo_dir/luci-app-stargate/root/etc/config/stargate"
grep -Fq "option block_stun '1'" "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/maintenance.sh"
grep -Fq "option netbird_proxy '1'" "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/maintenance.sh"
grep -Fq "config dedup 'dedup'" "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/maintenance.sh"
if grep -Fq "option final 'direct-dns'" "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/maintenance.sh"; then
  echo "reset_defaults still writes deprecated dns.final" >&2
  exit 1
fi

lab="$(mktemp -d)"
trap 'rm -rf "$lab"' EXIT

# Load real backend modules.
for mod in common rules rules_update config service firewall maintenance; do
  # shellcheck source=/dev/null
  . "$repo_dir/luci-app-stargate/root/usr/share/stargate/lib/$mod.sh"
done

app="stargate"
work_dir="$lab/work"
config_file="$work_dir/config.json"
next_file="$config_file.next"
backup_file="$config_file.bak"
tmp_prefix="$lab/tmp/stargate"
rules_update_pid_file="$tmp_prefix-rules-update.pid"
rules_update_status_file="$tmp_prefix-rules-update.status"
rules_update_log_file="$tmp_prefix-rules-update.log"
mkdir -p "$work_dir" "$lab/tmp" "$lab/rules"

for name in direct proxy; do
  printf '{"version":3,"rules":[]}\n' >"$lab/rules/$name.json"
  printf 'compiled\n' >"$lab/rules/$name.srs"
done

# Minimal in-memory UCI store.
uci_store="$lab/uci.state"
: >"$uci_store"
uci_set_val() {
  k="$1"; v="$2"
  grep -v "^$k=" "$uci_store" >"$uci_store.tmp" 2>/dev/null || true
  printf '%s=%s\n' "$k" "$v" >>"$uci_store.tmp"
  mv "$uci_store.tmp" "$uci_store"
}
uci_get() {
  if grep -q "^$1\.$2=" "$uci_store" 2>/dev/null; then
    grep "^$1\.$2=" "$uci_store" | tail -n 1 | cut -d= -f2-
  else
    printf '%s' "$3"
  fi
}
uci_cmd() {
  case "$1" in
    get)
      k="${2#$app.}"
      grep -q "^$k=" "$uci_store" 2>/dev/null || grep -q "^$k\." "$uci_store" 2>/dev/null
      ;;
    set)
      k="${2%%=*}"; k="${k#$app.}"; v="${2#*=}"
      uci_set_val "$k" "$v"
      ;;
    delete)
      k="${2#$app.}"
      grep -v "^$k=" "$uci_store" >"$uci_store.tmp" 2>/dev/null || true
      mv "$uci_store.tmp" "$uci_store"
      ;;
  esac
}
uci_commit() { :; }
uci() {
  # Minimal mock for `uci -q -c <dir> show/get stargate` used by backup_restore tests.
  if [ "${1:-}" = "-q" ] && [ "${2:-}" = "-c" ]; then
    cfg="$3/stargate"
    [ -f "$cfg" ] || return 1
    case "${4:-}" in
      show) grep -q '^config ' "$cfg" ;;
      get)
        key="$5"
        opt="${key##*.}"
        sed -n "s/^[[:space:]]*option[[:space:]]\+$opt[[:space:]]\+'\([^']*\)'.*/\1/p" "$cfg" | head -n 1
        ;;
      *) return 1 ;;
    esac
    return $?
  fi
  return 1
}

firewall_dns_ipv6_address() { printf 'fd00::1'; }

# Seed valid baseline UCI.
uci_set_val global.enabled 0
uci_set_val global.work_dir "$work_dir"
uci_set_val global.config_file "$config_file"
uci_set_val node.server "node.example.com"
uci_set_val node.password "secret-pass"
uci_set_val inbound.transparent_proxy 0
uci_set_val rules.direct_rule_set "$lab/rules/direct.json"
uci_set_val rules.proxy_rule_set "$lab/rules/proxy.json"
uci_set_val rules.geoip_direct_rule_set ""
uci_set_val rules.geoip_proxy_rule_sets ""

# ---------------------------------------------------------------------------
# 1. P0-1: `if apply_config && ...` suppresses set -e; check failure must NOT
#    overwrite the live config.json!
# ---------------------------------------------------------------------------
fake_sb="$lab/fake-sing-box"
cat >"$fake_sb" <<'SB'
#!/bin/sh
if [ "$1" = "version" ]; then
  if [ -f "$FAKE_SB_EMPTY_VERSION" ]; then exit 0; fi
  if [ -f "$FAKE_SB_MULTILINE_VERSION" ]; then
    printf 'sing-box "1.12"\nsecond line\n'
    exit 0
  fi
  printf 'sing-box version 1.12.25\n'
  exit 0
fi
if [ "$1" = "check" ]; then
  [ ! -f "$FAKE_SB_FAIL_CHECK" ] || exit 1
  exit 0
fi
if [ "$1" = "rule-set" ] && [ "$2" = "compile" ]; then
  [ ! -f "$FAKE_SB_FAIL_COMPILE" ] || exit 1
  printf 'SRS\n' >"$5"
  exit 0
fi
exit 0
SB
chmod +x "$fake_sb"
export FAKE_SB_FAIL_CHECK="$lab/fail-check"
export FAKE_SB_FAIL_COMPILE="$lab/fail-compile"
export FAKE_SB_EMPTY_VERSION="$lab/empty-ver"
export FAKE_SB_MULTILINE_VERSION="$lab/multi-ver"
uci_set_val global.singbox_bin "$fake_sb"
singbox_bin="$fake_sb"

printf '{"sentinel":"original"}\n' >"$config_file"
touch "$FAKE_SB_FAIL_CHECK"
if apply_config >/dev/null 2>&1 && true; then
  echo "apply_config succeeded inside 'if ... &&' despite sing-box check failure!" >&2
  exit 1
fi
grep -Fq '"sentinel":"original"' "$config_file" || {
  echo "failed apply_config overwrote live config.json!" >&2
  exit 1
}
[ ! -e "$next_file" ] || { echo "failed apply_config left stale .next file" >&2; exit 1; }
rm -f "$FAKE_SB_FAIL_CHECK"

# ---------------------------------------------------------------------------
# 2. P0-5: status_json produces valid JSON for empty & multiline service/singbox
# ---------------------------------------------------------------------------
fake_init="$lab/fake-init"
export STARGATE_INIT_SCRIPT="$fake_init"
export STARGATE_LIVENESS_DELAY=0
cat >"$fake_init" <<'INIT'
#!/bin/sh
printf '%s skip_fw=%s\n' "$1" "${STARGATE_SKIP_INIT_FIREWALL:-0}" >>"$FAKE_INIT_LOG"
case "$1" in
  status)
    if [ -f "$FAKE_INIT_EMPTY_STATUS" ]; then exit 0; fi
    if [ -f "$FAKE_INIT_MULTILINE_STATUS" ]; then
      printf 'running "ok"\\path\tline1\nline2\n'
      exit 0
    fi
    [ -f "$FAKE_INIT_RUNNING" ] && { echo running; exit 0; } || { echo inactive; exit 3; }
    ;;
  enabled)
    [ -f "$FAKE_INIT_ENABLED" ]
    ;;
  enable)
    touch "$FAKE_INIT_ENABLED"
    ;;
  disable)
    rm -f "$FAKE_INIT_ENABLED"
    ;;
  start|restart)
    if [ -f "$FAKE_INIT_CRASH_AFTER_START" ]; then
      rm -f "$FAKE_INIT_CRASH_AFTER_START" "$FAKE_INIT_RUNNING"
      exit 0
    fi
    if [ -f "$FAKE_INIT_FAIL_START" ]; then
      rm -f "$FAKE_INIT_RUNNING"
      exit 1
    fi
    touch "$FAKE_INIT_RUNNING"
    exit 0
    ;;
  stop)
    rm -f "$FAKE_INIT_RUNNING"
    exit 0
    ;;
esac
INIT
chmod +x "$fake_init"
export FAKE_INIT_LOG="$lab/init.log"
export FAKE_INIT_RUNNING="$lab/init.running"
export FAKE_INIT_ENABLED="$lab/init.enabled"
export FAKE_INIT_EMPTY_STATUS="$lab/init.empty"
export FAKE_INIT_MULTILINE_STATUS="$lab/init.multi"
export FAKE_INIT_CRASH_AFTER_START="$lab/init.crash"
export FAKE_INIT_FAIL_START="$lab/init.fail"
: >"$FAKE_INIT_LOG"

firewall_status_json() { printf '{"backend":"nft","active":false,"message":"ok"}'; }

touch "$FAKE_INIT_EMPTY_STATUS" "$FAKE_SB_EMPTY_VERSION"
json_empty="$(status_json)"
rm -f "$FAKE_INIT_EMPTY_STATUS" "$FAKE_SB_EMPTY_VERSION"
python3 - "$json_empty" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["service"] == ""
assert d["singbox"] == ""
PY

touch "$FAKE_INIT_MULTILINE_STATUS" "$FAKE_SB_MULTILINE_VERSION"
json_multi="$(status_json)"
rm -f "$FAKE_INIT_MULTILINE_STATUS" "$FAKE_SB_MULTILINE_VERSION"
python3 - "$json_multi" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert "line1" in d["service"] and "\nline2" in d["service"], d["service"]
assert '"ok"\\path\t' in d["service"], d["service"]
assert d["singbox"] == 'sing-box "1.12"', d["singbox"]
PY

# ---------------------------------------------------------------------------
# 3. P0-4 / P1-8 / P0-1: rules_update Clash rule classification, error
#    propagation inside `if (rules_update_core)`, and atomic install.
# ---------------------------------------------------------------------------
cat >"$lab/clash-domains.txt" <<'CLASH'
payload:
  - 't.co'
  - 'DOMAIN,exact.example.com'
  - '+.suffix.example.com'
  - 'DOMAIN-SUFFIX,sub.example.org'
  - 'DOMAIN-KEYWORD,mykeyword'
  - 'PROCESS-NAME,ignored.exe'
CLASH
cat >"$lab/clash-ips.txt" <<'CLASH'
payload:
  - 'IP-CIDR,198.51.100.0/24,no-resolve'
  - 'IP-CIDR6,2001:db8::/32,no-resolve'
  - '203.0.113.0/24'
CLASH
write_rule_set_json "$lab/clash-domains.txt" "$lab/clash-ips.txt" "$lab/out-rules.json"
python3 - "$lab/out-rules.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
r = data["rules"][0]
assert set(r["domain"]) == {"t.co", "exact.example.com"}, r["domain"]
assert set(r["domain_suffix"]) == {"suffix.example.com", "sub.example.org"}, r["domain_suffix"]
assert set(r["domain_keyword"]) == {"mykeyword"}, r["domain_keyword"]
assert set(r["ip_cidr"]) == {"198.51.100.0/24", "2001:db8::/32", "203.0.113.0/24"}, r["ip_cidr"]
PY

# Atomic install_staged_rule_sets replaces target via new inode.
printf 'old\n' >"$lab/rules/atomic.srs"
printf 'new\n' >"$lab/staged-atomic.srs"
inode_before="$(stat -c %i "$lab/rules/atomic.srs")"
printf '%s\t%s\n' "$lab/staged-atomic.srs" "$lab/rules/atomic.srs" >"$lab/install.manifest"
install_staged_rule_sets "$lab/install.manifest"
[ "$(stat -c %i "$lab/rules/atomic.srs")" != "$inode_before" ] || {
  echo "install_staged_rule_sets modified file in place instead of atomic rename" >&2
  exit 1
}
[ "$(cat "$lab/rules/atomic.srs")" = "new" ]

# rules_update_core failure inside `if (rules_update_core)` must propagate.
fetch_rule_list() { printf "payload:\n  - '+.example.com'\n" >"$2"; }
touch "$FAKE_SB_FAIL_COMPILE"
if (rules_update_core >/dev/null 2>&1); then
  echo "rules_update_core succeeded despite compile_rule_set failure!" >&2
  exit 1
fi
rm -f "$FAKE_SB_FAIL_COMPILE"

# ---------------------------------------------------------------------------
# 4. P0-3: backup_restore rejects symlink/hardlink tar, unsafe UCI paths,
#    enforces 0600 permissions, and rolls back automatically on apply-runtime fail.
# ---------------------------------------------------------------------------
# 4a. Symlink tar rejected BEFORE extraction.
sym_src="$lab/tar-sym"
mkdir -p "$sym_src/etc"
printf 'name=stargate\nversion=1\n' >"$sym_src/manifest"
ln -s /tmp "$sym_src/etc/stargate"
tar -C "$sym_src" -czf "$lab/sym.tar.gz" manifest etc
if backup_restore "$lab/sym.tar.gz" >/dev/null 2>"$lab/sym.err"; then
  echo "backup_restore accepted symlink archive!" >&2
  exit 1
fi
grep -qi 'member type\|symbolic\|link' "$lab/sym.err"

# 4b. Hardlink tar rejected BEFORE extraction.
hl_src="$lab/tar-hl"
mkdir -p "$hl_src/etc/stargate" "$hl_src/etc/config"
printf 'name=stargate\nversion=1\n' >"$hl_src/manifest"
printf "config global 'global'\n\toption enabled '0'\n" >"$hl_src/etc/config/stargate"
ln "$hl_src/manifest" "$hl_src/etc/stargate/hardlinked.json"
tar -C "$hl_src" -czf "$lab/hl.tar.gz" manifest etc
if backup_restore "$lab/hl.tar.gz" >/dev/null 2>"$lab/hl.err"; then
  echo "backup_restore accepted hardlink archive!" >&2
  exit 1
fi
grep -qi 'member type\|link' "$lab/hl.err"

# 4c. Unsafe singbox_bin in restored UCI rejected.
badbin_src="$lab/tar-badbin"
mkdir -p "$badbin_src/etc/config" "$badbin_src/etc/stargate" "$badbin_src/usr/share/stargate/rules"
printf 'name=stargate\nversion=1\n' >"$badbin_src/manifest"
cat >"$badbin_src/etc/config/stargate" <<'UCI'
config global 'global'
	option enabled '0'
	option singbox_bin '/bin/sh'
	option work_dir '/etc/stargate'
UCI
tar -C "$badbin_src" -czf "$lab/badbin.tar.gz" manifest etc usr
if backup_restore "$lab/badbin.tar.gz" >/dev/null 2>"$lab/badbin.err"; then
  echo "backup_restore accepted disallowed singbox_bin!" >&2
  exit 1
fi
grep -q 'disallowed global.singbox_bin' "$lab/badbin.err"

# 4d. Valid archive enforces 0600 and rolls back on apply-runtime failure.
good_src="$lab/tar-good"
mkdir -p "$good_src/etc/config" "$good_src/etc/stargate" "$good_src/usr/share/stargate/rules"
printf 'name=stargate\nversion=1\n' >"$good_src/manifest"
cat >"$good_src/etc/config/stargate" <<'UCI'
config global 'global'
	option enabled '0'
	option singbox_bin '/usr/bin/sing-box'
	option work_dir '/etc/stargate'
	option config_file '/etc/stargate/config.json'
UCI
printf '{"restored":true}\n' >"$good_src/etc/stargate/config.json"
chmod 0644 "$good_src/etc/config/stargate" "$good_src/etc/stargate/config.json"
tar -C "$good_src" -czf "$lab/good.tar.gz" manifest etc usr

restore_root="$lab/restore-target"
mkdir -p "$restore_root/etc/config" "$restore_root/etc/stargate" "$restore_root/rules"
printf "config global 'global'\n\toption enabled '1'\n" >"$restore_root/etc/config/stargate"
printf '{"before":true}\n' >"$restore_root/etc/stargate/config.json"
fake_apply="$lab/fake-apply"
cat >"$fake_apply" <<'APPLY'
#!/bin/sh
if [ -f "$FAKE_APPLY_FAIL" ]; then
  rm -f "$FAKE_APPLY_FAIL"
  exit 1
fi
exit 0
APPLY
chmod +x "$fake_apply"
export FAKE_APPLY_FAIL="$lab/apply-fail"
export STARGATE_RESTORE_UCI_FILE="$restore_root/etc/config/stargate"
export STARGATE_RESTORE_WORK_DIR="$restore_root/etc/stargate"
export STARGATE_RESTORE_RULES_DIR="$restore_root/rules"
export STARGATE_APPLY_CMD="$fake_apply"

# First test failure -> automatic full rollback.
touch "$FAKE_APPLY_FAIL"
if backup_restore "$lab/good.tar.gz" >/dev/null 2>&1; then
  echo "backup_restore succeeded despite apply-runtime failure" >&2
  exit 1
fi
grep -Fq '{"before":true}' "$restore_root/etc/stargate/config.json" || {
  echo "backup_restore did not roll back config.json after apply-runtime failure" >&2
  exit 1
}
grep -Fq "option enabled '1'" "$restore_root/etc/config/stargate" || {
  echo "backup_restore did not roll back UCI after apply-runtime failure" >&2
  exit 1
}

# Now test success -> 0600 permissions enforced despite 0644 inside tar.
backup_restore "$lab/good.tar.gz" >/dev/null
[ "$(stat -c %a "$restore_root/etc/config/stargate")" = "600" ] || {
  echo "restored UCI permissions are not 0600" >&2
  exit 1
}
[ "$(stat -c %a "$restore_root/etc/stargate/config.json")" = "600" ] || {
  echo "restored config.json permissions are not 0600" >&2
  exit 1
}

# ---------------------------------------------------------------------------
# 5. P0-6 / P0-8: Single firewall apply, liveness crash rollback, and
#    preserving healthy runtime & global.enabled on failure.
# ---------------------------------------------------------------------------
fw_apply_count_file="$lab/fw-apply.count"
fw_clean_count_file="$lab/fw-clean.count"
: >"$fw_apply_count_file"
: >"$fw_clean_count_file"
fw_fail_flag="$lab/fw-fail"
firewall_require_no_proxy_conflict() { return 0; }
firewall_apply_rules() {
  echo apply >>"$fw_apply_count_file"
  [ ! -f "$fw_fail_flag" ] || return 1
}
firewall_clean() { echo clean >>"$fw_clean_count_file"; }

# 5a. Healthy start_transparent_proxy: init called with STARGATE_SKIP_INIT_FIREWALL=1,
#     firewall_apply_rules runs exactly ONCE.
: >"$FAKE_INIT_LOG"
: >"$fw_apply_count_file"
rm -f "$FAKE_INIT_RUNNING" "$FAKE_INIT_ENABLED"
start_transparent_proxy redirect 12345 >/dev/null
[ "$(wc -l <"$fw_apply_count_file")" -eq 1 ] || {
  echo "expected firewall_apply_rules to be called once, got $(wc -l <"$fw_apply_count_file")" >&2
  exit 1
}
grep -Fq 'start skip_fw=1' "$FAKE_INIT_LOG" || {
  echo "init was not called with STARGATE_SKIP_INIT_FIREWALL=1" >&2
  exit 1
}
[ "$(uci_get global enabled 0)" = "1" ]
[ "$(uci_get inbound transparent_proxy 0)" = "1" ]
[ -f "$FAKE_INIT_ENABLED" ]

# 5b. Crash immediately after async start -> liveness probe triggers rollback to .bak!
cp -a "$config_file" "$backup_file"
printf '{"broken":true}\n' >"$config_file"
touch "$FAKE_INIT_CRASH_AFTER_START"
if restart_service_with_rollback >/dev/null 2>&1; then
  echo "restart_service_with_rollback did not report failure when service crashed immediately" >&2
  exit 1
fi
cmp -s "$backup_file" "$config_file" || {
  echo "restart_service_with_rollback did not restore backup config after immediate crash" >&2
  exit 1
}

# 5c. Failing change while previously healthy transparent proxy was running must
#     restore global.enabled=1, transparent_proxy=1, init enabled, and NOT wipe service!
touch "$FAKE_INIT_RUNNING" "$FAKE_INIT_ENABLED" "$fw_fail_flag"
if start_transparent_proxy redirect 12346 >/dev/null 2>&1; then
  echo "start_transparent_proxy succeeded despite firewall failure" >&2
  exit 1
fi
rm -f "$fw_fail_flag"
[ "$(uci_get global enabled 0)" = "1" ] || { echo "global.enabled was lost after failed change" >&2; exit 1; }
[ "$(uci_get inbound transparent_proxy 0)" = "1" ] || { echo "transparent_proxy was lost after failed change" >&2; exit 1; }
[ "$(uci_get inbound transparent_port '')" = "12345" ] || { echo "transparent_port was not restored" >&2; exit 1; }
[ -f "$FAKE_INIT_ENABLED" ] || { echo "init enable state was wiped on failed change" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 6. P1-11: scripts/stargate.sh hardening (URI, safe env load, LuCI init guard)
# ---------------------------------------------------------------------------
sed -n '/^validate_port()/,/^action=/p' "$repo_dir/scripts/stargate.sh" | sed '$d' >"$lab/standalone-funcs.sh"
sh -eu -c '
  . "$1"
  [ "$(uri_decode "a+b%40c")" = "a+b@c" ] || exit 1
  parse_anytls_uri "anytls://p@ss+1@[2001:db8::2]:8443/?peer=sni.test&allowInsecure=0#frag+1"
  [ "$password" = "p@ss+1" ] || exit 1
  [ "$host" = "2001:db8::2" ] || exit 1
  [ "$port" = "8443" ] || exit 1
  [ "$sni" = "sni.test" ] || exit 1
  [ "$insecure" = "false" ] || exit 1

  # Safe env file loading must NOT execute command substitution.
  pwn="$2/pwned"
  printf "SOCKS=\$(touch %s)\nHTTP=127.0.0.1:10809\n" "$pwn" >"$2/env"
  socks="127.0.0.1:10808"; http="127.0.0.1:10809"
  load_env_file "$2/env"
  [ ! -e "$pwn" ] || { echo "env loader executed shell injection!" >&2; exit 1; }

  # install_init must refuse to overwrite LuCI-managed init without --force.
  init_file="$2/stargate.init"
  cp "$3" "$init_file"
  if install_init 0 >/dev/null 2>&1; then
    echo "install_init overwrote LuCI init without --force!" >&2
    exit 1
  fi
  install_init 1
  grep -Fq "nofile=\"1000000 1000000\"" "$init_file"
' sh "$lab/standalone-funcs.sh" "$lab" "$repo_dir/luci-app-stargate/root/etc/init.d/stargate"

# ---------------------------------------------------------------------------
# 7. rules_status single-pass counting + cache hit & invalidation
# ---------------------------------------------------------------------------
cat >"$lab/rules/direct.json" <<'JSON'
{
  "version": 3,
  "rules": [
    {
      "domain": [
        "a.example.com",
        "b.example.com"
      ],
      "domain_suffix": [
        "cn.example.org"
      ],
      "domain_keyword": [
        "directkw"
      ],
      "ip_cidr": [
        "198.51.100.0/24",
        "203.0.113.0/24"
      ]
    }
  ]
}
JSON
printf '{"version":3,"rules":[{"domain":["p1.example.com","p2.example.com"],"domain_suffix":["p3.example.org"],"ip_cidr":["192.0.2.0/24"]}]}\n' >"$lab/rules/proxy.json"
rm -f "$tmp_prefix-rules-count.cache"

rs_out1="$(rules_status)"
printf '%s\n' "$rs_out1" | grep -Fq 'Direct domains: 4 domains' || { echo "wrong direct domains: $rs_out1" >&2; exit 1; }
printf '%s\n' "$rs_out1" | grep -Fq 'Direct IPs: 2 CIDRs' || { echo "wrong direct IPs: $rs_out1" >&2; exit 1; }
printf '%s\n' "$rs_out1" | grep -Fq 'Proxy domains: 3 domains' || { echo "wrong proxy domains: $rs_out1" >&2; exit 1; }
printf '%s\n' "$rs_out1" | grep -Fq 'Proxy IPs: 1 CIDRs' || { echo "wrong proxy IPs: $rs_out1" >&2; exit 1; }
[ -s "$tmp_prefix-rules-count.cache" ] || { echo "rules count cache was not created" >&2; exit 1; }

# Cache hit test: tamper cached count with same signature, verify rules_status reads cache.
awk -F '\t' -v OFS='\t' -v p="$lab/rules/direct.json|" 'substr($1,1,length(p))==p { $2=99 } { print }' "$tmp_prefix-rules-count.cache" >"$tmp_prefix-rules-count.cache.t"
mv "$tmp_prefix-rules-count.cache.t" "$tmp_prefix-rules-count.cache"
rs_cached="$(rules_status)"
printf '%s\n' "$rs_cached" | grep -Fq 'Direct domains: 101 domains' || { echo "rules_status did not hit cache: $rs_cached" >&2; exit 1; }

# Modifying rule file invalidates cache and recounts accurately.
printf '{"version":3,"rules":[{"domain":["only.example.com"],"ip_cidr":["198.51.100.1/32","198.51.100.2/32","198.51.100.3/32"]}]}\n' >"$lab/rules/direct.json"
rs_invalidated="$(rules_status)"
printf '%s\n' "$rs_invalidated" | grep -Fq 'Direct domains: 1 domains' || { echo "rules_status failed to invalidate cache: $rs_invalidated" >&2; exit 1; }
printf '%s\n' "$rs_invalidated" | grep -Fq 'Direct IPs: 3 CIDRs' || { echo "rules_status failed to recount IPs: $rs_invalidated" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 8. status_json sing-box version cache + xray status fields + aux_nodes type/transport
# ---------------------------------------------------------------------------
ver_calls="$lab/sb-ver.calls"
: >"$ver_calls"
fake_sb_cnt="$lab/fake-sing-box-counted"
cat >"$fake_sb_cnt" <<SB2
#!/bin/sh
if [ "\$1" = "version" ]; then
  echo call >>"$ver_calls"
  printf 'sing-box version 1.12.99\n'
  exit 0
fi
exit 0
SB2
chmod +x "$fake_sb_cnt"
uci_set_val global.singbox_bin "$fake_sb_cnt"
singbox_bin="$fake_sb_cnt"
rm -f "$tmp_prefix-sb-ver.cache"

j1="$(status_json)"
j2="$(status_json)"
[ "$(wc -l <"$ver_calls")" -eq 1 ] || { echo "sing-box version was not cached (calls=$(wc -l <"$ver_calls"))" >&2; exit 1; }
# Updating the binary (different size/inode) invalidates cache.
cat >"$fake_sb_cnt.new" <<SB3
#!/bin/sh
if [ "\$1" = "version" ]; then
  echo call >>"$ver_calls"
  printf 'sing-box version 1.13.0\n'
  exit 0
fi
exit 0
SB3
chmod +x "$fake_sb_cnt.new"
mv "$fake_sb_cnt.new" "$fake_sb_cnt"
j3="$(status_json)"
[ "$(wc -l <"$ver_calls")" -eq 2 ] || { echo "sing-box version cache did not invalidate on binary update" >&2; exit 1; }
python3 - "$j1" "$j2" "$j3" <<'PY'
import json, sys
d1, d2, d3 = [json.loads(x) for x in sys.argv[1:4]]
assert d1["singbox"] == "sing-box version 1.12.99"
assert d2["singbox"] == "sing-box version 1.12.99"
assert d3["singbox"] == "sing-box version 1.13.0"
PY

# ---------------------------------------------------------------------------
# 9. Xray sidecar lifecycle + ordering + failure safety + status_json fields
# ---------------------------------------------------------------------------
order_log="$lab/service-order.log"
: >"$order_log"
fake_xray="$lab/fake-xray"
cat >"$fake_xray" <<'XR'
#!/bin/sh
if [ "$1" = "run" ] && [ "$2" = "-test" ]; then
  [ ! -f "$FAKE_XRAY_FAIL_TEST" ] || exit 1
  exit 0
fi
exit 0
XR
chmod +x "$fake_xray"
export FAKE_XRAY_FAIL_TEST="$lab/xray-fail-test"
export XRAY_BIN="$fake_xray"

fake_xray_init="$lab/fake-xray-init"
cat >"$fake_xray_init" <<'XINIT'
#!/bin/sh
printf 'xray:%s\n' "$1" >>"$ORDER_LOG"
case "$1" in
  status) [ -f "$FAKE_XRAY_RUNNING" ] && { echo running; exit 0; } || { echo inactive; exit 3; } ;;
  enabled) [ -f "$FAKE_XRAY_ENABLED" ] ;;
  enable) touch "$FAKE_XRAY_ENABLED" ;;
  disable) rm -f "$FAKE_XRAY_ENABLED" ;;
  start|restart) touch "$FAKE_XRAY_RUNNING"; exit 0 ;;
  stop) rm -f "$FAKE_XRAY_RUNNING"; exit 0 ;;
esac
XINIT
chmod +x "$fake_xray_init"
export STARGATE_XRAY_INIT_SCRIPT="$fake_xray_init"
export ORDER_LOG="$order_log"
export FAKE_XRAY_RUNNING="$lab/xray.running"
export FAKE_XRAY_ENABLED="$lab/xray.enabled"

# Wrap fake_init to also record into order_log.
cat >"$fake_init" <<'INIT2'
#!/bin/sh
printf 'stargate:%s\n' "$1" >>"$ORDER_LOG"
printf '%s skip_fw=%s\n' "$1" "${STARGATE_SKIP_INIT_FIREWALL:-0}" >>"$FAKE_INIT_LOG"
case "$1" in
  status) [ -f "$FAKE_INIT_RUNNING" ] && { echo running; exit 0; } || { echo inactive; exit 3; } ;;
  enabled) [ -f "$FAKE_INIT_ENABLED" ] ;;
  enable) touch "$FAKE_INIT_ENABLED" ;;
  disable) rm -f "$FAKE_INIT_ENABLED" ;;
  start|restart) touch "$FAKE_INIT_RUNNING"; exit 0 ;;
  stop) rm -f "$FAKE_INIT_RUNNING"; exit 0 ;;
esac
INIT2
chmod +x "$fake_init"

# Switch active node to VLESS+XHTTP and add a dedicated-port VLESS aux node.
uci_set_val node.type vless
uci_set_val node.server "xhttp-main.example.com"
uci_set_val node.server_port 443
uci_set_val node.password ""
uci_set_val node.uuid "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
uci_set_val node.security reality
uci_set_val node.sni "cdn.example.com"
uci_set_val node.pbk "SYNTHETIC_MAIN_PBK"
uci_set_val node.sid "1234"
uci_set_val node.transport xhttp
uci_set_val node.path "/main-xhttp"
uci_set_val node.xhttp_mode auto
uci_set_val node.xhttp_extra '{"xmux":{"cMaxReuseTimes":0}}'

uci_set_val node_aux1.type vless
uci_set_val node_aux1.label "Aux-WS"
uci_set_val node_aux1.server "secret-aux.example.com"
uci_set_val node_aux1.server_port 443
uci_set_val node_aux1.uuid "bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee"
uci_set_val node_aux1.security tls
uci_set_val node_aux1.transport ws
uci_set_val node_aux1.enable_port 1
uci_set_val node_aux1.socks_port 10838
uci_set_val node_aux1.listen 0.0.0.0
list_node_item_ids() { printf 'node_aux1\n'; }

# Failed xray run -test must NOT touch live config.json or xray.json.
printf '{"sentinel":"sb-keep"}\n' >"$config_file"
printf '{"sentinel":"xr-keep"}\n' >"$work_dir/xray.json"
touch "$FAKE_XRAY_FAIL_TEST"
if apply_config >/dev/null 2>&1; then
  echo "apply_config succeeded despite xray run -test failure" >&2
  exit 1
fi
grep -Fq '"sentinel":"sb-keep"' "$config_file" || exit 1
grep -Fq '"sentinel":"xr-keep"' "$work_dir/xray.json" || exit 1
[ ! -e "$work_dir/xray.json.next" ] || exit 1
rm -f "$FAKE_XRAY_FAIL_TEST"

# start_local_proxy must start stargate-xray BEFORE stargate.
: >"$order_log"
rm -f "$FAKE_INIT_RUNNING" "$FAKE_XRAY_RUNNING" "$FAKE_XRAY_ENABLED"
start_local_proxy >/dev/null
[ -f "$work_dir/xray.json" ] || { echo "xray.json was not applied" >&2; exit 1; }
[ -f "$FAKE_XRAY_RUNNING" ] && [ -f "$FAKE_XRAY_ENABLED" ] || { echo "stargate-xray was not enabled/started" >&2; exit 1; }
python3 - "$order_log" <<'PY'
import sys
lines = [l.strip() for l in open(sys.argv[1]) if l.strip()]
xr_idx = lines.index("xray:restart")
sb_idx = next(i for i, l in enumerate(lines) if l in ("stargate:start", "stargate:restart"))
assert xr_idx < sb_idx, lines
PY

# status_json reports xray_bin=true, xray_required=true, xray_service=running, node_ready=true, aux_nodes with type/transport and NO server IP.
st_xray="$(status_json)"
python3 - "$st_xray" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["node_ready"] is True
assert d["xray_bin"] is True
assert d["xray_required"] is True
assert d["xray_service"] == "running"
assert len(d["aux_nodes"]) == 1
aux = d["aux_nodes"][0]
assert aux["id"] == "node_aux1"
assert aux["type"] == "vless"
assert aux["transport"] == "ws"
assert "server" not in aux and "secret-aux.example.com" not in json.dumps(aux)
PY

# stop_service stops & disables stargate-xray and cleans xray.json.
stop_service >/dev/null
[ ! -f "$FAKE_XRAY_RUNNING" ] && [ ! -f "$FAKE_XRAY_ENABLED" ] || { echo "stop_service did not stop/disable stargate-xray" >&2; exit 1; }
[ ! -e "$work_dir/xray.json" ] || { echo "stop_service left stale xray.json" >&2; exit 1; }
st_stopped="$(status_json)"
python3 - "$st_stopped" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["xray_service"] == "stopped"
PY

# Missing XRAY_BIN reports xray_bin=false and xray_service=not_installed.
st_missing="$(XRAY_BIN="$lab/no-such-xray" status_json)"
python3 - "$st_missing" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["xray_bin"] is False
assert d["xray_service"] == "not_installed"
PY

# ---------------------------------------------------------------------------
# 10. probe_port command (http / socks / fail / invalid args)
# ---------------------------------------------------------------------------
fake_bin_dir="$lab/fake-bin"
mkdir -p "$fake_bin_dir"
curl_args_log="$lab/curl.args"
cat >"$fake_bin_dir/curl" <<CURL
#!/bin/sh
printf '%s\n' "\$*" >"$curl_args_log"
if [ -f "$lab/curl-502" ]; then
  printf '502 0.020'
  exit 0
fi
printf '204 0.045'
exit 0
CURL
chmod +x "$fake_bin_dir/curl"

out_http="$(PATH="$fake_bin_dir:$PATH" sh "$repo_dir/luci-app-stargate/root/usr/share/stargate/stargate.sh" probe-port http 10809)"
[ "$out_http" = "OK 204 45ms" ] || { echo "unexpected probe_port http output: $out_http" >&2; exit 1; }
grep -Fq -- '--proxy http://127.0.0.1:10809' "$curl_args_log"
grep -Fq -- 'https://www.gstatic.com/generate_204' "$curl_args_log"

out_socks="$(PATH="$fake_bin_dir:$PATH" probe_port socks 10808 https://example.com/check)"
[ "$out_socks" = "OK 204 45ms" ] || { echo "unexpected probe_port socks output: $out_socks" >&2; exit 1; }
grep -Fq -- '--proxy socks5h://127.0.0.1:10808' "$curl_args_log"
grep -Fq -- 'https://example.com/check' "$curl_args_log"

touch "$lab/curl-502"
if out_fail="$(PATH="$fake_bin_dir:$PATH" probe_port http 10809)"; then
  echo "expected HTTP 502 probe_port to fail" >&2
  exit 1
fi
[ "$out_fail" = "FAIL HTTP 502" ] || { echo "unexpected 502 output: $out_fail" >&2; exit 1; }
rm -f "$lab/curl-502"

if probe_port ftp 10809 >/dev/null 2>&1; then
  echo "expected invalid proto to fail" >&2
  exit 1
fi
if probe_port http 99999 >/dev/null 2>&1; then
  echo "expected invalid port to fail" >&2
  exit 1
fi

echo "service and core backend tests passed"
