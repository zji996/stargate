#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_url=${REPO_URL:-https://github.com/chasey-dev/immortalwrt-mt798x-rebase.git}
branch=${BRANCH:-25.12}
force_reset=0
workdir=""

while [ $# -gt 0 ]; do
  case "$1" in
    --force-reset) force_reset=1; shift ;;
    -h|--help)
      echo "Usage: $0 [--force-reset] [workdir]" >&2
      exit 0
      ;;
    -*)
      echo "Unknown option: $1" >&2
      echo "Usage: $0 [--force-reset] [workdir]" >&2
      exit 2
      ;;
    *)
      [ -z "$workdir" ] || { echo "Unexpected extra argument: $1" >&2; exit 2; }
      workdir=$1
      shift
      ;;
  esac
done

workdir=${workdir:-tmp/build/s20m-nftables}
src="$workdir/source"
overlay="$workdir/overlay"
out="$workdir/out"

mkdir -p "$workdir" "$overlay" "$out"

if [ ! -d "$src/.git" ]; then
  git clone --depth 1 --branch "$branch" "$repo_url" "$src"
else
  if [ "$force_reset" != 1 ]; then
    if [ -n "$(git -C "$src" status --porcelain)" ]; then
      echo "Refusing to overwrite dirty worktree at $src; commit/stash changes or re-run with --force-reset" >&2
      exit 1
    fi
    git -C "$src" fetch --depth 1 origin "$branch"
    git -C "$src" checkout "$branch"
    git -C "$src" merge --ff-only "origin/$branch" || {
      echo "Local branch $branch in $src diverged from origin/$branch; re-run with --force-reset to discard local commits" >&2
      exit 1
    }
  else
    git -C "$src" fetch --depth 1 origin "$branch"
    git -C "$src" checkout "$branch"
    git -C "$src" reset --hard "origin/$branch"
  fi
fi

mkdir -p \
  "$overlay/target/linux/mediatek/dts-ext" \
  "$overlay/target/linux/mediatek/image" \
  "$overlay/files/etc/uci-defaults"

cp "$script_dir/openwrt-nftables.config" "$workdir/nftables.config"
cp "$script_dir/s20m-no-wifi.config" "$workdir/s20m-no-wifi.config"
cp "$script_dir/files-uci-disable-wireless" "$overlay/files/etc/uci-defaults/99-s20m-disable-wireless"
chmod +x "$overlay/files/etc/uci-defaults/99-s20m-disable-wireless"

cat >"$workdir/README-next-steps.md" <<'EOF'
# S20M nftables build workspace

This workspace clones the closest known 6.12 MT798x buildroot and stages
Stargate's nftables/no-wifi config fragments.

Manual build steps:

```sh
cd tmp/build/s20m-nftables/source
./scripts/feeds update -a
./scripts/feeds install -a
cat ../nftables.config ../s20m-no-wifi.config >> .config
make defconfig
make menuconfig
make -j$(nproc) V=s
```

Before building, add or verify the exact S20L/S20M device DTS and image
profile. Do not flash an S20P image on S20M.
EOF

cat >"$workdir/build.env" <<EOF
REPO_URL=$repo_url
BRANCH=$branch
SOURCE=$src
OVERLAY=$overlay
OUT=$out
EOF

echo "prepared: $workdir"
echo "source:   $src"
echo "next:     $workdir/README-next-steps.md"
