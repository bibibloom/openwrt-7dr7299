#!/usr/bin/env bash
# XDR6088 V1.0 prepare — run from the root of a freshly cloned
# chasey-dev/immortalwrt-mt798x-rebase @ rework-24.10 source tree.
#
# 1) port stock TP-Link partition layout (FIT-in-UBI -> plain UBI/sysupgrade-tar)
# 2) import the packages that exist in the 237-style tree but not in this base
#    (OpenAppFilter, luci-app-turboacc-mtk, luci-app-eqos-mtk)
# 3) bake in NTP / offline clock floor / default LAN IP
# 4) install the V1.0 config and assert every must-have symbol survives
set -euo pipefail

recipe_dir="${RECIPE_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}"
lan_ip="${LAN_IP:-192.168.1.1}"
echo "== XDR6088 V1.0 prepare (recipe=$recipe_dir) =="

# ---------------------------------------------------------------- 1) DTS/image
# Physical partitions are IDENTICAL between chasey and 237 trees; only the
# image/boot description changes. Never touch bl2/config/factory/reserved/fip.
python3 - "$recipe_dir" <<'PY'
import sys, pathlib
recipe = pathlib.Path(sys.argv[1])

# --- DTS: drop FIT bootargs + UBI volumes ---
p = pathlib.Path('target/linux/mediatek/dts/mt7986a-tplink-tl-xdr-common.dtsi')
s = p.read_text(encoding='utf-8')
old_chosen = ('\tchosen {\n'
              '\t\tbootargs = "root=/dev/fit0 rootwait";\n'
              '\t\trootdisk = <&ubi_rootdisk>;\n'
              '\t\tstdout-path')
assert old_chosen in s, 'DTS anchor bootargs/rootdisk missing'
s = s.replace(old_chosen, '\tchosen {\n\t\tstdout-path', 1)

old_ubi = '''			partition@580000 {
				compatible = "linux,ubi";
				reg = <0x580000 0x7800000>;
				label = "ubi";

				volumes {
					ubi_rootdisk: ubi-volume-fit {
						volname = "fit";
					};
				};
			};'''
new_ubi = '''			partition@580000 {
				label = "ubi";
				reg = <0x580000 0x7800000>;
			};'''
assert old_ubi in s, 'DTS anchor ubi block missing'
s = s.replace(old_ubi, new_ubi, 1)
assert 'root=/dev/fit0' not in s and 'linux,ubi' not in s and 'ubi_rootdisk' not in s
assert 'reg = <0x580000 0x7800000>;' in s, 'stock ubi offset lost'

# The proprietary mt_wifi driver locates calibration by MTD PARTITION NAME:
# ee_flash.c calls ra_mtd_read_nm("Factory") -> get_mtd_device_nm(), which is
# case-sensitive. The stock dtsi label is lowercase "factory", so the driver
# silently fails to read calibration and falls back to 25 dBm defaults.
# OpenWrt's mt76 path (mediatek,mtd-eeprom = <&factory 0x0>) uses the phandle,
# not the label string, so renaming is safe for both drivers.
assert 'label = "factory";' in s, 'factory label anchor missing'
s = s.replace('label = "factory";', 'label = "Factory";', 1)
p.write_text(s, encoding='utf-8', newline='\n')
print('[OK] DTS stock-partition port')

# --- image: FIT-in-UBI -> sysupgrade-tar (LZMA FIT kernel) ---
p = pathlib.Path('target/linux/mediatek/image/filogic.mk')
s = p.read_text(encoding='utf-8')
old = '''define Device/tplink_tl-xdr-common
  DEVICE_VENDOR := TP-Link
  DEVICE_DTS_DIR := ../dts
  UBINIZE_OPTS := -E 5
  BLOCKSIZE := 128k
  PAGESIZE := 2048
  KERNEL_IN_UBI := 1
  UBOOTENV_IN_UBI := 1
  IMAGES := sysupgrade.itb
  KERNEL_INITRAMFS_SUFFIX := -recovery.itb
  KERNEL := kernel-bin | gzip
  KERNEL_INITRAMFS := kernel-bin | lzma | \\
        fit lzma $$(KDIR)/image-$$(firstword $$(DEVICE_DTS)).dtb with-initrd | pad-to 64k
  IMAGE/sysupgrade.itb := append-kernel | \\
        fit gzip $$(KDIR)/image-$$(firstword $$(DEVICE_DTS)).dtb external-with-rootfs | append-metadata
  DEVICE_PACKAGES := kmod-usb3 kmod-mt7915e kmod-mt7986-firmware mt7986-wo-firmware automount
  ARTIFACTS := preloader.bin bl31-uboot.fip
  ARTIFACT/preloader.bin := mt7986-bl2 spim-nand-ddr3
endef'''
new = '''define Device/tplink_tl-xdr-common
  DEVICE_VENDOR := TP-Link
  DEVICE_DTS_DIR := ../dts
  BLOCKSIZE := 128k
  PAGESIZE := 2048
  KERNEL := kernel-bin | lzma | fit lzma $$(KDIR)/image-$$(firstword $$(DEVICE_DTS)).dtb
  KERNEL_INITRAMFS := kernel-bin | lzma | \\
        fit lzma $$(KDIR)/image-$$(firstword $$(DEVICE_DTS)).dtb with-initrd | pad-to 64k
  IMAGE/sysupgrade.bin := sysupgrade-tar | append-metadata
  DEVICE_PACKAGES := kmod-usb3 kmod-mt7915e kmod-mt7986-firmware mt7986-wo-firmware automount
endef'''
assert old in s, 'filogic.mk anchor tplink_tl-xdr-common block missing'
s = s.replace(old, new, 1)
block = s[s.find('define Device/tplink_tl-xdr-common'):]
block = block[:block.find('endef')]
assert 'KERNEL_IN_UBI' not in block and 'sysupgrade.itb' not in block and 'ARTIFACTS' not in block
assert 'IMAGE/sysupgrade.bin := sysupgrade-tar | append-metadata' in block

# sysupgrade-tar names its members "sysupgrade-$(DEVICE_NAME)/{kernel,root,
# CONTROL}" and writes BOARD=$(DEVICE_NAME) into CONTROL. The stock xdr6088
# block defines no DEVICE_NAME, leaving BOARD empty: flashing tools reject
# the image and verification cannot match members. Pin it explicitly.
old_dn = ('define Device/tplink_tl-xdr6088\n'
          '  DEVICE_MODEL := TL-XDR6088\n'
          '  DEVICE_DTS := mt7986a-tplink-tl-xdr6088\n')
new_dn = ('define Device/tplink_tl-xdr6088\n'
          '  DEVICE_MODEL := TL-XDR6088\n'
          '  DEVICE_NAME := tplink_tl-xdr6088\n'
          '  DEVICE_DTS := mt7986a-tplink-tl-xdr6088\n')
assert old_dn in s, 'xdr6088 device block anchor missing'
s = s.replace(old_dn, new_dn, 1)

p.write_text(s, encoding='utf-8', newline='\n')
print('[OK] image sysupgrade-tar port (LZMA FIT + DEVICE_NAME)')
PY

# -------------------------------------------------- 2) import missing packages
import_tarball() {
  local repo="$1" rev="$2" dir="$3" strip="$4"; shift 4
  local archive
  archive="$(mktemp)"
  trap 'rm -f "$archive"' RETURN
  echo "-- import $repo@$rev :: $* --"
  curl -fsSL --retry 3 --connect-timeout 20 --max-time 300 \
    "https://codeload.github.com/$repo/tar.gz/$rev" -o "$archive"
  mkdir -p "$dir"
  local members=()
  for m in "$@"; do members+=("${repo##*/}-$rev/$m"); done
  tar -xzf "$archive" --strip-components="$strip" -C "$dir" "${members[@]}"
  rm -f "$archive"
  trap - RETURN
}

# OpenAppFilter: kmod-oaf must be built in (vermagic); userspace =m attachments.
import_tarball destan19/OpenAppFilter 282ea051b10a4c0ffc67037d631793b655c50b9d \
  package 1 oaf open-app-filter luci-app-oaf

# 237-style LuCI apps for the "Network" tab (absent from the chasey 24.10 tree).
import_tarball padavanonly/immortalwrt edd25462a13ab1fde900869b4d1464601d857dc3 \
  package/emortal 3 package/emortal/luci-app-turboacc-mtk package/emortal/luci-app-eqos-mtk

# TurboACC's DNS acceleration needs pdnsd-alt; it is not shipped by the
# immortalwrt 24.10 packages feed, so import it from the Lean packages feed.
import_tarball coolsnowwolf/packages aee39188ccfcf997dba0fd46b66fda0186f139aa \
  package 1 net/pdnsd-alt

# 24.10 luci.mk only recognizes po dirs named with BCP47 tags (LUCI_LANG
# list is zh_Hans etc). The Lean-style packages use po/zh-cn, which is
# filtered out of LUCI_LANGUAGES, so the luci-i18n-*-zh-cn subpackages are
# never generated and the UIs stay in English. Rename to zh_Hans.
for app in luci-app-turboacc-mtk luci-app-eqos-mtk; do
  if [ -d "package/emortal/$app/po/zh-cn" ]; then
    mv "package/emortal/$app/po/zh-cn" "package/emortal/$app/po/zh_Hans"
  fi
  test -d "package/emortal/$app/po/zh_Hans" \
    || { echo "FAIL: $app has no po/zh_Hans after rename"; exit 1; }
done

# The 24.10 base ships its own simplified luci-app-turboacc-mtk / eqos-mtk.
# Delete them so Kconfig sees only the imported 237-style packages (whose
# config symbols and dependencies match the ipks we actually build).
rm -rf package/mtk/applications/luci-app-turboacc-mtk \
       package/mtk/applications/luci-app-eqos-mtk

for p in package/oaf package/appfilter package/luci-app-oaf \
         package/emortal/luci-app-turboacc-mtk package/emortal/luci-app-eqos-mtk \
         package/net/pdnsd-alt; do
  # appfilter lives inside open-app-filter/ (PKG_NAME differs from directory).
  if [ "$p" = package/appfilter ]; then p=package/open-app-filter; fi
  test -f "$p/Makefile" || { echo "FAIL: imported package missing: $p"; exit 1; }
done
echo '[OK] package imports (OpenAppFilter + MTK LuCI apps)'

# ------------------------------------- 2b) fix broken datconf source reference
# rework-24.10's datconf Makefile pins PKG_REVISION:=757f9679 but declares no
# PKG_SOURCE_URL / PKG_HASH, so `make download` silently skips it and compile
# dies with "bzcat: datconf-757f9679.tar.bz2: No such file". Point it at the
# same working object the 7DR7299 base uses (19d67f @ chasey-dev/objs v1).
python3 - <<'PY'
from pathlib import Path
p = Path('package/mtk/applications/datconf/Makefile')
s = p.read_text(encoding='utf-8')
needle = 'PKG_REVISION:=757f9679\nPKG_SOURCE:=$(PKG_NAME)-$(PKG_REVISION).tar.bz2'
assert needle in s, 'datconf Makefile unexpected (already patched?)'
s = s.replace(
    needle,
    'PKG_REVISION:=19d67f\n'
    'PKG_SOURCE:=$(PKG_NAME)-$(PKG_REVISION).tar.bz2\n'
    'PKG_SOURCE_URL:=https://github.com/chasey-dev/objs/releases/download/v1\n'
    'PKG_HASH:=926e5da545170e17e7de452fa5bbc52959a772cebf21e3a8a78983b2ab798db1',
    1,
)
p.write_text(s, encoding='utf-8', newline='\n')
print('[OK] datconf source fixed -> 19d67f @ chasey-dev/objs v1')
PY

# ------------------------------------------------- 3) NTP / clock / default IP
build_epoch=$(date -u +%s)
build_stamp=$(date -u '+%Y-%m-%d %H:%M:%S')

if [ -f package/base-files/files/bin/config_generate ]; then
  sed -i -e "s/192\.168\.[0-9]\+\.1/${lan_ip}/g" -e "s/10\.0\.1\.1/${lan_ip}/g" \
    package/base-files/files/bin/config_generate
fi

mkdir -p files/etc/uci-defaults files/etc/init.d files/etc/rc.d files/lib/upgrade/keep.d
cat > files/etc/uci-defaults/96-xdr6088-ntp.sh <<'EOF'
#!/bin/sh
# RTC-less board: reachable NTP servers fix "certificate is not yet valid"
# before any HTTPS package operation.
uci -q delete system.ntp.server
uci add_list system.ntp.server='ntp.aliyun.com'
uci add_list system.ntp.server='time.cloudflare.com'
uci set system.ntp.enabled='1'
uci commit system
exit 0
EOF
chmod 0755 files/etc/uci-defaults/96-xdr6088-ntp.sh

cat > files/etc/uci-defaults/99-xdr6088-settings <<EOF
#!/bin/sh
uci -q delete network.lan.ipaddr
uci add_list network.lan.ipaddr='${lan_ip}/24'
uci commit network
uci set luci.main.lang='zh_cn'
uci set luci.main.mediaurlbase='/luci-static/bootstrap'
uci commit luci
exit 0
EOF
chmod 0755 files/etc/uci-defaults/99-xdr6088-settings

cat > files/etc/init.d/95-xdr6088-clock-floor <<EOF
#!/bin/sh /etc/rc.common
START=01
STOP=99
start() {
  now=\$(date -u +%s)
  if [ "\$now" -lt "$build_epoch" ]; then
    logger -t clock-floor "RTC-less clock \$now < $build_epoch; setting to build time $build_stamp UTC"
    date -u -s "$build_stamp" >/dev/null 2>&1 || date -s "$build_stamp" >/dev/null 2>&1 || true
  fi
}
EOF
chmod 0755 files/etc/init.d/95-xdr6088-clock-floor
ln -sfn ../init.d/95-xdr6088-clock-floor files/etc/rc.d/S0195-xdr6088-clock-floor
test -L files/etc/rc.d/S0195-xdr6088-clock-floor
printf '%s\n' /etc/apk/keys/nikki.pem > files/lib/upgrade/keep.d/apkkeys
echo "[OK] NTP + clock floor (build epoch $build_epoch) + LAN $lan_ip"

# ---------------------------------------------------------- 4) config + asserts
cp "$recipe_dir/configs/xdr6088-v1.config" .config
# Single-device selection in this 24.10 base uses the OLD-style choice symbol.
grep -qx 'CONFIG_TARGET_mediatek_filogic_DEVICE_tplink_tl-xdr6088=y' .config \
  || { echo 'FAIL: xdr6088 device not selected (old-style symbol)'; exit 1; }

./scripts/feeds update -a
# feeds install -a can fail on unrelated upstream packages; install feed by feed
# and then assert the packages this image actually needs.
feeds_rc=0
while read -r f; do
  ./scripts/feeds install -p "$f" -a || { feeds_rc=1; echo "::warning::feed $f install incomplete"; }
done < <(awk '$1 ~ /^src-/ {print $2}' feeds.conf.default)
for p in package/feeds/luci/luci-base package/feeds/luci/luci-compat \
         package/feeds/luci/luci-lib-jsonc package/feeds/packages/curl; do
  test -e "$p" || { echo "FAIL: critical feed package missing: $p"; exit 1; }
done
echo "feeds install rc=$feeds_rc (critical packages present)"

# Several packages-feed entries carry broken self-dependencies
# (PACKAGE_dnsdist depends on PACKAGE_dnsdist, likewise snort3,
# knot-resolver, openappid). When kconfig parses them during defconfig it
# prints "recursive dependency detected" and then SILENTLY drops unrelated
# symbols -- including our selected target device -- falling back to a
# default device. None of these packages are in this image, so remove their
# feed symlinks before defconfig to get a clean, deterministic config.
for badpkg in dnsdist dnsdist-full snort3 knot-resolver openappid; do
  link="package/feeds/packages/$badpkg"
  if [ -L "$link" ] || [ -e "$link" ]; then
    echo "removing broken-feed package symlink: $link"
    rm -f "$link"
  fi
done

make defconfig

# -------------------------------------------------------------------------
# Device selection is settled by defconfig itself (no sed patching): the
# OLD-style choice symbol is the real switch, and it is present in the
# source config, so defconfig keeps it. We assert BOTH the choice symbol and
# the derived TARGET_PROFILE; if either is wrong, fail in seconds instead of
# wasting a 40-min compile on an empty/wrong image.
#
# NOTE: this base has no `olddefconfig` target (see include/toplevel.mk) and
# sed-editing .config does NOT update auto.conf, so never try to "restore"
# symbols by hand -- fix the source config instead.
# -------------------------------------------------------------------------
TARGET_SYM='CONFIG_TARGET_mediatek_filogic_DEVICE_tplink_tl-xdr6088'
grep -qx "${TARGET_SYM}=y" .config \
  || { echo "FAIL: ${TARGET_SYM} missing after defconfig; no image would be built"; exit 1; }
grep -qx 'CONFIG_TARGET_PROFILE="DEVICE_tplink_tl-xdr6088"' .config \
  || { echo "FAIL: TARGET_PROFILE is not DEVICE_tplink_tl-xdr6088; wrong image would be built"; \
       grep -E '^CONFIG_TARGET_PROFILE=' .config; exit 1; }

echo '=== post-defconfig target selection ==='
grep -E '^CONFIG_TARGET_(mediatek|PROFILE|mediatek_filogic_DEVICE_tplink_tl-xdr6088)' .config | head -20

for sym in \
  CONFIG_KERNEL_DEBUG_INFO_BTF=y \
  CONFIG_KERNEL_DYNAMIC_FTRACE=y \
  CONFIG_PACKAGE_kmod-dummy=y \
  CONFIG_PACKAGE_kmod-netlink-diag=y \
  CONFIG_PACKAGE_kmod-oaf=y \
  CONFIG_PACKAGE_kmod-sched-cake=y \
  CONFIG_PACKAGE_kmod-nfnetlink-queue=y \
  CONFIG_PACKAGE_kmod-nft-queue=y \
  CONFIG_PACKAGE_kmod-sched-bpf=y \
  CONFIG_PACKAGE_luci-app-turboacc-mtk=y \
  CONFIG_PACKAGE_luci-app-turboacc-mtk_INCLUDE_PDNSD=y \
  CONFIG_PACKAGE_pdnsd-alt=y \
  CONFIG_PACKAGE_luci-app-eqos-mtk=y; do
  grep -qx "$sym" .config || { echo "FAIL: $sym dropped by defconfig"; exit 1; }
done
echo '[OK] defconfig + feature assertions passed'
