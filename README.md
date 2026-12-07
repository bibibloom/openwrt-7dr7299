# XDR6088 237 风格闭源固件构建包

## 已确认的信息

| 项目 | 值 |
| --- | --- |
| 源码 | `https://github.com/padavanonly/immortalwrt-mt798x-24.10` |
| 分支 | `openwrt-24.10-6.6`（源码最新 6.6 内核分支） |
| 源码提交 | `ec9ef10efc65da1e6d1de4e2c043c0e13d08eed8`（2026-07-23） |
| 内核 | Linux `6.6.133`（`include/kernel-6.6`） |
| 目标设备 | `mediatek/filogic/tplink_tl-xdr6088` |
| 无线驱动 | MTK 闭源 `mt_wifi`（沿用 237 分支） |
| 分区 | TP 原厂分区：`bl2/config/factory/reserved/fip/ubi`，`ubi` 从 `0x580000` 开始，大小 `0x7800000`（120 MiB） |
| 镜像格式 | `sysupgrade-tar`（解包为 `kernel`、`root`、`CONTROL` 三个文件），无需第三方 U-Boot |
| kmod-dummy | 已在 `.config` 中显式启用 `CONFIG_PACKAGE_kmod-dummy=y`；该源码 `target/linux/mediatek/Makefile` 的 `DEFAULT_PACKAGES` 也默认包含 `kmod-dummy` |

## 插件基准：1206 精简版

按 237 的 1206 精简版思路：**只集成常见依赖、kmod 和 ksmbd，可选插件留给用户在线自装**。

- 全面关闭可选 LuCI 插件（OpenClash、ZeroTier、TurboACC、UPnP、EqoS、WrtBWMon、SSR-Plus、passwall 等全部不选）。
- 仅保留闭源驱动配置必需的 `luci-app-mtwifi-cfg` 和中文语言包。
- 显式加入 `kmod-dummy`（你特别要求），以及 `ksmbd-server`、`autoksmbd`、`kmod-fs-ksmbd`、`kmod-fs-smbfs-common`、常见 USB/文件系统 kmod。
- 源码自带的 `DEFAULT_PACKAGES` 中的基础网络/防火墙/LuCI 核心包保持不变。

显式选中的包见 `slim-package-selection.txt`。

## GitHub Actions 云端编译

1. 新建一个空仓库（建议私有），例如 `xdr6088-build`。
2. 生成本仓库的 Personal Access Token（fine-grained 或 classic 均可），需要：
   - `Contents: read/write`
   - `Workflows: read/write`
   - `Actions: read/write`
3. 将本目录内容推送到该仓库的 `main` 分支。
4. 在仓库 Actions 页面手动运行 `Build XDR6088 237-style 6.6 firmware`，或推送配置文件自动触发。
5. 构建完成后从 Artifacts 下载 `xdr6088-1206-slim-kmod-dummy`。

> 注意：不要泄露令牌。建议为这个专用仓库生成最小权限令牌。

## 本地 Ubuntu 编译

```bash
sudo apt update -y && sudo apt full-upgrade -y
curl -fsSL https://build-scripts.immortalwrt.org/init_build_environment.sh | sudo bash

git clone --depth=1 --filter=blob:none \
  --branch openwrt-24.10-6.6 \
  https://github.com/padavanonly/immortalwrt-mt798x-24.10.git source

cp xdr6088-237-6.6.config source/.config
cd source
./scripts/feeds update -a
./scripts/feeds install -a
make defconfig
make -j$(nproc)
```

产物位于：

`source/bin/targets/mediatek/filogic/immortalwrt-mediatek-filogic-tplink_tl-xdr6088-squashfs-sysupgrade.bin`

## 刷机说明（TP 原厂分区，不使用第三方 U-Boot）

1. 从 TP-Link 官方恢复模式刷入对应 TP 官方固件，再进入 debug 固件。
2. 用 debug 固件刷入一个**官方分区布局**的 OpenWrt/ImmortalWrt（例如 23.05.x 或 24.10.x 官方 filogic 镜像，注意不是 `ubootmod` 变体）。
3. 在该 OpenWrt/ImmortalWrt 的“备份/升级”页面**不保留配置**刷入本固件解包后的 `kernel`/`root`（即 sysupgrade tar 内三个文件），或直接上传本 `.bin`（sysupgrade-tar）。
4. 不要从 ImmortalWrt 官方 24.10.x（大分区/ubootmod）直接通刷；237 固件与官方 24.10.x 分区不同，直接刷会出现升级后版本不变或无法获取 IP。若已刷错，长按复位键进入 TP 官方恢复模式（电脑设 `192.168.1.x`）用 TFTP 救回。

默认 IP：`192.168.6.1`，用户名 `root`，密码为空。
