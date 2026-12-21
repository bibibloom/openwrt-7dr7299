#!/usr/bin/env bash
# XDR6088 V3.0 recipe application.
# Run with working-directory = OpenWrt source tree (padavanonly
# openwrt-24.10-6.6 pinned by the workflow). Env:
#   RECIPE_DIR - path to this recipe checkout
#   LAN_IP     - LAN address to preset (default 192.168.1.1)
set -euo pipefail

RECIPE_DIR="${RECIPE_DIR:?RECIPE_DIR must be set}"
LAN_IP="${LAN_IP:-192.168.1.1}"
OAF_REV="282ea051b10a4c0ffc67037d631793b655c50b9d"   # destan19/OpenAppFilter master 2026-12-02, pinned

echo "== 1. Clone OpenAppFilter @ pin =="
rm -rf package/OpenAppFilter
git init -q package/OpenAppFilter
git -C package/OpenAppFilter remote add origin https://github.com/destan19/OpenAppFilter.git
git -C package/OpenAppFilter fetch -q --depth=1 origin "$OAF_REV"
git -C package/OpenAppFilter checkout -q --detach FETCH_HEAD
rm -rf package/OpenAppFilter/.git
ls package/OpenAppFilter
test -f package/OpenAppFilter/oaf/Makefile
test -f package/OpenAppFilter/open-app-filter/Makefile
test -f package/OpenAppFilter/luci-app-oaf/Makefile

echo "== 2. Feeds =="
./scripts/feeds update -a
./scripts/feeds install -a

echo "== 3. Rootfs overlay: NTP + LAN preset =="
mkdir -p files/etc/uci-defaults
cat > files/etc/uci-defaults/99-xdr6088 <<EOF
#!/bin/sh
uci -q batch <<'UCI'
set system.@system[0].timezone='CST-8'
set system.@system[0].zonename='Asia/Shanghai'
delete system.ntp.server
add_list system.ntp.server='ntp.aliyun.com'
add_list system.ntp.server='time.cloudflare.com'
set system.ntp.enabled='1'
set system.ntp.enable_server='1'
set network.lan.ipaddr='${LAN_IP}'
commit
UCI
EOF

echo "== 4. Config =="
cp "$RECIPE_DIR/configs/xdr6088-v3.config" .config
make defconfig

echo "== 5. Assertions (fail fast before a 90-min build) =="
while IFS= read -r sym; do
    grep -qx "$sym" .config || { echo "ASSERTION FAILED: missing $sym"; exit 1; }
done <<'EOF'
CONFIG_TARGET_DEVICE_mediatek_filogic_DEVICE_tplink_tl-xdr6088=y
CONFIG_PACKAGE_kmod-dummy=y
CONFIG_PACKAGE_kmod-mediatek_hnat=y
CONFIG_PACKAGE_kmod-mt_wifi=y
CONFIG_PACKAGE_kmod-warp=y
CONFIG_PACKAGE_luci-app-turboacc-mtk=y
CONFIG_PACKAGE_luci-app-eqos-mtk=y
CONFIG_PACKAGE_kmod-oaf=y
CONFIG_PACKAGE_appfilter=m
CONFIG_PACKAGE_luci-app-oaf=m
CONFIG_PACKAGE_sqm-scripts=y
CONFIG_PACKAGE_luci-app-sqm=y
CONFIG_PACKAGE_kmod-sched-cake=y
CONFIG_PACKAGE_ip-full=y
CONFIG_PACKAGE_libcurl=y
CONFIG_PACKAGE_libsqlite3=y
CONFIG_PACKAGE_luci-compat=y
CONFIG_PACKAGE_luci-lib-jsonc=y
CONFIG_KERNEL_DEBUG_INFO_BTF=y
CONFIG_KERNEL_DYNAMIC_FTRACE=y
EOF
echo "All config assertions passed."
