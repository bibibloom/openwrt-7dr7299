#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
base=dca94685cd73309b9902b1976aab4b2deccf86eb
board_source=1d585dc90248b09ff61358e504edf2a302d3493a
switch_source=d72da634462e60f63b7391e3bea867bfdae6f4a8
upstream=https://raw.githubusercontent.com/coolsnowwolf/lede
old_board_source=30fbc1d6deba23c0e850185021e9ee42214925eb
old_upstream=https://raw.githubusercontent.com/padavanonly/immortalwrt-mt798x-6.6
soc=target/linux/mediatek
board=tplink,tl-7dr7299-v1
lan_ip="${LAN_IP:-192.168.6.1}"

if [[ $(git rev-parse HEAD) != "$base" ]]; then
  echo "Run this script from the pinned 25.12 Wi-Fi 7 source tree ($base)" >&2
  exit 1
fi

fetch_file() {
  local source=$1 revision=$2 path=$3
  mkdir -p "$(dirname "$path")"
  # Explicit timeouts: without them a stalled connection hangs the whole
  # build step silently (seen on run 48835587196).
  curl -fsSL --retry 3 --connect-timeout 15 --max-time 300 \
    "$source/$revision/$path" -o "$path.tmp"
  mv "$path.tmp" "$path"
}

# Keep the PHY driver known to the 6.6 profile. The 6.12 tree's RTL8261N
# driver matches a different PHY ID from the board's RTL8261D.
board_dts="$soc/dts/mt7988a-tplink-tl-7dr7299-v1.dts"
fetch_file "$upstream" "$board_source" "$board_dts"
sed -i 's/label = "factory";/label = "Factory";/' "$board_dts"
fetch_file "$upstream" "$board_source" "$soc/patches-6.12/738-net-phy-reset-before-reading-id-when-requested.patch"
fetch_file "$upstream" "$switch_source" package/kernel/rtl837x-dsa/Makefile
fetch_file "$upstream" "$switch_source" package/kernel/rtl837x-dsa/patches/001-guard-optional-mxl862xx-tag-protocol.patch
sed 's/\r$//' "$project/patches/6.12/rtl837x-phylink-get-state.patch" \
  > package/kernel/rtl837x-dsa/patches/002-phylink-get-state.patch
fetch_file "$old_upstream" "$old_board_source" package/kernel/rtl8261d/Makefile

# V8-Lzma: switch the shared TP-Link 7DR image recipe from gzip to LZMA.
# The 7DR7299 device inherits this recipe, so its FIT kernel node changes from
# compression = "gzip" to compression = "lzma" without touching the DTS.
# Guard on a marker unique to the tplink_tl-7dr-common recipe (the generic
# 'KERNEL := kernel-bin | lzma' line already exists for other devices in the
# lede base, so it cannot be used to detect whether the patch was applied).
# The BTF+OAF-only variant (V7 kernel, stock gzip FIT) builds with SKIP_LZMA=1.
if [[ "${SKIP_LZMA:-0}" == 1 ]]; then
  echo "SKIP_LZMA=1: keeping the stock gzip FIT kernel compression (V7 recipe)"
else
  if ! grep -q 'fit lzma $$(KDIR)/image-$$(firstword $$(DEVICE_DTS)).dtb external-with-rootfs' "$soc/image/filogic.mk"; then
    patch -p1 --forward < "$project/patches/6.12/v8-lzma-kernel-compression.patch"
  fi
  grep -q 'KERNEL := kernel-bin | lzma' "$soc/image/filogic.mk"
  grep -q 'fit lzma $$(KDIR)/image-$$(firstword $$(DEVICE_DTS)).dtb external-with-rootfs' "$soc/image/filogic.mk"
fi

# V9.6: kernel 6.12.116 -> 6.12.118 (chasey-dev 4a0c682e4825 + 8d054d984a54).
# The pinned 25.12 base ships 6.12.116; apply the exact upstream bump's
# refreshed generic/mediatek patches from our local mirror (no runtime network
# dependency), then remove the three patches upstream 6.12.117 already carries
# (743-06, 743-07 mt7530 backports per MediaTek 0c76da9e, and the mt7986 timer
# DTS fix). Everything else in the pinned tree stays byte-identical.
V96_KMIRROR="$project/patches/6.12/kernel-6.12.118"
test -d "$V96_KMIRROR/target/linux/generic" \
  || { echo "FAIL: V9.6 kernel mirror missing"; exit 1; }
while IFS= read -r rel; do
  [[ -n "$rel" ]] || continue
  test -s "$V96_KMIRROR/$rel" \
    || { echo "FAIL: V9.6 mirror missing $rel"; exit 1; }
  cp "$V96_KMIRROR/$rel" "$rel"
done < <(grep -v '^#' "$project/patches/6.12/v96-kernel-6.12.118-sync.txt" | grep -v '^[[:space:]]*$')
while IFS= read -r rel; do
  [[ -n "$rel" ]] || continue
  rm -f "$rel"
done < <(grep -v '^#' "$project/patches/6.12/v96-kernel-6.12.118-remove.txt" | grep -v '^[[:space:]]*$')
grep -q '^LINUX_VERSION-6.12 = .118$' target/linux/generic/kernel-6.12 \
  || { echo "FAIL: kernel version is not 6.12.118"; exit 1; }
grep -q '^LINUX_KERNEL_HASH-6.12.118 = 08308460320e852ac0745b2be3c7ae1cd81bdad713506ed7d817ba1ec9e1a5a5$' \
  target/linux/generic/kernel-6.12 \
  || { echo "FAIL: 6.12.118 kernel hash drift"; exit 1; }
# V9.6 (rebase 999-backport-03): Linux 6.12.117 reworked mtk_pcs_lynxi_get_state()
# to check regmap_read() return values, so the stock 6.14 neg_mode backport hunk
# no longer matches pcs-mtk-lynxi.c.  Rebased onto the new context (keeps the
# neg_mode argument so the 999-backport-01..05 phylink neg_mode series still
# compiles against 6.12.118).
BAD03="$soc/patches-6.12/999-backport-03-v6.14-net-phylink-pass-neg_mode-into-c22-state-decoder.patch"
sed 's/\r$//' "$project/patches/6.12/999-backport-03-v6.14-net-phylink-pass-neg_mode-into-c22-state-decoder.patch" \
  > "$BAD03"
grep -q 'phylink_mii_c22_pcs_decode_state(state, neg_mode,' "$BAD03" \
  || { echo "FAIL: 999-backport-03 rebase missing neg_mode call"; exit 1; }
grep -q 'bmsr, FIELD_GET(SGMII_LPA, adv)' "$BAD03" \
  || { echo "FAIL: 999-backport-03 rebase missing 750 workaround bmsr context"; exit 1; }
# V9.6 (rebase 999-pcs-03): 6.12.117 + 750 workaround reworked
# mtk_pcs_lynxi_get_state(); the stock 999-pcs-03 hunk no longer matches.
# Rebased onto the 999-backport-03 context (keeps the if-regmap check, drops
# the 2500BaseX branch, feeds FIELD_GET(SGMII_BMSR, bm) to the neg_mode
# decoder; also fixes the upstream state.link -> state->link typo).
PCS03="$soc/patches-6.12/999-pcs-03-mtk-lynxi-add-autoneg-off.patch"
sed 's/\r$//' "$project/patches/6.12/999-pcs-03-mtk-lynxi-add-autoneg-off.patch" \
  > "$PCS03"
grep -q 'unsigned int bm, adv;' "$PCS03" \
  || { echo "FAIL: 999-pcs-03 rebase missing bmsr-variable drop"; exit 1; }
grep -q 'FIELD_GET(SGMII_BMSR, bm)' "$PCS03" \
  || { echo "FAIL: 999-pcs-03 rebase missing FIELD_GET(SGMII_BMSR, bm)"; exit 1; }
# V9.6 (fix 999-pcs-07): the upstream link_poll patch moves the old
# get_state() regmap_read error path (state->link = false;) into the new
# value-typed mtk_pcs_lynxi_update_state(), which fails to compile
# ("invalid type argument of '->'"). Fix that line to state.link = false;.
PCS07="$soc/patches-6.12/999-pcs-07-mtk-lynxi-add-link_poll-mechanism.patch"
sed 's/\r$//' "$project/patches/6.12/999-pcs-07-mtk-lynxi-add-link_poll-mechanism.patch" \
  > "$PCS07"
grep -Eq '^\+[[:space:]]+state\.link = false;$' "$PCS07" \
  || { echo "FAIL: 999-pcs-07 fix missing state.link = false;"; exit 1; }
# V9.6 (983e81b9): MediaTek [HIGH] v2 of 999-eth-48 swaps mtk_pse_gdm_enable()
# and mtk_poll_mac123_idle() so PSE_OQ stops taking new packets while XGMAC
# drains remaining ones on MAC link-down (MT7988).
sed 's/\r$//' "$project/patches/6.12/999-eth-48-v2-pse-port-link-983e81b9.patch" \
  > "$soc/patches-6.12/999-eth-48-mtk_eth_soc-add-PSE-port-link-handling-for-MAC-ports.patch"
grep -q '^v2: Swap the call order of mtk_pse_gdm_enable()' \
  "$soc/patches-6.12/999-eth-48-mtk_eth_soc-add-PSE-port-link-handling-for-MAC-ports.patch" \
  || { echo "FAIL: 999-eth-48 v2 (983e81b9) not applied"; exit 1; }
echo "V9.6: kernel 6.12.118 + 999-eth-48 v2 (983e81b9) installed"

# V9.4: kernel + package source fixes.
# 1) 999-ppe-46: refuse nft flowtable hw offload while the vendor mtkhnat
#    driver owns the PPE. Without it, selecting 硬件流量分载 (fw4
#    flow_offloading_hw) oopses in mtk_flow_offload_replace and the box
#    reboots (ramoops: workqueue nf_ft_offload_add, fatal exception on
#    MT7988); with it fw4 applies cleanly, the flowtable falls back to its
#    software path and HNAT keeps doing the real hw acceleration.
# 2) 110: libiwinfo per-wiphy regdom query so 2.4G/5G each display their own
#    country code instead of the merged kernel global regdom ("98").
KPATCH="target/linux/mediatek/patches-6.12"
test -d "$KPATCH" || { echo "FAIL: $KPATCH missing"; exit 1; }
ls "$KPATCH" | grep -q '^999-ppe-45' \
  || { echo "FAIL: base 999-ppe-45 missing (sort-order anchor)"; exit 1; }
sed 's/\r$//' "$project/patches/6.12/999-ppe-46-mtk_ppe-offload-refuse-hw-offload-when-mtkhnat-active.patch" \
  > "$KPATCH/999-ppe-46-mtk_ppe-offload-refuse-hw-offload-when-mtkhnat-active.patch"
grep -q 'mtk_flow_hnat_enabled' "$KPATCH/999-ppe-46-mtk_ppe-offload-refuse-hw-offload-when-mtkhnat-active.patch" \
  || { echo "FAIL: 999-ppe-46 content broken"; exit 1; }

# V9.7: scope driver regulatory hints to their own wiphy (XDR6088 OSAL
# "only follow rules from user" policy in mt_osal_cfg80211.c).  Driver hints
# from CFG80211OS_RegHint() and OSAL mt_cfg80211_sup_band_reinit() update
# wiphy->regd only; hostapd's USER request remains the sole global regdom
# authority, so regdom_intersect() never produces alpha2 "98" and per-band
# DAT channel/power capability is preserved.  Paired with 059-keep-*.patch.
GHACK="target/linux/generic/hack-6.12"
test -d "$GHACK" || { echo "FAIL: $GHACK missing"; exit 1; }
GREG="$GHACK/999-cfg80211-driver-hint-per-wiphy-only.patch"
sed 's/\r$//' "$project/patches/6.12/999-cfg80211-driver-hint-per-wiphy-only.patch" \
  > "$GREG"
grep -q 'driver_request->intersect = false;' "$GREG" \
  || { echo "FAIL: 999-cfg80211-driver-hint content broken"; exit 1; }
grep -q 'return -EALREADY;' "$GREG" \
  || { echo "FAIL: 999-cfg80211-driver-hint global guard missing"; exit 1; }

# V9.5: two official MediaTek HNAT fixes for the 6.12 mtk_hnat driver source
# (target/linux/mediatek/files-6.12/drivers/net/ethernet/mediatek/mtk_hnat).
# Both apply with --fuzz=0 to the pinned base in upstream commit order:
# 1) 73c90fec: WiFi TID follows DSCP change of bound flow (re-learn WiFi
#    entry + PPPoE/NAT66/DS-Lite/MAP-E/6RD/464XLAT DSCP updates).
# 2) 80305a5a: per-PPE foe_bind_bitmap[] for entry_delete_by_mac(), cutting
#    FT roaming control-plane cleanup from ~11-15ms full-FOE scan to bitmap
#    iteration (MT7988A, kernel 6.12).
HNAT_SRC="target/linux/mediatek/files-6.12"
test -f "$HNAT_SRC/drivers/net/ethernet/mediatek/mtk_hnat/hnat_nf_hook.c" \
  || { echo "FAIL: mtk_hnat driver source missing"; exit 1; }
sed 's/\r$//' "$project/patches/6.12/hnat-wifi-tid-dscp-73c90fec.patch" \
  | patch -p1 -d "$HNAT_SRC" --forward --fuzz=0
sed 's/\r$//' "$project/patches/6.12/hnat-ft-roaming-bind-bitmap-80305a5a.patch" \
  | patch -p1 -d "$HNAT_SRC" --forward --fuzz=0
grep -q 'bool relearn;' "$HNAT_SRC/drivers/net/ethernet/mediatek/mtk_hnat/hnat_nf_hook.c" \
  || { echo "FAIL: HNAT DSCP/TID fix not applied"; exit 1; }
grep -q 'foe_bind_bitmap_set' "$HNAT_SRC/drivers/net/ethernet/mediatek/mtk_hnat/hnat.c" \
  || { echo "FAIL: HNAT FT roaming bitmap fix not applied"; exit 1; }
echo "V9.5: HNAT WiFi DSCP/TID + FT roaming bind bitmap applied"

# V9.6 (4ee9f964): MediaTek HNAT hook register/unregister RCU protection.
# hook_toggle is switched with WRITE_ONCE/READ_ONCE and synchronize_net() is
# issued before post-routing hooks bind or BIND entries are flushed, so packets
# that passed before the pre-routing hooks went live cannot bind to a wrong PPE
# port during HNAT enable/disable (critical with HNAT on by default).
sed 's/\r$//' "$project/patches/6.12/hnat-hook-rcu-protection-4ee9f964.patch" \
  | patch -p1 -d "$HNAT_SRC" --forward --fuzz=0
grep -q 'WRITE_ONCE(hook_toggle, 1);' "$HNAT_SRC/drivers/net/ethernet/mediatek/mtk_hnat/hnat.c" \
  || { echo "FAIL: HNAT hook RCU protection not applied to hnat.c"; exit 1; }
grep -q 'READ_ONCE(hook_toggle)' "$HNAT_SRC/drivers/net/ethernet/mediatek/mtk_hnat/hnat_nf_hook.c" \
  || { echo "FAIL: HNAT hook RCU protection not applied to hnat_nf_hook.c"; exit 1; }
echo "V9.6: HNAT hook register/unregister RCU protection applied"

# V9.5: dropbear CVE-2026-146431 ECDSA timing side-channel backport (three
# patches from chasey-dev 6b6cb497, for the pinned dropbear 2025.89).
# Guard the version so a future upgrade to 2026.95 (which already includes
# these fixes) can never apply them twice.
DBP="package/network/services/dropbear/patches"
grep -q 'PKG_VERSION:=2025.89' package/network/services/dropbear/Makefile \
  || { echo "FAIL: dropbear version is not 2025.89; review CVE backport"; exit 1; }
test -d "$DBP" || { echo "FAIL: $DBP missing"; exit 1; }
for p in 920-bignum-add-m_mp_burn.patch \
         921-libtomcrypt-avoid-timing-leakage-in-ltc_ecc_mulmod_timing.patch \
         922-ecdsa-apply-randomisation-to-ecdsa-signing.patch; do
  sed 's/\r$//' "$project/patches/dropbear/$p" > "$DBP/$p"
  grep -q '^diff --git' "$DBP/$p" || { echo "FAIL: dropbear patch broken: $p"; exit 1; }
done
echo "V9.5: dropbear CVE-2026-146431 ECDSA timing backport installed"

sed 's/\r$//' "$project/patches/6.12/110-nl80211-get-country-per-wiphy.patch" \
  > package/network/utils/iwinfo/patches/110-nl80211-get-country-per-wiphy.patch
test -s package/network/utils/iwinfo/patches/110-nl80211-get-country-per-wiphy.patch \
  || { echo "FAIL: iwinfo 110 patch missing"; exit 1; }
grep -q 'nl80211_get_wiphy_cb' package/network/utils/iwinfo/patches/110-nl80211-get-country-per-wiphy.patch \
  || { echo "FAIL: iwinfo 110 patch content broken"; exit 1; }

# V9.4: wifi-scripts ucode iwinfo get_country per-wiphy (same logic as the
# libiwinfo patch; keeps CLI/ucode consumers consistent with LuCI).
IWUC="package/network/config/wifi-scripts/files-ucode/usr/share/ucode/iwinfo.uc"
test -f "$IWUC" || { echo "FAIL: $IWUC missing"; exit 1; }
cp "$project/overlay/iwinfo-per-phy-country/iwinfo.uc" "$IWUC"
grep -q 'NL80211_CMD_GET_INTERFACE' "$IWUC" \
  || { echo "FAIL: iwinfo.uc overlay broken"; exit 1; }

# V9.4/V9.5: firewall4 userspace half of the hw-offload guard (015).  999-ppe-46
# keeps the kernel from oopsing if a "flags offload" flowtable ever reaches
# mtk_ppe; this patch stops fw4 from generating that rule while HNAT is live
# (resolve_hw_offload_devices() sees /sys/kernel/debug/hnat and drops
# flow_offloading_hw to the software path).  HNAT (mtkhnat.ko + WHNAT) keeps
# doing the real hardware acceleration, and cold boots no longer freeze.
# DO NOT patch LuCI's zones.js: on this 25.12 LuCI uci.js has no commit()
# and the global L has no reload(), so a zones.js patch calling them throws
# and aborts Map.save() (no "等待配置应用" dialog; the offload option snaps
# back to "无" after reload).
FW4P="package/network/config/firewall4/patches"
test -d "$FW4P" || { echo "FAIL: $FW4P missing"; exit 1; }
sed 's/\r$//' "$project/patches/firewall4/015-7dr7299-firewall4-hnat-guard.patch" \
  > "$FW4P/015-7dr7299-firewall4-hnat-guard.patch"
grep -q 'MTK HNAT is active' "$FW4P/015-7dr7299-firewall4-hnat-guard.patch" \
  || { echo "FAIL: 015 fw4 HNAT guard content broken"; exit 1; }
echo "V9.4/V9.5 kernel + firewall4 HNAT guards, iwinfo per-wiphy country installed"

# Silence the MT7992 closed driver's "frame len check error" kern.err spam:
# move the MTK OUI check ahead of the strict DABS length check so non-MTK
# vendor action frames are dropped silently (see patches/mtwifi/).
install -d package/mtk/drivers/mt_wifi7/patches
sed 's/\r$//' \
  "$project/patches/mtwifi/fix-qos-peer-vendor-spec-action-frame-check.patch" \
  > package/mtk/drivers/mt_wifi7/patches/027-fix-qos-peer-vendor-spec-action-frame-check.patch

# Upstream chasey-dev fixes not present in the pinned 25.12-dev-wifi7 base:
# - stale cached TX power after firmware reports a power reduction
# - probe requests dropped when a client puts vendor IEs before the SSID IE
# V9.2 batch (030-051): security/sanity hardening backported from chasey-dev
# 25.12 branch (upstream 037-041 + 042-064 subset), each rebased onto
# mt7993_20250613-415824 (no embedded/ layer, MLO peer table). The whole
# 51-patch sequence was verified to apply cleanly (fuzz<=2, zero .rej) on a
# fresh extract of the pinned tarball. Skipped upstream patches overlap our
# 011/012 OWE fixes or reference code paths that do not exist in this tree.
# V9.5 (060): PMF robust action category MSB bypass fix (SAEnguine disclosure
# 2026-12-12, issue 8) - mask category & 0x7f in PMF_RobustFrameClassify to
# match APMsgTypeSubst, plus truncated-frame bounds check (upstream 053).
# V9.9 (061): 2.4G 40MHz-intolerant is kept per-STA (matches XDR6088 7.6.7.3);
# stop lifting it into CommonCfg.bForty_Mhz_Intolerant, and log STA MAC +
# entry/anySta/global flags on association for field diagnosis.
for p in \
  028-fix-stale-tx-power-report.patch \
  029-fix-PeerProbeReqSanity.patch \
  030-fix-fortify-warning-3-sta-sanity-memmove-overflo.patch \
  031-fix-rrm-snprintf-read-overflow-adapted-neighbor-.patch \
  032-fix-predictable-key-material-adapted-bn_lib.c-cl.patch \
  033-fix-premature-four-way-handshake.patch \
  034-fix-ap-association-state-on-rejection-partial-AK.patch \
  035-fix-eapol-key-dispatch-and-request-validation-ad.patch \
  036-fix-rx-fragment-buffer-lifetime-adapted-TKIP-pat.patch \
  037-fix-ft-event-and-rsn-lengths-adapted-ap_ftkd-all.patch \
  038-fix-wnm-notification-interface-adapted-notify-lo.patch \
  039-fix-four-address-peer-learning-adapted-ARP-Proto.patch \
  040-fix-ap-broadcast-isolation.patch \
  041-fix-pmf-action-category-handling-adapted-MSB-mas.patch \
  042-fix-pmf-session-teardown-on-auth-adapted-SAQuery.patch \
  043-fix-sae-instance-cleanup.patch \
  044-fix-iapp-update-before-port-authorization.patch \
  045-fix-channel-switch-wrapper-parsing.patch \
  046-fix-gas-request-validation-and-peer-setup-adapte.patch \
  047-fix-gas-initial-response-size.patch \
  048-fix-rrm-neighbor-request-lengths-adapted-full-sa.patch \
  049-fix-wnm-action-validation-adapted-element-bounds.patch \
  050-fix-wnm-and-gas-event-allocation-adapted-btm_req.patch \
  051-fix-sae-authentication-failure-notification.patch \
  052-fix-a4-port-check-and-pmf-auth-port-state.patch \
  053-fix-sae-cleanup-placement-and-pmf-auth-api.patch \
  054-fix-sae-removable-call-tree-idioms.patch \
  055-sae-removable-guard-cfg80211.patch \
  056-fix-wnm-btm-req-length-check-placement.patch \
  057-fix-rrm-nr-rsp-buf-check-placement.patch \
  058-fix-rrm-sanity-invalid-msglen-return.patch \
  059-keep-cfg80211-os-reg-hint-per-wiphy.patch \
  060-fix-pmf-robust-category-msb-bypass.patch \
  061-2g-40mhz-intolerant-per-sta-and-assoc-log.patch; do
  sed 's/\r$//' "$project/patches/mtwifi/$p" \
    > "package/mtk/drivers/mt_wifi7/patches/$p"
done

# mtwifi-cfg-ucode: keep the pinned package (v4, mt799x/MLO aware) by default.
# DO NOT replace it with the upstream mt798x v3 tree: run 49125889784 proved
# that whole-directory overlay breaks WiFi on this board (mtwifi-cfg-ucode
# went 4-r1 -> 3-r1 and the local hostapd/MLO integration was dropped).
# The upstream "quick settings via iwpriv" fix belongs to the v3 code path and
# has no equivalent in v4; v4 already avoids whole-card reloads here.
cfg_dir=package/mtk/applications/mtwifi-cfg-ucode
if [[ "${CFG_UCODE_UPSTREAM_OVERLAY:-0}" == 1 ]]; then
  echo "WARNING: upstream v3 cfg-ucode overlay enabled (known to break 7DR7299 WiFi)"
  while IFS= read -r rel; do
    [[ -n $rel ]] && rm -f "$cfg_dir/$rel"
  done < "$project/overlay/mtwifi-cfg-ucode.stale-files"
  cp -a "$project/overlay/mtwifi-cfg-ucode/." "$cfg_dir/"
  test -f "$cfg_dir/files/usr/share/ucode/mtwifi/quick_settings.uc"
  grep -q 'quick_settings' "$cfg_dir/files/usr/share/ucode/mtwifi/config.uc"
elif [[ "${CFG_UCODE_DAT_FALLBACK:-0}" == 1 ]]; then
  # Minimal port of the upstream "DAT write failure" fix into v4's own setup():
  # if merge/commit fails, restore the vifs we took down instead of leaving
  # the radio configured from a half-written profile. Idempotent.
  python3 - "$cfg_dir/files/usr/share/ucode/mtwifi/config.uc" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text()
old = """\tctx.merge(dat_update.values);
\tctx.commit();
\tctx.close();
\tsystem("sync");

\tif (!cur_vif_inited)
\t\tdriver.init_main_vif(cur_dev.main_ifname);

\treturn true;
"""
new = """\t// Upstream fix: a failed DAT write must not leave the vifs down with a
\t// half-written profile. Bring them back on the existing DAT and report
\t// the failure to netifd instead of returning success.
\tlet saved = ctx.merge(dat_update.values) && ctx.commit();
\tctx.close();
\tsystem("sync");

\tif (!saved) {
\t\tlog.error(`[Main] Could not save wireless profile ${cur_dev.profile_path}; restoring vifs with existing DAT`);
\t\tfor (let vif in vifs) driver.ifup(vif);
\t}

\tif (!cur_vif_inited)
\t\tdriver.init_main_vif(cur_dev.main_ifname);

\treturn saved;
"""
if new in s:
    pass
elif old not in s:
    raise SystemExit("v4 config.uc DAT commit block not found - refusing to patch")
else:
    p.write_text(s.replace(old, new, 1))
PY
  grep -q 'Could not save wireless profile' "$cfg_dir/files/usr/share/ucode/mtwifi/config.uc"
else
  echo "Keeping pinned mtwifi-cfg-ucode v4 (known-good WiFi scripts)"
fi

# V8: OpenAppFilter. Pin the upstream commit so rebuilds stay reproducible.
# The source tree is needed for kmod-oaf, which is built into the image
# (vermagic constraint). The userspace packages appfilter + luci-app-oaf are
# selected as =m in .config: OpenWrt builds standalone .apk files for them but
# does not install them into rootfs, and the workflow ships those .apk as
# Release attachments. With no userspace plugin, oaf.ko stays unloaded at boot
# and HNAT is not disabled until the user installs/enables OAF.
oaf_rev=282ea051b10a4c0ffc67037d631793b655c50b9d
if [[ ! -d package/OpenAppFilter/.git ]]; then
  git clone --depth=1 https://github.com/destan19/OpenAppFilter.git package/OpenAppFilter
fi
git -C package/OpenAppFilter fetch --depth=1 origin "$oaf_rev"
git -C package/OpenAppFilter checkout --detach FETCH_HEAD

BOARD="$board" SOC="$soc" python3 - <<'PY'
import os
from pathlib import Path

board = os.environ["BOARD"]
soc = Path(os.environ["SOC"])


def insert_before(path, anchor, addition, count=1):
    content = path.read_text()
    if addition in content:
        return
    if content.count(anchor) != count:
        raise SystemExit(f"Expected {count} occurrences of the board insertion point in {path}")
    path.write_text(content.replace(anchor, addition + anchor))


insert_before(
    soc / "image/filogic.mk",
    "define Device/tplink_tl-7dr7230-v1\n",
    r"""define Device/tplink_tl-7dr7299-v1
  DEVICE_MODEL := TL-7DR7299
  DEVICE_VARIANT := v1
  DEVICE_DTS := mt7988a-tplink-tl-7dr7299-v1
  $(call Device/tplink_tl-7dr-common)
  DEVICE_DTS_LOADADDR := 0x47f00000
  KERNEL_LOADADDR := 0x48000000
  DEVICE_PACKAGES += kmod-dsa-rtl837x kmod-phy-rtl8261d kmod-sfp kmod-usb3 mt7988-wo-firmware
  ARTIFACTS :=
endef
TARGET_DEVICES += tplink_tl-7dr7299-v1

""",
)
board_files = soc / "filogic/base-files"
group = "\ttplink,tl-7dr7230-v1|\\\n"
insert_before(
    board_files / "etc/board.d/02_network",
    group,
    f'\t{board})\n\t\tucidef_set_interfaces_lan_wan "lan1 lan2 lan3 lan4 lan5 lan6 sfp" "eth1"\n\t\t;;\n',
)
insert_before(board_files / "lib/upgrade/platform.sh", group, f"\t{board}|\\\n", count=2)
PY

# Default LAN address (also patch config_generate so the fallback matches).
if [[ -f package/base-files/files/bin/config_generate ]]; then
  sed -i -e "s/192\.168\.[0-9]\+\.1/${lan_ip}/g" -e "s/10\.0\.1\.1/${lan_ip}/g" \
    package/base-files/files/bin/config_generate
fi

# Avoid setting a shared root password in the public preview image.
mkdir -p files/etc/uci-defaults
cat > files/etc/uci-defaults/99-7dr7299-settings <<EOF
#!/bin/sh
uci -q delete network.lan.ipaddr
uci add_list network.lan.ipaddr='${lan_ip}/24'
uci commit network
uci set luci.main.lang='zh_cn'
uci set luci.main.mediaurlbase='/luci-static/bootstrap'
uci commit luci
exit 0
EOF
chmod 0755 files/etc/uci-defaults/99-7dr7299-settings

# V9: preconfigure a reachable NTP server. A freshly flashed image has no RTC
# battery, so its clock starts at build/epoch time; apk then rejects HTTPS feeds
# with "certificate is not yet valid" (apk update exit 7). The stock pool.ntp.org
# servers are often unreachable from CN, so pin aliyun + cloudflare and make sure
# sysntpd is enabled. UDP/123 needs no certificate, so the clock converges on
# first boot before the user installs packages.
cat > files/etc/uci-defaults/96-7dr7299-ntp-feed.sh <<'EOF'
#!/bin/sh
uci -q delete system.ntp.server
uci add_list system.ntp.server='ntp.aliyun.com'
uci add_list system.ntp.server='time.cloudflare.com'
uci set system.ntp.enabled='1'
uci commit system

# Preconfigure the daeuniverse apk feed for honk userspace. Path is hardcoded
# to 25.12: DISTRIB_RELEASE is 25.12-SNAPSHOT and `cut -d. -f1-2` yields the
# wrong 25.12-SNAPSHOT (404). Only the packages feed is added; the daeuniverse
# kmods feed is NOT used because its vermagic does not match this kernel.
mkdir -p /etc/apk/repositories.d /etc/apk/keys
cat > /etc/apk/repositories.d/daeuniverse.list <<'FEED'
@daeuniverse https://openwrt.daeuniverse.org/25.12/packages/aarch64_cortex-a53/packages.adb
FEED
exit 0
EOF
chmod 0755 files/etc/uci-defaults/96-7dr7299-ntp-feed.sh

# V9: offline first-boot clock floor. NTP needs a network route, but a fresh
# flash with no WAN yet still has to pass apk's HTTPS certificate checks. Bake
# the build time into an early init script: if the RTC-less board boots with a
# clock behind the image build time, lift it to that floor. The build time is
# always after every signing key's notBefore, so TLS validation succeeds even
# fully offline; NTP/browser sync then corrects it to the real time once WAN is
# up. START=01 runs before network/apk. Writing each boot (not just firstboot)
# also covers a power cycle before WAN was ever configured.
build_epoch=$(date -u +%s)
build_stamp=$(date -u '+%Y-%m-%d %H:%M:%S')
# OpenWrt only executes /etc/init.d scripts that have an /etc/rc.d/S* symlink;
# writing the script alone (run 49204876749) leaves the floor inert.
install -d files/etc/init.d files/etc/rc.d
cat > files/etc/init.d/95-7dr7299-clock-floor <<EOF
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
chmod 0755 files/etc/init.d/95-7dr7299-clock-floor
grep -q "START=01" files/etc/init.d/95-7dr7299-clock-floor
ln -sfn ../init.d/95-7dr7299-clock-floor files/etc/rc.d/S0195-7dr7299-clock-floor
test -L files/etc/rc.d/S0195-7dr7299-clock-floor

# The image ships ip-full (see configs/7dr7299-6.12.config). Drop a stale
# ip-tiny left over from an earlier image: ip-tiny is iproute2's default
# variant and conflicts with ip-full, which nikki/mihomo need.
cat > files/etc/uci-defaults/98-7dr7299-ipfull.sh <<'EOF'
#!/bin/sh
if command -v apk >/dev/null 2>&1 && apk info -e ip-tiny >/dev/null 2>&1; then
  apk del --force-broken-world ip-tiny >/dev/null 2>&1 || true
fi
exit 0
EOF
chmod 0755 files/etc/uci-defaults/98-7dr7299-ipfull.sh

# V9.3: hardware NAT (HNAT + WiFi WHNAT) enabled by default, matching the 237
# firmware's first-boot behaviour. The base ships turboacc's init script whose
# start_service() turns HNAT OFF unless turboacc.config.fastpath is set to
# mediatek_hnat (S90turboacc writes 0 to /sys/kernel/debug/hnat/hook_toggle
# when fastpath is unset). padavanonly's tree enables it via a uci-defaults
# auto-detect script (root/etc/uci-defaults/turboacc); chasey's base dropped
# that script, so on stock V9.2 HNAT is switched off on every boot and the
# LuCI firewall "hardware flow offloading" toggle is a no-op for Wi-Fi flows:
# the nft flowtable hw-offload path binds flow blocks on netdevs, which the
# closed mt_wifi7 driver does not support — only HNAT+WHNAT (mtkhnat.ko +
# kmod-mtk_wed + WARP) can accelerate WLAN<->WAN flows on this platform.
# NOTE: hardware offload bypasses netfilter, so users who install the OAF
# plugin and enable application filtering must turn HNAT off (either select
# "软件流量卸载"/无 on the LuCI turboacc page or set
# turboacc.config.fastpath='none') — same trade-off as before, user's choice.
cat > files/etc/uci-defaults/94-7dr7299-hnat.sh <<'EOF'
#!/bin/sh
if [ -e "/lib/modules/$(uname -r)/mtkhnat.ko" ]; then
  uci -q set turboacc.config.fastpath='mediatek_hnat'
  uci -q set turboacc.config.fastpath_mh_bind_rate='30'
  uci -q set turboacc.config.fastpath_mh_update_nfct='0'
  uci -q commit turboacc
fi
exit 0
EOF
chmod 0755 files/etc/uci-defaults/94-7dr7299-hnat.sh

# V9.5: zram swap (1GB device). kmod-zram + zram-swap are selected in the
# variant config (KERNEL_ZRAM_BACKEND_ZSTD/LZ4/LZO). Here: sysctl tuning +
# uci-defaults for the zram-swap init script (which reads
# system.@system[0].zram_size_mb / zram_comp_algo from /etc/config/system).
# 512MB zram swap, zstd backend (zram.init default 'lzo' is overridden).
install -d files/etc/sysctl.d files/etc/uci-defaults
cat > files/etc/sysctl.d/99-7dr7299-zram.conf <<'EOF'
# zram swap tuning for a 1GB device (kernel-side WARP/HNAT/DMA memory is
# reserved and never swapped; swappiness only steers userspace pages).
# zram hits cost RAM-speed IO, so prefer swapping over evicting page cache.
vm.swappiness = 100
vm.vfs_cache_pressure = 150
EOF
cat > files/etc/uci-defaults/95-7dr7299-zram.sh <<'EOF'
#!/bin/sh
[ -e "/lib/modules/$(uname -r)/zram.ko" ] || exit 0
uci -q set system.@system[0].zram_size_mb='512'
uci -q set system.@system[0].zram_comp_algo='zstd'
uci -q commit system
exit 0
EOF
chmod 0755 files/etc/uci-defaults/95-7dr7299-zram.sh
grep -q 'zram_size_mb' files/etc/uci-defaults/95-7dr7299-zram.sh \
  && grep -q 'vm.swappiness' files/etc/sysctl.d/99-7dr7299-zram.conf \
  && echo "V9.5 zram uci-defaults + sysctl tuning installed"

# 5G default stays 160MHz (52/EHT160): beacon 50ms and DAT 80MHz patches were
# evaluated on-device 2026-12-18 and rejected (beacon interval does not move
# PHY-layer retrans; 160MHz kept for peak throughput, weak-link clients may
# still see the retry storm — revisit only if user opts for ch36/EHT80 later).

# V8: OAF's userspace plugin (appfilter + luci-app-oaf) is now shipped as an
# optional APK attachment instead of being built in. oaf.ko is compiled into
# the kernel but is only modprobed by appfilter.init, so with the plugin absent
# the module stays unloaded and MTK HNAT remains fully enabled. We therefore do
# NOT force fwx.advanced.disable_hnat=1 here. Once the user installs OAF and
# wants application filtering, they can enable it from the LuCI OAF page (or
# set fwx.advanced.disable_hnat=1) — that trade-off is theirs to make.
rm -f files/etc/uci-defaults/97-7dr7299-oaf.sh
echo "Default LAN IP configured as ${lan_ip}"

# Use the native APK feeds plus the nikki APK feed.
# This build is based on ImmortalWrt 25.12-SNAPSHOT, so use the ImmortalWrt
# 25.12.1 APK feeds whose signing key is shipped by the openwrt-keyring package
# (immortalwrt/keyring) built into the image. Package versions there match this
# base. Add the nikki feed for nikki/mihomo; its key is installed below.
# The target-specific feed provides target-only libraries such as libatomic
# (which satisfies libatomic1 needed by libgnutls / samba4). Add it so those
# packages can be installed. Its kmod-* packages are built for the official
# kernel and are NOT usable with this custom kernel (vermagic mismatch).
IW_APK="https://downloads.immortalwrt.org/releases/25.12.1"
NIKKI_APK="https://nikkinikki.pages.dev/openwrt-25.12/aarch64_cortex-a53/nikki"

install -d files/etc/apk/repositories.d files/etc/apk/keys
# Clear the build-generated feed list (points at snapshot feeds not matching
# this release) and put all feeds in customfeeds.list, which base-files never
# generates and the user can freely edit later.
: > files/etc/apk/repositories.d/distfeeds.list
cat > files/etc/apk/repositories.d/customfeeds.list <<EOF
${IW_APK}/packages/aarch64_cortex-a53/base/packages.adb
${IW_APK}/packages/aarch64_cortex-a53/packages/packages.adb
${IW_APK}/packages/aarch64_cortex-a53/luci/packages.adb
${IW_APK}/packages/aarch64_cortex-a53/routing/packages.adb
${IW_APK}/packages/aarch64_cortex-a53/telephony/packages.adb
${IW_APK}/targets/mediatek/filogic/packages/packages.adb
${NIKKI_APK}/packages.adb
EOF
# nikki feed public key (https://nikkinikki.pages.dev/public-key.pem),
# named nikki.pem as required by nikki's own feed.sh.
cat > files/etc/apk/keys/nikki.pem <<'EOF'
-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAETOwt83tzTFqyvjwimjuuvslR40t6
XnROMwxZsC0iQAr2hHjuXX8qyhf5WaD2Hd897+Gc1/+4W4DMqroNp5w2Dg==
-----END PUBLIC KEY-----
EOF
chmod 0644 files/etc/apk/keys/nikki.pem
# V9: daeuniverse feed public key (https://openwrt.daeuniverse.org/public-key.pem)
# needed to verify honk userspace packages installed from that feed.
cat > files/etc/apk/keys/daeuniverse.pem <<'EOF'
-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAERf20tmNBwLDuBwz+xqRCdbC2ZaRb
NFtMWyDs1/vKUNWxLZ0gfHU0jxR9TV8vs6dGFXaoMeOBxD4S5ZYCYpMicQ==
-----END PUBLIC KEY-----
EOF
chmod 0644 files/etc/apk/keys/daeuniverse.pem
# Keep the custom keys across sysupgrade.
install -d files/lib/upgrade/keep.d
printf '%s\n' /etc/apk/keys/nikki.pem > files/lib/upgrade/keep.d/apkkeys
printf '%s\n' /etc/apk/keys/daeuniverse.pem >> files/lib/upgrade/keep.d/apkkeys

# Keep the upstream radio profile options together with the shared app selection.
profile=defconfig/low-mem-512m/mt7988-mt7992-be7200.config
{
  awk '/^# +MTK SDK KMODS +#/{keep=1} keep && /^(CONFIG_|# CONFIG_)/' "$profile"
  sed -e 's/\r$//' -e '/^CONFIG_TARGET_/d' "$project/configs/7dr7299-no-docker.config"
  sed 's/\r$//' "$project/configs/7dr7299-6.12.config"
  # Config overlay is variant-selectable: the V8-Lzma build uses the default
  # (v8-lzma), the BTF+OAF-only variant passes CONFIG_OVERLAY to pick its own.
  sed 's/\r$//' "$project/${CONFIG_OVERLAY:-configs/7dr7299-v8-lzma.config}"
} | awk '
  /^(CONFIG_|# CONFIG_)/ {
    key = $0
    sub(/^# /, "", key)
    sub(/[= ].*$/, "", key)
    if (!(key in settings)) order[++n] = key
    settings[key] = $0
  }
  END { for (i = 1; i <= n; i++) print settings[order[i]] }
' > .config
