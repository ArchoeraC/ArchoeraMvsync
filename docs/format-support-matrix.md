# 音频格式支持矩阵（三维）
> 盘点自研内核 / 生产引擎 / 曲库扫描三层对格式的支持现状。元数据列由 **TagLibSharp 2.3.0（scanner 实际引用版本）实测**（对真实或 ffmpeg 自造样本执行 `TagLib.File.Create` 探测，历史见 `archive/format-gap-analysis.md`）；内核列对应 `app/core/audio-engine/kernel/fmt/*`（自研解码，`zig build test` 434/434 绿）。

## 1. 三维支持模型（务必区分）
- **L1 内核自研解码**（`kernel/fmt/*`，Zig，434 单测全绿）：决定该格式**能否脱离 FFmpeg 解码**；常见格式已全覆盖（见 §2 内核列 ✅）。
- **L2 生产引擎**（`app/core/audio-engine`，C/CMake）：播放时实际解码器，以 **FFmpeg 兜底**为主（`avformat/avcodec` 全量），内核逐步接管。
- **L3 曲库扫描**（`app/core/scanner` C# `ScannerEngine.cs` `AudioExt` 白名单 **29 种** + 内核元数据直桥 `zk_metadata_*`（probe-only，优先）/ TagLibSharp 提元数据）：决定文件**能否入库显示**；白名单 = mp3 mp2 mp1 flac ogg oga opus m4a m4b mp4 aac wav aiff aif aifc ape wv dsf dsd dff wma mka mpc mpp mp+ webm spx tta tak。

**推论**：某格式「能播」≠「能被收藏」。文件即使 L1/L2 都能解，只要扩展名不在 L3 白名单，scanner 直接忽略，用户曲库不显示。

## 2. 全格式矩阵
图例：内核 fmt = 是否自研实现（格式级）；白名单 = C# `AudioExt`；TagLib = TagLibSharp 2.3.0 实测能否提时长/属性；✅=支持，❌=不支持，—=未实现/未测。

| 扩展 / 格式 | 内核 fmt（自研） | 引擎 FFmpeg | L3 白名单 | TagLib 实测 | 备注 |
|---|---|---|---|---|---|
| mp3 / mp2 / mp1 | ✅（Layer I/II/III） | ✅ | ✅（三种均入；mp1 后补） | mp3/mp2/mp1 OK（按内容解析，不校验扩展名） | 内核侧同走 fmt/mp3 layer12 |
| flac | ✅ | ✅ | ✅ | OK | — |
| ogg / oga | ✅（Opus/Vorbis/FLAC） | ✅ | ✅（ogg/oga） | OK（vorbis/opus） | ogg 内 Speex 轨未实现（见 §4） |
| opus | ✅ | ✅ | ✅ | OK | — |
| m4a / mp4 | ✅（ALAC+AAC+SBR/PS） | ✅ | ✅ | OK | — |
| aac（ADTS 裸流） | ✅ | ✅ | ✅ | OK | — |
| latm / loas | ✅（fmt/latm.zig） | ✅ | ❌ | UNSUP | 广播少见；TagLib 无元数据 → 不入库或内核兜底 |
| wav / rf64 / w64 | ✅（PCM/G.711/ADPCM（含 IMA Citrix/Rhetorex）/GSM/MACE） | ✅ | wav 在，**w64/rf64 不在** | wav OK、w64 UNSUP | w64 需内核 Info 兜底才可入库 |
| aob（DVD-Audio，MPEG-PS 0xA0） | ✅（fmt/mpegps，pcm_dvda 16/24-bit 多声道） | ✅ | ❌ | — | 仅 0xA0 私有流接管；普通 MPEG-PS/视频回退 FFmpeg |
| aiff / aif / aifc | ✅（含 ima4/GSM） | ✅ | aiff/aif 在，**aifc 不在** | aiff OK | aifc 少见；建议补白名单 |
| caf / au / snd（未压缩 PCM） | ✅（已并入 fmt/wav） | ✅ | ❌ | UNSUP | 压缩轨少见；未压缩 PCM 内核可播但 TagLib 无 → 内核兜底候选 |
| ape | ✅（bit-exact） | ✅ | ✅ | 未测（TagLib 支持） | — |
| wv（WavPack） | ✅（bit-exact） | ✅ | ✅ | 未测（TagLib 支持） | `.wvc` companion 需与 .wv 同读（非独立轨道） |
| dsf / dsd / dff | ✅（DSD→PCM） | ✅ | ✅ | dsf OK、dff 未测 | — |
| asf / **wma**（wmav1/v2/pro/lossless/voice） | ✅（全族） | ✅ | ✅（wma） | wma OK（含 speech/lossless/multichannel） | 已入白名单（.asf 未入） |
| dts / dca / dtshd（core/XLL/X96/XCH/XXCH）、ac3 / eac3、mlp / thd / truehd | ✅（dts bit-exact 定点） | ✅ | ❌ | UNSUP | 电影音轨；TagLib 无元数据 → 需内核 Info 兜底（决策项） |
| amr / 3gp(amr) / amrwb（全 9 mode） | ✅（vendored OpenCORE） | ✅ | ❌ | amr UNSUP | 语音录音；决策项 |
| **mka**（Matroska 纯音频） | ✅（fmt/mka） | ✅ | ✅ | mka OK（AAC/AC3/Opus 内轨均可提时长） | 容器+白名单完成 |
| mpc / mpp / mp+（Musepack SV7/8） | ✅ SV8+SV7 均 bit-exact（fmt/mpc） | ✅ | ✅ | mpc OK（SV7/SV8 实测） | 全部完成 |
| tta（TrueAudio） | ✅（fmt/tta，bps 8/16/24、mono/stereo，100% bit-exact） | ✅ | ✅ | UNSUP（TagLib 无元数据） | 已入库：走内核 `zk_metadata_*` probe-only 直桥 |
| spx（Ogg-Speex） | ✅（fmt/spx，NB/WB/UWB/VBR，100% bit-exact） | ✅ | ✅ | UNSUP（TagLib 无元数据） | 已入库：走内核 `zk_metadata_*` probe-only 直桥 |
| mka 内 Vorbis | ✅（Ogg 合成复用 stb_vorbis；codec 层 ±1 LSB 既有） | ✅ | ✅（随 mka） | mka OK | — |
| mka 内 DTS-HD MA/XBR/XXCH | ✅（合成 .dtshd 容器复用 fmt/dts 全管线） | ✅ | ✅（随 mka） | mka OK | — |
| DTS XBR / LBR（DTS Express）/ DTS:X | ✅ XBR bit-exact；✅ LBR 已移植（与 FFmpeg C 逐位，无公开真实样本）；DTS:X 对齐 ffmpeg（解 MA 部分+profile 标注，对象渲染同 ffmpeg 不做） | ✅ | — | — | — |
| shn（Shorten） | ✅（fmt/shn，bit-exact，v0/v1/v2 U8/S16） | ✅ | ❌ | UNSUP（实测） | 内核已接入；元数据桥未覆盖 → 仍未入库（待 Info 兜底 / F4） |
| ofr / ra / rm / oma / aa3 / at3 / vqf（OptimFROG、RealAudio、ATRAC、TwinVQ） | ❌ | ✅ | ❌ | 未测 | 老网络 / Sony 设备音频；维持 FFmpeg 兜底 |
| aax / aa（Audible DRM） | ❌ | ⚠️（DRM 多不可） | ❌ | — | 受 DRM 保护，超出解码范畴 |
| mod/xm/s3m/it、mid/kar/rmi、xwma/xma、hca、bink、playstation 等游戏音轨 | ❌（MIDI 需合成器渲染） | ✅（部分） | ❌ | — | chiptune / 游戏专用；与音乐曲库定位不同，维持兜底 |

## 3. 决策记录（2026-09-04 起；含 09-10 / 09-22 更新）
1. **P0 内核层：补 MKA（Matroska）纯音频容器解复用**。收益最高——容器内 AAC / AC3 / DTS / FLAC / Opus / WavPack / TrueHD 等 codec 内核已全部自研，只缺容器层；且 TagLib 实测可提元数据 → 白名单可安全加入 `.mka`。
2. **L3 白名单扩容（已完成）**：`ScannerEngine.AudioExt` 加入内核可解且元数据可得的扩展——`.wma`、`.mka`、`.mpc`/`.mpp`/`.mp+`、`.mp2`、`.aifc`、`.m4b`、`.webm`、`.mp1`；`.spx`、`.tta`、`.tak`（TagLib 无元数据）改走内核 `zk_metadata_*` probe-only 直桥。仍 **TagLib UNSUP 且内核元数据桥未覆盖**而未入者：`.shn`、`.asf`、`.caf`、`.w64`、`.dts/.dtshd/.dca`、`.ac3/.ec3`、`.mlp/.thd`、`.amr/.awb`、`.latm`。
3. **元数据兜底（决策项，需产品确认）**：dts/dtshd、ac3/ec3、mlp/thd、amr/awb、latm、au/caf/w64 等 TagLib 无元数据、但内核能解的裸流/影视音轨，若要在曲库可见，需在 scanner 增加「内核 Info 兜底」（调用 kernel 的 probe→Info 取时长/位深，替代 TagLib），否则保持不进曲库（文件仍可经文件系统直接播放）。
4. **低优残余（L1 内核）**：DTS LBR/DTS:X、AMR-WB 6k60 1-f32-ulp、wmavoice 逐函数浮点对拍等，按 `archive/format-gap-analysis.md` §3/P2 处理。
5. **接管门控与可观测（F5）**：内核导出静态接管位图（`zk_takeover_bitmap` / `of_format` / `of_ext`），C 壳对**明确未接管**的扩展名跳过无效 native open、直进 FFmpeg（未知扩展仍 try-then-fallback）；ready 事件新增 `backend` 字段（`"zig"`/`"ffmpeg"`）+ 接管 hit/miss 计数。**不改变**任何格式的现有可播/可入库结论。
## 4. 旧版 / 小众格式「参考价值」清单（下一批内核实现候选）
Musepack（`.mpc/.mpp`）、TTA（`.tta`）、Ogg-Speex（`.spx`）、Shorten（`.shn`）均已接入（fmt/mpc、fmt/tta、fmt/spx、fmt/shn，符号已 `era_` 前缀化），MPEG 裸流 mp2/mp1 已落库，对应 ffmpeg 参考实现均已完成。剩余候选：**P3** OptimFROG / TAK / `.ofr` / realaudio cook（极罕见/老旧）与 MIDI / tracker / 游戏音轨（定位外），均维持 FFmpeg 兜底。

## 5. 测量方法与可复现性
- TagLib 矩阵：`dotnet` 控制台引 `TagLibSharp 2.3.0`，对样本执行 `TagLib.File.Create`；样本 = ffmpeg n9.0.1 自造（sine 2.5s，覆盖 wav/aiff/mp3/mp2/flac/m4a/aac/ogg/opus/ac3/eac3/latm/caf/au/w64/mka(mp4a/ac3/opus)）+ FATE 真实样本（wma 四变体、dtshd 七样本、dsf）。
- 内核支持列以 `kernel/probe.zig` `Format`/`formats` 开关与 `zig build test`（434/434）为准；验证级别见各 `fmt/*` 单测（bit-exact / corr golden）。本文是「当前支持面快照」，`archive/format-gap-analysis.md` 是「缺口演化记录」。

## 6. 终审（2026-09-04 重比对，ffmpeg n9.0.1 227 个音频解码器 vs 内核）
常见格式已无缺口。剩余分三类：

**A. L1 内核 codec 缺口（已全部关闭）**：MP4 容器 codec 面（`fmt/m4a.zig` 扩 FLAC/Opus/AC-3/E-AC-3/MP3，elst priming/seek 对齐 ffmpeg）、DST（`fmt/dst/`，与 ffmpeg f32 逐位一致）、TAK（`fmt/tak/`，FATE luckynight 100% bit-exact）、ALS（`fmt/als/`，含 RA/LTP/块切换/JS/mcc/BGMC，FATE conformance 00-05 + 09(512ch) 全 bit-exact）均已补齐；LBR/DST 多声道真实样本仍需收集。维持 FFmpeg 兜底（不值自研）：RealAudio、ATRAC1/3/plus/9、TwinVQ/QDM2、HCA/XMA/Bink（游戏）、APTX/SBC（蓝牙）、语音族（G.722-729/iLBC/QCELP/EVRC/Nellymoser/…）、游戏 ADPCM 变体。

**B. L3 白名单/曲库快赢（已完成）**：`ScannerEngine.AudioExt` 已加 `.m4b`、`.webm`（TagLib 实测可提时长；`.weba` TagLib 不映射故未加）与 `.mp1`（端到端 `scan` 入库成功）。

**C. 产品决策项（未实施）**：「内核 Info 兜底」——shn/dts/dtshd/ac3/ec3/mlp/thd/amr/awb/latm/caf/au/w64 等内核可解但 TagLib 无元数据、且内核元数据直桥未覆盖的格式，若要进曲库需 scanner 接内核 probe→Info；否则保持「文件系统直放、不入库」。（tta/spx/tak 已由 `zk_metadata_*` probe-only 直桥入库，不在此列。）
