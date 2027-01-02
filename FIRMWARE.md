# TL-7DR7299 自编译固件说明

面向 TP-Link TL-7DR7299 v1（MT7992 / filogic，aarch64_cortex-a53）的自编译 ImmortalWrt 25.12 固件。底座固定 `chasey-dev/immortalwrt-mt798x-rebase @ 5acee194`（25.12-dev-wifi7，内核 6.12.122），闭源 Wi-Fi 驱动 `mt7993_20250613-415824`；本地驱动补丁以 `900-*` 前缀叠加在上游 `001-029` 之后（共 63 个）。V9.10 起基于该底座构建；V9.x 早期产物仍对应旧底座 `dca94685`。

---

## 1. 版本一览与选型

| 版本 | 内核压缩 | 大小 | 内含 vermagic kmod | 适用场景 |
|---|---|---|---|---|
| **V9**（本次新增） | LZMA + BTF | 26.20 MB | kmod-oaf、SQM 两件、honk 三件 | 需要 SQM 限速 + honk 透明代理，且要刷机后免配置直接装插件 |
| V8-SQM-v2 | LZMA + BTF | 26.18 MB | kmod-oaf、SQM 两件 | 只需要 SQM，不需要 honk；已知良好基线 |
| V8-Lzma | LZMA + BTF | 26.15 MB | kmod-oaf | 只要 BTF + OAF，不要 SQM |
| V7-BTF-OAF | gzip + BTF | 28.47 MB | kmod-oaf | 保留官方 gzip 内核，仅加 BTF + OAF |

**已交付产物**（`firmware-output/`，均通过 LZMA/BTF/OAF/sha256 全绿校验）：

| 文件 | sha256 |
|---|---|
| `V9-BTF-OAF-SQM-Honk-tl-7dr7299-sysupgrade.itb` | `beba4a4a2ba6b7343a69342bcc74539da2f1cd1e1570fa2988b2b3731340174d` |
| `V8-SQM-v2-BTF-OAF-tplink_tl-7dr7299-sysupgrade.itb` | `7b9b8e870ef9185c770120c0f6a6682f6c10e900236d2195d7b82b1e407a255e` |
| `V8-SQM-BTF-OAF-tl-7dr7299-sysupgrade.itb`（v1，cfg-ucode 降级问题版，勿用） | `3ddfec4e87173e8233e21d80f3c44b90499e65df04cf112d7e2d95bfd3c3c100` |
| `V8-Lzma-BTF-OAF-tplink_tl-7dr7299-v1-sysupgrade.itb` | `c8f38fdb60cf91c06d6dc71d9456e09ef10e97a273e38801b60dcbcbf42e5a60` |
| `V7-BTF-OAF-tplink_tl-7dr7299-v1-sysupgrade.itb` | `a5c67b314682a73a6ec70946b375c8c07ac34a5a163274e9debab548bb46b6da` |

> ⚠️ `V8-SQM-BTF-OAF-...`（无 `-v2`）为 FIRST 版，整目录替换 cfg-ucode 到上游 v3，导致 **WiFi 起不来 / 后台进不去**，已被 V8-SQM-v2 取代。请勿使用。

---

## 2. V9 相对 V8-SQM-v2 的变更

1. **新增 honk 三件 vermagic kmod（内置）**：`kmod-nfnetlink-queue`、`kmod-nft-queue`、`kmod-sched-bpf`。这三个模块与自编译 6.12 内核 vermagic 绑定，任何 apk 源都无法在刷机后提供，必须编译进固件。honk 用户态仍从软件源后装。
2. **预置 NTP**：`ntp.aliyun.com` + `time.cloudflare.com`，并启用 sysntpd。修复刷机后无 RTC 导致时钟停在出厂/编译时间、apk update 报 `certificate is not yet valid` + `unexpected end of file`（exit 7）的问题。
3. **预置 daeuniverse 软件源**：写入 `@daeuniverse https://openwrt.daeuniverse.org/25.12/packages/aarch64_cortex-a53/packages.adb` 及其公钥 `/etc/apk/keys/daeuniverse.pem`——路径写死 `25.12`（`DISTRIB_RELEASE=25.12-SNAPSHOT` 用 `cut -d. -f1-2` 会得到错误的 `25.12-SNAPSHOT` → 404）。刷机后可直接 `apk add honk@daeuniverse ...`，无需手动加源。
4. **保留全部已知良好基线**：LZMA FIT 内核 + BTF、内置 kmod-oaf、SQM 两件 kmod、`mtwifi-cfg-ucode` 保持 v4（4-r1，含 mt799x/MLO/hostapd 适配）、DAT 写失败回退最小修复。

**不变/刻意不做**：
- `luci-app-sqm`、`honk`、`luci-app-honk`、`luci-i18n` 等用户态一律不内置，按设计后装。
- `appfilter` / `luci-app-oaf` 仍为附件 apk，不装则 HNAT 全速。
- 不整目录替换 cfg-ucode 到上游 v3（会降级成 3-r1，破坏 Wi-Fi）。
- 不强塞 quick settings 不重载修复（v3 代码路径，v4 无对应机制且 v4 本身不做整卡 reload）。

---

## 2d. V9.10 变更（2027-01-01，仅 LuCI 兜底补丁，无内核补丁）

- **背景**：2027-01-01 无线页「模式/通道宽度」空白事故定案——`luci.getFeatures` 探测失败（保存无线触发 wifi reload 后 rpcd 忙碌瞬间）时，空对象 `{}` 被写进浏览器 `sessionStorage` 且后续页面把 `{}` 当有效数据永不重探 → 整个会话 `hasSystemFeature('hostapd','11be')` 恒 false → EHT 配置渲染空白。另有浏览器 HTTP 缓存旧版 `wireless.js`（94908B / 新版 134300B，`?v=` 版本参数相同）导致下拉缺 BE 选项，需在浏览器侧清一次缓存。
- **修法**：`scripts/prepare-6.12.sh` 对 `feeds/luci/modules/luci-base/htdocs/luci-static/resources/luci.js`（未压缩的 `immortalwrt/luci openwrt-25.12` 源）做锚点补丁，标记 `7dr7299 features-retry`，幂等：
  1. 缓存中的空 features 视为无效 → 强制重探；
  2. 探测失败/返回空 **不写缓存**，下次页面加载自动重试；
  3. `hasSystemFeature()` 对 null `sysFeatures` 加守卫。
- **校验**：补丁后 `node --check` 通过；锚点缺失时 prepare 显式 FAIL（防 feed 漂移）；`build-7dr7299-v9-10.yml` 在编译前断言补丁已落地。无内核补丁，mt_wifi7 63 个补丁 deck 不变。
- **发布策略**：V9.10 仅产出 GitHub Actions Artifact（`7dr7299-v9.10-firmware`），**不创建 Release 或 tag**。
- **候选项（未纳入）**：`luci-proto-wireguard`（控制台有 `wireguard.js 404`，因当前未使用 WireGuard 暂不加）；手机 Wi-Fi 随机 MAC 导致设备名显示 IPv6 属终端侧设置，与固件无关。

---

## 2e. V9.11 变更（2027-01-02，对比版：TP-Link 原厂 MT7992 芯片固件 blob）

- **目的**：对比试验版。唯一变更 = MT7992 芯片侧 MCU 固件从 SDK blob（415824 tarball 配套）切换为 **TP-Link TL-7DR7299 V1.0 原厂固件提取的 20260316 blob**（`WIFI_RAM_CODE_MT7992_1_1` / `PATCH_MCU` / `WACPU` / `PHY_RAM_CODE`）。**闭源驱动 kmod 仍为 `2025.06.13~415824`，内核、LuCI（含 V9.10 features-retry 补丁）、63 个 mt_wifi7 补丁全部不变**。
- **机制**：5acee194 底座引入 `CONFIG_MTK_HWIFI_MT7992_FIRMWARE_*` choice（仅当 `MTK_WIFI7_SKU_TYPE` 为 BE7200/BE5040 且 `FW_LOG_TYPE=string_log`、非 CASAN 时可见；本板目标 defconfig 已是 `BE7200`）。overlay `configs/7dr7299-v9.11.config` 选 `FIRMWARE_20260316=y`，blob 路径 `package/mtk/drivers/mt_hwifi/files/firmware/mt7992/BE7200/20260316/`。`SKU_TYPE` 对 BE7200 无其他 make 时副作用（特殊分支仅 BE13000_255/BE5040/BE6500/BE3600SDB）。
- **工作流**：`build-7dr7299-v9-11.yml`（仅产出 artifact `7dr7299-v9.11-firmware`，不创建 Release/tag），defconfig 后断言 `FIRMWARE_VERSION="20260316"` 已解析、SDK 选项已退出、blob 文件在树。
- **回退**：无线表现如劣化（信号/速率/兼容性），直接刷回 V9.10（`v9.10-firmware` artifact）即可；配置可保留（仅芯片固件差异，配置格式无变化）。
- **其他候选**（同 choice，如需对比再加）：`20260306` / `20260728`（mtk-openwrt-feeds）、`20261209`（softmac_mt76）。

---

## 2f. V9.12 变更（2027-01-02，对比版：softmac_mt76 20261209 芯片固件 blob）

- **目的**：对比试验版第二弹。唯一变更 = MT7992 芯片 MCU 固件切换为 **`mediatek/softmac_mt76` 树 20261209 blob**。驱动 kmod 仍为 `2025.06.13~415824`，内核、LuCI、补丁 deck 与 V9.10 完全一致。机制、断言、回退方式同 2e（overlay `configs/7dr7299-v9.12.config`，工作流 `build-7dr7299-v9-12.yml`，artifact `7dr7299-v9.12-firmware`，不建 Release/tag）。
- **注意**：softmac_mt76 是 MediaTek 官方的开源 mt76（mac80211 softmac）驱动树，其固件 bin 通常与 mt76 驱动配套发布；此处仅借其**芯片 MCU 固件 blob** 配闭源 mt_wifi7 驱动跑——chasey-dev 底座在 Kconfig 里显式提供该选项，但这条组合路线的实测数据较少，属三个候选里最激进的一档。若出现无法建链/性能异常，刷回 V9.10 即可。

---

## 3. 刷机

1. 进入 LuCI → 系统 → 备份/升级；**先备份当前配置**。
2. 选择 `V9-...-sysupgrade.itb`。
3. **不要勾选「保留配置」**，用全新默认配置验证（避免旧 overlay 与新脚本混用）。
4. 刷入后先确认：① Wi-Fi 能起；② 后台能进（默认 IP 见下方）；③ `date` 时间是否正确。

默认后台：`http://192.168.6.1`（root，空密码；由 `lan_ip` 参数决定）。

### 3.1 时间同步（三种途径，按场景取用）

刷机后路由器无 RTC 电池、时钟会停在编译时刻；**首次启动、WAN 还没联网**时无法用 NTP，但 apk 的 HTTPS 证书校验又要求时间正确。V9 已按三层处理：

1. **开机自动兜底（无需联网、无需操作）**：`/etc/init.d/95-7dr7299-clock-floor`（`START=01`，通过 `/etc/rc.d/S0195-7dr7299-clock-floor` 开机自启）在开机时把落后于固件编译时刻的时钟抬到该时刻。编译时刻一定晚于所有签名证书的生效时间，因此离线状态下 `apk update` 不再报 `certificate is not yet valid`。
2. **浏览器同步（无需 WAN，只要能进后台）**：LuCI → 系统 → 系统 → 「时间同步」/本地时间处点 **「同步浏览器时间」**，浏览器会用你电脑的当前时间（电脑本身已联网校时）直接写入路由器，立刻得到精确到秒的正确时间。这是"路由还没联网但电脑能上网"时最准的办法。
3. **NTP 自动校时（WAN 连通后）**：预置 `ntp.aliyun.com` / `time.cloudflare.com` 并启用 sysntpd，WAN 起来后 UDP/123 自动校正到真实时间并长期保持。

只要进后台后 `date` 显示 2026 年即可继续装插件；若显示 1970/2025 等异常时间，先做第 2 步浏览器同步，再 `apk update`。

---

## 4. 后装插件

刷机、NTP 校时完成后（`date` 显示 2026 年），SSH 进路由器操作。

### 4.1 SQM（限速/QoS）

```sh
apk update
apk add luci-app-sqm
```
所需 kmod（`kmod-sched-cake`、`kmod-ipt-ipopt`）已内置，不会再报缺依赖。在 LuCI → 网络 → SQM 里配置接口与速率。

### 4.2 honk（eBPF 透明代理）

源、公钥、三个 kmod 均已预置/内置，直接装用户态：

```sh
apk update
apk add honk@daeuniverse luci-app-honk@daeuniverse \
    luci-i18n-daeuniverse-zh-cn@daeuniverse
```

配置并按文章启动（默认 `br-lan`）：

```sh
# 编辑 /etc/honk/config.dae 后：
uci set honk.config.enabled=1
uci commit honk
/etc/init.d/honk start
```

doona 面板：`http://<路由器LAN IP>:9527/`。内核 BTF 可用 `ls -l /sys/kernel/btf/vmlinux` 确认（V9 已内置 BTF，无需 `vmlinux-btf`）。

### 4.3 OpenAppFilter（OAF）

固件根目录随附两个 apk 附件：`appfilter-*.apk`、`luci-app-oaf-*.apk`。上传安装后从 LuCI OAF 页启用。注意：装 OAF 会 modprobe `oaf.ko` 并可能关闭 HNAT；不装则保持全速。

---

## 5. 排障速查

| 现象 | 原因 | 处理 |
|---|---|---|
| `apk update` 报 `certificate is not yet valid` / `unexpected end of file` / exit 7 | 系统时间不同步 | V9 已预置 NTP；临时救急 `date -s "2026-12-14 12:00:00"` 后 `apk update`。确认 `uci show system.ntp` |
| LuCI 点「升级」显示 `OK: ... in N packages` 但版本没变 | `/etc/apk/world` 里是 checksum pin（`pkg><Q...=`，本地 apk 装的包被哈希锁定），`apk upgrade` 不动它 | 用 `apk add -u pkg...` 替换约束；**勿用 `apk upgrade --available`**（会重置全部约束、换掉 vermagic kmod） |
| `apk add honk@daeuniverse` 报 `repository tag ... does not exist` | daeuniverse 源地址拼错（25.12-SNAPSHOT → 404） | V9 已写死 25.12 路径；手工修正见第 2 节 |
| `honk` 依赖 `kmod-nfnetlink-queue / kmod-nft-queue / kmod-sched-bpf` 报 no such package | 这三个 kmod  vermagic 绑定，源里没有 | V9 已内置；**不要**试图从 kmods 源安装（vermagic 不匹配） |
| 刷某版后 WiFi 起不来 / 后台进不去 | cfg-ucode 被降级到 v3（3-r1） | 回刷 V8-Lzma / V8-SQM-v2 / V9，均保持 v4；确认 `grep -E '^mtwifi-cfg-ucode' *.manifest` 为 4-r1 |

---

## 6. 已知约束

- **vermagic 绑定**：所有 kmod（oaf、SQM、honk、wireguard、fs-cifs/nfs、nft-compat 等）必须与本固件同批编译；用户态可从源后装。全量 `apk upgrade` / `apk upgrade --available` 有把内置 kmod 换成源版本的风险，避免之。系统级升级请用 ASU / `owut` 整包重编。
- **cfg-ucode 必须保持 v4（4-r1）**：任何整目录替换到上游 v3 的改动都会破坏 mt799x 的 Wi-Fi。V9 的 prepare 默认保持基线 v4，另有 `CFG_UCODE_DAT_FALLBACK=1` 开关只做 DAT 写失败回退最小补丁。
- **闭源 SDK 未根治「HNAT + 地区切换 WiFi 死」**：驱动仍是 mt7993_20250613-415824。缓解措施已含：hnat-detect + DAT 写失败回退。上游 DAT 回退与 quick settings 修复中，quick settings 属 v3 路径，v4 未移植。

---

## 7. 构建与校验（开发者备忘）

- 配方仓库：`bibibloom/openwrt-7dr7299`，main 分支；workflow 在 `.github/workflows/`（**必须在此目录**，曾两次误推根目录导致不注册）。
- 远端写入走 Git Data API（blob→tree→commit→PATCH ref），上传内容需 LF。
- V9 配置：`configs/7dr7299-v9.config`；workflow：`build-7dr7299-v9.yml`。
- 校验链：`verify-firmware.sh 6.12` → defconfig 后逐项 kmod 断言 → `verify-v8-lzma.py`（LZMA FIT + `.BTF` 魔数 + OAF + 附件）→ manifest kmod/版本断言。
- 关键教训（详见 `.workbuddy/memory/MEMORY.md`）：新增 CONFIG 必须显式写入 variant 并在 defconfig 后断言（defconfig 会静默丢弃）；=y kmod 必须 manifest + .config 双重断言；依赖闭包提前算全；verify 脚本本地 `bash -n` + YAML `yaml.safe_load`；所有网络命令带超时；feed 名从 `feeds.conf.default` 用 awk 解析；LZMA 守卫用 7dr 独有标记。
