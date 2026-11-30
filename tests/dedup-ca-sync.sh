#!/bin/sh
# Run tools/dedup/ca-sync.sh against real name-constrained CAs, with the router,
# trust store update and service manager replaced by recorders.
set -eu
repo_dir="$(CDPATH= cd "$(dirname "$0")/.." && pwd)"
command -v openssl >/dev/null 2>&1 || { echo "skip dedup-ca-sync: openssl not found" >&2; exit 0; }
lab="$(mktemp -d)"
trap 'rm -rf "$lab"' EXIT
mkdir -p "$lab/bin" "$lab/ca" "$lab/certs" "$lab/globdir"
echo root@router.test > "$lab/ca/router"
cat > "$lab/bin/ssh" <<STUB
#!/bin/sh
if [ -f "$lab/ssh.mode" ]; then
  mode=\$(cat "$lab/ssh.mode")
  case "\$mode" in
    hostkey)
      echo "REMOTE HOST IDENTIFICATION HAS CHANGED!" >&2
      echo "Host key verification failed." >&2
      exit 255
      ;;
    badperm)
      echo "Permissions 0644 for '$lab/ca/id_ed25519' are too open." >&2
      echo "UNPROTECTED PRIVATE KEY FILE!" >&2
      exit 255
      ;;
    authfail)
      echo "Permission denied (publickey)." >&2
      exit 255
      ;;
    timeout)
      echo "ssh: connect to host router.test port 22: Connection timed out" >&2
      exit 255
      ;;
    noca)
      echo "cat: can't open '/etc/stargate/dedup/ca.pem': No such file or directory" >&2
      exit 1
      ;;
  esac
fi
cat "$lab/served.pem"
STUB
cat > "$lab/bin/update-ca-certificates" <<STUB
#!/bin/sh
echo update >> "$lab/calls"
STUB
cat > "$lab/bin/systemctl" <<STUB
#!/bin/sh
echo "systemctl \$*" >> "$lab/calls"
STUB
printf '#!/bin/sh\n' > "$lab/bin/logger"
chmod +x "$lab/bin/"*

# make_ca NAME DNS...: a CA matching stargate-dedup's basicConstraints & nameConstraints.
make_ca() {
  name=$1; shift
  permitted=$(printf 'permitted;DNS:%s,' "$@" | sed 's/,$//')
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 \
    -keyout "$lab/$name.key" -out "$lab/$name.pem" -subj "/CN=$name" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" -addext "nameConstraints=critical,$permitted" 2>/dev/null
}
make_ca_raw() {
  name=$1 bc=$2 nc=$3
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 \
    -keyout "$lab/$name.key" -out "$lab/$name.pem" -subj "/CN=$name" \
    -addext "basicConstraints=$bc" -addext "nameConstraints=$nc" 2>/dev/null
}

make_ca old chatgpt.com api.openai.com
make_ca old_reordered api.openai.com chatgpt.com
make_ca new chatgpt.com api.openai.com api.commandcode.ai
make_ca new_reordered api.commandcode.ai api.openai.com chatgpt.com
make_ca odd example.com
make_ca_raw with_ip "critical,CA:TRUE,pathlen:0" "critical,permitted;DNS:chatgpt.com,permitted;DNS:api.openai.com,permitted;IP:0.0.0.0/0.0.0.0"
make_ca_raw with_uri "critical,CA:TRUE,pathlen:0" "critical,permitted;DNS:chatgpt.com,permitted;DNS:api.openai.com,permitted;URI:https://evil.example"
make_ca_raw with_email "critical,CA:TRUE,pathlen:0" "critical,permitted;DNS:chatgpt.com,permitted;DNS:api.openai.com,permitted;email:admin@example.com"
make_ca_raw no_pathlen "critical,CA:TRUE" "critical,permitted;DNS:chatgpt.com,permitted;DNS:api.openai.com"
make_ca_raw noncrit_bc "CA:TRUE,pathlen:0" "critical,permitted;DNS:chatgpt.com,permitted;DNS:api.openai.com"
make_ca_raw with_excluded "critical,CA:TRUE,pathlen:0" "critical,permitted;DNS:chatgpt.com,permitted;DNS:api.openai.com,excluded;DNS:sub.chatgpt.com"

sync() {
  : > "$lab/calls"
  PATH="$lab/bin:$PATH" STARGATE_DEDUP_CA_DIR="$lab/ca" STARGATE_DEDUP_CERT_DIR="$lab/certs" \
    STARGATE_DEDUP_LOCK_WAIT=0 sh "$repo_dir/tools/dedup/ca-sync.sh" >/dev/null
}
fail() { echo "dedup-ca-sync: $*" >&2; exit 1; }
restarted() { grep -q 'try-restart sub2api.service' "$lab/calls"; }

# Without a domains file the names are the original pair.
cp "$lab/old.pem" "$lab/served.pem"
sync || fail "first install failed"
cmp -s "$lab/old.pem" "$lab/certs/stargate-dedup.crt" && restarted || fail "first install did not install and restart"
sync || fail "unchanged CA failed"
[ ! -s "$lab/calls" ] || fail "unchanged CA touched the store: $(cat "$lab/calls")"

# Unordered valid domain set in CA should be accepted.
cp "$lab/old_reordered.pem" "$lab/served.pem"
sync || fail "reordered valid CA was rejected"
cmp -s "$lab/old_reordered.pem" "$lab/certs/stargate-dedup.crt" && restarted || fail "reordered CA did not install"

# Reject CAs with non-DNS name constraints (IP/URI/email), missing pathlen:0, non-critical BC, or Excluded.
for bad in with_ip with_uri with_email no_pathlen noncrit_bc with_excluded; do
  cp "$lab/$bad.pem" "$lab/served.pem"
  if sync; then fail "unsafe CA ($bad) was accepted"; fi
  cmp -s "$lab/old_reordered.pem" "$lab/certs/stargate-dedup.crt" || fail "unsafe CA ($bad) modified installed cert"
done

# Rotation: the new CA is pre-installed, the old one kept as prev.
echo "chatgpt.com api.openai.com api.commandcode.ai" > "$lab/ca/domains"
cp "$lab/new.pem" "$lab/certs/stargate-dedup.crt"
cp "$lab/old.pem" "$lab/certs/stargate-dedup-prev.crt"
cp "$lab/old.pem" "$lab/served.pem"
sync || fail "mid-rotation old CA was rejected"
[ ! -s "$lab/calls" ] && [ -f "$lab/certs/stargate-dedup-prev.crt" ] || fail "mid-rotation changed the store"
cp "$lab/new.pem" "$lab/served.pem"
sync || fail "rotated CA failed"
[ ! -f "$lab/certs/stargate-dedup-prev.crt" ] || fail "prev kept after the router switched"
grep -q update "$lab/calls" && ! restarted || fail "dropping prev should update the store without a restart"

# Unordered domains file compared against CA set should also succeed.
echo "api.commandcode.ai chatgpt.com api.openai.com" > "$lab/ca/domains"
cp "$lab/new_reordered.pem" "$lab/served.pem"
sync || fail "reordered domains file and CA were rejected"
cmp -s "$lab/new_reordered.pem" "$lab/certs/stargate-dedup.crt" || fail "reordered new CA not installed"

# Wildcard input in domains file must not glob-expand to filenames in CWD.
touch "$lab/globdir/api.openai.com" "$lab/globdir/chatgpt.com"
echo "*" > "$lab/ca/domains"
cp "$lab/old.pem" "$lab/served.pem"
if (cd "$lab/globdir" && sync); then
  fail "wildcard domains file expanded to CWD filenames and accepted CA"
fi
cmp -s "$lab/new_reordered.pem" "$lab/certs/stargate-dedup.crt" || fail "wildcard test modified installed cert"

# Restore valid domains file and test remaining refusal + SSH error handling.
echo "chatgpt.com api.openai.com api.commandcode.ai" > "$lab/ca/domains"
cp "$lab/odd.pem" "$lab/served.pem"
if sync; then fail "a CA for other names was accepted"; fi
cmp -s "$lab/new_reordered.pem" "$lab/certs/stargate-dedup.crt" || fail "a refused CA replaced the installed one"
cp "$lab/old.pem" "$lab/served.pem"
if sync; then fail "the old CA was accepted after prev was dropped"; fi

# SSH error classification: fatal security/auth errors fail; transient/no-CA exit 0.
for fatal in hostkey badperm authfail; do
  echo "$fatal" > "$lab/ssh.mode"
  if sync; then fail "fatal ssh error ($fatal) was silently swallowed"; fi
done
for soft in timeout noca; do
  echo "$soft" > "$lab/ssh.mode"
  sync || fail "soft ssh condition ($soft) should keep installed CA and exit 0"
done
rm -f "$lab/ssh.mode"

# Concurrency lock: a second invocation fails immediately when lock is held and LOCK_WAIT=0.
if command -v flock >/dev/null 2>&1; then
  cp "$lab/new_reordered.pem" "$lab/served.pem"
  if flock "$lab/ca/.sync.lock" sh -c 'PATH="$1/bin:$PATH" STARGATE_DEDUP_CA_DIR="$1/ca" STARGATE_DEDUP_CERT_DIR="$1/certs" STARGATE_DEDUP_LOCK_WAIT=0 sh "$2/tools/dedup/ca-sync.sh" >/dev/null' _ "$lab" "$repo_dir"; then
    fail "concurrent invocation succeeded while lock was held"
  fi
fi

echo "dedup-ca-sync: ok"
