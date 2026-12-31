#!/usr/bin/env bash
set -euo pipefail

# 128 MiB NAND contains a 119.5 MiB UBI partition. Reserve space for
# UBI overhead, bad blocks and the writable overlay.
max_bytes=$((96 * 1024 * 1024))
device=tplink_tl-7dr7299-v1
version=${1:-6.6}
required=(kmod-mt_wifi7 kmod-mt_hwifi kmod-mt7992 kmod-tun
  luci-app-crontab-wizard luci-app-sysctl)
forbidden='easytier|easytier-noweb|luci-app-easytier|luci-i18n-easytier[^ ]*'

case "$version" in
  6.6) subtarget=filogic_a73 ;;
  6.12)
    subtarget=filogic
    # apk-tools ships as a variant package (apk-openssl / apk-mbedtls), both
    # PROVIDES:=apk. Check it separately below instead of an exact "apk" name.
    required+=(kmod-dsa-rtl837x kmod-phy-rtl8261d kmod-sfp fitblk mtwifi-cfg-ucode wifi-profile openwrt-keyring kmod-dummy kmod-inet-diag luci-theme-bootstrap ip-full)
    # VPN + NAS filesystem kmods built in (vermagic-bound, cannot be installed later).
    required+=(kmod-wireguard wireguard-tools kmod-nft-compat kmod-fs-cifs kmod-fs-nfs kmod-fs-nfs-common kmod-fs-nfs-v3 kmod-fs-f2fs)
    # V9.8: Docker + Diskman install-time kernel dependencies (5 blockers +
    # btrfs/msdos dependency closure). Userspace docker/dockerd/diskman stay
    # forbidden below and are installed from the apk feed after flashing.
    required+=(kmod-fs-btrfs kmod-crypto-blake2b kmod-crypto-xxhash kmod-fs-msdos \
      kmod-nls-cp932 kmod-nls-cp936 kmod-nls-cp950 \
      kmod-lib-raid6 kmod-lib-xor kmod-lib-zlib-inflate kmod-lib-zlib-deflate)
    # V9.9: luci-app-docker ("Luci for Docker CE") install-time dependency.
    # kmod-ipt-extra (addrtype/owner/pkttype/quota/cgroup) is a base netfilter
    # kmod; the LuCI app itself is still installed from the apk feed later.
    required+=(kmod-ipt-extra)
    forbidden+='|kmod-mt7996e|kmod-mt7992-firmware|kmod-switch-rtl837x|swconfig|opkg[^ ]*|dockerd|docker|docker-compose|luci-app-dockerman'
    # 用户要求移除的插件（依赖类包如 dnsmasq-full / kmod-nft-tproxy / kmod-tun 不在禁用列表）
    forbidden+='|luci-app-passwall|luci-i18n-passwall[^ ]*|xray-core|v2ray-geodata'
    forbidden+='|smartdns|luci-app-smartdns|luci-i18n-smartdns[^ ]*'
    forbidden+='|ddns-go|luci-app-ddns-go|luci-i18n-ddns-go[^ ]*'
    forbidden+='|luci-app-upnp|luci-i18n-upnp[^ ]*|miniupnpd'
    forbidden+='|luci-app-diskman|luci-i18n-diskman[^ ]*|luci-app-samba4|luci-i18n-samba4[^ ]*|samba4-libs'
    # 用户要求改为后装/换主题：fastnet 全家桶、vantage 主题、ttyd、yq 等用户态依赖。
    # ip-full 现在必须与固件同批编译（替代默认变体 ip-tiny，避免 nikki/mihomo 安装冲突）。
    forbidden+='|fastnet|luci-app-fastnet|luci-i18n-fastnet[^ ]*|luci-lib-linkeaseauth|linkease-app-entry'
    forbidden+='|luci-theme-vantage|luci-app-vantage|luci-i18n-vantage[^ ]*|luci-theme-vantage-zh-cn'
    forbidden+='|luci-app-ttyd|luci-i18n-ttyd[^ ]*|ttyd|ip-tiny|yq'
    ;;
  *) echo "Unsupported firmware series: $version" >&2; exit 1 ;;
esac

target_dir="bin/targets/mediatek/$subtarget"
shopt -s nullglob
images=("$target_dir"/*-"$device"-squashfs-sysupgrade.itb)
if (( ${#images[@]} != 1 )); then
  echo "::error::Expected one 7DR7299 v1 sysupgrade image in $target_dir"
  exit 1
fi
image=${images[0]}
manifest="${image%-squashfs-sysupgrade.itb}.manifest"

if [[ ! -s "$image" || ! -s "$manifest" ]]; then
  echo "::error::Missing 7DR7299 v1 sysupgrade image or package manifest"
  exit 1
fi

image_bytes=$(wc -c < "$image")
echo "7DR7299 v1 sysupgrade: $image_bytes bytes (limit $max_bytes bytes)"
if (( image_bytes > max_bytes )); then
  echo "::error::7DR7299 v1 sysupgrade exceeds the 96 MiB release limit"
  exit 1
fi

for package in "${required[@]}"; do
  if ! grep -q "^$package - " "$manifest"; then
    echo "::error::Required package $package is missing from the 7DR7299 v1 image"
    exit 1
  fi
done

# APK package manager is installed as a variant (apk-openssl by default when
# USE_APK=y, apk-mbedtls otherwise); both PROVIDES:=apk. Accept any of them.
if [[ "$version" == 6.12 ]] && ! grep -Eq '^apk(-openssl|-mbedtls)? - ' "$manifest"; then
  echo "::error::APK package manager (apk-openssl/apk-mbedtls) is missing from the 7DR7299 v1 image"
  exit 1
fi

if grep -E "^($forbidden) - " "$manifest"; then
  echo "::error::Unexpected packages in the $version image"
  exit 1
fi

if [[ "$version" == 6.12 ]]; then
  prefix=${image%-squashfs-sysupgrade.itb}
  [[ -s "$prefix-initramfs-recovery.itb" ]] || {
    echo "::error::Missing 7DR7299 v1 RAM recovery image"
    exit 1
  }
  grep -Eq '^kernel - 6\.12\.' "$manifest" || {
    echo "::error::The package manifest does not identify a 6.12 kernel"
    exit 1
  }
  metadata=$(mktemp)
  trap 'rm -f "$metadata"' EXIT
  staging_dir/host/bin/fwtool -i "$metadata" "$image"
  python3 - "$metadata" <<'PY'
import json
import sys

with open(sys.argv[1]) as data:
    metadata = json.load(data)
assert metadata["supported_devices"] == ["tplink,tl-7dr7299-v1"], metadata
assert metadata["version"]["target"] == "mediatek/filogic", metadata
PY
fi
