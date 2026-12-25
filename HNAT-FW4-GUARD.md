# 7DR7299 HNAT 与 fw4 硬件卸载守卫（015 fw4 层 + 999 内核层）

## 一句话结论

**保留 fw4.uc 的 015 用户态守卫**：HNAT 激活时忽略 `flow_offloading_hw`、回退软件卸载路径；
**不改 LuCI 的 `zones.js`**（保持原生）；**硬件加速继续由默认开启的 MediaTek HNAT 提供**；
内核层 `999-ppe-46` 保留作兜底。这样既能杜绝冷启动冻死，LuCI 里的「软件/硬件卸载」选项也能正常弹出
「等待配置应用」并保存生效。

## 根因

- 7DR7299（MT7988）上 vendor `mtkhnat`（MTK PPE/HNAT）与 nftables flowtable 的 `flags offload`
  驱动的是同一块 PPE 硬件引擎。
- HNAT 在固件里默认开启：`scripts/prepare-6.12.sh` 生成的 `94-7dr7299-hnat.sh` 设置
  `turboacc.config.fastpath='mediatek_hnat'`，S90turboacc 启动时开启 `/sys/kernel/debug/hnat/hook_toggle`。
- 一旦 fw4 生成带 `flags offload` 的 hardware flowtable（LuCI 防火墙选「硬件流量分载」或
  `firewall.@defaults[0].flow_offloading_hw=1`），两边同时操作 PPE，冷启动后 1–2 分钟会冻死，
  或在 MT7988 上触发 `mtk_flow_offload_replace` Oops → 秒级重启 → apply 回滚（v9.4 `999-ppe-46` 记录的现场）。
- 反例：XDR6088 V4.3 曾用 LuCI 补丁（016）在 `zones.js` 里联动 `uci.commit('turboacc')` /
  `L.reload()`。25.12 的 `uci.js` 没有 `commit()`、全局 `L` 没有 `reload()`，调用即 TypeError 中断
  `Map.save()` → 改卸载选项不弹「等待配置应用」、刷新后回「无」。**该补丁已废，不要复用。**

## 方案分层

| 层 | 文件 | 作用 |
|---|---|---|
| fw4 用户态（015，本仓库新增） | `patches/firewall4/015-7dr7299-firewall4-hnat-guard.patch` → 构建树 `package/network/config/firewall4/patches/` | 在 `resolve_hw_offload_devices()` 开头检测 `fs.access("/sys/kernel/debug/hnat")`；存在则 `warn("MTK HNAT is active; ignoring flow_offloading_hw ...")`、`this.state.defaults.flow_offloading_hw = false` 并 `return null`，`resolve_offload_devices()` 随之走软件卸载设备列表，`nft` 不再生成 `flags offload` flowtable |
| 内核兜底（999，已有） | `patches/6.12/999-ppe-46-mtk_ppe-offload-refuse-hw-offload-when-mtkhnat-active.patch` | DT `mediatek,mtk-hnat` 可用时 `mtk_flow_offload_cmd()` 返回 `-EOPNOTSUPP`，兜住任何绕过 fw4 的 hw offload 路径 |
| 硬件加速来源 | `94-7dr7299-hnat.sh`（`prepare-6.12.sh` 生成） | 默认 `fastpath='mediatek_hnat'`；HNAT + WHNAT/WARP 负责 WLAN↔WAN、LAN↔WAN 的硬件转发 |
| LuCI | `zones.js` 原生不动 | 避开 25.12 `uci.js` 无 `commit()` / `L.reload()` 的保存崩溃 |

> 015 补丁的上下文已按 7299 底座（firewall4 `b6e5157` + 既有 `001-fullcone` 补丁之后）重新生成，
> 可无 offset / 无 fuzz 直接应用（本地 `patch -p1 --fuzz=0 --dry-run` 已验证）。
> 两个守卫是互补而非重复：015 从源头不生成危险规则，999 是内核最后一道安全网。

## 效果

- 冷启动不再冻死（fw4 不生成 `flags offload` flowtable + 内核准入层拒绝兜底）。
- LuCI 防火墙切换「无 / 软件流量分载 / 硬件流量分载」会正常弹「等待配置应用」并持久化；
  选硬件时 fw4 日志出现上述 warn，实际按软件 offload 运行，HNAT 继续做真正的硬件加速。
- 用户若安装 OAF 应用过滤并启用，需按原有说明关闭 HNAT（`turboacc.config.fastpath='none'`），
  这是 OAF 与 HNAT 的固有互斥，与 015 无关。

## 上机验证清单

```sh
# 1. 内核层兜底在位
lsmod | grep -E 'mtkhnat|mediatek_hnat'

# 2. HNAT 默认开启
uci get turboacc.config.fastpath        # 期望 mediatek_hnat
ls /sys/kernel/debug/hnat/hook_toggle

# 3. fw4 用户态守卫在位且生效
grep -n 'MTK HNAT is active' /usr/share/ucode/fw4.uc
logread | grep -i 'MTK HNAT is active'  # 在 LuCI 选择「硬件流量分载」后应出现

# 4. 不再生成 nft hw offload flowtable
nft list ruleset | grep -c 'flags offload'   # 期望 0

# 5. LuCI 保存流程
# 防火墙页面切换卸载选项 → 应弹「等待配置应用」→ 保存 → 刷新后保持所选项

# 6. 反复冷启动（断电重启）3 次，5 分钟内网络/SSH 正常，无重启/冻死
```

## 参考

本方案来自 XDR6088（MT7986）V4.4 的实机修复与验收：保留 015 fw4 守卫、删除破坏 LuCI 保存流程的
016 LuCI 补丁、HNAT 默认开启，LuCI 卸载选项恢复正常。7DR7299 侧差异仅在底座：firewall4
`b6e5157` + `001-fullcone`，故 015 的 hunk 位置针对应用 001 后的 `fw4.uc` 生成。
