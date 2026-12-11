#!/usr/bin/env bash
set -euo pipefail

# V8 注：不再添加 PassWall feeds。固件自 V4 起明确不含 PassWall（config 与
# 校验脚本均将其列为禁装项），此前用 `src-git ...;main` 跟随分支最新提交，
# 2026-12-11 上游更新后 `feeds install -a` 在 passwall feed 上静默失败
# （Actions run 48832094672）。移除后既消除该故障点，也缩短编译时间。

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
