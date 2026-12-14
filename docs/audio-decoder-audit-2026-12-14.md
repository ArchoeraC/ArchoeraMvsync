# 音频引擎解码性能审计与修改方案（2026-12-14）

审计基线：`main@cb2d8fdd`。状态：**首轮已实施，语义契约已确认（见下）**。文中源码行号以此提交为准，路径省略 `app/core/audio-engine/`。伪代码描述行为约束，不是可直接应用的补丁。

> **实施记录（2026-12-14，基线 `cb2d8fdd`）**
>
> 已落地：**AAC-01**（ADTS 双游标扫描）、**MKA-01**（流式 FLAC 零尾窗）、
> **IO-01 方案 A**（文件源保留区间内有效前瞻缓存）、**DTS-02**（顺序帧读取 +
> 失步才重同步）、**DTS-01**（可证明头部等价的裸 core 只做头部扫描）、
> **MP3/MP2 精确帧长补读**（先读 4B 帧头，再只补本帧字节；free-format/无效头
> 仍读满缓冲）、**MLP-01**（`BB`/`BA` 主同步分别识别）。
>
> 本地验证：`zig build test` 788 项、`ctest` 48 项全绿；新旧 ReleaseFast 静态库
> 对 8 s 合成语料逐格式 PCM FNV 哈希完全一致（含 DTS/AC-3/MP3/MP2/AAC/ALAC/FLAC/
> MKA/Opus/WAV）。同机探针（`zk_decoder_open` → 4,096 帧循环读 → `close`，
> 读 `/proc/self/io`）结果：
>
> | 格式 | `rchar/输入` 旧 → 新 | 打开 ms 旧 → 新 | 备注 |
> |---|---:|---:|---|
> | ADTS | 2.14× → 2.14×（系统调用不变） | 7.9 → 0.4 | 收益在 memmove 与指令数 |
> | AAC M4A | 50.4× → 1.16× | 0.36 → 0.27 | `syscr` 548 → 15 |
> | ALAC M4A | 3.40× → 1.04× | 0.11 → 0.12 | `syscr` 224 → 36 |
> | MP3 | 41.0× → 1.13× | 0.06 → 0.07 | `syscr` 411 → 15 |
> | MP2 | 14.1× → 1.04× | 0.07 → 0.08 | `syscr` 364 → 32 |
> | DTS core | 102.6× → 2.00× | 20.4 → 0.79 | 创建 P50 同向下降 |
> | MKA-FLAC | 3.38× → 2.00× | 0.21 → 0.22 | 解码 20.5 → 12.4 ms |
> | FLAC / AC-3 / WAV | ≈1.0× | 持平 | 无回退 |
>
> **已确认的语义契约（2026-12-14 评审）：**
> - **DTS-01 保留**：可证明头部等价的裸 core 流在 `open` 只解首帧 + 扫帧头；
>   中途帧体损坏延迟到实际 `read` 以 `error.Corrupt` 返回，**不会以 0/EOF 收尾**。
>   实测 `--engine-mode 1` 对损坏样本输出 `EraAudio 解码错误: -3（损坏）`、退出码 3。
> - **DTS 首次读取失败的管线行为（已确认）**：现有管线只在 `open` / offset-seek
>   失败时回退 FFmpeg，**`read` 阶段不回退**。损坏帧在首个 `read` 返回错误，此时
>   尚无 PCM 交付；如需恢复旧 UX，可在“尚未交付 PCM”时增加 read 级回退，属独立
>   改动（本轮未做）。
> - **IO-01 方案 A 接受**：本地文件源在打开期间假定内容与布局稳定；`seek` 仅改变
>   逻辑读取位置，不承担外部文件修改的同步职责；需要读取修改后的内容时，关闭并
>   重新打开文件。契约已写入 `kernel/io.zig` 的 `file_cache` / `seek` 注释。
> - MKA 仍沿用 `FLAC tail_rate = 0`（不处理 `DiscardPadding`）；MLP 高位深输出
>   仍按 16 bit 声明，未扩大接管范围。
>
> **复核清单：**
> - [x] DTS 中途损坏 → `read` 明确 `Corrupt`，不被误判为 EOF（新增回归用例）。
> - [x] DTS 首次读取失败 → 已确认管线不回退 FFmpeg；错误码 `-3` 上报（CLI 实测）。
> - [x] IO 缓存区间起点、终点前一字节、右端点、跨区间读取、EOF 后反向 seek
>       （新增回归断言）。
> - [x] 随机 seek 后 PCM 与顺序解码一致：MP3 样本级 seek 4 组夹具 + DTS 裸 core
>       前进/回退 seek 新增逐字节对照；`ctest` 随机 seek 用例全绿。
> - [x] 两处契约写入源码注释与本文（§5、§6）。
>
> **第二轮复核（2026-12-14）：**
> - [x] **DTS callback Reader 副本状态**：`FrameReader.reader` 改为借用
>   `*io.Reader`，`StreamCtx` 持有唯一 `reader` 字段并由 `fr.reader` 指向它；
>   扫描/解码不再复制 Reader（callback 的 `buf_pos/buf_len` 与宿主位置只有一份）。
>   新增 callback 源逐字节 PCM 对齐、“头部扫描后回退完整扫描仍从头开始”两项回归。
>   两项均用 1537 B 窗口读取 6144 B 夹具，断言实际发生宿主回绕；头部扫描直接
>   计入已解码的首帧，省去一次回绕和重复读取。
> - [x] **DTS 连续 seek 用例修正**：改为同一会话 `10→45→20→5→40 ms`，其中
>   `45→20`、`20→5` 为真实回退并断言 `backward_seeks == 2`，逐字节对齐顺序解码。
> - [x] **MLP / TrueHD 探测回归**：`BB`→`.mlp`、`BA`→`.truehd`（偏移 0/4、负例、
>   probe 不消耗位置）；两处同时命中时，probe 与 `mlp.open` 均优先偏移 4。
>   `mlp.open` 主同步识别单测。CLI 实测 `a.mlp`（BB）已接管并
>   转码完成；TrueHD 的首读 `Corrupt` 在第三轮定位并修复（见下）。
> - [x] 重新执行：`zig build test` **788 项全绿**；Release 重建 + `ctest` **48 项全绿**。
>
> **第三轮复核（TrueHD 首读 Corrupt）：**
> - 根因 1：TrueHD 单 substream（`num_substreams=1`）时 `substream[0].mask`
>   未按验收基准落定（原实现只在多 substream 时赋值），restart header 的
>   `ch_assign` 经 `thdExtractChannel(mask=0)` 失败 → 首帧 `Corrupt`。已补齐
>   1/2/多 substream 的 stereo / mono / stream2 mask 选择；MLP 多 substream 的
>   布局同步修正到最后一个 substream。
> - 根因 2（修完 mask 后暴露）：`decodeFrame` 在 EOF/截断返回 `false` 时未清空
>   上一帧待发窗口，`readImpl` 会把最后一帧反复投放（形式上的无限流）。EOF 改为
>   粘滞，每帧入口清空窗口，EOF 后 `read` 恒为 0。
> - 回归：新增 4 个夹具（MLP/TrueHD × 立体声/5.1，ffmpeg 编码，参考 s16 逐字节）
>   与“EOF 后连续 read 必须为 0”断言；`zig build test` **792 项全绿**、
>   `ctest` **48 项全绿**。CLI `a.thd`/`a.mlp` 均接管并转码完成；8 s 立体声与
>   5.1 TrueHD 的 PCM 哈希与 ffmpeg s16→float 参考完全一致。
>
> **第四轮复核（MLP / TrueHD 原生 24-bit 输出）：**
> - 输出宽度由 major sync 的 `group1_bits` 决定：`≤16 → s16`，`>16 → 打包 s24`
>   （小端、符号扩展）；`DecoderCtx.sample_bytes` 会话内固定，`Info.bits_per_sample`
>   随之声明 16/24。16-bit 分支保持原 `sample >> 8` 截断次序。
> - 既有 `m_test/t_test/m51/t51` 实际是 24-bit 容器（`group1_bits=24`，低 8 位
>   非零）；现按 24-bit 原生产出，旧 `ref_*.s16` 作为高 16 位回归锚点。新增
>   `m16`（真正 group1_bits=16）与 24-bit 立体声/5.1 夹具，`ref24_*.s24` 与
>   ffmpeg `-f s24le` 逐字节一致。
> - 内核 `zig build test` **799 项全绿**；引擎新增 `zk` 24-bit 契约测试
>   （s24→float 归一化 + EOF 粘滞）。未覆盖：MLP 20-bit（无编码器夹具）、
>   非帧对齐 TrueHD 的尾块 `shorten_by` padding（既有范围外）。
> - 补充复核：MLP/TrueHD 从头重解时同步重置样本位置与解码历史，移除百万帧
>   定位上限；四个夹具均在 EOF 后连续定位至 17、51、0 ms，分别读取 97 帧
>   与顺序 PCM 对齐。预读和帧体遇到短读继续补齐，读到 0 才判定输入结束。



## 1. 评审摘要

**先做 ADTS 游标、MKA-FLAC 零尾窗、文件缓存复用、DTS 顺序读取。** 每项独立复测；达到目标即停止扩展。DTS 轻量扫描需先确认报错时点。表中 M 指百万条用户态指令，目标只适用于本次语料。

| 顺序 | 编号 | 已确认的行为 | 拟修改内容 | 首轮验收目标（非实测收益） |
|---|---|---|---|---|
| 0 | BENCH | 冷启动计时混入销毁；指定后端不保证实际接管 | 分阶段计时、记录真实后端及构建来源 | 失败、回退、无 PCM 不进入自研成绩 |
| 1 | AAC-01 | ADTS 逐帧压实扫描区，约 470 KiB 输入搬移 43.3 MiB | 双游标，只在补读时压实 | 搬移 ≤ 2 MB；完整管线 ≤ 480 M 条指令 |
| 2 | MKA-01 | FLAC 不裁尾仍保留 65,536 帧 | 打开和重置时取消尾窗 | MKA-FLAC 直接内核 ≤ 530 M 条指令 |
| 3 | IO-01 | 小包定位使 16 KiB 前瞻缓存反复失效 | 文件源复用有效区间，校正逐包读取 | AAC-M4A、MP3、MP2 逻辑读取 ≤ 2×；ALAC ≤ 1.5× |
| 4 | DTS-02 | 正常帧也要搜索同步字，再分别定位帧头、帧体 | 顺序读取，失步才搜索 | 与 DTS-01 合并验收读取 ≤ 3× |
| 5 | DTS-01 | 裸 Core 打开时完整解码，播放时再解一次 | 对可证明输出规格的帧流只扫描头部 | 完整管线 ≤ 1,300 M 条指令；创建耗时 P50 下降 ≥ 80% |
| 按需 | MKA-02 | 其他格式释放 PCM 后仍搬移尾窗 | 仅在对应音轨实测为热点时改队列 | 裁尾不变、搬移减少、峰值 RSS 不增 |
| 独立 | MLP-01/02 | 裸 MLP 回退；TrueHD 接管后首帧报错 | 核对识别、访问单元及输出位深 | 可支持样本完整解码；未支持样本正确回退 |

**评审时需要决定：**

- [ ] DTS：是否允许原先在 `open` 暴露的后续帧体损坏推迟到 `read` 报错？若不允许，保留完整扫描，仅实施 DTS-02。
- [ ] IO：本地媒体打开期间能否按内容不变处理？若要求显式 seek 可刷新外部修改，保持公共 `seek` 行为，只在已知顺序读取点优化。
- [ ] MKA：本轮是否沿用 `FLAC tail_rate = 0` 的既有语义？若需要支持 FLAC `DiscardPadding`，先定义预期输出，再决定能否绕过尾窗。
- [ ] MLP/TrueHD：高位深流未验证前，是否优先让不支持的规格由现有 FFmpeg 后端处理？

默认沿用 [解码提速专项 §4](decode-optimization.md) 的精度中性约束：不新增持久缓冲或预读层；不降低位深，不改变浮点运算顺序，不放宽校验或删除错误处理。每项优化独立提交，文件拆分另行提交。

## 2. 测量口径和原始基线

### 2.1 环境与边界

- Linux x86_64 / WSL，i7-1180G7，6 个可用逻辑核。Zig 0.17.1 `ReleaseFast`，CMake `Release`，系统 FFmpeg 9.1。此处的 Stable 是同一 C 管线的 FFmpeg 后端，不是另一进程运行的 FFmpeg CLI，也不是 9 月报告的定制 FFmpeg。
- 独立构建目录 `build/audit-cb2d8fdd/`。新建 Zig 静态库和 CMake 链接用库 SHA-256 均为 `4d3513c497f63b796ed974e1372945b6be155c3cc766d041514204b7be13c045`。复用本地变速静态库，测试未启用变速。
- 主语料为 30 秒 48 kHz 双声道 16 位合成扫频；Speex 转为 16 kHz 单声道。M4A→ADTS、FLAC→MKA 只重封装。AAC 容器对编码延迟和末尾填充的处理不同，比较性能时保留各自输出长度。
- 完整管线：绑逻辑核 2，每后端预热一次，再交替顺序运行三轮取中位数。`tests/bench/insn_count.c` 用 `perf_event_open` 计用户态指令和周期。计时含进程启动、打开、解码、转换、PCM 写文件和退出。虚拟机墙钟波动大，不宜据此解释几个百分点的差异。
- 直接内核：通过 `zk_decoder_open` / `zk_decoder_open_mem` → `zk_decoder_read`（每次最多 4,096 帧）→ `zk_decoder_close`，不写 PCM 文件。包含解封装、转浮点等开销，不等于纯数学内核。文件/内存指令对照的计数还包含探针启动和输入准备，两路使用相同准备步骤。
- 读取量：文件源打开前后至关闭的 `/proc/self/io` 差值，`rchar / 输入字节数` 为逻辑读取倍数；`syscr` 为近似读取调用数。含页缓存命中和少量探针开销，不是物理磁盘流量。不能把倍数直接换算成提速倍数。
- 热点：直接内核用 `ITIMER_PROF` 周期采样，函数级每格式重复 6 次，重点格式另做 8 次行级采样。按共享库内可映射样本统计，函数和行号来自不同轮次；内联、短任务、库外执行会影响归属。占比用于排序，不是可直接兑现的加速比例。

### 2.2 完整管线与直接内核读取量

双值为 **自研 / Stable**（已核对实际后端）；最后两列单独测量直接内核文件源。

| 格式 | 指令 M | 耗时 ms | 读取倍数 | 读取调用约数 |
|---|---:|---:|---:|---:|
| DTS Core | 1,883 / 457 | 206.04 / 65.36 | 103.89 | 17,048 |
| AAC ADTS | 641 / 211 | 79.09 / 50.23 | 2.03 | 47 |
| MKA-FLAC | 976 / 371 | 189.94 / 97.22 | 2.48 | 55 |
| Vorbis | 432 / 222 | 59.34 / 45.43 | 1.48 | 11 |
| AC-3 | 483 / 251 | 71.12 / 49.94 | 1.02 | 56 |
| E-AC-3 | 480 / 250 | 76.01 / 51.22 | 1.02 | 56 |
| WMA v2 | 403 / 211 | 61.45 / 59.12 | 1.00 | 2 |
| AAC M4A | 386 / 216 | 107.85 / 77.22 | 48.93 | 1,567 |
| FLAC | 563 / 377 | 85.04 / 72.91 | 1.02 | 136 |
| ALAC M4A | 1,046 / 727 | 123.36 / 87.87 | 2.74 | 480 |
| MP3 | 310 / 256 | 62.54 / 70.80 | 42.21 | 1,325 |
| TTA | 858 / 725 | 121.37 / 101.12 | 1.02 | 32 |
| WavPack | 991 / 887 | 123.14 / 122.23 | 1.00 | 123 |
| Opus | 601 / 546 | 125.76 / 120.92 | 1.16 | 92 |
| Speex | 287 / 304 | 46.49 / 45.62 | 1.76 | 15 |
| MP2 | 318 / 486 | 75.48 / 74.15 | 14.18 | 1,278 |
| WAV | 124 / 422 | 45.31 / 59.99 | 1.01 | 358 |

裸 MLP 的两路实际都是 FFmpeg；TrueHD 自研端无有效输出。两项排除，详见 §7。

### 2.3 对照实验

| 直接内核 | 文件源 M | 内存源 M | 解释 |
|---|---:|---:|---|
| FLAC | 460.1 | 443.5 | 与 MKA 使用同一 FLAC 码流 |
| MKA-FLAC | 869.9 | 870.0 | 换内存源后仍有明显额外开销 |
| AAC M4A | 284.4 | 284.1 | 读取放大很高，但用户态指令差很小 |
| AAC ADTS | 539.1 | 539.2 | 相同 AAC 码流，额外约 255 M 条指令 |
| DTS | 1,784.2 | 1,810.2 | 内存源仍执行两遍解码 |
| MP3 | 209.8 | 209.6 | 优先验收读取量，不承诺等比例 CPU 收益 |
| MP2 | 218.8 | 218.6 | 同上 |
| AC-3 | 379.9 | 379.8 | 重点看系数和位分配计算 |

热池首帧复核（逻辑核 4，9 轮，P50，单位 µs）：

| 格式 | 创建：自研 / Stable | 创建后到首次产出：自研 / Stable |
|---|---:|---:|
| DTS | 126,232 / 1,856 | 561 / 52 |
| ADTS | 25,999 / 1,173 | 246 / 45 |
| MKA-FLAC | 293 / 446 | 3,234 / 286 |
| FLAC | 31 / 315 | 158 / 248 |

两列分开统计，不相加冒充端到端 P50。另一次 15 轮 DTS 创建 P50 为 413,028 µs，说明需同机交替 A/B，不能把绝对毫秒数作为跨机门槛。

## 3. AAC-01：ADTS 精确时长扫描

**位置：** [adts.zig:353](../app/core/audio-engine/kernel/fmt/adts.zig#L353)、[countFrames:427–498](../app/core/audio-engine/kernel/fmt/adts.zig#L427)。

扫描区已有 64 KiB。每识别一帧，第 493 行将未消费部分整体前移。按本次 480,569 字节、1,408 帧文件的实际帧长复算，正常路径累计搬移 **45,361,883 字节**（94.4×，计算值而非硬件计数）。行级采样 28/89 命中该行。现有函数注释承诺恢复位置，但部分提前 `return null` 绕过末尾 seek。

**修改：** 复用原数组，未消费范围为 `[begin,end)`。连续补读时底层游标已在窗口末尾，无需逐次 seek。只维护一个绝对量：窗口起点 `base`；当前帧偏移为 `base + begin`。

```text
countFrames(reader, start, size):
    base = start; begin = end = frames = 0
    result = scan(reader, size)                 # 包括失败出口
    restore reader to start or report seek failure
    return result

ensure(n):
    if end - begin >= n: return ready
    if begin != 0:
        move buf[begin:end] to buf[0:]          # 只在补读时压实一次
        base += begin; end -= begin; begin = 0
    while end < n:
        got = read into buf[end:]; propagate I/O errors
        if got == 0: return eof
        end += got
    return ready

while ensure(header_size) == ready:
    length = parse existing sync and 13-bit length at begin
    if invalid:
        resync within existing bound, retaining possible split sync byte
        advance begin; stop if no progress
        continue
    if ensure(length) == eof: break             # 不计截断尾帧
    frames += 1; begin += length
```

**约束：** 仅改扫描窗口。正常 EOF 返回完整帧数；扫描不可靠沿用码率估算；恢复失败单独报告。`countFrames` 当前返回 `?u64`，若要向上传递恢复错误，需同步调整签名和调用点。保留扫描上限、CRC 头、PCE/SBR/PS 前四帧探测及历史重置。

**验证：** 构造帧头跨块、帧体跨块、最后只剩一个同步字节、短读多次、垃圾段重同步、末帧截断、ID3 前缀和不可恢复 seek。比较准确/估计时长标志、首帧位置、帧数与旧版 PCM。通过测试计数器或离线重放记录搬移字节，正式构建不常驻计数器。

## 4. MKA-01/02：取消无用尾窗，保留必要裁尾

**位置：** [初始化:656–668](../app/core/audio-engine/kernel/fmt/mka/lib.zig#L656)、[readDelegated:1046](../app/core/audio-engine/kernel/fmt/mka/lib.zig#L1046)、[tightenTail:1092](../app/core/audio-engine/kernel/fmt/mka/lib.zig#L1092)、[resetStream:1157](../app/core/audio-engine/kernel/fmt/mka/lib.zig#L1157)。

流式 FLAC 设置 `priming = 0, tail_rate = 0`，EOF 不执行丢尾，却与其他格式一样保留 `1 << 16` 帧。16 位双声道对应 256 KiB。每释放一小块，`readDelegated:1057` 又把剩余数据移到头部；行级采样 **94/203** 命中该行。裸 FLAC 与 MKA 输出相同，直接内核差约 410 M 条指令。

### MKA-01：先只改流式 FLAC

```text
initStreamingTail(codec, tail_rate, frame_bytes):   # 仅流式委托路径
    bypass = codec == FLAC and tail_rate == 0
    reserve_hold_bytes = 0 if bypass else tail_guard_frames * frame_bytes
    tail_settled = bypass
```

`open` 与 `resetStream` 复用该策略。重置时在 `openInner` 重新确认 `frame_bytes` 后计算，避免使用旧规格。首版沿用 `readDelegated`，不动 EOF、位置记账和短读语义。若仍未达标且采样确认 `scratch → reserve → out` 占主导，再试无待发数据、无首尾裁剪时直写调用方。

### MKA-02：需要延迟裁尾的路径

本次仅测了 MKA-FLAC。先补测 MKA-Opus 等确需裁尾的音轨；若搬移仍显著，复用 `reserve`，以 `head/used` 表示有效区间。进入环形模式前确认原容量足够容纳尾窗和一次内层最大产出，不按旧下标跨扩容操作。

```text
available = max(used - hold, 0)
emit = min(available, remaining_output_bytes) aligned to frame_bytes
if emit > 0:
    copy at most two contiguous spans into output
    head = (head + emit) mod capacity; used -= emit
else if not inner_eof:
    decode into existing scratch; skip remaining priming
    append body in at most two spans; update used
else if not tail_settled:
    hold = min(discard_frames, guard_frames, used / frame_bytes) * frame_bytes
    tail_settled = true
else:
    finish without emitting the held tail
```

**边界：** `isDone()` 与 `tightenTail()` 同步改用 `used`。空队列不对零容量取模；EOF 只收紧一次；重置清空头、长度和裁尾状态。覆盖 Opus Pre-skip、CodecDelay、DiscardPadding、短于或等于尾窗、环绕读写、单帧请求、反复 seek。对比逐帧 PCM 和最后一帧位置。

**独立正确性检查：** [feedRead:1493](../app/core/audio-engine/kernel/fmt/mka/lib.zig#L1493) 将部分 `feedRefill` 错误转换为 EOF，外层又会在 `feed.eof` 时吞掉部分错误。建议区分正常耗尽与源错误，先交付已产出的合法数据，再按接口契约报告真实错误。此项单独验证，不和队列优化混合。

## 5. IO-01：顺序小包与文件缓存

**位置：** [Reader.seek:244](../app/core/audio-engine/kernel/io.zig#L244)、[readFile:375](../app/core/audio-engine/kernel/io.zig#L375)、[Reader.readAt:184](../app/core/audio-engine/kernel/io.zig#L184)、[M4A decodeOneFrame:2092](../app/core/audio-engine/kernel/fmt/m4a.zig#L2092)、[MP3 readImpl:537](../app/core/audio-engine/kernel/fmt/mp3/lib.zig#L537)。

`seek` 在文件路径无条件清空缓存；`readFile` 对小请求在未命中时读取最多 16 KiB。M4A 的局部 `readAt` 是 `seek + read`，与不推进文件游标的 `io.Reader.readAt` 不同。MP3/MP2 每帧读入一个窗口，`next_offset` 可能落在已读窗口内部；只跳过同位置 seek 不足以解决它们。

**按文件一致性契约二选一，不叠加两套快路径：**

> **本轮采用方案 A（已确认契约）：** 本地文件源在打开期间假定内容与布局稳定；
> `seek` 仅改变逻辑读取位置，不承担外部文件修改的同步职责。落点在当前前瞻缓存
> 有效区间内则保留缓存，区间外作废；需要读取修改后的内容时关闭并重新打开文件。
> 实现见 `kernel/io.zig` 的 `file_cache` / `seek` 注释。

```text
方案 A：允许保留本地文件缓存
positionFile(target):
    check abort; resolve origin and validate target as today
    if source != file: use existing source-specific implementation
    inside = target >= cache_start and target - cache_start < cache_len
    if not inside: invalidate cache
    logical_pos = target

方案 B：显式 seek 必须刷新文件内容
readM4aSample(sample):
    if file and logical_pos == sample.offset: read normally
    else: use existing position + read semantics
    require bytes_read == sample.size
```

- **A：** 先只改文件源，复测四种输入。区间用差值判断，右端点不命中；保留取消检查、`peek` 和 `readAt` 的位置契约。若达标，不改格式层。
- **B：** M4A 仅跳过连续包定位，交错音视频、非连续 chunk 仍定位。MP3/MP2 若仍超标，再复用 `frame_buf` 未消费后缀，跨窗补读；按实际 `info.frame_bytes` 推进，保留自由码率、填充、Xing/LAME、位储备、失步搜索及惰性索引。绝对位置直读仍可能每包一次系统调用。

**验证：** 文件缓存首字节、末字节、右端点、跨块请求、后退、EOF、负定位、`.current/.end`、取消、短读、流式回调失败。对照同一请求序列下的内存源字节与位置。关注 `syscr`、`rchar`、系统态 CPU 和首帧，不以指令数作为唯一验收条件。

## 6. DTS Core：分离定位、扫描和正式解码

### DTS-02：正常帧不走重同步

**位置：** [FrameReader.next:466](../app/core/audio-engine/kernel/fmt/dts/lib.zig#L466)、[findSyncFrom:504](../app/core/audio-engine/kernel/fmt/dts/lib.zig#L504)。现有路径每帧搜索窗口，再定位读取头部，再定位帧体。两轮遍历叠加后，约 5.1 MiB 输入实际产生约 530 MiB 逻辑读取。

```text
nextFrame():
    off = next_off
    while off < file_size:
        position only if needed; read exact header into existing frame_buf
        if no valid header or impossible size:
            off = findSyncFrom(off + 1) or EOF
            continue
        if frame_size > file_size - off: finish as incomplete tail
        read exact remaining body sequentially, without rereading header
        apply le16 conversion once, if needed
        next_off = off + frame_size
        return frame
```

保留同步字跨扫描窗口时最后 3 字节、伪同步至少前进 1 字节、截断尾帧规则和大小端处理。短读与真正 I/O 错误分开处理。优先单独落地此项，仍用原全解码扫描，便于隔离读取收益。

### DTS-01：避免为了统计时长重复完整解码

**位置：** [scanStreamCore:546](../app/core/audio-engine/kernel/fmt/dts/lib.zig#L546)、[openStreamCore:732](../app/core/audio-engine/kernel/fmt/dts/lib.zig#L732)、[decodeNextFrame:609](../app/core/audio-engine/kernel/fmt/dts/lib.zig#L609)、[core.filter:1489](../app/core/audio-engine/kernel/fmt/dts/core.zig#L1489)。

`scanStreamCore()` 为确定 `sr/ch/total_samples/max_interleaved` 逐帧执行 `dec.decode`，随后回到文件开头，播放再解码一次。`StreamCtx.read()` 使用 `total_samples` 截止输出，`decodeNextFrame()` 校验队列长度，因此错误估算会导致截断或误报损坏，不能简单用文件大小除以首帧大小。

```text
scanCore(reader):
    if not eligible raw seekable core: use original path
    parse and fully decode first valid frame with isolated state
    verify header-derived sample count and output layout against first frame
    if not provable: restart original full scan from byte zero
    for each complete frame header, including the first exactly once:
        if unsupported extension, varying layout/rate or uncertain sample count:
            release temporary state; restart original full scan from byte zero
        samples = checked(pcm_blocks * samples_per_block)  # ordinary core only
        total = checked(total + samples)
        max_interleaved = max(max_interleaved, checked(samples * channels))
        advance by validated frame_size; reuse resync rules
    restore reader; create fresh playback decoder; publish exact metadata
```

**不能推断的流：** X96 合成会影响样本数；扩展声道或流内参数变化可能改变输出规格。若仅看头部无法可靠排除，须保留完整扫描。DTS-HD 容器、EXSS-only、LBR、XLL 不适用本快路径。遇真实错误、取消、内存不足不能伪装成普通回退。首次试验允许首帧多解一次，避免引入额外 PCM 缓存或复用错误历史状态。

> **报错时点契约（2026-12-14 确认）：** 本快路径不在 `open` 解码后续帧体；
> 帧体损坏延迟到实际 `read` 时返回 `error.Corrupt`，**绝不以 0/EOF 收尾**
> （帧数未达 `total_samples` 时提前耗尽同样判 `Corrupt`）。现有管线只在
> `open` / offset-seek 失败时回退 FFmpeg，read 阶段不回退；损坏样本实测上报
> `-3（损坏）`，首个 read 失败发生在任何 PCM 交付之前。契约见
> `kernel/fmt/dts/lib.zig` 的 `scanStreamCoreHeaders` 注释。

**验证：** 对比旧扫描的四个输出字段、整曲 PCM、顺序/随机 seek、尾帧与 EOF。覆盖 BE/LE、变帧长、前导垃圾、伪同步、残帧、扩展流和中途参数变化。检查首帧、全曲、峰值 RSS；对损坏中间帧单独记录报错时点。即使优化成功，头部扫描仍随帧数增长，不等同于常数时间打开。

## 7. 独立正确性问题：MLP / TrueHD

| 输入 | 首 8 字节 | 请求自研后实际行为 | Stable |
|---|---|---|---|
| `a.mlp` | `c0 4e ff d8 f8 72 6f bb` | 直接内核拒绝，管线回退 FFmpeg | 1,440,000 帧 |
| `a.thd` | `c0 4e ff d8 f8 72 6f ba` | 接管成功，首读 `-3 / Corrupt`，0 帧，四次复现 | 1,440,000 帧 |

**识别问题：** [probe.zig:324](../app/core/audio-engine/kernel/probe.zig#L324) 和 [mlp/lib.zig:1181](../app/core/audio-engine/kernel/fmt/mlp/lib.zig#L1181) 的对应检测只匹配 `BA`；`registry.zig:99–100` 已登记两类。`readAccessUnit:903` 的 31 位比较则可覆盖两类。建议共享主同步解析，明确区分 `BB` 与 `BA`，验证候选偏移、可用长度及扩展头实际长度。不要仅凭扩展名或同步字宣布可接管。

**首读失败：** TrueHD 已进入 [decodeFrame:1023](../app/core/audio-engine/kernel/fmt/mlp/lib.zig#L1023) 对应的读取路径。具体触发条件未定位，不能归因于 MLP 的 `BB` 检测差异。用测试构建分阶段记录第一个失败点：访问单元长度 → 主同步长度和校验 → 子流边界 → 重启头 → 矩阵/通道 → PCM 输出。以更小的合法样本固化回归，保留校验。

**接管策略：** 有充分证据表明规格不支持时在打开阶段返回 `Unsupported`；真实截断/损坏仍报告错误。若试解首访问单元，必须保留已解输出或完整恢复读取与解码状态，避免少帧、重复帧或非寻址流无法回退。不要在已交付 PCM 后静默从头切换后端。

**高位深：** 当前 `readImpl:1073` 按每声道 2 字节计算，`open:1212` 声明 16 位。分别用 16/24 位输入核对源位深、元数据、实际有效位和参考 PCM；尚未证明高位深保真。处理顺序为先验收输出能力，再扩大接管范围。

> **2026-12-14 修复记录：** 首读 `Corrupt` 的触发点在
> `readRestartHeader` 的 `thdExtractChannel(s.substream[substr].mask, …)`：
> TrueHD 单 substream 的 `mask` 未赋值，任何 `ch_assign` 都映射失败。修复后
> 立体声/5.1 TrueHD 与 MLP 均与 ffmpeg 参考 s16 逐字节一致。另修复 EOF 后
> `readImpl` 重复投放最后一帧的粘滞 EOF 问题（详见 §1 实施记录第三轮）。
>
> **高位深已落地：** 同一轮后续实现按 `group1_bits` 输出原生 s16 / 打包 s24；
> 24-bit 立体声/5.1 MLP/TrueHD 与 ffmpeg `-f s24le` 逐字节一致（见 §1 第四轮）。
> TrueHD 尾块修复见下。
>
> **尾块复核：** TrueHD 在最后一块后按 16 位对齐，排除可选校验字后读取
> `D234` 结束标记及 `shorten_by`，裁剪量不超过当前子流实际样本数。
> 48 kHz 立体声 4781、4799、4800、4801 帧的 CLI 输出与 FFmpeg 显式指定
> `-f truehd` 的 f32le 逐字节一致。4801 帧夹具覆盖首次越尾 seek、回退、
> 最后一帧及 EOF。
>
> **校验与覆盖补齐（见 §7.2）：** restart header 校验字改为完整校验并拒绝失配；
> 新增 96/192 kHz MLP/TrueHD、7.1 多子流 TrueHD、MLP 20-bit 夹具与完整 PCM/seek
> 回归；本地文件/内存源取消 16 MiB 惰性扫描人为上限，回调源保留并完成预算耗尽
> 实测。Zig **813/813**、CTest **48/48** 通过。

### 7.2 校验、高采样率、7.1 与 MLP 20-bit 夹具（2026-12-14）

- **Restart Header Checksum：** `readRestartHeader` 原先只读取 8 位校验字。
  现按上游 `ff_mlp_restart_checksum`（AV_CRC_8_EBU 多项式 0x1D、逐位尾处理，
  覆盖 restart header 自身与校验字）计算并比对；失配返回 `error.Corrupt`，
  `probeSafeRestart` 因此不会把损坏头当作安全点，稀疏索引自动跳过/回退。
  增加截断长度守卫（校验所需字节不足即 `Corrupt`）。新增回归篡改 `m_test`
  首 AU 校验位（byte 50 bit7）断言首读 `Corrupt`。与 FFmpeg 仅打 warning 不同，
  本内核选择严格拒绝损坏重启头；所有现有/新增夹具校验均通过。
  多子流解码直接传播重启头和解码参数错误。翻转 `t24_71.thd` 首子流 byte 52
  bit7 后，索引跳过首 AU，顺序首读返回 `Corrupt`；CLI 退出码 3，仅写 WAV 头。
- **高采样率 TrueHD/MLP：** 新增 96 kHz、192 kHz 立体声 24-bit 夹具各一对
  （MLP + TrueHD，0.1 s，`access_unit_size` 80/160，适配
  `MAX_BLOCKSIZE=160`/`MAX_BLOCKSIZE_POW2=256`）。整曲 PCM 与 ffmpeg
  `-f s24le` 参考逐字节一致（MLP 与 TrueHD 参考相同），并加入稀疏索引
  Phase 0 逐安全点重启与反复 seek/EOF 回退矩阵；`open` 正确报告
  96000/192000 Hz、2ch、24-bit。
- **7.1 多子流覆盖：** ffmpeg `mlpenc` 布局表最多 5.1，故新增**无压缩 raw PCM
  TrueHD** 8ch/2-substream 夹具（48 kHz、0.1 s、floating 8 路不同频率/幅度正弦）：
  major sync 复用合法 TrueHD 头并设 `channel_arrangement=15`、
  `channel_arrangement8=79`（FL/FR/FC/LFE/BL/BR/SL/SR）、重算 CRC16；
  sub0=0..1、sub1=2..7（`max_matrix_channel=7`、`noise_type=1` 满足上游
  >6 声道要求），restart header 写标准校验字，substream 头 parity 精确计算。
  ffmpeg 识别为 `7.1`/8ch 并解码得到与源逐字节一致的 s24 PCM 且无告警；
  内核整曲 PCM 与参考一致（独立声道信号验证声道映射），稀疏索引 Phase 0、
  完整 seek 序列与 8ch 缓冲均覆盖。MLP 格式布局表最大 6ch（5.1），7.1 仅
  TrueHD。
- **MLP 20-bit：** ffmpeg `mlpenc` 仍为 `TODO 20 bits`，只能产出 16/24-bit。
  新增夹具由 20-bit 量化源（24-bit 容器低 4 位清零）经 ffmpeg MLP 编码后，
  将每个 major sync 的 `group1_bits` 索引由 24 改为 20 并重算 major CRC16；
  ffprobe 报告 `bits_per_raw_sample=20`，ffmpeg `-f mlp -f s24le` 解码与源
  WAV payload 逐字节一致（无告警）。内核按 24-bit 打包容器输出
  （`bits_per_sample=24`、3 字节/样本，满足引擎 `convert` 契约），整曲 PCM
  与 `ref20_stereo.s24` 逐字节一致且每样本低 4 位保持 0；索引/seek 矩阵覆盖。
  限制：该夹具是合法头字段改写而非编码器原生 20-bit 编码，验证的是解码器
  对 20-bit 容器的位深声明、24-bit 容器对齐与低位保真。
- **扫描预算实测：** 本地文件/内存源 `idx_scan_budget` 设为无界（仍受文件大小
  与 65,536 索引项上限约束），可寻址回调源保留 16 MiB；新增用例把预算调为
  4096 字节强制耗尽，验证从最近安全点/从头重解后位置与 PCM 仍逐字节正确。
  合成 8 分钟流（16× `a.thd` 拼接，33,160,864 字节，480 s）新会话首次 seek：
  15 s 文件 4.0 ms / 回调 4.3 ms；470 s 文件 90.0 ms（全量头扫描）、内存
  89.5 ms、回调 1090.9 ms（16 MiB 预算耗尽后重解剩余约 238 s 音频）。
  回调预算限制单次扫描的逻辑读取，不包含底层预读及后续重解。剩余不足 4 字节
  不读帧头，预算无法覆盖完整 AU 时不读帧体、不推进覆盖边界。预算耗尽
  后耗时随目标距离近似线性增长（2 小时级流可能达数十秒），属已知权衡。

### 7.1 长音频 seek：独立重启点稀疏索引（2026-12-14 已实施）

原 `seekMsImpl` 从文件头重解到目标；现改为**安全 restart 点稀疏索引 +
最近安全点有界重解**，与顺序解码逐位一致，且失败自动回退。

- **安全点定义**：major sync AU，且 `0..max_decoded_substream` 每个 substream
  在本 AU 内都实际读到 restart header；restart 后第一个 decoding params 块中
  `FIR order == 0` 且（`IIR order == 0` 或 IIR 显式携带 state，新增
  `FilterParams.state_present` 判定）。`readAccessUnit` 解析完整 AU 后写入
  `Ctx.au_safe`（`probeSafeRestart` 走同一判定）。
- **依据**：restart header 不携带 FIR/IIR delay line，只把 order 置 0；
  `noisegen_seed`/matrix/quant/output_shift/ch_assign 都从 restart +
  decoding params 重建。若首块不重新启用 FIR/IIR，delay line 会在 ≤8 样本内
  被当前输出覆盖，后续启用滤波器仍确定。
- **索引结构**：`IndexEntry { offset: u64, sample_pos: i64, safe: bool }`，只记
  安全 AU 起点（2 字节长度前缀偏移）与首样本累计位置；默认步长
  `sample_rate / 2`（500 ms）；上限 `MAX_INDEX_ENTRIES = 65_536`，满后保留偶数
  项抽稀并步长翻倍（内存/成本有界，禁止无界增长）。2 小时约 346 KB。
- **流参数指纹**：major sync 的 stream type / access unit size / substream
  数量与 mask / 采样率 / 声道变化时停用索引，seek 回退从头重解。
- **构建**：顺序回放增量记录；首次前进 seek 从已覆盖边界按长度前缀惰性扫描
  （只解析到 restart/首个 decoding params，不完整解码）。本地文件/内存源
  不设 16 MiB 人为预算上限（受文件大小与 65,536 项索引上限约束），
  `random_access == true` 的回调源保留 16 MiB 扫描预算；`random_access ==
  false` 的回调源不建索引、不做回退扫描。
- **seek**：二分找 `sample_pos <= target` 的最近安全 entry → 重置
  Ctx/reader/EOF/out → `total_samples = entry.sample_pos` → 解到 target
  （帧内 skip）；`position_samples == target` 契约不变。候选失败回退更早
  entry，全部失败/无安全点则走原有从头重解。
- **夹具统计**：16 个夹具（16/24-bit、20-bit 容器、2.0/5.1/7.1、96/192 kHz、
  MLP/TrueHD）在 Phase 0 均有独立安全点，从每个安全点重置解码 640 样本与整曲
  顺序解码逐字节一致（既有 10 个 0.1 s 流 8/8、0.25 s 流 19/19；新增 6 个
  0.1 s 流 8/8）。审计 `a.thd`（30 s、36,000 AU、2,250 major sync）实测
  2,250/2,250 安全。
- **回归**：稀疏索引/校验/夹具相关新增用例覆盖 Phase 0 统计、反复 seek 与
  EOF 回退、惰性扫描首次 seek 与跨目标续扫、扫描预算耗尽回退、损坏候选回退、
  禁用索引/`random_access=false` 回退、满容量抽稀、截断尾帧不越界、
  restart checksum 拒绝、96/192 kHz、7.1 多子流与 20-bit 完整 PCM。
  补充多子流错误传播和扫描预算边界后，`zig build test -j1` **815/815 全绿**、ReleaseFast 重建成功、`ctest`
  **48/48 全绿**。
- **30 s 长夹具实测**：对 `a.thd` / `a.mlp` 在新会话中依次 seek
  `{15000, 29000, 1000, 29990, 17, 25000, 0}` ms，每次读 4096 帧与整曲全量
  解码逐字节一致；首次 15 s seek 含惰性扫描为 17.68 ms（TrueHD）/ 31.11 ms
  （MLP），后续 seek 为 1.85–12.22 ms（TrueHD）/ 5.62–20.00 ms（MLP），
  均满足 `position_samples == target`。
- **尾块与回退**：惰性扫描发现 AU 末尾疑似 TrueHD 裁尾标记时停在该 AU 前，
  由实际解码推进覆盖位置。扫描中参数变化停用索引后，本次 seek 也从头重解。
- **仍未覆盖/风险**：流内参数域变化选择停用索引而非重建；回调源 16 MiB
  扫描预算耗尽后重解距离可超过一个步长（实测与权衡见 §7.2）；截断异常流
  仍按既有方式在解码时报错，不保证所有截断位置都能定位。

## 8. 第二轮：重测后再选择计算热点

以下是第一轮函数采样占比，含内联代码。不同格式不可直接比较百分比。第一轮修改会改变占比，应按优化后的绝对 CPU 时间和指令数重新排序。

| 格式 | 主要热点（约） | 建议的最小实验 |
|---|---|---|
| FLAC | `decodeResiduals` 50%、`decodeContent` 25% | Rice 分区常量外提、常用 LPC 阶数专用化，见下文 |
| ALAC | `decodeScalar` 44%、`lpcPrediction` 34% | 先看现有位累加器命中路径，再验证自适应预测更新顺序 |
| DTS | `extractAudio` 41%、`filter` 38%、`parseFrameData` 9% | 先去双解码，再查共享取位、Huffman、定点合成索引 |
| AC-3 | 尾数 33%、MDCT 15%、BAP/PSD 各 11% | `ac3/mantissa.zig` 和 `bitalloc.zig` 优先；E-AC-3 单独补采样 |
| AAC M4A | `decodeIcs` 27%、`Vlc.decode` 22%、`decodeFrame` 17% | 检查重复取位和码长分派；先不改 MDCT |
| MP3 | `readImpl` 45%、`synthGranule` 32%、`imdct36` 14% | 完成窗口复用后重测；合成算法另议 |
| Vorbis | `inverse_mdct` 48%、`vorbis_decode_packet` 18% | 核对 C 实现编译参数、向量化报告；保持舍入次序 |
| Opus | `quantBand` 61%、CELT `decodeFrame` 22% | 仅在真实音乐回归仍明显时评估 PVQ 整数分区运算 |
| WavPack | `getValue` 73%、`decodePacket` 23% | 在不同位深、混合模式上验证整数熵解码路径 |
| TTA | `read` 98% | 函数内联严重，需先做行级归属，不直接重写滤波器 |
| WMA v2 | `decodeSuperframe` 62%、`open` 15% | 分离启动与稳态；不能外推到 Pro/Lossless/Voice |

### FLAC 的三个独立实验

1. [residual.zig:18](../app/core/audio-engine/kernel/fmt/flac/residual.zig#L18)：每分区确定 `k`、移位上限和掩码，`k == 0` 与通用路径分开。缓存能覆盖完整 Rice 码时再尝试合并消费；跨字节、长前缀、escape、溢出和截断保留现有处理。先查优化后机器码，避免重复实现编译器已外提的操作。
2. [subframe.zig:158](../app/core/audio-engine/kernel/fmt/flac/subframe.zig#L158)：统计真实 16/24 位音乐的 LPC 阶数，选择少量常见阶数 `comptime` 展开，其余走动态循环。保留 i64 内积、移位、环绕和重调制。只展开单个样本内部的点积，不把有历史依赖的连续样本并行计算。
3. [bitreader.zig:89](../app/core/audio-engine/kernel/fmt/flac/bitreader.zig#L89)：验证 `frame.zig:113` 完成帧头 CRC-8 检查后，帧体是否可省去 CRC-8 更新。CRC-16 必须覆盖完整帧。核对 `loaded/drained`、前瞻、跨帧与损坏恢复；若新增分支抵消收益则撤回。

建议同语料目标：完整管线 ≤ 480 M、直接内核 ≤ 380 M。每个实验单独做前后对照，同时记录二进制体积，防止全阶数展开造成代码膨胀。

## 9. 测量工具与构建一致性

### BENCH-01：首帧计时

[bench_coldstart.c:45–65](../app/core/audio-engine/tests/bench/bench_coldstart.c#L45) 的 `create_and_first` 包含创建、处理和销毁；[第 109 行](../app/core/audio-engine/tests/bench/bench_coldstart.c#L109) 在函数返回后计算 `cc`。当前冷启动列已包含首帧和销毁，不能再加 `cf`。这里的冷指重建解码池，不是清空系统页缓存。

```text
t0 = monotonic(); begin_pool()
t1 = monotonic(); create_pipeline()
t2 = monotonic(); process_until_first_positive_pcm_or_error()
t3 = monotonic(); destroy_pipeline()
t4 = monotonic()
record(init=t1-t0, open=t2-t1, first=t3-t2, total=t3-t0, destroy=t4-t3)
```

逐轮记录总时间再求 P50/P95；创建失败、无 PCM、处理错误保留错误计数，排除出成功延迟分布。若引擎支持，记录首次实际交付帧数，避免首次块大小不同造成误读。

### BENCH-02/03：吞吐与覆盖

保留 [scorecard_scoring.py:25](../app/core/audio-engine/tests/bench/scorecard_scoring.py#L25) 的 50× 达标分，另报不封顶指标。建议在现有测量和报告模块增加以下字段，不另建一套评分工具：

```text
commit, compiler, build_flags, kernel_sha256, ffmpeg_version, input_sha256
requested_backend, actual_backend, fallback_reason, rc, decoded_frames
sample_rate, channels, source_bits, output_format, pcm_hash
wall_ms, user_ms, sys_ms, instructions, cycles, peak_rss_kib
rchar_delta, syscr_delta, first_pcm_us, status

realtime = (decoded_frames / sample_rate) / wall_seconds
instructions_per_scalar_sample = instructions / (decoded_frames * channels)
read_amplification = rchar_delta / input_bytes
```

仅在实际接管、退出成功、输出非空且长度符合该容器预期时计自研吞吐；缺硬件计数器标记不可用，不填零。单列 fallback、截断、失败。参考后端也核对真实路由。测量阶段不把生成语料、计算 PCM 哈希和正确性比对计入解码耗时。

### BENCH-04：构建来源

[CMakeLists.txt:78–108](../app/core/audio-engine/CMakeLists.txt#L78) 优先复用 `zig-out/lib`；自动构建分支未显式追踪全部 Zig 输入。本次原 `build/libarchoera_kernel.a` 时间早于多份源码，时间戳只能提示风险，不能证明二进制内容一定过期。

建议显式区分平台预构建输入与本地增量构建：前者由平台脚本给出目标与产物，后者交给 `zig build` 自身缓存判断；链接前记录实际静态库哈希。验证修改一个 Zig 输入后重建会更新库和最终程序，第二次无改动构建不重复链接。遵守现有三平台独立构建方式，测试只在本地运行。

## 10. 本地复测方法

以下在 `app/core/audio-engine/` 执行。使用新的空目录，避免覆盖审计样本或原构建产物。命令用于复测完整管线；直接内核采样是本次临时探针，尚未纳入仓库，§2.1 给出其接口和统计口径。

```bash
set -eu
D=build/audit-review
mkdir -p "$D/media"
zig build -Doptimize=ReleaseFast -j2 --prefix "$D/zig"
cp "$D/zig/lib/libarchoera_kernel.a" "$D/libarchoera_kernel.a"
cmake -S . -B "$D" -DCMAKE_BUILD_TYPE=Release
cmake --build "$D" --target archoera-audio-engine bench_coldstart -j2
cmp "$D/zig/lib/libarchoera_kernel.a" "$D/libarchoera_kernel.a"
cc -O2 tests/bench/insn_count.c -o "$D/count"
```

若 `cmp` 失败，停止记录成绩，核对 CMake 是否复制了另一份 `zig-out` 库。基线与候选必须使用相同编译选项、依赖和媒体文件。

```bash
ff() { ffmpeg -nostdin -loglevel error -threads 1 "$@"; }
M="$D/media"
ff -f lavfi -i 'aevalsrc=0.32*sin(2*PI*(250*t+33*t*t))+0.1*sin(2741*t)|0.25*cos(2*PI*(560*t+21*t*t))+0.12*sin(2741*t):s=48000:d=30' "$M/a.wav"
for pair in flac:flac m4a:aac alac.m4a:alac dts:dca ac3:ac3 eac3:eac3 \
            mp3:libmp3lame opus:libopus ogg:libvorbis tta:tta wv:wavpack \
            mp2:mp2 wma:wmav2 mlp:mlp thd:truehd; do
    ff -i "$M/a.wav" -c:a "${pair#*:}" -strict -2 "$M/a.${pair%%:*}"
done
ff -i "$M/a.wav" -c:a libspeex -strict -2 -ar 16000 -ac 1 "$M/a.spx"
ff -i "$M/a.m4a" -c copy "$M/a.aac"
ff -i "$M/a.flac" -c copy "$M/a.mka"
sha256sum "$M"/a.* > "$D/inputs.sha256"
```

下例为单个输入的一轮对照。先确认本机可用核，基线复现时每后端预热一次，然后交替顺序三轮；正式验收建议增加交替轮次并记录离散程度。错误样本单独执行，记录退出码和 stderr。

```bash
F="$M/a.mka"
for mode in 1 0; do
    taskset -c 2 "$D/count" "$D/archoera-audio-engine" "$F" \
        --engine-mode "$mode" --player-file "$D/out-$mode.wav" --no-limiter \
        2> "$D/backend-$mode.log"
    grep 'backend=' "$D/backend-$mode.log"
done
taskset -c 4 "$D/tests/bench_coldstart" "$F" 9
```

基线本地文件（忽略目录 `build/audit-cb2d8fdd/`，不随 Git 分发）：`results.json` 完整管线逐轮数据；`file-mem.json` 直接内核中位数；`io.json` 读取统计；`hot.json` 函数采样；`lines.json` 行级采样。`results.json` 每个模式的首项为实际后端、PCM 字节数和 SHA-256 前 10 位，后续为 `[指令 M, 周期 M, 墙钟 ms]`。短哈希仅供定位，验收使用完整内容或完整哈希。通用工具应解析 WAV `data` 块，不假设固定 44 字节头。

## 11. 回归矩阵与交付顺序

### 已验证和未验证的边界

- 本次 WAV、FLAC、MKA-FLAC、ALAC、TTA、WavPack 的完整浮点 PCM 与 Stable 逐字节一致。仅覆盖当前 16 位源；高位深无损验收还需原生整数 PCM，不能仅凭 float32 推断 32 位整数逐位保真。
- 有损主语料已核对成功解码和两后端输出长度，未完成全部相关性、最大误差及声道顺序验收。ADTS 产出 1,441,792 帧，M4A 为 1,440,000 帧，不能直接要求跨容器等长。
- 仓库短夹具中 APE 3.94、TAK、Musepack SV7/SV8、Shorten、WMA Pro/Lossless/Voice、DSF、DFF/DST 均确认 Zig 接管并产出 PCM。部分样本很短或截断，只作冒烟。DSF/DST 自研输出 44.1 kHz，Stable 输出 352.8 kHz，应先对齐采样率和时长口径。

### 每个候选修改的验收清单

| 维度 | 最少覆盖 | 判定 |
|---|---|---|
| 正确性 | 变更前后同后端、同一输入 | 精度中性修改 PCM、帧数、声道顺序、元数据和时长等级不变；纠错另列预期 |
| 独立参照 | 无损原生整数；有损对齐编码延迟后按声道比较 | 无损逐位；有损沿用专项既定相关性和 LSB 门槛，不用相关性掩盖反相或缺帧 |
| 音频规格 | 格式支持范围内的 16/24/32 位、44.1/48/96/192 kHz、单/双/5.1/7.1 声道 | 加入真实音乐、静音、瞬态、不同压缩等级和变码率，不只扫频 |
| 输入 | 文件、内存、短读回调、不可寻址回调 | 字节、位置、错误、取消和 EOF 语义一致；网络只用本地假源 |
| 定位 | 起点、中间、尾部、连续前后跳、解码后重置 | 与顺序参考片段对齐，检查首尾裁剪、索引和历史状态 |
| 异常 | 截断、失步、错误帧体、非法尺寸 | 无死循环、越界、静默吞错；DTS 报错时点按评审决定 |
| 性能 | 同版本工具链、同机交替 A/B | 对照 §1 主指标，并检查首帧、稳态、峰值 RSS、二进制体积和其他格式回退 |

按 §1 顺序逐项验收。收益落在噪声内或代价转移到首帧、内存、其他格式时，不以综合分提升为由合并。

### 结构整理（性能基线稳定后）

| 当前模块 | 建议拆分 | 边界 |
|---|---|---|
| `fmt/dts/lib.zig` | `frame_reader.zig`、`scan.zig`、`stream.zig`、`container.zig` | 同步恢复归读取器；扫描只返回统计；播放历史只归流式上下文 |
| `fmt/mka/lib.zig` | `ebml.zig`、`tracks.zig`、`cluster.zig`、`feed.zig`、`tail.zig` | 容器导航、回调错误、PCM 裁尾分别测试 |
| `fmt/m4a.zig` | `m4a/boxes.zig`、`sample_table.zig`、`demux.zig`、`metadata.zig`、`gapless.zig` | 先保留原入口转发，避免一次性修改所有导入 |
| `fmt/wav/adpcm.zig` | 按 ADPCM 编码家族拆分 | 共享块边界检查，预测状态与码表留在家族内 |

只提取语义一致、可保持内联的基础操作；不为统一外观合并不同位序、CRC 或回调契约。纯文件移动保留来源与许可头，单独核对行为及性能。

### 后续代码提交前的本地门禁

在 `app/core/audio-engine/` 执行；改 Zig 内核后按仓库约定先清除旧构建库。

```bash
rm -f build/libarchoera_kernel.a
zig build -Doptimize=ReleaseFast
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j2
ctest --test-dir build --output-on-failure
```

在 `app/` 执行 `flutter pub get`、`dart analyze lib`、`flutter test`。涉及跨架构专用化时补 x86_64、ARM64 真机对照。以上为实施后的门禁，本次审计未运行完整回归。
