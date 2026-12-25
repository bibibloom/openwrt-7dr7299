# 7DR7299 编译时间压缩方案（移植自 XDR6088 V4.4）

## 结论

在私有仓库 2000 分钟/月的 Actions 限额下，V4.4 通过四项改动把单次构建从 ~121 分钟压到 ~64 分钟
（缓存预热后），并消除了失败后的"二次全量单线程重编"黑洞。已同步到 7DR7299 的
`.github/workflows/build-7dr7299-v9-5.yml`（当前最新 V9.5）与
`.github/workflows/build-7dr7299-v9-4.yml`（V9.4）：

| # | 改动 | 位置（两个 workflow 相同） | 效果 |
|---|---|---|---|
| 1 | `concurrency` 排队（`group: 7dr7299-build`，`cancel-in-progress: false`） | 顶层 `permissions` 之后 | 连续点两次不再并发构建双倍烧分钟，后来的 run 排队等前一个结束 |
| 2 | `actions/cache/restore@v4` 恢复 `openwrt-6.12/dl` + `openwrt-6.12/ccache` | Download 步骤前 | 依赖包下载与 C/C++ 编译对象跨 run 复用，第二次起下载步骤只剩增量 |
| 3 | `CCACHE_DIR` + 原地并行重试替换 `make -j1 V=s` | Compile firmware 步骤 | 并行编译失败时只重跑未完成部分（约几分钟），不再从头 `make -j1`（+100 分钟以上） |
| 4 | 编译成功后立即 `actions/cache/save@v4` | Compile 之后、Organize/Verify 之前 | 后续校验/打包出错也不会丢掉已预热的 dl/ccache |

## 缓存 key 设计

```yaml
key: 7dr7299-${{ runner.os }}-${{ hashFiles(
  'firmware-7dr7299/scripts/prepare-6.12.sh',
  'firmware-7dr7299/configs/7dr7299-6.12.config',
  'firmware-7dr7299/configs/7dr7299-no-docker.config',
  'firmware-7dr7299/configs/7dr7299-v9.2.config',
  'firmware-7dr7299/configs/7dr7299-v8-lzma.config') }}
restore-keys: |
  7dr7299-${{ runner.os }}-
```

- `hashFiles` 路径包含 checkout 子目录 `firmware-7dr7299/`（workflow 把仓库 checkout 到该路径，
  不能用仓库根相对路径，否则 hash 恒为空）；
- `7dr7299-` 前缀让 V9.4 与 V9.5 共享同一份 dl/ccache：改配方/关键 config（V9.5 已改
  `configs/7dr7299-v9.2.config` 与 `prepare-6.12.sh`）→ 精确 key 变化，但 `restore-keys` 前缀
  仍命中最新的旧缓存，dl 里没变的包直接复用，ccache 按源内容哈希安全命中；
- 只改补丁内容而不改 `prepare-6.12.sh` 时 key 不变，ccache 依然安全（内容哈希校验），不会用错对象。

## 未改动 / 边界

- 保留独立的 `Download source packages` 步骤（`make download -j8 || make download -j1`）：
  缓存命中后该步骤只下载缺失包，比删掉它让编译期临时下载更可控、日志更清晰；
- `runs-on: ubuntu-22.04`、`timeout-minutes: 360`、prepare/verify/release 流程不变；
- 缓存受 GitHub 仓库 10GB 缓存上限约束（dl + ccache 通常 1–2GB，超限按 LRU 淘汰旧缓存；
  可在 Actions → Caches 手动清理 `7dr7299-*`）；
- 缓存保存仅在编译成功后执行（失败时不保存，避免冻结坏状态）；
- V9.5 的 `build-7dr7299-v9-5.yml` 与 V9.4 的 `build-7dr7299-v9-4.yml` 使用同一 `concurrency` 组
  （`7dr7299-build`），两者也不会并发互抢 runner 分钟。

## 验证

- 运行日志出现 `Cache restored from key: ...`（第二次及以后）与 `Cache saved with key: ...`；
- 第二次运行 `Download source packages` 步骤耗时显著下降；
- 编译步骤日志有 `BUILD START ... UTC` / `BUILD DONE ... UTC`，失败时提示
  `parallel build failed; retrying in place (no full single-threaded rebuild)` 而非重跑 `make -j1`。

## 来源

XDR6088 V4.4 实测（2026-12-24）：`concurrency` + `dl/ccache` 缓存 + 原地重试落地后，
Actions Run 51569766718 编译耗时 63.7 分钟、总 121 分钟，固件产物验收通过。
