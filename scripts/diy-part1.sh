#!/usr/bin/env bash
set -euo pipefail

# 添加 PassWall 官方 feeds（packages 放前面优先索引）
sed -i '/passwall/d' feeds.conf.default
echo 'src-git passwall_packages https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git;main' >> feeds.conf.default
echo 'src-git passwall https://github.com/Openwrt-Passwall/openwrt-passwall.git;main' >> feeds.conf.default

# 仅导入需要的包，避免覆盖 24.10 的基础库及 LuCI feed。
import_packages() (
  local repo="$1" revision="$2"
  shift 2
  local archive package_name
  local members=()
  archive="$(mktemp)"
  trap 'rm -f "$archive"' EXIT

  curl -fsSL --retry 3 "https://codeload.github.com/$repo/tar.gz/$revision" -o "$archive"
  for package_name in "$@"; do
    members+=("${repo##*/}-$revision/$package_name")
  done
  tar -xzf "$archive" --strip-components=1 -C package "${members[@]}"
)

# 精简：vantage 主题与 FastNet/LinkEase 全家桶均可后装，不再导入源码。
# 保留 crontab-wizard / sysctl 两个小工具插件。
import_packages kiddin9/op-packages bb5f83e9b993c05a0ba7ebabc4bb4540b4363a52 \
  luci-app-crontab-wizard luci-app-sysctl
