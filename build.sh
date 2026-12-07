#!/usr/bin/env bash
set -euo pipefail

# One-click local build for XDR6088 237-style firmware (kernel 6.6.133).
# Run on Ubuntu 22.04/24.04 x86_64 with at least 25 GB free disk.

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/source"

if [ ! -f "$HERE/xdr6088-237-6.6.config" ]; then
  echo "ERROR: xdr6088-237-6.6.config not found" >&2
  exit 1
fi

if [ ! -d "$SRC/.git" ]; then
  git clone --depth=1 --filter=blob:none \
    --branch openwrt-24.10-6.6 \
    https://github.com/padavanonly/immortalwrt-mt798x-24.10.git \
    "$SRC"
fi

cp "$HERE/xdr6088-237-6.6.config" "$SRC/.config"
cd "$SRC"

./scripts/feeds update -a
./scripts/feeds install -a
make defconfig

grep -q 'CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_tplink_tl-xdr6088=y' .config
grep -q 'CONFIG_PACKAGE_kmod-dummy=y' .config

make -j"$(nproc)"

echo
echo "Build finished:"
ls -lh bin/targets/mediatek/filogic/*xdr6088*sysupgrade*.bin
