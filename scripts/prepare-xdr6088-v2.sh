#!/usr/bin/env bash
# XDR6088 V2.0 prepare — run from the root of a freshly cloned
# padavanonly/immortalwrt-mt798x-24.10 @ openwrt-24.10-6.6 (c377f2a9+) tree.
#
# Why V2.0 switches the base back to padavanonly:
#   * HW offload: the chasey 6.6.116 base ships a divergent mtk_hnat stack and
#     enabling "硬件流量卸载" killed the kernel. The 237 tree carries a fixed
#     HNAT/eth driver stack (9999-01..18 + commit c377f2a9 "mediatek: fix hnat
#     and ethernet drivers", 2026-12-17) — the proven-working implementation.
#   * Kernel 6.6.133 (source-newest) instead of 6.6.116.
#   * mt_wifi driver: 7.6.6.1 in-tree + the 2026-12-17 security patch set
#     (025..042), a continuously-maintained driver bundle. The raw 7.6.7.2
#     snapshot (20231229) is only coherent with the chasey warp/conninfra
#     bundle whose offload path crashes, so V2.0 stays on the 237 bundle.
#
# The base already produces TP stock-partition sysupgrade-tar images, so the
# FIT-in-UBI port of V1 is not needed here. What IS still needed:
#   1) rename the DTS "factory" partition label to "Factory" so the closed
#      mt_wifi driver (ra_mtd_read_nm, case-sensitive) reads calibration;
#   2) import OpenAppFilter (absent from this base);
#   3) bake in NTP / offline clock floor / default LAN IP / Chinese LuCI;
#   4) install the V2.0 config and assert every must-have symbol survives.
set -euo pipefail

recipe_dir="${RECIPE_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}"
lan_ip="${LAN_IP:-192.168.1.1}"
echo "== XDR6088 V2.0 prepare (recipe=$recipe_dir) =="

# ------------------------------------------------------------- 1) kernel/DTS
python3 - "$recipe_dir" <<'PY'
import sys, pathlib

recipe = pathlib.Path(sys.argv[1])

# --- kernel version guard: must stay on the newest 6.6 stable of the base ---
kv = pathlib.Path('include/kernel-6.6').read_text(encoding='utf-8')
assert 'LINUX_VERSION-6.6 = .133' in kv, 'kernel 6.6.133 expected (include/kernel-6.6)'
print('[OK] kernel 6.6.133 (source-newest)')

# --- DTS: calibration partition name is case-sensitive for the closed driver ---
p = pathlib.Path('target/linux/mediatek/dts/mt7986a-tplink-tl-xdr-common.dtsi')
s = p.read_text(encoding='utf-8')
assert 'label = "factory";' in s, 'factory label anchor missing'
s = s.replace('label = "factory";', 'label = "Factory";', 1)
# stock TP partition layout must remain untouched
for anchor in ('partition@160000', 'reg = <0x580000 0x7800000>;'):
    assert anchor in s, f'stock partition anchor lost: {anchor}'
p.write_text(s, encoding='utf-8', newline='\n')
print('[OK] DTS factory->Factory (closed-driver calibration read)')

# --- image contract: this base already emits sysupgrade-tar ---
img = pathlib.Path('target/linux/mediatek/image/filogic.mk').read_text(encoding='utf-8')
blk = img[img.find('define Device/tplink_tl-xdr-common'):]
blk = blk[:blk.find('endef')]
assert 'sysupgrade-tar' in blk, 'expected native sysupgrade-tar image for xdr devices'
assert 'KERNEL_IN_UBI' not in blk, 'unexpected FIT-in-UBI image definition'
print('[OK] image format: stock-partition sysupgrade-tar (native)')
PY

# ------------------------------------------------- 2) package import / checks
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
# NOTE: keep the pinned 282ea05 rev (V1-proven); newer revs change package names.
import_tarball destan19/OpenAppFilter 282ea051b10a4c0ffc67037d631793b655c50b9d \
  package 1 oaf open-app-filter luci-app-oaf

# TurboACC-mtk / EqoS-mtk are IN-TREE on this base, already with po/zh_Hans
# (BCP47) translations — no import, no po rename, no duplicate-package
# deletion here (that was a chasey-base workaround). Assert they exist and
# that the Chinese po dirs are present so the UI is never silently English.
for app in luci-app-turboacc-mtk luci-app-eqos-mtk luci-app-mtwifi-cfg; do
  test -f "package/mtk/applications/$app/Makefile" \
    || { echo "FAIL: in-tree MTK LuCI app missing: $app"; exit 1; }
  test -d "package/mtk/applications/$app/po/zh_Hans" \
    || { echo "FAIL: $app has no po/zh_Hans (Chinese UI would break)"; exit 1; }
done
echo '[OK] in-tree MTK LuCI apps + zh_Hans translations'

for p in package/oaf package/open-app-filter package/luci-app-oaf; do
  test -f "$p/Makefile" || { echo "FAIL: imported package missing: $p"; exit 1; }
done
echo '[OK] package imports (OpenAppFilter)'

# ------------------------------------- 3) NTP / clock floor / default LAN IP
build_epoch=$(date -u +%s)
build_stamp=$(date -u '+%Y-%m-%d %H:%M:%S')

if [ -f package/base-files/files/bin/config_generate ]; then
  sed -i -e "s/192\.168\.[0-9]\+\.1/${lan_ip}/g" -e "s/10\.0\.1\.1/${lan_ip}/g" \
    package/base-files/files/bin/config_generate
fi

mkdir -p files/etc/uci-defaults files/etc/init.d files/etc/rc.d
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
echo "[OK] NTP + clock floor (build epoch $build_epoch) + LAN $lan_ip"

# --------------------------------------------------------- 4) config + asserts
cp "$recipe_dir/configs/xdr6088-v2.config" .config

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

# Several packages-feed entries carry broken self-dependencies (dnsdist,
# snort3, knot-resolver, openappid). When kconfig parses them during
# defconfig it prints "recursive dependency detected" and then SILENTLY drops
# unrelated symbols -- including our selected target device. None of them are
# in this image; remove their feed symlinks before defconfig.
for badpkg in dnsdist dnsdist-full snort3 knot-resolver openappid; do
  link="package/feeds/packages/$badpkg"
  if [ -L "$link" ] || [ -e "$link" ]; then
    echo "removing broken-feed package symlink: $link"
    rm -f "$link"
  fi
done

make defconfig

# This base keeps TARGET_MULTI_PROFILE=y, so the NEW-style device symbol is
# the real switch here (unlike the chasey base, which needed the old-style
# choice symbol). Assert it; fail in seconds instead of wasting a build.
DEV_SYM='CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_tplink_tl-xdr6088'
grep -qx "${DEV_SYM}=y" .config \
  || { echo "FAIL: ${DEV_SYM} missing after defconfig; no image would be built"; exit 1; }

echo '=== post-defconfig target selection ==='
grep -E '^CONFIG_TARGET_(mediatek|DEVICE_mediatek_filogic_DEVICE_tplink)' .config | head -10

# Hardware offload contract: the HNAT stack must be selected, or the
# "硬件流量卸载" toggle has nothing to drive.
for sym in \
  CONFIG_KERNEL_DEBUG_INFO_BTF=y \
  CONFIG_KERNEL_DEBUG_INFO_BTF_MODULES=y \
  CONFIG_KERNEL_DYNAMIC_FTRACE=y \
  CONFIG_PACKAGE_kmod-mediatek_hnat=y \
  CONFIG_PACKAGE_kmod-warp=y \
  CONFIG_PACKAGE_kmod-mt_wifi=y \
  CONFIG_MTK_WHNAT_SUPPORT=m \
  CONFIG_PACKAGE_kmod-dummy=y \
  CONFIG_PACKAGE_kmod-netlink-diag=y \
  CONFIG_PACKAGE_kmod-oaf=y \
  CONFIG_PACKAGE_kmod-sched-cake=y \
  CONFIG_PACKAGE_kmod-nfnetlink-queue=y \
  CONFIG_PACKAGE_kmod-nft-queue=y \
  CONFIG_PACKAGE_kmod-sched-bpf=y \
  CONFIG_PACKAGE_luci-app-turboacc-mtk=y \
  CONFIG_PACKAGE_luci-app-eqos-mtk=y \
  CONFIG_PACKAGE_luci-i18n-turboacc-mtk-zh-cn=y \
  CONFIG_PACKAGE_luci-i18n-eqos-mtk-zh-cn=y \
  CONFIG_PACKAGE_luci-i18n-mtwifi-cfg-zh-cn=y; do
  grep -qx "$sym" .config || { echo "FAIL: $sym dropped by defconfig"; exit 1; }
done
echo '[OK] defconfig + feature assertions passed'
