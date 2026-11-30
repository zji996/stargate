#!/bin/sh
set -eu

# stargate-dedup is anytls-go's cmd/dedup built from a pinned upstream commit;
# Stargate keeps no copy of its source and never builds from third_party/.
# godebug.go there only takes effect with Go 1.27 or newer; older toolchains
# build a back whose TLS handshakes differ from a Go 1.27 client's, so the
# toolchain is pinned too (go downloads it when missing).
repository=https://github.com/zji996/anytls-go.git
commit=83a33205f1cc549db50f3854055d4545a62267e7
base=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
output=${1:-"$base/../../.local/dedup-build"}
mkdir -p "$output"
output=$(CDPATH='' cd -- "$output" && pwd)
source=$(mktemp -d)
cleanup() { rm -rf "$source"; }
trap 'cleanup' EXIT
trap 'cleanup; trap - EXIT; exit 130' INT
trap 'cleanup; trap - EXIT; exit 143' TERM
git -C "$source" init -q
git -C "$source" fetch -q --depth 1 "$repository" "$commit"
git -C "$source" checkout -q FETCH_HEAD
[ "$(git -C "$source" rev-parse HEAD)" = "$commit" ] || {
  echo "fetched anytls-go does not match $commit" >&2
  exit 1
}
cd "$source"
export GOTOOLCHAIN="${GOTOOLCHAIN:-go1.27.2}"
case "$(go env GOVERSION)" in
  go1.2[7-9]*|go1.[3-9][0-9]*|go1.[1-9][0-9][0-9]*|go[2-9].*|go[1-9][0-9].*) ;;
  *) echo "stargate-dedup needs Go 1.27 or newer, got $(go env GOVERSION)" >&2; exit 1 ;;
esac
for target in linux_arm64 linux_amd64; do
  mkdir -p "$output/$target"
  CGO_ENABLED=0 GOOS="${target%_*}" GOARCH="${target#*_}" go build -mod=readonly -trimpath -buildvcs=false -ldflags='-s -w' -o "$output/$target/stargate-dedup" ./cmd/dedup
done
if command -v sha256sum >/dev/null 2>&1; then
  (cd "$output" && sha256sum linux_arm64/stargate-dedup linux_amd64/stargate-dedup > SHA256SUMS)
elif command -v shasum >/dev/null 2>&1; then
  (cd "$output" && shasum -a 256 linux_arm64/stargate-dedup linux_amd64/stargate-dedup > SHA256SUMS)
fi
printf 'Built stargate-dedup %s in %s\n' "$(printf '%s' "$commit" | cut -c1-12)" "$output"
