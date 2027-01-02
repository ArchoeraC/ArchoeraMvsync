# ArchoeraMvsync 综合 Benchmark（暴力压测 + 历史汇总）

> 日期：2026-09-10 · 机器：x86_64 cachyos，i9-13980HX（**P 核 cpu0–15 + E 核 cpu16–31**）· 构建：ReleaseFast 内核 + CMake 引擎。口径：墙钟 `time.monotonic`；CPU = user+sys；峰值 RSS = `/proc/<pid>/status VmHWM` 2ms 轮询；静音/headless（不写音频设备）。跨机请比**相对值/×RT**，勿比毫秒。
> **更新（2026-09-21）**：本篇 §1「解码 scorecard」已被 [`benchmark-2026-09-21.md`](benchmark-2026-09-21.md) **取代**（最小/最大 FFmpeg 双基线 + TTA/DTS/AC-3/Speex 修复后结果，对 FFmpeg 归一 100.8%）；本篇其余章节（并发、扫描、历史汇总）仍然有效。
## 1. 解码 scorecard（15 格式，FFmpeg = 100 分）——已由 2026-09-21 快照取代

> 语料：可复现的**音乐结构仿真**（和声/旋律/颤音/低频噪声打击，多段 6/9/12s，44.1k 立体声，200s 基噪派生）。评分：speed=`ffmpeg_wall/era_wall`；cpu=`ffmpeg_cpu/era_cpu`；mem=`ffmpeg_rss/era_rss`；总分 `=100·speed^0.6·(0.5cpu+0.5mem)^0.4`（>100 = era 更优），每项 2 轮。

当轮结果（**仅作历史对照**）：EraAudio 综合 **95.7 (A+)** vs Stable(mode0/FFmpeg) 97.6、ffmpeg CLI 97.7、独立专业工具 100 → **相对 FFmpeg = 98.1%（Δ −1.9）**；差距集中在 speed（wall）与少数格式 correctness。逐格式短板：tta 82(B)、dts 82(B)（RSS 55.3MB / 84.5MB 抬高 memory 罚分）、ac3/eac3 92(A)（corr ≈0.964/0.963）、speex 88(B)（corr 0.932）——**这四项已在 2026-09-21 快照中全部修复为 100**。要点：无损全逐位（flac/wav/wv/tta/mka）；RSS 全面优于 FFmpeg（单进程 29–85MB vs ffmpeg CLI 49–67MB；era 与 Stable 同库，内存主要来自内核常驻）；wall 落后 FFmpeg 约 1.5–3.4×（flac/mka 最明显），与 §4.1 perf 结论一致——**era 指令数是 ffmpeg 的 2–3.4×，非访存瓶颈**。

## 2. 内核池并发压力（解码，N 拉到 128）

> `bench_era_pool`：N 个文件 = N 个并发流；`zk_engine_init_streams(1, N, 256, N)`（流上限对齐并发）。语料 `/tmp/opencode/corpus`（a.flac/a.m4a/a.mp3 + d1000/d2000 轮转）。

| N（并发/流上限） | 进程墙钟 ms | 池内 wall ms | 峰值 RSS MB | files_ok | 合计帧 |
|---|---|---|---|---|---|
| 1 | 26.5 | 6 | 27.3 | 1/1 | 132,300 |
| 8 | 24.4 | 8 | 33.4 | 8/8 | 793,800 |
| 32 | 26.1 | 11 | 46.3 | 32/32 | 2,910,600 |
| 64 | 43.4 | 23 | 54.8 | 64/64 | 5,733,000 |
| **128** | **45.9** | **28** | **76.6** | **128/128** | **11,377,800** |

池内 wall 6→28ms（1→128）、合计帧 132,300→11,377,800（**86×**），**128 路零失败**、峰值 RSS 仅 76.6MB。1→8 路几乎线性；16→128 因 P 核数（16）与调度趋饱和，吞吐仍随 N 增长（×RT 上升）。

**关键发现：默认流上限 = 8**（`zk_engine_init` 的 `max_streams` 默认值，见 `kernel_bridge.h`）。未显式放开时 N=128 仅 **22/128** 成功，`zk_engine_init_streams(...,128)` 则 **128/128**。**结论：宿主必须按目标并发调用 `zk_engine_init_streams` 设 `max_streams`；默认 8 是保守护栏，生产接入需显式配置（并纳入启动门禁）。** 首帧响应（冷含引擎 init / 热复用池）：flac 1 / 0 ms、m4a 1 / 1 ms、mp3 1 / 0 ms。

## 3. scanner 元数据高压（内核 probe-only vs TagLib）

> 语料 `/tmp/opencode/scan_corpus`（1000 个小文件，flac/m4a/mp3 轮转，各 0.6s）；`SCANNER_MAX_PARALLELISM` 1→128；headless；各 1 次。

wall（ms，kernel / taglib）：1 并行 254.8 / 275.0（RSS 54.2 / 53.9）；8 并行 214.5 / 195.2；32 并行 244.3 / 232.2；64 并行 240.2 / 215.6；128 并行 280.1 / 277.2；tracks 均 1000、RSS 56.9→65.8MB。**结论：小文件下二者基本持平**（差异在噪声内）——进程启动 + SQLite 写入 + 文件 IO 主导，标签解析占比小；内核路径价值在**统一解析/无 JSON/低内存/共享内核**而非此语料上的吞吐（真实大文件/网络源趋势另测）；并发 8 附近最优（再升被 IO/写库争用抵消）。

## 4. 历史与专项汇总（已被本文取代的旧报告数据）

**4.1 解码热循环**（perf 采样，合成 20s 语料，`taskset -c 12`）：flac era 152.8M cycles / 600.1M insn / CPI 0.255 vs Stable 78.3M / 177.5M / 0.441 → 指令 **3.38×**；m4a era 136.2M / 454.7M / 0.300 vs 77.3M / 161.1M / 0.480 → **2.82×**；mp3 era 113.0M / 366.0M / 0.309 vs 72.1M / 171.8M / 0.419 → **2.13×**。era CPI 更低（执行更宽）但**指令多** → 优化方向是减指令而非补吞吐；cache-miss 同级且低 → 非访存瓶颈。热区：flac `readBits`+`io.Reader.read` ≈50%；aac `decodeIcs/decodeFrame` ≈50%（MDCT ~12%）；mp3 合成+IMDCT ≈28%。

**4.2 解码 A 档优化（精度中性，已落地）**：flac 位流（`readByte` 快路径 + `readBits` 缓存/comptime 掩码 + `readBit` 直取）→ 指令 **600M→462M（−23%）**，逐位一致；flac Rice（`readUnary1` 批量数零）461.9M→460.7M（前缀短，收益小）；aac Huffman（`Vlc` 规范表 O(1)/长度查表）m4a **455M→418.7M（−8%）**，逐位一致；flac LPC 内层（滑动窗口切片 zip + i32 环绕）合成语料中性、代码更简；mp3 Huffman 已为直接查表、无 A 档空间。B 档（浮点重排/SIMD：mp3 synth/imdct、aac MDCT）因精度风险列为需授权专项，未做。

**4.3 scanner 去 async 重构**：旧版(Channel+async) wall 151ms / 6619.2 files/s / CPU 0.26s / RSS 68.8MB → 新版(去 async) 138ms / 7260.7 files/s / 0.20s / 66.8MB，即 wall −8.8%、files/s ×1.1、CPU −23%、RSS −2MB。

**4.4 元数据 probe-only 覆盖（A2）**：已 probe-only = **flac、mp3、wav、m4a、ape、wv、mpc、dsd、tta、wma、mka、tak** + Ogg 全家（vorbis/opus/ogg-flac/speex）；仍走 TagLib = amr/awb/aac(ADTS)/ac3/dts/shn（内核不解析其标签，probe-only 无收益）。内核直桥：结构化 C ABI `zk_metadata_*`（无 JSON）+ scanner `KernelMetadata.cs` P/Invoke，按 `AdaptiveConcurrency` 指标协商并发。

## 5. 结论与风险

① **综合得分 EraAudio 95.7 vs FFmpeg 97.6（98.1%）**：无损全逐位、有损 corr 达标、内存占优；差距在 wall（指令多）。② **128 路并发解码零失败**（RSS 76.6MB），但**默认 `max_streams=8` 必须由宿主显式放开**——这是接入的必做项与风险点。③ **首帧 0–1ms**，远优于 ffmpeg 整文件解码口径。④ scanner 元数据在小文件语料上与 TagLib 持平，价值在统一/低内存。⑤ 有损 correctness 短板：ac3/eac3（corr≈0.963）、speex（0.932）——非位精确但 |corr| 门内，如需更高需专门评估（已于 2026-09-21 修复为 1.0）。

## 6. 复现

```bash
# 1) 解码 scorecard（15 格式，FFmpeg=100）
cd app/core/audio-engine
zig build -Doptimize=ReleaseFast --prefix ./zig-out && cmake --build build
python3 tests/bench/scorecard.py --corpus /tmp/sc --engine build/archoera-audio-engine \
        --csv /tmp/score.csv --md /tmp/score.md --reps 2
# 2) 内核池并发压力（N=128，流上限对齐）
cmake --build build --target bench_era_pool
build/tests/bench_era_pool -streams 128 128 $(for i in $(seq 1 128); do echo /tmp/corpus/a.flac; done)
# 3) 冷/热首帧
build/tests/bench_era_pool -latency /tmp/corpus/a.flac
# 4) scanner 元数据高压
SCANNER_MAX_PARALLELISM=8 ARCHOERA_DB_PATH=/tmp/s.db ARCHOERA_DATA_DIR=/tmp/sd \
  dotnet app/core/scanner/bin/Debug/net11.0/archoera-scanner.dll scan --dirs /tmp/scan_corpus --full
```

> **历史文本清理**：本文合并并**取代** `tests/bench/BENCH_2026-09-04.md`、`BENCH_2026-09-05.md`、`SCORE_2026-09-05.md`、`SCORE_2026-09-06.md`、`SCORE_results.md`、`REPORT_ERA_POOL_2026-09-10.md`、`REPORT_ERA_POOL_SCORE_2026-09-10.md`、`PERF_HOT_2026-09-10.md`、`tests/bench/data/*.csv`、`scanner/bench/REPORT_SCANNER_ASYNC_2026-09-10.md`（已删除，数据并入本文或为一次性产物）。保留作方法/设计引用：`docs/benchmark-industry-2026-09-05.md`、`docs/decode-optimization.md`、`docs/engine-master-pool-design.md`、`docs/audio-kernel-zig.md`。
