#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
src=${1:-}

if [ -z "$src" ] || [ ! -d "$src" ]; then
  echo "Usage: $0 /path/to/openwrt-buildroot" >&2
  exit 2
fi

root=$(CDPATH='' cd -- "$src" && pwd)
dts_dir="$root/target/linux/mediatek/dts-ext"
image_mk="$root/target/linux/mediatek/image/filogic-ext.mk"
base_files="$root/files"

[ -d "$dts_dir" ] || {
  echo "missing dts-ext directory: $dts_dir" >&2
  exit 1
}
[ -f "$image_mk" ] || {
  echo "missing filogic-ext.mk: $image_mk" >&2
  exit 1
}

cp "$script_dir/mt7986a-clx-s20l.dts" "$dts_dir/mt7986a-clx-s20l.dts"
cp "$script_dir/mt7986a-chuliuxiang-s20m.dts" "$dts_dir/mt7986a-chuliuxiang-s20m.dts"

if ! grep -q '^define Device/clx_s20l$' "$image_mk"; then
  cat >>"$image_mk" <<'EOF'

define Device/clx_s20l
  DEVICE_VENDOR := CLX
  DEVICE_MODEL := S20L AX4200
  DEVICE_DTS := mt7986a-clx-s20l
  DEVICE_DTS_DIR := ../dts-ext
  DEVICE_PACKAGES := -automount -block-mount -ntfs3-mount -e2fsprogs \
    -kmod-fs-exfat -kmod-fs-ext4 -kmod-fs-ntfs3 -kmod-fs-vfat \
    -kmod-usb-storage -kmod-usb-storage-extras -kmod-usb-storage-uas \
    -kmod-usb3
  IMAGE/sysupgrade.bin := sysupgrade-tar | append-metadata
endef
TARGET_DEVICES += clx_s20l

define Device/chuliuxiang_s20m
  DEVICE_VENDOR := Chuliuxiang
  DEVICE_MODEL := S20M
  DEVICE_DTS := mt7986a-chuliuxiang-s20m
  DEVICE_DTS_DIR := ../dts-ext
  DEVICE_PACKAGES := -automount -block-mount -ntfs3-mount -e2fsprogs \
    -kmod-fs-exfat -kmod-fs-ext4 -kmod-fs-ntfs3 -kmod-fs-vfat \
    -kmod-usb-storage -kmod-usb-storage-extras -kmod-usb-storage-uas \
    -kmod-usb3
  IMAGE/sysupgrade.bin := sysupgrade-tar | append-metadata
endef
TARGET_DEVICES += chuliuxiang_s20m
EOF
fi

mkdir -p "$base_files/etc/uci-defaults"
cp "$script_dir/files-uci-disable-wireless" "$base_files/etc/uci-defaults/99-s20m-disable-wireless"
chmod +x "$base_files/etc/uci-defaults/99-s20m-disable-wireless"

tmp_frag=$(mktemp "$root/.config.s20m.frag.XXXXXX")
tmp_cfg=$(mktemp "$root/.config.s20m.next.XXXXXX")
trap 'rm -f "$tmp_frag" "$tmp_cfg"' EXIT

cat \
  "$script_dir/openwrt-nftables.config" \
  "$script_dir/s20m-no-wifi.config" \
  "$script_dir/s20m-lean.config" \
  >"$tmp_frag"

if [ -f "$root/.config" ]; then
  awk '
    NR == FNR {
      if ($0 ~ /^CONFIG_[A-Za-z0-9_-]+=/) {
        k = $0; sub(/=.*/, "", k); keys[k] = 1
      } else if ($0 ~ /^# CONFIG_[A-Za-z0-9_-]+ is not set$/) {
        k = $0; sub(/^# /, "", k); sub(/ is not set$/, "", k); keys[k] = 1
      }
      next
    }
    $0 == "# >>> stargate s20m-nftables >>>" { in_block = 1; next }
    $0 == "# <<< stargate s20m-nftables <<<" { in_block = 0; next }
    in_block { next }
    /^CONFIG_TARGET_mediatek_filogic_DEVICE_/ { next }
    /^# CONFIG_TARGET_mediatek_filogic_DEVICE_/ { next }
    /^CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_/ { next }
    /^# CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_/ { next }
    {
      k = ""
      if ($0 ~ /^CONFIG_[A-Za-z0-9_-]+=/) {
        k = $0; sub(/=.*/, "", k)
      } else if ($0 ~ /^# CONFIG_[A-Za-z0-9_-]+ is not set$/) {
        k = $0; sub(/^# /, "", k); sub(/ is not set$/, "", k)
      }
      if (k != "" && (k in keys)) next
      print
    }
  ' "$tmp_frag" "$root/.config" >"$tmp_cfg"
else
  : >"$tmp_cfg"
fi

{
  printf '# >>> stargate s20m-nftables >>>\n'
  cat "$tmp_frag"
  printf '# <<< stargate s20m-nftables <<<\n'
} >>"$tmp_cfg"

mv -f "$tmp_cfg" "$root/.config"
rm -f "$tmp_frag"

echo "applied S20L/S20M profile and config fragments to: $root"
echo "next:"
echo "  cd $root"
echo "  make defconfig"
echo "  make -j\$(nproc) V=s"
