#!/bin/sh
# Keeps the Stargate dedup CA from the router in a device's system trust store.
# Installed on a dedup device (Sub2API host 8.12) as
# /usr/local/sbin/stargate-dedup-ca-sync and run hourly by a systemd timer.
#
# The router key only allows "cat /etc/stargate/dedup/ca.pem". Leaf
# certificates renew on the router by themselves; this follows CA changes.
# The CA's permitted names must be an exact set match (order-independent) for
# those in $dir/domains (whitespace-separated domain names).
#
# Widening the names rotates the CA. To restart the clients only once, the
# rotation pre-installs the new CA as $dest and keeps the old one as $prev
# until the router serves the new one; this script then drops $prev.
set -eu
set -f

dir=${STARGATE_DEDUP_CA_DIR:-/etc/stargate-dedup-ca}
certs=${STARGATE_DEDUP_CERT_DIR:-/usr/local/share/ca-certificates}
dest=$certs/stargate-dedup.crt
prev=$certs/stargate-dedup-prev.crt
lock=${STARGATE_DEDUP_LOCK_FILE:-$dir/.sync.lock}
lock_wait=${STARGATE_DEDUP_LOCK_WAIT:-30}
services="sub2api.service"

log() { logger -t stargate-dedup-ca -- "$*"; echo "$*"; }

tmp=""
ssh_err=""
dest_tmp=""
lockdir=""
cleanup() {
  rm -f "$tmp" "$ssh_err" "$dest_tmp"
  if [ -n "$lockdir" ]; then
    rmdir "$lockdir" 2>/dev/null || true
  fi
}
trap 'cleanup' EXIT
trap 'cleanup; trap - EXIT; exit 130' INT
trap 'cleanup; trap - EXIT; exit 143' TERM

# Serialize concurrent manual and timer runs.
if command -v flock >/dev/null 2>&1; then
  exec 9>"$lock"
  if [ "$lock_wait" = 0 ]; then
    flock -n 9 || { log "another ca-sync instance is already running"; exit 1; }
  else
    flock -w "$lock_wait" 9 || { log "timed out waiting for ca-sync lock"; exit 1; }
  fi
else
  lockdir="${lock}.d"
  mkdir "$lockdir" 2>/dev/null || { log "another ca-sync instance is already running"; exit 1; }
fi

# $dir/router holds the router's ssh destination, e.g. root@<router address>.
router=$(cat "$dir/router")
domains="chatgpt.com api.openai.com"
[ -f "$dir/domains" ] && domains=$(cat "$dir/domains")

# Parse domains without shell word-splitting / glob expansion, then sort-dedup.
expected_raw=$(printf '%s\n' "$domains" | tr ' \t\r' '\n\n\n' | awk '
  NF {
    if ($0 !~ /^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$/) {
      bad = 1
      exit 1
    }
    print "DNS:" $0
  }
  END { if (bad) exit 1 }
') || {
  log "rejected: invalid domain entry in domains list"
  exit 1
}
[ -n "$expected_raw" ] || { log "rejected: empty domains list"; exit 1; }
expected_constraints=$(printf '%s\n' "$expected_raw" | LC_ALL=C sort -u)

tmp=$(mktemp)
ssh_err=$(mktemp)

ssh_rc=0
ssh -i "$dir/id_ed25519" -o IdentitiesOnly=yes -o BatchMode=yes \
  -o UserKnownHostsFile="$dir/known_hosts" -o StrictHostKeyChecking=yes \
  -o ConnectTimeout=10 "$router" ca >"$tmp" 2>"$ssh_err" || ssh_rc=$?

if [ "$ssh_rc" != 0 ]; then
  err_summary=$(tr '\r\n' '  ' <"$ssh_err" | sed 's/  */ /g; s/^ //; s/ $//')
  # Fatal SSH security, key permission, or authentication errors must fail loudly.
  if grep -Eqi 'REMOTE HOST IDENTIFICATION HAS CHANGED|Host key verification failed|Offending .* key|host key is known|UNPROTECTED PRIVATE KEY FILE|bad permissions|Load key|Identity file .* not accessible|Permission denied|Authentication failed|Too many authentication failures' "$ssh_err"; then
    log "ssh error (exit $ssh_rc): ${err_summary:-authentication or host key failure}"
    exit 1
  fi
  # Remote CA file not generated yet (remote cat returned exit 1 / No such file).
  if [ "$ssh_rc" != 255 ] && [ ! -s "$tmp" ] && grep -Eqi 'No such file or directory' "$ssh_err"; then
    log "no CA on router yet; keeping the installed one"
    exit 0
  fi
  # Transient network / reachability errors keep the currently installed CA.
  if [ "$ssh_rc" = 255 ] && grep -Eqi 'Connection timed out|Operation timed out|Connection refused|No route to host|Network is unreachable|Could not resolve hostname|Temporary failure in name resolution|Name or service not known|Connection reset by peer|Connection closed by|kex_exchange_identification' "$ssh_err"; then
    log "router unreachable; keeping the installed one (${err_summary})"
    exit 0
  fi
  log "ssh failed (exit $ssh_rc): ${err_summary:-unknown error}"
  exit 1
fi

# Exactly one certificate, a CA limited to the dedup domains with pathlen:0.
[ "$(grep -c 'BEGIN CERTIFICATE' "$tmp")" = 1 ] || { log "rejected: not exactly one certificate"; exit 1; }
text=$(openssl x509 -in "$tmp" -noout -ext basicConstraints,nameConstraints) || { log "rejected: unreadable certificate"; exit 1; }

parse_rc=0
got_raw=$(printf '%s\n' "$text" | awk '
  function trim(s) {
    sub(/^[[:space:]]+/, "", s)
    sub(/[[:space:]]+$/, "", s)
    return s
  }
  /^[[:space:]]*X509v3 Basic Constraints:/ {
    section = "bc"
    if ($0 ~ /critical/) bc_crit = 1
    next
  }
  /^[[:space:]]*X509v3 Name Constraints:/ {
    section = "nc"
    nc_sub = ""
    if ($0 ~ /critical/) nc_crit = 1
    next
  }
  /^[[:space:]]*X509v3 / {
    section = "other"
    next
  }
  section == "bc" {
    line = trim($0)
    if (line == "") next
    n = split(line, parts, ",")
    for (i = 1; i <= n; i++) {
      tok = trim(parts[i])
      if (tok == "CA:TRUE") bc_ca = 1
      else if (tok == "pathlen:0") bc_pathlen0 = 1
      else if (tok == "critical") bc_crit = 1
    }
    next
  }
  section == "nc" {
    line = trim($0)
    if (line == "") next
    if (line == "critical") {
      nc_crit = 1
      next
    }
    if (line == "Permitted:") {
      nc_sub = "permitted"
      saw_permitted = 1
      next
    }
    if (line ~ /^Excluded(:|$)/) {
      nc_sub = "excluded"
      saw_excluded = 1
      next
    }
    if (nc_sub == "permitted") {
      n = split(line, parts, ",")
      for (i = 1; i <= n; i++) {
        tok = trim(parts[i])
        if (tok == "") continue
        if (tok !~ /^DNS:\.?[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*$/) {
          print "ERR:non-DNS or invalid name constraint: " line
          abort = 1
          exit 2
        }
        dns[++dns_count] = tok
      }
      next
    }
    print "ERR:unexpected line in Name Constraints: " line
    abort = 1
    exit 2
  }
  END {
    if (abort) exit 2
    if (bc_ca != 1) { print "ERR:not a CA"; exit 2 }
    if (bc_crit != 1) { print "ERR:basic constraints not critical"; exit 2 }
    if (bc_pathlen0 != 1) { print "ERR:missing basic constraints pathlen:0"; exit 2 }
    if (nc_crit != 1) { print "ERR:name constraints not critical"; exit 2 }
    if (saw_excluded == 1) { print "ERR:unexpected excluded names"; exit 2 }
    if (saw_permitted != 1 || dns_count == 0) { print "ERR:no permitted DNS names"; exit 2 }
    for (i = 1; i <= dns_count; i++) {
      print dns[i]
    }
  }
') || parse_rc=$?

if [ "$parse_rc" != 0 ]; then
  reason=${got_raw#ERR:}
  log "rejected: ${reason:-invalid certificate extensions}"
  exit 1
fi

got=$(printf '%s\n' "$got_raw" | LC_ALL=C sort -u)
if [ "$got" != "$expected_constraints" ]; then
  # Mid-rotation the router still serves the old CA, which both stores trust.
  if [ -f "$prev" ] && cmp -s "$tmp" "$prev"; then
    openssl x509 -in "$tmp" -noout -checkend 0 >/dev/null || { log "rejected: expired"; exit 1; }
    exit 0
  fi
  got_flat=$(printf '%s\n' "$got" | tr '\n' ' ' | sed 's/ $//')
  log "rejected: unexpected permitted names: $got_flat"
  exit 1
fi
openssl x509 -in "$tmp" -noout -checkend 0 >/dev/null || { log "rejected: expired"; exit 1; }

if [ -f "$dest" ] && cmp -s "$tmp" "$dest"; then
  if [ -f "$prev" ]; then
    # The router serves the new CA: the old one is no longer needed. Running
    # clients keep it until their next restart, which is harmless.
    rm -f "$prev"
    update-ca-certificates --fresh >/dev/null
    log "router serves the new CA; dropped the previous one"
  fi
  exit 0
fi

dest_tmp=$(mktemp "$certs/.stargate-dedup.crt.XXXXXX")
cp "$tmp" "$dest_tmp"
chmod 0644 "$dest_tmp"
mv -f "$dest_tmp" "$dest"
dest_tmp=""
rm -f "$prev"
update-ca-certificates --fresh >/dev/null
log "installed CA $(openssl x509 -in "$dest" -noout -fingerprint -sha256 | cut -d= -f2)"
# Go and Rust clients read the trust store once at start.
for unit in $services; do
  systemctl try-restart "$unit" && log "restarted $unit"
done
