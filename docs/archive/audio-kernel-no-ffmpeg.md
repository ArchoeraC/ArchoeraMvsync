# 独立音频内核设计（去除 FFmpeg）—— C 方案（已废弃，保留作历史分析）

> 状态：**已废弃 · 2026-08-15**（设计稿 v1 同日）。本稿为 **C11 语言**方案的早期设计，仅保留作历史分析；**当前方案改用 Zig**，见
> **[`audio-kernel-zig.md`](audio-kernel-zig.md)**（权威设计，与之冲突处以 Zig 方案为准，尤其是解码器选型与依赖账本）。
> 仍有参考价值、且已并入 Zig 设计的部分：FFmpeg 依赖点审计（§2）、格式覆盖范围（§1）、时长/seek 语义、错误与容错、测试护栏。
>
> 定位：为 `app/core/audio-engine/` 设计一套**完全不依赖 FFmpeg** 的自包含音频内核；音频内核只做音频，**不做任何视频解码**（视频轨直接跳过）。
> 许可前提：项目为 AGPL-3.0，新引入第三方须为 Permissive（MIT / Apache-2.0 / BSD / ISC / OFL / MIT-0 / 公有领域）且与 AGPL 兼容（见 `docs/licensing.md`）。

---

## 1. 背景、目标与格式范围

现状解码/重采样/编码三环依赖系统 FFmpeg：`decode（libavformat+libavcodec）→ resample（libswresample）→ EQ → loudness → limiter → tempo（Rust）→ FFT → encode（muxer+libopus）`。带来的问题：三平台随包携带运行库、FFmpeg major 升级即破 ABI、视频能力纯冗余、构建链是依赖黑洞。

目标：零 FFmpeg（不链接任何 `libav*`/`libsw*`）、纯音频、覆盖核心格式、仅宽松许可、行为不回退（`audio_engine_process.dart` 与 `archoera_mediaengine.h` FFI 协议零改动）、内核自包含（只依赖 C 工具链 + 可选 libopus）。非目标：视频/多轨容器、"任意协议 URL"（网络输入改由 Dart 预下载）、穷举格式。

格式范围（与 C# 扫描器 `ScannerEngine.cs` 的扩展名清单对齐，但内核按"播放解码"职责收敛）：

| 优先级 | 格式 | 说明 |
|---|---|---|
| P0 | MP3 / FLAC / WAV | 本地 + 平台默认音源 |
| P0 | OGG / Opus | 本地 + Web 兼容转码输出目标 |
| P1 | AAC / M4A | 平台默认 m4a；AAC 是唯一"硬骨头" |
| P2 | Vorbis / AIFF | `stb_vorbis` / `dr_wav` 已内嵌 |
| P3 | APE / WavPack / DSD | 小众；DSD 建议先砍 |

---

## 2. FFmpeg 依赖点审计（结论仍适用）

依赖面只有三处源文件 + 构建脚本：

| 文件 | 用到的 FFmpeg API | 职责 |
|---|---|---|
| `src/decoder.c` | `avformat_open_input` / `av_find_best_stream` / `avcodec_*` / `av_read_frame` / `av_seek_frame` / `avio_alloc` 中断回调 | 解复用 + 解码 + 探测 + seek + 时长 |
| `src/resampler.c` | `swr_alloc_set_opts2` / `swr_convert` / `av_channel_layout_default` / `av_rescale_rnd` | 采样格式/采样率转换 + 声道下混 |
| `src/encoder.c` | `avformat_alloc_output_context2("ogg")` / `avcodec_find_encoder(OPUS)` / `av_interleaved_write_frame` | Opus 编码 + OGG 封装 |
| `src/pipeline.c` | `AVFrame` / `AVSampleFormat` 类型透传 | 唯一类型侵入点 |

已无 FFmpeg 的模块保持不变：`equalizer.c`、`loudness.c`、`limiter.c`、`fft.c`、`tempo.c`(+Rust)、`player.c`（miniaudio）、`pcm_uds.c`。**结论：替换这三处并清理 `pipeline.c` 的类型侵入即完成"去 FFmpeg"，DSP 链、播放器、FFI 协议全部不动。**

关键事实：桌面播放路径**并不编码**——FFI 与 CLI 播放模式都强制 `skip_encoder=true`（转码 PCM 直落 float32 WAV，miniaudio 用 `dr_wav` 播放），Opus/OGG 编码器只服务 Web 兼容与 CLI 批量转码，故编码器降级为可选模块。

---

## 3. 架构与输入抽象

模块划分：`kernel/`（`audio_io` 输入抽象、`probe` 魔数嗅探、`audio_decoder.h` 统一接口、`decoder_factory`、`fmt/{ogg_opus,ogg_vorbis,flac,mp3,wav,m4a,aac_adts}.c`、`pcm/{pcm_convert,downmix,resampler}.c`）；`src/` 中 `decoder.c` / `resampler.c` / `encoder.c` 删除，`pipeline.c` 仅类型脱敏，DSP 与 FFI 文件不动；`encode/`（`opus_encoder.c` + `ogg_muxer.c`）为可选模块。

- **`AudioInput`**：文件 / 内存 / 回调三种来源，带 16~64KB 内部缓冲与 `peek` 语义（探测需回溯魔数），`seek` 分别走 `fseeko` / 偏移 / `onSeek`；`volatile aborted` 标志挂在这里供中断检查。
- **`probe`**：读前 64 字节（跳过 ID3v2 头）按魔数判定——`OggS`+`OpusHead`/`vorbis`、`fLaC`、`RIFF/RIFX/RF64/w64/FORM(AIFF)`、`ID3` 或 MPEG sync、`ftyp`(M4A)、ADTS sync、`MAC `/`wvpk`/`DSD `；返回 0 = 不支持 / >0 = 置信度（用于消解 MP3 sync 与 ADTS 的歧义），无匹配时写 `errbuf` 由上层提示。
- **网络输入：Dart 预下载（关键决策）**：在线源一律由 Dart 层 `fetchToTemp(url, headers)` 落到会话临时文件，引擎只收本地路径。理由：引擎本就是"全速转码 → 落盘 → 播放"，预下载无额外等待；鉴权 cookie/签名头本来就在 Dart 平台层；内核可彻底去掉 HTTP/TLS/重定向与网络中断回调；本地文件随机访问使探测与 seek 最稳。断流/超时由 Dart `HttpClient` 转成既有 `EngineError` 事件。
- **`AudioDecoder` 统一接口**：`probe` / `open`（填 `AudioDecoderInfo`：源采样率、声道、位深、是否 float、`duration_us`、codec/format 名）/ `read`（输出**原生位深交错 PCM**，返回样本数，0=EOF，<0=错误）/ `seek_ms` / `position_ms` / `close`；采样转换统一由 `kernel/pcm/*` 做，`position_ms` 取代 `resampler_get_output_samples` 追踪位置。注册表静态展开，无动态加载；探测失败可二次尝试（ADTS vs MP3）。

---

## 4. 各格式方案与许可分析

许可审查前置：引入组件须宽松许可、可在其条款下与 AGPL-3.0 代码共存，并写入 `THIRD-PARTY-LICENSES.md`。

| 格式 | 实现 | 许可证 | 依赖形态 |
|---|---|---|---|
| MP3 / FLAC / WAV / Vorbis | dr_mp3 / dr_flac / dr_wav / stb_vorbis | MIT-0 / PD / PD / MIT | ✅ 已内嵌于 `include/miniaudio.h` |
| OGG/Opus | 自写 OGG 解复用 + libopus（备选 libopusfile） | BSD-3-Clause | ➕ 新增（pkg-config / vcpkg） |
| Opus 编码 | libopus | BSD-3-Clause | ➕ 新增 |
| AAC / M4A / ADTS | OpenCORE AAC（推荐）+ 自写 ADTS / MP4 音频轨解复用 | Apache-2.0 | ➕ 新增（vendored） |
| APE / WavPack / DSD | 待选型 | — | P3 按需 |

被排除的候选：libfdk-aac（非自由许可，有专利/许可争议）、faad2（GPL-2.0-or-later，与 AGPL 兼容有争议）、自写 AAC 解码器（工作量不现实）。

要点：

- **P0 零新增依赖**：直接复用 `miniaudio.h` 内已内嵌的 `dr_*` / `stb_vorbis`（与 `player.c` 同源同许可），调用底层 `ma_dr_*` / `ma_stb_vorbis_*` 函数而非 `ma_engine`；单头文件只能实例化一次，故新增 `kernel/ma_decoders.c` 作为唯一 `MINIAUDIO_IMPLEMENTATION` 点，`player.c` 改为只 include 头。
- **Opus 决策**：先自写 OGG 解复用（≈200 行）+ libopus 解码（内核自包含度最高、体积最小），libopusfile 作为实现受阻时的备选——两者都被 `AudioDecoder` 抽象隔离，可无缝切换。
- **AAC 降级策略**（不阻塞发布）：`fmt/aac_adts.c` 自写 ADTS 解复用（≈150 行）、`fmt/m4a.c` 解析 `moov`/`stbl`/`stco`/`stsc`/`stsz`/`stts` 只取 `mp4a` 轨（≈600~800 行）；集成受阻时平台侧优先请求 mp3/flac 音源、本地 m4a 返回明确错误，并用构建开关 `ARCHOERA_AAC=OFF` 静默降级。
- `THIRD-PARTY-LICENSES.md` 更新：保留 miniaudio（MIT-0/PD）、新增 libopus（BSD-3-Clause）、OpenCORE（Apache-2.0）、既有 tempo-rs/signalsmith-stretch（MIT）；**删除 FFmpeg（LGPL）声明**与 `rebuild-engine.sh` 的 FFmpeg 分支。

---

## 5. 采样转换三件套

`resampler.c` 的 `libswresample` 一站式处理拆成三个可各自旁路的原语：

- `pcm_convert.c`：s16/s24/s32/f32/f64 交错 → float32 交错，仅位深提升与归一化（`/32768`、`/8388608`、`/2147483648`），始终执行、成本约等于 memcpy。
- `downmix.c`：源声道数 > 目标时才执行；按 ITU-R BS.775（5.1：`L = FL + 0.707·C + 0.707·BL`，LFE 不入下混），未知布局用等权回退。
- `resampler.c`：`passthrough`（桌面默认）且采样率相同则零成本直通；否则用自写 windowed-sinc（Kaiser 窗）多相 FIR，`2^n` 相位 + 链式倍率逼近，阻带 ~100 dB、通带波动 <0.01 dB；极大倍率退化为线性插值兜底。质量/性能不达标则改引 `libsamplerate`（BSD-3-Clause，接口已隔离）。

---

## 6. 编码器与 OGG 封装（可选）

- `opus_encoder.c`：`libopus` 的 `opus_encoder_create` / `opus_encode_float`，替代 `avcodec_find_encoder(OPUS)`；48 kHz 固定、`application=audio`、20 ms 帧（960 样本 @48k）、码率映射 QualityLevel。
- `ogg_muxer.c`：自写 `OggS` 页（版本/序列号/页序/granule）+ lacing + CRC-32 + OpusHead/OpusTags，规格依据 RFC 3533 与 RFC 7845（granule = 3840·(n−1) + pre-skip 语义）。
- 输出接口（`OutputCallback`）与 UDS/stdout 路径不变。

---

## 7. 时长 / seek / 中断 / 容错

- 时长三态：精确（FLAC STREAMINFO、WAV/AIFF data chunk、OGG 尾页 granule、M4A `mvhd`）、估算（MP3 CBR 由大小/码率、VBR 靠 XING/Info 头）、未知（−1）。
- **MP3 seek 是已知短板**：`dr_mp3` 无帧级 seek，方案是首遍顺序解析建稀疏锚点表（每 ~1 s 一个）后用二分 + 帧同步重入；桌面主流程本就是全速转码，索引伴随产生、无额外成本，批量模式可关闭；有 XING/Info 头时直接利用。
- seek 允许近似（帧/granule 对齐），只保证不低于现状精度；实时 seek 走 miniaudio（WAV 即时），解码器 seek 只用于 CLI/Web 兼容/CUE 起始偏移。
- 中断：`audio_input_abort()` 置位，所有 `read/seek/peek` 立即返回；响应延迟 < 一帧时长（本地文件不阻塞）。
- 容错：坏帧/坏包跳过（`consecutive_errors` 上限 ~256 后放弃），flush 后继续；错误码统一为 `AUDIO_OK / ERR_OPEN / UNSUPPORTED / CORRUPT / ABORTED / SEEK`，pipeline 转成既有 `{"type":"error"}` 事件（Dart `EngineError` 零改动）。

---

## 8. 与既有管线、构建的关系

- `pipeline.c` 是唯一侵入点：`process_frame(AVFrame*)` 改为 `audio_decoder_read` → `pcm_convert` → `downmix` → `resampler` → DSP 链；`AVSampleFormat` → 内核枚举、`ch_layout` → 声道数 + 布局枚举；公开头 `audio_engine.h` 不暴露 FFmpeg 类型，Dart FFI 无感。
- 不变量：FFI 符号与事件/命令语义不变、`audio_engine.h` API 不变、输出契约（float32 WAV + `stream.pcm` 块格式）不变、采样率语义（`output_sample_rate<=0` 跟随源）不变、DSP 顺序不变。
- 构建：`CMakeLists.txt` 删除 `pkg_check_modules(FFMPEG ...)` 与运行库内嵌块，新增 `kernel/` 源 + `libopus`（+ 可选 AAC 开关）；`vcpkg.json` 删 `ffmpeg` 加 `opus`；CI 与打包移除 FFmpeg 安装/内嵌步骤，Linux 不再拷入 `build/ffmpeg/`。

## 9. 测试护栏与迁移路线

- 单测：每格式黄金文件 + PCM MD5；`probe` 全表与混淆用例；`pcm` 的格式转换/下混/SRC 逐样本与误差界；`ogg_muxer` 产物可被 `opusinfo` 打开。
- 并行验证：迁移期保留 FFmpeg 内核为独立 target（不进发布），同输入比 float32 WAV——全链（无 DSP）期望 `MAX_DIFF < 1e-4`、整数路径逐样本 bit-exact；有 DSP 时用响度/频谱统计断言。三平台核心格式通过后删除对照 target。
- 性能基线：SRC 自写耗时 ≤ 2× `swr_convert`；解码单核实时因子 ≥ 5×；首帧耗时对标 `probesize=1MB / analyzeduration=0.5s` 的体验。
- 分阶段：A 内核骨架 + P0 解码（dr_* 复用、`ma_decoders.c` 单实现、pipeline 脱敏）→ B Opus 链路 → C AAC/M4A（含降级）→ D 清残留并更新许可清单。
- 主要风险与对策：MP3 seek/时长（首遍索引 + XING + 三态时长）、AAC 集成（P1 + 开关降级）、SRC 质量（独立基准，不达标换 libsamplerate）、miniaudio 单实现冲突（收敛一个翻译单元）、OGG 尾页扫描（先估算后回填）、在线源格式漂移（明确错误 + 音源降级）、DSD/APE/WavPack（砍 DSD，其余 P3）。

---

## 10. 决策记录

1. 零 FFmpeg：不链接 `libav*`/`libsw*`，不做视频解码。
2. P0 复用内嵌解码器（dr_mp3/dr_flac/dr_wav/stb_vorbis），零新增依赖；miniaudio 实现单例收敛于 `kernel/ma_decoders.c`。
3. Opus：自写 OGG 解复用 + libopus（libopusfile 备选，接口经 `AudioDecoder` 隔离）。
4. AAC：OpenCORE（Apache-2.0）+ 自写 ADTS/MP4 解复用，`ARCHOERA_AAC` 开关可降级。
5. 网络输入：Dart 预下载临时文件，引擎只收本地路径（内核零网络/TLS）。
6. 统一接口输出原生位深 PCM，转换由 `pcm_convert + downmix + resampler` 三件套负责。
7. 编码器为可选模块：桌面 `skip_encoder` 不变，仅 Web 兼容/CLI 批量走 libopus + 自写 muxer。
8. FFI / Dart 协议零改动，Dart 仅新增预下载一步。
9. 时长/seek 分精确/估算/未知三态；MP3 首遍索引 + XING；Opus 尾页扫描回填。
10. 许可合规：仅引 MIT-0/PD/BSD-3/Apache-2.0，逐一登记；明确排除 faad2（GPL）与 libfdk-aac（非自由）。
