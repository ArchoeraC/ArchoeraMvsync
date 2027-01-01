# 音频引擎解码性能审计与修改方案（2026-12-14）

审计基线：`main@cb2d8fdd`。状态：**首轮已实施，语义契约已确认**。文中源码行号以此提交为准，路径省略 `app/core/audio-engine/`。伪代码描述行为约束，不是可直接应用的补丁。

---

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

默认沿用 [解码提速专项 §4](decode-optimization.md) 的精度中性约束：不新增持久缓冲或预读层；不降低位深，不改变浮点运算顺序，不放宽校验或删除错误处理。每项优化独立提交，文件拆分另行提交。

### 1.1 实施记录与语义契约（2026-12-14）

**已落地**：AAC-01（ADTS 双游标扫描）、MKA-01（流式 FLAC 零尾窗）、IO-01 方案 A（文件源保留区间内有效前瞻缓存）、DTS-02（顺序帧读取 + 失步才重同步）、DTS-01（可证明头部等价的裸 core 只做头部扫描）、MP3/MP2 精确帧长补读（先读 4B 帧头再只补本帧字节；free-format/无效头仍读满缓冲）、MLP-01（`BB`/`BA` 主同步分别识别）。

**本地验证**：`zig build test` 788 项、`ctest` 48 项全绿；新旧 ReleaseFast 静态库对 8 s 合成语料逐格式 PCM FNV 哈希完全一致（含 DTS/AC-3/MP3/MP2/AAC/ALAC/FLAC/MKA/Opus/WAV）。同机探针（`zk_decoder_open` → 4,096 帧循环读 → `close`，读 `/proc/self/io`）：

| 格式 | `rchar/输入` 旧 → 新 | 打开 ms 旧 → 新 | 备注 |
|---|---:|---:|---|
| ADTS | 2.14× → 2.14×（系统调用不变） | 7.9 → 0.4 | 收益在 memmove 与指令数 |
| AAC M4A | 50.4× → 1.16× | 0.36 → 0.27 | `syscr` 548 → 15 |
| ALAC M4A | 3.40× → 1.04× | 0.11 → 0.12 | `syscr` 224 → 36 |
| MP3 | 41.0× → 1.13× | 0.06 → 0.07 | `syscr` 411 → 15 |
| MP2 | 14.1× → 1.04× | 0.07 → 0.08 | `syscr` 364 → 32 |
| DTS core | 102.6× → 2.00× | 20.4 → 0.79 | 创建 P50 同向下降 |
| MKA-FLAC | 3.38× → 2.00× | 0.21 → 0.22 | 解码 20.5 → 12.4 ms |
| FLAC / AC-3 / WAV | ≈1.0× | 持平 | 无回退 |

**已确认的语义契约**：① **DTS-01 保留**——可证明头部等价的裸 core 流在 `open` 只解首帧 + 扫帧头，中途帧体损坏延迟到实际 `read` 以 `error.Corrupt` 返回、**不会以 0/EOF 收尾**（实测 `--engine-mode 1` 对损坏样本输出 `EraAudio 解码错误: -3（损坏）`、退出码 3）。② **DTS 首次读取失败的管线行为**——现有管线只在 `open` / offset-seek 失败时回退 FFmpeg，**`read` 阶段不回退**；损坏帧在首个 `read` 返回错误时尚未交付 PCM；如需恢复旧 UX 可加「尚未交付 PCM」时的 read 级回退，属独立改动（本轮未做）。③ **IO-01 方案 A 接受**——本地文件源在打开期间假定内容与布局稳定；`seek` 仅改变逻辑读取位置、不承担外部文件修改同步；需读修改后内容时关闭并重开。契约已写入 `kernel/io.zig` 的 `file_cache` / `seek` 注释。④ MKA 仍沿用 `FLAC tail_rate = 0`（不处理 `DiscardPadding`）；MLP 高位深输出仍按 16 bit 声明，未扩大接管范围。 **复核清单（均已勾定）**：DTS 中途损坏 → `read` 明确 `Corrupt` 不被误判 EOF（新增回归用例）；DTS 首次读取失败已确认管线不回退、`-3` 上报；IO 缓存区间起点/终点前一字节/右端点/跨区间/EOF 后反向 seek 新增断言；随机 seek 后 PCM 与顺序解码一致（MP3 样本级 seek 4 组夹具 + DTS 裸 core 前进/回退逐字节对照）；两处契约写入源码注释与本文。

**第二轮**：DTS callback Reader 副本状态——`FrameReader.reader` 改为借用 `*io.Reader`、`StreamCtx` 持唯一 `reader`，扫描/解码不再复制 Reader（callback 的 `buf_pos/buf_len` 与宿主位置只有一份），新增 callback 源逐字节 PCM 对齐与「头部扫描后回退完整扫描仍从头开始」两项回归（均以 1537 B 窗口读 6144 B 夹具并断言宿主回绕）；DTS 连续 seek 用例改为同会话 `10→45→20→5→40 ms`（`45→20`、`20→5` 为真实回退，断言 `backward_seeks == 2`）；MLP/TrueHD 探测回归（`BB`→`.mlp`、`BA`→`.truehd`，偏移 0/4、负例、probe 不消耗位置；两处同时命中时 probe 与 `mlp.open` 均优先偏移 4）。`zig build test` **788**、`ctest` **48** 全绿。

**第三/四轮**：TrueHD 首读 `Corrupt` 的两处根因——① 单 substream（`num_substreams=1`）时 `substream[0].mask` 未按验收基准落定（原实现只在多 substream 时赋值），restart header 的 `ch_assign` 经 `thdExtractChannel(mask=0)` 失败 → 首帧 `Corrupt`；已补齐 1/2/多 substream 的 stereo/mono/stream2 mask 选择，MLP 多 substream 布局同步修正到最后一个 substream。② `decodeFrame` 在 EOF/截断返回 `false` 时未清空上一帧待发窗口，`readImpl` 反复投放最后一帧（形式上的无限流）；EOF 改为粘滞、每帧入口清空窗口、EOF 后 `read` 恒为 0。随后输出宽度改由 major sync 的 `group1_bits` 决定（`≤16 → s16`，`>16 → 打包 s24`，小端符号扩展），`DecoderCtx.sample_bytes` 会话内固定、`Info.bits_per_sample` 随之声明 16/24，16-bit 分支保持原 `sample >> 8` 截断次序；既有 `m_test/t_test/m51/t51` 实为 24-bit 容器（低 8 位非零），现按 24-bit 原生产出、旧 `ref_*.s16` 作高 16 位回归锚点，新增 `m16`（真 16 bit）与 24-bit 立体声/5.1 夹具，`ref24_*.s24` 与 ffmpeg `-f s24le` 逐字节一致。回归：新增 4 个 ffmpeg 编码夹具（MLP/TrueHD × 立体声/5.1）与「EOF 后连续 read 必须为 0」断言；`zig build test` **792 → 799**、`ctest` **48** 全绿，CLI `a.thd`/`a.mlp` 均接管并转码完成、8 s 立体声与 5.1 TrueHD 的 PCM 哈希与 ffmpeg s16→float 参考完全一致，引擎新增 `zk` 24-bit 契约测试（s24→float 归一化 + EOF 粘滞）。未覆盖：MLP 20-bit 无编码器夹具、非帧对齐 TrueHD 尾块 `shorten_by` padding（既有范围外）。补充复核：从头重解时同步重置样本位置与解码历史、移除百万帧定位上限；四个夹具 EOF 后连续定位至 17/51/0 ms 各读 97 帧与顺序 PCM 对齐；预读和帧体遇短读继续补齐，读到 0 才判输入结束。

---

## 2. 测量口径和原始基线

### 2.1 环境与边界

- Linux x86_64 / WSL，i7-1180G7，6 个可用逻辑核；Zig 0.17.1 `ReleaseFast`、CMake `Release`、系统 FFmpeg 9.1。此处的 Stable 是同一 C 管线的 FFmpeg 后端，不是另一进程的 FFmpeg CLI，也不是 9 月报告的定制 FFmpeg。独立构建目录 `build/audit-cb2d8fdd/`；新建 Zig 静态库与 CMake 链接用库 SHA-256 均为 `4d3513c497f63b796ed974e1372945b6be155c3cc766d041514204b7be13c045`。复用本地变速静态库，测试未启用变速。主语料为 30 秒 48 kHz 双声道 16 位合成扫频；Speex 转为 16 kHz 单声道。M4A→ADTS、FLAC→MKA 只重封装。AAC 容器对编码延迟与末尾填充的处理不同，比较性能时保留各自输出长度。
- **完整管线**：绑逻辑核 2，每后端预热一次，再交替顺序运行三轮取中位数。`tests/bench/insn_count.c` 用 `perf_event_open` 计用户态指令和周期；计时含进程启动、打开、解码、转换、PCM 写文件和退出。虚拟机墙钟波动大，不宜据此解释几个百分点的差异。**直接内核**：`zk_decoder_open` / `zk_decoder_open_mem` → `zk_decoder_read`（每次最多 4,096 帧）→ `zk_decoder_close`，不写 PCM 文件；含解封装、转浮点等开销，不等于纯数学内核。文件/内存指令对照的计数还包含探针启动和输入准备，两路使用相同准备步骤。**读取量**：文件源打开前后至关闭的 `/proc/self/io` 差值，`rchar / 输入字节数` 为逻辑读取倍数、`syscr` 为近似读取调用数；含页缓存命中和少量探针开销，不是物理磁盘流量，不能把倍数直接换算成提速倍数。**热点**：直接内核用 `ITIMER_PROF` 周期采样，函数级每格式重复 6 次，重点格式另做 8 次行级采样；按共享库内可映射样本统计，内联、短任务、库外执行会影响归属。占比用于排序，不是可直接兑现的加速比例。

### 2.2 完整管线与直接内核读取量

双值为 **自研 / Stable**（已核对实际后端）；最后两列单独测量直接内核文件源。

| 格式 | 指令 M | 耗时 ms | 读取倍数 | 读取调用约数 |
|---|---:|---:|---:|---:|
| DTS Core | 1,883 / 457 | 206.04 / 65.36 | 103.89 | 17,048 |
| AAC ADTS | 641 / 211 | 79.09 / 50.23 | 2.03 | 47 |
| MKA-FLAC | 976 / 371 | 189.94 / 97.22 | 2.48 | 55 |
| AC-3 / E-AC-3 | 483 / 251、480 / 250 | 71.12/49.94、76.01/51.22 | 1.02 | 56 |
| AAC M4A | 386 / 216 | 107.85 / 77.22 | 48.93 | 1,567 |
| FLAC | 563 / 377 | 85.04 / 72.91 | 1.02 | 136 |
| ALAC M4A | 1,046 / 727 | 123.36 / 87.87 | 2.74 | 480 |
| MP3 | 310 / 256 | 62.54 / 70.80 | 42.21 | 1,325 |
| Opus | 601 / 546 | 125.76 / 120.92 | 1.16 | 92 |
| MP2 | 318 / 486 | 75.48 / 74.15 | 14.18 | 1,278 |
| WAV | 124 / 422 | 45.31 / 59.99 | 1.01 | 358 |
| 其余（Vorbis / WMA v2 / TTA / WavPack / Speex） | 432/222、403/211、858/725、991/887、287/304 | 59.34/45.43、61.45/59.12、121.37/101.12、123.14/122.23、46.49/45.62 | 1.00–1.76 | 2–123 |

裸 MLP 的两路实际都是 FFmpeg；TrueHD 自研端无有效输出。两项排除，详见 §6。

### 2.3 对照实验

直接内核文件源与内存源指令对照（M）：FLAC 460.1 / 443.5（与 MKA 同一 FLAC 码流）；MKA-FLAC 869.9 / 870.0（换内存源后仍有明显额外开销）；AAC M4A 284.4 / 284.1（读取放大很高但用户态指令差很小）；AAC ADTS 539.1 / 539.2（相同 AAC 码流额外约 255 M 条指令）；DTS 1,784.2 / 1,810.2（内存源仍执行两遍解码）；MP3 209.8 / 209.6、MP2 218.8 / 218.6（优先验收读取量，不承诺等比例 CPU 收益）；AC-3 379.9 / 379.8（重点看系数和位分配计算）。

热池首帧复核（逻辑核 4，9 轮，P50，µs）：DTS 创建 126,232 / 1,856、创建后到首次产出 561 / 52；ADTS 25,999 / 1,173、246 / 45；MKA-FLAC 293 / 446、3,234 / 286；FLAC 31 / 315、158 / 248。两列分开统计、不相加冒充端到端 P50。另一次 15 轮 DTS 创建 P50 为 413,028 µs，说明需同机交替 A/B，不能把绝对毫秒数作为跨机门槛。

---

## 3. AAC-01：ADTS 精确时长扫描（[adts.zig:353](../app/core/audio-engine/kernel/fmt/adts.zig#L353) / `countFrames:427`）

扫描区已有 64 KiB，但每识别一帧就把未消费部分整体前移。按本次 480,569 字节、1,408 帧文件复算，正常路径累计搬移 **45,361,883 字节（94.4×）**，行级采样 28/89 命中该行；函数注释承诺恢复位置，但部分提前 `return null` 绕过末尾 seek。**修改**：复用原数组，未消费范围为 `[begin,end)`；连续补读时底层游标已在窗口末尾，无需逐次 seek；只维护一个绝对量「窗口起点 `base`」，当前帧偏移为 `base + begin`；`ensure(n)` 只在补读时压实一次（`buf[begin:end] → buf[0:]`、`base += begin`），读满或遇 EOF 返回。约束：仅改扫描窗口，正常 EOF 返回完整帧数、扫描不可靠沿用码率估算、恢复失败单独报告（`countFrames` 返回 `?u64`，若要向上传递恢复错误需同步调整签名与调用点），保留扫描上限、CRC 头、PCE/SBR/PS 前四帧探测及历史重置。**验证**：帧头/帧体跨块、末帧只剩一个同步字节、多次短读、垃圾段重同步、末帧截断、ID3 前缀、不可恢复 seek；比较准确/估计时长标志、首帧位置、帧数与旧版 PCM；用测试计数器或离线重放记录搬移字节（正式构建不常驻计数器）。

## 4. MKA-01/02：取消无用尾窗，保留必要裁尾（`fmt/mka/lib.zig` 初始化:656 / `readDelegated:1046` / `tightenTail:1092` / `resetStream:1157`）

流式 FLAC 设 `priming = 0, tail_rate = 0`（EOF 不丢尾）却仍保留 `1 << 16` 帧（16 位双声道 = 256 KiB），且每释放一小块又把剩余数据移到头部（行级采样 94/203 命中）。裸 FLAC 与 MKA 输出相同，直接内核差约 410 M 条指令。**MKA-01（先只改流式 FLAC）**：`bypass = (codec == FLAC and tail_rate == 0)` 时 `reserve_hold_bytes = 0`、`tail_settled = bypass`；`open` 与 `resetStream` 复用该策略（重置时在 `openInner` 重新确认 `frame_bytes` 后计算，避免用旧规格）；首版沿用 `readDelegated`，不动 EOF、位置记账与短读语义。若仍未达标且采样确认 `scratch → reserve → out` 占主导，再试「无待发数据、无首尾裁剪时直写调用方」。

**MKA-02（需延迟裁尾的路径）**：本次仅测 MKA-FLAC，先补测 MKA-Opus 等确需裁尾的音轨；若搬移仍显著再复用 `reserve`，以 `head/used` 表示有效区间，进入环形模式前确认原容量足够容纳尾窗和一次内层最大产出。边界：`isDone()` / `tightenTail()` 同步改用 `used`；空队列不对零容量取模；EOF 只收紧一次；重置清空头、长度与裁尾状态；覆盖 Opus Pre-skip、CodecDelay、DiscardPadding、短于或等于尾窗、环绕读写、单帧请求、反复 seek。**独立正确性检查**：`feedRead:1493` 把部分 `feedRefill` 错误转成 EOF、外层又在 `feed.eof` 吞错，建议区分正常耗尽与源错误（先交付已产出合法数据再报真实错误），单独验证、不与队列优化混合。

## 5. IO-01：顺序小包与文件缓存（`kernel/io.zig` `Reader.seek:244` / `readFile:375` / `Reader.readAt:184`、`fmt/m4a.zig:2092`、`fmt/mp3/lib.zig:537`）

`seek` 在文件路径无条件清空缓存；`readFile` 对小请求未命中时读取最多 16 KiB。M4A 的局部 `readAt` 是 `seek + read`，与不推进文件游标的 `io.Reader.readAt` 不同；MP3/MP2 每帧读一个窗口，`next_offset` 可能落在已读窗口内部，仅跳过同位置 seek 不足以解决。**本轮采用方案 A（已确认契约）**：本地文件源在打开期间假定内容与布局稳定；`seek` 只改逻辑位置，落点在当前前瞻缓存有效区间内则保留缓存、区间外作废；需读修改后内容时关闭并重开。实现见 `kernel/io.zig` 的 `file_cache` / `seek` 注释。**方案 B（显式 seek 必须刷新文件内容）**未采用：M4A 仅跳过连续包定位、交错音视频与非连续 chunk 仍需定位，MP3/MP2 若仍超标再复用 `frame_buf` 未消费后缀跨窗补读。**验证**：文件缓存首字节、末字节、右端点、跨块请求、后退、EOF、负定位、`.current/.end`、取消、短读、流式回调失败；对照同一请求序列下的内存源字节与位置；关注 `syscr`、`rchar`、系统态 CPU 与首帧，不以指令数作为唯一验收条件。

## 6. DTS Core：分离定位、扫描和正式解码

- **DTS-02 正常帧不走重同步**（`fmt/dts/lib.zig` `FrameReader.next:466` / `findSyncFrom:504`）：现有路径每帧搜索窗口、再定位读头部、再定位帧体；两轮遍历叠加后约 5.1 MiB 输入产生约 530 MiB 逻辑读取。**修改**：保留 `next_off`，只在需要时 position 并读精确头部到既有 `frame_buf`；无有效头或尺寸不可能 → `findSyncFrom(off+1)`；`frame_size > file_size - off` 视为不完整尾帧；顺序读精确剩余帧体（不重读头部）、`le16` 转换一次；`next_off = off + frame_size`。保留同步字跨窗口最后 3 字节、伪同步至少前进 1 字节、截断尾帧规则与大小端处理；短读与真正 I/O 错误分开处理。优先单独落地，仍用原全解码扫描以隔离读取收益。

- **DTS-01 避免为了统计时长重复完整解码**（`scanStreamCore:546` / `openStreamCore:732` / `decodeNextFrame:609` / `core.zig:1489`）：`scanStreamCore()` 为确定 `sr/ch/total_samples/max_interleaved` 逐帧 `dec.decode`，随后回文件开头、播放再解一次。`StreamCtx.read()` 用 `total_samples` 截止输出、`decodeNextFrame()` 校验队列长度，故错误估算会导致截断或误报损坏，不能简单用「文件大小 / 首帧大小」。

**修改**：仅对**可证明头部等价的裸可寻址 core 流**走快路径——解首帧（隔离状态）→ 校验头部推导的样本数与输出布局 → 不可证明则从字节 0 重跑原全扫描；逐完整帧头累计 `samples = pcm_blocks × samples_per_block`（普通 core 专用）与 `max_interleaved`，遇不支持的扩展、布局/采样率变化或样本数不确定 → 释放临时状态、从零重扫；最后恢复 reader、建新播放解码器、发布精确元数据。**不能推断的流**：X96 合成会影响样本数，扩展声道或流内参数变化可能改变输出规格；DTS-HD 容器、EXSS-only、LBR、XLL 不适用。遇真实错误、取消、OOM 不能伪装成普通回退；首帧允许多解一次，避免引入额外 PCM 缓存或复用错误历史状态。

**报错时点契约（2026-12-14 确认）**：本快路径不在 `open` 解码后续帧体，帧体损坏延迟到实际 `read` 返回 `error.Corrupt`、**绝不以 0/EOF 收尾**（帧数未达 `total_samples` 时提前耗尽同样判 `Corrupt`）；现有管线只在 `open` / offset-seek 失败时回退 FFmpeg，read 阶段不回退，损坏样本实测上报 `-3（损坏）`、首个 read 失败发生在任何 PCM 交付之前。契约见 `kernel/fmt/dts/lib.zig` 的 `scanStreamCoreHeaders` 注释。**验证**：对比旧扫描的四个输出字段、整曲 PCM、顺序/随机 seek、尾帧与 EOF；覆盖 BE/LE、变帧长、前导垃圾、伪同步、残帧、扩展流与中途参数变化；检查首帧、全曲、峰值 RSS，对损坏中间帧单独记录报错时点。即使优化成功，头部扫描仍随帧数增长，不等同于常数时间打开。

## 7. 独立正确性问题：MLP / TrueHD

| 输入 | 首 8 字节 | 请求自研后实际行为 | Stable |
|---|---|---|---|
| `a.mlp` | `c0 4e ff d8 f8 72 6f bb` | 直接内核拒绝，管线回退 FFmpeg | 1,440,000 帧 |
| `a.thd` | `c0 4e ff d8 f8 72 6f ba` | 接管成功，首读 `-3 / Corrupt`，0 帧，四次复现 | 1,440,000 帧 |

**识别问题**：`probe.zig:324` 与 `mlp/lib.zig:1181` 的检测只匹配 `BA`，而 `registry.zig:99–100` 已登记两类；`readAccessUnit:903` 的 31 位比较可覆盖两类。建议共享主同步解析、明确区分 `BB` 与 `BA`，验证候选偏移、可用长度及扩展头实际长度；不要仅凭扩展名或同步字宣布可接管。**首读失败**：TrueHD 已进入 `decodeFrame:1023` 路径，触发条件需用测试构建分阶段记录（访问单元长度 → 主同步长度与校验 → 子流边界 → 重启头 → 矩阵/通道 → PCM 输出）。**接管策略**：有充分证据表明规格不支持时在打开阶段返回 `Unsupported`，真实截断/损坏仍报错；若试解首访问单元必须保留已解输出或完整恢复读取与解码状态；不要在已交付 PCM 后静默从头切后端。**高位深**：原 `readImpl:1073` 按每声道 2 字节计算、`open:1212` 声明 16 位，尚未证明高位深保真。**已修复（2026-12-14 四轮）**：根因 = `readRestartHeader` 的 `thdExtractChannel(s.substream[substr].mask, …)`——单 substream 的 `mask` 未赋值致任何 `ch_assign` 映射失败，修复后立体声/5.1 TrueHD 与 MLP 均与 ffmpeg 参考 s16 逐字节一致；另修 EOF 后 `readImpl` 重复投放最后一帧的粘滞问题。高位深按 `group1_bits` 输出原生 s16 / 打包 s24，24-bit 立体声/5.1 与 ffmpeg `-f s24le` 逐字节一致。TrueHD 尾块在最后一块后按 16 位对齐，排除可选校验字后读 `D234` 结束标记及 `shorten_by`，裁剪量不超过当前子流实际样本数（48 kHz 立体声 4781/4799/4800/4801 帧 CLI 输出与 FFmpeg `-f truehd` 的 f32le 逐字节一致；4801 帧夹具覆盖首次越尾 seek、回退、最后一帧与 EOF）。

### 7.1 校验、高采样率、7.1 与 MLP 20-bit 夹具

- **Restart Header Checksum**：原只读 8 位校验字，现按上游 `ff_mlp_restart_checksum`（AV_CRC_8_EBU 多项式 0x1D、逐位尾处理，覆盖 restart header 自身与校验字）计算比对，失配返回 `error.Corrupt`，`probeSafeRestart` 因此不会把损坏头当安全点、稀疏索引自动跳过/回退；增加截断长度守卫；新增回归篡改 `m_test` 首 AU 校验位（byte 50 bit7）断言首读 `Corrupt`。与 FFmpeg 仅打 warning 不同，本内核选择严格拒绝损坏重启头。多子流解码直接传播重启头与解码参数错误（翻转 `t24_71.thd` 首子流 byte 52 bit7 后索引跳过首 AU、顺序首读 `Corrupt`、CLI 退出码 3、仅写 WAV 头）。**高采样率 TrueHD/MLP**：新增 96 kHz、192 kHz 立体声 24-bit 夹具各一对（0.1 s，`access_unit_size` 80/160，适配 `MAX_BLOCKSIZE=160`/`MAX_BLOCKSIZE_POW2=256`），整曲 PCM 与 ffmpeg `-f s24le` 参考逐字节一致，并加入稀疏索引 Phase 0 逐安全点重启与反复 seek/EOF 回退矩阵；`open` 正确报告 96000/192000 Hz、2ch、24-bit。
- **7.1 多子流覆盖**：ffmpeg `mlpenc` 布局表最多 5.1，故新增**无压缩 raw PCM TrueHD** 8ch/2-substream 夹具（48 kHz、0.1 s、8 路不同频率/幅度正弦）：major sync 复用合法 TrueHD 头并设 `channel_arrangement=15`、`channel_arrangement8=79`（FL/FR/FC/LFE/BL/BR/SL/SR）、重算 CRC16；sub0=0..1、sub1=2..7（`max_matrix_channel=7`、`noise_type=1` 满足上游 >6 声道要求）。ffmpeg 识别为 7.1/8ch 且解码与源逐字节一致；内核整曲 PCM 与参考一致（独立声道信号验证声道映射）。MLP 布局表最大 6ch（5.1），7.1 仅 TrueHD。**MLP 20-bit**：ffmpeg `mlpenc` 仍为 `TODO 20 bits`，只能产 16/24-bit；新增夹具由 20-bit 量化源（24-bit 容器低 4 位清零）经 MLP 编码后把每个 major sync 的 `group1_bits` 索引由 24 改 20 并重算 major CRC16。ffprobe 报 `bits_per_raw_sample=20`，ffmpeg 解码与源 WAV payload 逐字节一致；内核按 24-bit 打包容器输出（`bits_per_sample=24`、3 字节/样本，满足引擎 `convert` 契约），整曲 PCM 与 `ref20_stereo.s24` 一致且每样本低 4 位保持 0。限制：该夹具是合法头字段改写而非编码器原生 20-bit，验证的是位深声明、容器对齐与低位保真。**扫描预算实测**：本地文件/内存源 `idx_scan_budget` 设为无界（仍受文件大小与 65,536 索引项上限约束），可寻址回调源保留 16 MiB；新增用例把预算调为 4096 字节强制耗尽，验证从最近安全点/从头重解后位置与 PCM 仍逐字节正确。合成 8 分钟流（16× `a.thd` 拼接，33,160,864 字节，480 s）新会话首次 seek：15 s 文件 4.0 ms / 回调 4.3 ms；470 s 文件 90.0 ms（全量头扫描）、内存 89.5 ms、回调 1090.9 ms（预算耗尽后重解剩余约 238 s 音频）。预算耗尽后耗时随目标距离近似线性增长（2 小时级流可能达数十秒），属已知权衡。

### 7.2 长音频 seek：独立重启点稀疏索引（已实施）

原 `seekMsImpl` 从文件头重解到目标，现改为**安全 restart 点稀疏索引 + 最近安全点有界重解**，与顺序解码逐位一致，失败自动回退。

- **安全点定义**：major sync AU，且 `0..max_decoded_substream` 每个 substream 在本 AU 内都实际读到 restart header；restart 后第一个 decoding params 块的 `FIR order == 0` 且（`IIR order == 0` 或 IIR 显式携带 state，新增 `FilterParams.state_present`）。`readAccessUnit` 解析完整 AU 后写入 `Ctx.au_safe`（`probeSafeRestart` 同一判定）。依据：restart header 不携带 FIR/IIR delay line、只把 order 置 0，`noisegen_seed`/matrix/quant/output_shift/ch_assign 都从 restart + decoding params 重建；首块若不重新启用 FIR/IIR，delay line 会在 ≤8 样本内被当前输出覆盖。
- **结构**：`IndexEntry { offset: u64, sample_pos: i64, safe: bool }` 只记安全 AU 起点（2 字节长度前缀偏移）与首样本累计位置；默认步长 `sample_rate / 2`（500 ms）；上限 `MAX_INDEX_ENTRIES = 65_536`，满后保留偶数项抽稀并步长翻倍（2 小时约 346 KB）。major sync 的 stream type / access unit size / substream 数量与 mask / 采样率 / 声道变化时停用索引、seek 回退从头重解。**构建与 seek**：顺序回放增量记录；首次前进 seek 从已覆盖边界按长度前缀惰性扫描（只解析到 restart/首个 decoding params，不完整解码）；本地文件/内存源不设 16 MiB 人为预算，`random_access == true` 的回调源保留 16 MiB 预算、`random_access == false` 的回调源不建索引也不做回退扫描。seek 二分找 `sample_pos <= target` 的最近安全 entry → 重置 Ctx/reader/EOF/out → `total_samples = entry.sample_pos` → 解到 target（帧内 skip），`position_samples == target` 契约不变；候选失败回退更早 entry，全部失败/无安全点则走原从头重解。
- **夹具与回归**：16 个夹具（16/24-bit、20-bit 容器、2.0/5.1/7.1、96/192 kHz、MLP/TrueHD）在 Phase 0 均有独立安全点，从每个安全点重置解码 640 样本与整曲顺序解码逐字节一致（既有 10 个 0.1 s 流 8/8、0.25 s 流 19/19；新增 6 个 0.1 s 流 8/8）；审计 `a.thd`（30 s、36,000 AU、2,250 major sync）实测 **2,250/2,250 安全**。回归覆盖 Phase 0 统计、反复 seek 与 EOF 回退、惰性扫描首次 seek 与跨目标续扫、预算耗尽回退、损坏候选回退、禁用索引/`random_access=false` 回退、满容量抽稀、截断尾帧不越界、restart checksum 拒绝、96/192 kHz、7.1 多子流与 20-bit 完整 PCM；`zig build test -j1` **815/815 全绿**、ReleaseFast 重建成功、`ctest` **48/48 全绿**。**30 s 长夹具实测**：对 `a.thd` / `a.mlp` 在新会话中依次 seek `{15000, 29000, 1000, 29990, 17, 25000, 0}` ms，每次读 4096 帧与整曲全量解码逐字节一致；首次 15 s seek（含惰性扫描）17.68 ms（TrueHD）/ 31.11 ms（MLP），后续 seek 1.85–12.22 ms / 5.62–20.00 ms，均满足 `position_samples == target`。**未覆盖/风险**：流内参数域变化选择停用索引而非重建；回调源 16 MiB 预算耗尽后重解距离可超过一个步长；截断异常流仍按既有方式在解码时报错，不保证所有截断位置都能定位。

---

## 8. 第二轮：重测后再选择计算热点

以下是第一轮函数采样占比（含内联，不同格式不可直接比较百分比）。第一轮修改会改变占比，应按优化后的绝对 CPU 时间与指令数重新排序。

函数采样主热点（约）：FLAC `decodeResiduals` 50% + `decodeContent` 25%（→ Rice 分区常量外提、常用 LPC 阶数专用化）；ALAC `decodeScalar` 44% + `lpcPrediction` 34%（→ 先看现有位累加器命中路径，再验证自适应预测更新顺序）；DTS `extractAudio` 41% + `filter` 38% + `parseFrameData` 9%（→ 先去双解码，再查共享取位、Huffman、定点合成索引）；AC-3 尾数 33% + MDCT 15% + BAP/PSD 各 11%（→ `ac3/mantissa.zig` 与 `bitalloc.zig` 优先，E-AC-3 单独补采样）；AAC M4A `decodeIcs` 27% + `Vlc.decode` 22% + `decodeFrame` 17%（→ 检查重复取位与码长分派，先不改 MDCT）；MP3 `readImpl` 45% + `synthGranule` 32% + `imdct36` 14%（→ 完成窗口复用后重测）；Vorbis `inverse_mdct` 48% + `vorbis_decode_packet` 18%（→ 核对 C 实现编译参数与向量化报告，保持舍入次序）；Opus `quantBand` 61% + CELT `decodeFrame` 22%（→ 仅在真实音乐回归仍明显时评估 PVQ 整数分区运算）；WavPack `getValue` 73% + `decodePacket` 23%、TTA `read` 98%（内联严重，需先行级归属）、WMA v2 `decodeSuperframe` 62% + `open` 15%（分离启动与稳态，不能外推到 Pro/Lossless/Voice）。

**FLAC 的三个独立实验**：① `residual.zig:18` 每分区确定 `k`、移位上限和掩码，`k == 0` 与通用路径分开，缓存能覆盖完整 Rice 码时再尝试合并消费（跨字节、长前缀、escape、溢出、截断保留现有处理；先查优化后机器码）；② `subframe.zig:158` 统计真实 16/24 位音乐的 LPC 阶数，少量常见阶数 `comptime` 展开、其余走动态循环，保留 i64 内积/移位/环绕/重调制，只展开单样本内部的点积、不并行有历史依赖的连续样本；③ `bitreader.zig:89` 验证 `frame.zig:113` 完成帧头 CRC-8 后帧体是否可省 CRC-8（CRC-16 必须覆盖完整帧），核对 `loaded/drained`、前瞻、跨帧与损坏恢复。同语料建议目标：完整管线 ≤ 480 M、直接内核 ≤ 380 M；每个实验单独对照并记录二进制体积，防全阶数展开膨胀。

---

## 9. 测量工具与构建一致性

- **BENCH-01 首帧计时**：`tests/bench/bench_coldstart.c:45–65` 的 `create_and_first` 含创建、处理与销毁（第 109 行在函数返回后算 `cc`），当前冷启动列已含首帧和销毁、不能再加 `cf`；此处「冷」指重建解码池，不是清空系统页缓存。应分阶段记录 `init / open / first / total / destroy`，逐轮记总时间求 P50/P95；创建失败、无 PCM、处理错误保留错误计数并排除出成功延迟分布；若引擎支持，记录首次实际交付帧数。
- **BENCH-02/03 吞吐与覆盖**：保留 `tests/bench/scorecard_scoring.py:25` 的 50× 达标分，另报不封顶指标（不另建评分工具）。建议在现有测量/报告模块增加字段：`commit, compiler, build_flags, kernel_sha256, ffmpeg_version, input_sha256, requested_backend, actual_backend, fallback_reason, rc, decoded_frames, sample_rate, channels, source_bits, output_format, pcm_hash, wall_ms, user_ms, sys_ms, instructions, cycles, peak_rss_kib, rchar_delta, syscr_delta, first_pcm_us, status`；派生 `realtime = (decoded_frames / sample_rate) / wall_seconds`、`instructions_per_scalar_sample`、`read_amplification = rchar_delta / input_bytes`。仅在实际接管、退出成功、输出非空且长度符合容器预期时计自研吞吐；缺硬件计数器标记不可用、不填零；单列 fallback/截断/失败；参考后端也核对真实路由；测量阶段不把生成语料、算 PCM 哈希与正确性比对计入解码耗时。**BENCH-04 构建来源**：`CMakeLists.txt:78–108` 优先复用 `zig-out/lib`，自动构建分支未显式追踪全部 Zig 输入；原 `build/libarchoera_kernel.a` 时间早于多份源码，时间戳只能提示风险、不能证明二进制过期。建议显式区分平台预构建输入与本地增量构建，链接前记录实际静态库哈希；验证「改一个 Zig 输入后重建会更新库和最终程序、第二次无改动构建不重复链接」；遵守现有三平台独立构建方式，测试只在本地运行。

## 10. 本地复测方法

以下在 `app/core/audio-engine/` 执行；使用新的空目录，避免覆盖审计样本或原构建产物。

```bash
set -eu
D=build/audit-review
mkdir -p "$D/media"
zig build -Doptimize=ReleaseFast -j2 --prefix "$D/zig"
cp "$D/zig/lib/libarchoera_kernel.a" "$D/libarchoera_kernel.a"
cmake -S . -B "$D" -DCMAKE_BUILD_TYPE=Release
cmake --build "$D" --target archoera-audio-engine bench_coldstart -j2
cmp "$D/zig/lib/libarchoera_kernel.a" "$D/libarchoera_kernel.a"   # 失败即停止记录，核对是否复制了另一份 zig-out 库
cc -O2 tests/bench/insn_count.c -o "$D/count"

# 单个输入的对照：先确认可用核，每后端预热一次再交替顺序三轮
M="$D/media"; F="$M/a.mka"
for mode in 1 0; do
    taskset -c 2 "$D/count" "$D/archoera-audio-engine" "$F" \
        --engine-mode "$mode" --player-file "$D/out-$mode.wav" --no-limiter 2> "$D/backend-$mode.log"
    grep 'backend=' "$D/backend-$mode.log"
done
taskset -c 4 "$D/tests/bench_coldstart" "$F" 9
```

语料说明（`$D/media`，由 `ffmpeg` 幂等生成）：30 s 48 kHz 双声道扫频 `a.wav`，再派生 `a.flac / a.m4a / a.alac.m4a / a.dts / a.ac3 / a.eac3 / a.mp3 / a.opus / a.ogg / a.tta / a.wv / a.mp2 / a.wma / a.mlp / a.thd / a.spx`，`a.m4a` / `a.flac` 另 `-c copy` 出 `a.aac` / `a.mka`，最后 `sha256sum "$M"/a.* > "$D/inputs.sha256"`。正式验收增加交替轮次并记录离散程度；错误样本单独执行、记录退出码与 stderr。

基线本地文件（忽略目录 `build/audit-cb2d8fdd/`，不随 Git 分发）：`results.json`（完整管线逐轮数据，每模式首项为实际后端、PCM 字节数与前 10 位 SHA-256，后续为 `[指令 M, 周期 M, 墙钟 ms]`）、`file-mem.json`（直接内核中位数）、`io.json`（读取统计）、`hot.json`（函数采样）、`lines.json`（行级采样）。短哈希仅供定位，验收用完整内容或完整哈希；通用工具应解析 WAV `data` 块，不假设固定 44 字节头。

---

## 11. 回归矩阵与交付顺序

**已验证和未验证的边界**：本次 WAV、FLAC、MKA-FLAC、ALAC、TTA、WavPack 的完整浮点 PCM 与 Stable 逐字节一致，但仅覆盖当前 16 位源，高位深无损验收还需原生整数 PCM（不能凭 float32 推断 32 位整数逐位保真）；有损主语料已核对成功解码与两后端输出长度，未完成全部相关性、最大误差及声道顺序验收（ADTS 产 1,441,792 帧、M4A 1,440,000 帧，不能要求跨容器等长）；仓库短夹具中 APE 3.94、TAK、Musepack SV7/SV8、Shorten、WMA Pro/Lossless/Voice、DSF、DFF/DST 均确认 Zig 接管并产出 PCM（部分样本很短或截断，只作冒烟；DSF/DST 自研输出 44.1 kHz、Stable 352.8 kHz，应先对齐采样率与时长口径）。

**每个候选修改的验收清单**：正确性（变更前后同后端同输入 → 精度中性修改的 PCM、帧数、声道顺序、元数据和时长等级不变，纠错另列预期）；独立参照（无损原生整数逐位；有损对齐编码延迟后按声道比较，沿用既定相关性与 LSB 门槛，不用相关性掩盖反相或缺帧）；音频规格（16/24/32 位、44.1/48/96/192 kHz、单/双/5.1/7.1 声道，加入真实音乐/静音/瞬态/不同压缩等级/变码率，不只扫频）；输入（文件、内存、短读回调、不可寻址回调 → 字节/位置/错误/取消/EOF 语义一致，网络只用本地假源）；定位（起点/中间/尾部/连续前后跳/解码后重置 → 与顺序参考片段对齐，检查首尾裁剪、索引与历史状态）；异常（截断、失步、错误帧体、非法尺寸 → 无死循环/越界/静默吞错，DTS 报错时点按评审决定）；性能（同版本工具链、同机交替 A/B → 对照 §1 主指标并检查首帧、稳态、峰值 RSS、二进制体积与其他格式回退）。按 §1 顺序逐项验收；收益落在噪声内或代价转移到首帧/内存/其他格式时，不以综合分提升为由合并。**结构整理（性能基线稳定后）**：`fmt/dts/lib.zig` → `frame_reader.zig` / `scan.zig` / `stream.zig` / `container.zig`（同步恢复归读取器、扫描只返回统计、播放历史只归流式上下文）；`fmt/mka/lib.zig` → `ebml.zig` / `tracks.zig` / `cluster.zig` / `feed.zig` / `tail.zig`（容器导航、回调错误、PCM 裁尾分别测试）；`fmt/m4a.zig` → `m4a/boxes.zig` / `sample_table.zig` / `demux.zig` / `metadata.zig` / `gapless.zig`（先保留原入口转发）；`fmt/wav/adpcm.zig` 按 ADPCM 编码家族拆分（共享块边界检查，预测状态与码表留在家族内）。只提取语义一致、可保持内联的基础操作，不为统一外观合并不同位序、CRC 或回调契约；纯文件移动保留来源与许可头，单独核对行为与性能。**后续代码提交前的本地门禁**（在 `app/core/audio-engine/` 执行；改 Zig 内核后按仓库约定先清旧构建库）：

```bash
rm -f build/libarchoera_kernel.a
zig build -Doptimize=ReleaseFast
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j2
ctest --test-dir build --output-on-failure
```

在 `app/` 执行 `flutter pub get`、`dart analyze lib`、`flutter test`。涉及跨架构专用化时补 x86_64、ARM64 真机对照。以上为实施后的门禁，本次审计未运行完整回归。
