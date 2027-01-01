# 引擎集成与基准（EraAudio vs Stable）

> 2026-09-05 · 解码引擎选择（Flutter UI，冷重启生效）、C↔Zig 兼容层、内存流式化与基准结论速记。配套 `app/core/audio-engine/tests/bench/`。
> **更新（2026-09-21）**：本篇 §3/§4 的内存/基准数字早于 TTA/DTS「整文件读入 → 流式/定长缓冲」修复；最新口径与结果见 [`benchmark-2026-09-21.md`](benchmark-2026-09-21.md)（TTA RSS 35→9MB、DTS 65→10MB；对 FFmpeg 归一 100.8%）。同批还修复了 opus 解码非确定性、并落地在线流回调（`zk_decoder_open_cb`）与 EraSync 常驻池覆盖内存/回调源。

## 1. 引擎选择

Dart prefs `audio.engine` = `'stable'`（FFmpeg，默认）/ `'eraudio'`（自研 Zig 内核，实验性）；UI 在设置 playback 分类、切换后冷重启生效（Vault 同款流程），l10n 9 语种。C 契约 `EngineConfig.engine_mode`（0/1）随 FFI config 传入，Dart 镜像 `EngineConfigC.engineMode`；CLI 为 `archoera-audio-engine <file> [--engine-mode 0|1]`。`src/native_decoder.{h,c}`：EraAudio 先 `zk_decoder_open`（`libarchoera_kernel.a`，Zig 静态库），未接管（ZK_UNSUPPORTED 等）/失败 → 日志 + 回退 FFmpeg；native 输出 f32 交错喂同一 swr/DSP 链。CMake 优先复用 `zig-out/lib/libarchoera_kernel.a`（或跑 `zig build` 生成）并静态链接；无 zig 时 `HAS_ARCHOERA_KERNEL=OFF` 走 stub（EraAudio 全回退）。

> **⚠ 构建顺序（陈旧产物坑）**：改动 kernel 后必须 `zig build -Doptimize=ReleaseFast` → `cmake --build build`。曾因链接到陈旧 `libarchoera_kernel.a` 出现「m4a AAC 段错误」假象（Debug 下 m4a open 也有大栈帧问题，引擎请勿用 Debug kernel）。

## 2. EOF / 错误语义（已收敛）与输出一致性

- **EOF 判定单一来源**：`src/pipeline.c native_process_chunk` 只以 `native_decoder_read` 返回 0 帧为 EOF（此前把 `encoder_write_pcm` 成功返回 0 误判为 EOF → EraAudio 只输出 ~0.067s，已修；成功统一收敛为「已处理」）。含 resampler 缓冲 pending（out_samples==0 继续读）、tempo、末帧 flush、encoder flush、skip_encoder（player 模式）各路径复核均无早退。
- **错误 ≠ EOF**：`kernel/engine.zig zkRead` 曾把 `dec.read()` 的任何错误吞成 0（`catch return 0`）→ 坏帧/损坏文件被静默截断为 EOF。现改为 EOF 仍是 `read` 返回 0 帧；解码错误经**负状态码**上报（返回值 = `-err.Status`：-3=Corrupt / -4=DecodeFailed / -8=IoError，与 `include/kernel_bridge.h` 的 `ZkStatus` 逐号对齐）。契约同步 `kernel_bridge.h` 注释、`kernel/kernel.zig` 导出（`zk_decoder_read` 返回 `long long`，<0 即错误）、`src/native_decoder.c`（透传负值）与 `.h` 语义注释；`pipeline.c` 对 `<0` 报「自研内核解码错误」并中止（批量模式 rc=3），不再静默短输出。注意：多数格式解码器对中途坏帧本身具备重同步/PLC（mp3 逐字节重同步、flac 帧 CRC 跳帧、opus 丢包隐藏），这些不构成错误、仍继续解码到文件尾（与 FFmpeg 一致）；负值错误仅在解码器真正不可恢复时上报。
- **修复的静默截断实例 —— mp3/mp2 read 分块丢帧**：`kernel/fmt/mp3/lib.zig readImpl` 曾在输出缓冲不够容纳一整帧时丢弃该帧尾部样本（`avail<frames` 直接 break），输出随 read 分块变化——引擎每 chunk 读 2048 帧而 mp3 帧 = 1152 → 每块丢 256 样本，mp3/mp2 输出恒定偏短 **~11%**（big300.mp3 只出 ~267s / 300s）。修复：解码帧尾残余跨 read 调用保留（`Ctx.tail`，seek 时清空），全流输出 == ffmpeg 物理帧数（`zig build test` 565 全绿；mka mp3 golden 更新为与 ffmpeg 等长）。

**Stable vs EraAudio 输出长度（2026-09-05 修复后）**：解码样本数比对 = 内核 read 全量输出帧数（44.1k/48k 源域）vs FFmpeg `-f s16le` 参考；Era 输出经同一 48k/2ch 重采样 + Opus 编码链后按 OGG 输出字节比对 Stable。

| 格式 | 解码样本数 vs Stable | Era OGG 输出 vs Stable | 结论 |
|---|---|---|---|
| flac / wv(pcm 轨) / wav / tta / mka(flac,pcm) | == | 逐字节一致（0B） | lossless PCM bit-exact，长度对齐 |
| m4a(AAC) | ==（13,230,000 @44.1k，含 elst/CodecDelay 语义） | 基本等长（同 packet/同 granule），字节差内容级：big300 −15B、nz +4B、big900 +15B | 非尾差/非采样差（§2.1） |
| ogg(vorbis) / opus | ==（5,760,000 @48k；pre-skip/末页 granule 修整一致） | 基本等长，字节差内容级：nz.opus −2B、x.opus −19B、big300.ogg −19B | 非尾差/非采样差（§2.1） |
| mp3 | == 物理帧数（= ffmpeg 全流）；big300 = 13,233,024 | 差 +3~4 Opus 帧（≈+2.5KB @300s） | 唯一残余：ffmpeg 消费 Xing/LAME gapless trim（delay+padding ≈3024 样本 @300s），**非截断**（§2.2） |
| mp2 / ac3 / ec3 / aac(.aac/.mka 内轨) | ==（mp2 88,704） | packet 数一致，字节差内容级（mp2 ±~500B） | 长度对齐 |

**2.1 m4a(8B)/opus(2B) 尾差根因——定档内容级、非长度级**：逐 OGG 页解析比对，m4a/opus/vorbis 的 Era 与 Stable 输出**packet 数与末页 granule 完全相同**（喂入 Opus 编码器的重采样样本数一致）→ 不存在 priming/skip/gapless/尾帧丢弃差异（CodecDelay/elst、pre-skip、末页 granule 语义均已与 FFmpeg 对齐）。少量字节差来自**有损解码 PCM 非 bit-exact**（同一 bitstream 经两套解码器输出小幅不同样本，16bit 域 RMS 数百级、含 ±1~数 LSB 实现差），再经同一 libopus 编码成不同载荷。**判定：无需对齐，如实定档内容级差异**；长度（样本数）两边一致。个别异常样本 `big.opus`(120s) +35KB、`x.ogg`(2s) −6KB 同理（内容级，非长度问题）。

**2.2 mp3 残余（如实定档）**：修复分块丢帧后 mp3 为全物理帧解码（无截断）；与 Stable 的样本数差 = ffmpeg 从 Xing/LAME 头读的 encoder delay+padding gapless 修整（big300.mp3 ≈3024 样本 ≈ +3~4 Opus 帧）。后续对齐方式：解析首帧 LAME/Lavc 的 delay/padding（各 12bit），起始跳 delay、末尾按 total−padding 截断；不做会造成音频错位的整体前移。

## 3. 内存流式化（防 OOM）

- 普查：其余 fmt 均为流式，唯一整读是 `fmt/mka`；已流式化——open 只扫 header/Info/Tracks（小），read/seek 按 Cluster 有界读取（单块上限 32MB，用后即释放），FLAC/PCM/Opus 走 callback 流式 feed（真流式）；AAC/AC3/EAC3/MP3/DTS/Vorbis 因内层解码器依赖整流/随机访问 → 有界整拼 + `spool_budget=256MB`，超限返回 UnsupportedFormat（回退 FFmpeg，杜绝真 OOM）。
- 实测（引擎 VmRSS 峰值，基座 ~34MB）：big300.mka(34MB)/big600.mka(68MB) 均 ~35MB → **不随文件线性增长**；改前 big300≈98MB、big600≈163MB（≈2× 容器）。

## 4. 基准（tests/bench/，2026-09-05 EOF/错误语义修复后重跑）

最新产物：`docs/archive/benchmark-2026-09-10.md`（`run_suite.py` 生成）。全格式矩阵 CPU×RT：Era native 全时长解码后首次可测（此前 EOF bug 使 native 秒退不可测）。代表性摘录（墙钟/源时长）：

| 文件 | 时长(s) | Stable×RT | Era×RT(native) |
|---|---|---|---|
| big300.m4a (AAC) | 300 | 0.0051 | 0.0059 |
| big300.ogg (vorbis) | 300 | 0.0052 | 0.0057 |
| big.opus | 120 | 0.0055 | 0.0064 |
| big300.mp3 | 300 | 0.0051 | 0.0056 |
| big300.flac | 300 | 0.0051 | 0.0218 |
| big600.mka (flac 轨) | 600 | 0.0050 | 0.0078 |
| big.wav (pcm) | 120 | 0.0051 | 0.0047 |

结论：有损类与 mka 与 Stable 同量级（×RT 0.005–0.008，≈130–200× 实时）；直解 `.flac`（大/高熵）native 最慢 ×RT≈0.022（≈45× 实时，仍余量大），CPU 差异主要在自研 flac 帧解码器，待专项优化；pcm/wv 等无损 native ≤ Stable。RSS 平台值与趋势：**mka 流式 ~35MB**（big300 35.5 / big600 35.2，不随体积涨）；flac/wv/mp3/vorbis/opus/wav/tta/ac3/ec3 Era 恒定 ~34–36MB（big900/74MB 不涨）；m4a/AAC 固定高缓冲 ~51–61MB（非整读，待裁 allocator 保留区/缓冲复用），x.mka(AAC 轨) ~51MB。

重跑：`zig build -Doptimize=ReleaseFast && cmake --build build && python3 tests/bench/run_bench.py --corpus /tmp/eng`（`zig build test` 保持 565 全绿）。

## 5. 已知限制 / 待办（当轮结论）

mp3 gapless（LAME/Xing delay+padding）尚未消费 → Era 输出多含首端 priming/尾 pad（+3~4 Opus 帧 @300s，非截断；mp3 内轨经 mka 已由容器层 CodecDelay/DiscardPadding 修整、输出 == ffmpeg）；直解 `.flac` native CPU×RT ≈0.022（显著慢于 Stable/同码流 mka 轨）为专项优化点；有损格式（AAC/Opus/Vorbis/MP3）解码 PCM 与 FFmpeg 非 bit-exact → OGG 输出存在内容级字节差（长度一致；无损逐字节一致），个别长样本（如 big.opus）内容级字节差较大；m4a/AAC 固定 ~60MB 工作集、mka/其余 ~34–36MB 平台值可后续裁 allocator 保留区/缓冲复用；native 路径若干 codec 仍需有界整拼（非整文件，256MB 预算），真实超大 mka 内 AAC/AC3/DTS 会回退 FFmpeg；OGG/Opus 容器对损坏页的恢复目前按流尾处理（可能比 FFmpeg 早停），不可恢复错误已走负状态码上报，容器层坏页尚可加「跳页续扫」。EraAudio 仍标「实验性」。

## 6. 2026-09-05 收口（正确性与内存）

- **mp3/mp2 gapless 对齐**（fmt/mp3）：精确解析 Xing/Info + LAME/Lavc/Lavf 36B 扩展 delay/padding；内核 read 起丢 encoder_delay、尾截 padding，Xing 帧整体跳过。样本数 8 档与 ffmpeg 全一致（nz=5,292,000 / big300=13,230,000 / big900=39,690,000 等），corr≈1.0、max_abs≤1（±LSB）。引擎 OGG 长度由 ~+1–2.5KB 收敛到 ±40B（余为 ±1LSB → Opus/DSP 编码响应，非时长差）。574/574。
- **m4a/AAC 高水位裁剪**（fmt/m4a + fmt/aac）：根因 = `M4aCtx`/`Aac` 整结构字面量物化 ~9MB 零常量整块拷贝 + open 期 1MB `frame_buf` 预分配 + SBR 缓冲全量初值。改：逐字段初始化（未用 union 留虚拟零页）、`frame_buf` on-demand、元素槽首用惰性零化、SBR 惰性 ensure/init。zk 层 AAC open/峰 ~30MB→~10.5–12.4MB（−59~−65%）；引擎 Era m4a RSS 51–61MB→~40MB。L2 建议：`ChannelState` 重型缓冲按元素独立小分配，可压到与流式一致。
- **Opus「长流漂移」定档为不存在**：600–960s（SILK/HYBRID/CELT、mono/stereo、多码率/多帧长/奇尾/任意 chunk/任意 seek）mine 与 `libopus` 全程 ≥0.999、多数窗逐位一致；各 30s 窗 exact 恒定 → 无状态累积。系统 ffmpeg 默认 **native** opus 与 libopus 在低码率 SILK/HYBRID 白噪有**静态**差（mine 忠实 libopus）→ **比对 Opus 请用 `ffmpeg -c:a libopus`**。
- **新增缺口（后已修）**：fmt/ogg(opus/vorbis) open 未读尾页 granule → `duration_unknown`、引擎显示「时长 0.0s」；修复 = open 时 seek 读末页 granule。

## 7. 2026-09-05 时长与内存二次收口

- **Ogg 家族时长**（fmt/ogg 新增 `scanTailPage` 共享原语，64KB 尾窗 + EOS 校验；callback 流降级）：Opus/Vorbis/Speex/Ogg-FLAC `duration_us` 精确化（Speex first_pts 语义对齐 oggparsespeex；Ogg-FLAC 在 STREAMINFO total=0 时用 granule 补齐）。**Opus 取 granule（含 pre-skip）对齐 ffprobe/Stable 显示**，有效样本数仍由解码侧 pre_skip 消费（职责分离）。
- **AAC L2**（fmt/aac + m4a 接线）：`Aac.che` 改 `?*Che` 按元素首用独立分配（`@sizeOf(Aac)` 8.35MB→57KB，断言锁定）；SBR `?*Sbr` 惰性；9 处槽位访问全守卫；deinit 幂等。zk 层 m4a RSS **12.2–12.6MB→4.5–5.1MB**；引擎 m4a **34.9–35.8MB**（≈opus 流式地板 +0.4–1.3MB）。输出逐位回归（nz/aac51/big900/HE/PS/5.1 hash 全等）。
- **全格式 duration 审查**：adts/latm（跳帧计数 exact）、amr（ToC 扫描 exact，ffprobe 自身为码率估算且不准）、amrwb/dts/.dtshd（预解码总数/AUPR exact，dtshd 时长此前完全失效→现 exact）、wma 全族（asf play_duration−preroll，自洽性校验）、dsf（Data 区整块计，不信任谎报的 sample_count）、ape µs 舍入；ac3/eac3 bounded 前导外推 estimate（<0.2ms 偏差，不做全扫）；mlp/truehd/shn 裸流保持 unknown（格式本质）。wmapro/wmalossless 截断样本 mine=解码真值（ffprobe PTS 估算不可靠）。矩阵：wav/flac/mka/mp3/wv/ape/tta/tak/mpc/dsd=exact；adts/latm/amr/amrwb/dts/wma=exact；ac3/ec3=estimate；shn/mlp/truehd=unknown。
- **工具**：`kernel/info_dump.zig`（全链路 Info 打印，按 `*_dump` 约定仅本地保留，已从仓库移除）。审查期间并行代理曾报 engine Stable 段错误，实为**并发重链瞬时态**，收敛后正常。

## 8. 输出 sink 自动选择 → 只尊重显式选择（PipeWire 蓝牙 HFP 无声修复）

- **现象**：默认 sink = 蓝牙 HSP/HFP（16k/1ch，如 HUAWEI FreeLace Pro active profile=headset-head-unit）时，miniaudio(pulse) `ma_device` 可 init/start 但 data callback 饥饿（2.5s 仅 ~1800 帧 vs 内置 121500），Stable/EraAudio 均无声且可致卡顿（根因在输出设备，非解码内核）。
- **决策与修复**：v1 曾自动选「优质」sink，后经产品决策**撤回**——不应替用户改输出设备。`src/player.c` `player_sink_select()` 现**只尊重选择**：env `ARCHOERA_AUDIO_SINK=<子串>` 显式路由，否则一律用系统默认、绝不自动切到其它 sink；默认设备为低质量/单声道（蓝牙 HFP 16k/1ch）时仅打印提示（建议切系统默认到 A2DP/其它设备或用 env 指定），不擅改路由。`ma_engine` 经自建 pulse→alsa context + `pPlaybackDeviceID` 钉到选中 sink（`MA_PA_STREAM_DONT_MOVE`）；日志 `[player] sink=<名>(<id>) backend=… native=…hz/ch reason=…`；engine init 失败回退默认路径。
- **验证**：默认内置→用默认；默认 BT-HFP→用默认（仅提示，不自动改道）；env=HUAWEI→显式路由到 HFP。附：HFP sink 按其原生格式(s16/16k/1ch)可满速泵流，强上 f32/48k 才饥饿。

## 9. 输出设备选择（UI）+ 蓝牙原生格式适配 + 音质门控

- **原则**：**只响应显式选择，绝不自动改道**（用户可：系统默认 / 指定 sink）。引擎导出 `archoera_mediaengine_list_sinks(buf,cap)`（会话无关，JSON: id/name/rate/channels/default）；命令 `{"type":"set_sink","id":…}`（播放中平滑切换或下次启动生效）→ 事件 `sink_changed`；初始可读 env `ARCHOERA_AUDIO_SINK`。原生适配：所选设备 native 为单声道/<44.1k（如 HFP 16k/1ch）时以 native 开 `ma_engine`（16000hz/1ch）满速泵流（实测 1.00x 速率、sink-input 指向目标），常规设备语义不变。
- **Dart**：prefs `audio.sink`；设置 playback「输出设备」（list_sinks 列「系统默认」+ 设备，rate/ch 副标题 + 默认徽章）；低质/HFP 行显示质量受限说明 + A2DP 引导（断开重连→切「音频/A2DP」→仍 Headset 则重配对）；l10n 11 key ×9。
- **音质策略（通话/HFP 门控）**：`list_sinks` 每项增加 `"class":"a2dp|hfp|low|hdmi|usb|internal|unknown"`（启发式：native<44.1k 或单声道且带蓝牙/headset 特征→hfp；蓝牙且≥44.1k/2ch→a2dp；余按名/特征）。Dart 按 class/规格分 good vs call；call 行带「通话/低质」错误 chip；选中/系统默认=call 时**需显式确认**（危险文案：音质通话级、部分耳机故意不兼容）才应用，或一键「改用高质量输出」（用户显式动作）；系统默认=call 顶部非阻断 banner。验证：默认内置正常、显式选 HFP 原生 16k/1ch 满速、`set_sink ""` 回默认、env 启动生效、转码期提前 set 下次即用；CTest 4/4、`zig build test` 596/596。

## 9b. 2026-09-18 输出枚举模块化（audio_output 接口 + KDE 式折叠）

- 动机：枚举/分类逻辑散在 `player.c` + `mediaengine_lib.c`，且 `player_context_open` 硬编码 pulse/alsa、Windows/macOS 枚举为空。改为引擎内独立模块、经**接口**注入平台差异（枚举与打开设备同源，彻底避免「桥接枚举 id 与引擎 id 对不上」）。
- 模块：`src/audio_output.{h,c}`（通用枚举/默认标记/flag 归纳 + `audio_output_provider` 函数指针表）+ `audio_output_platform.{h,c}`（通用小工具/名称启发式/选择入口）+ 平台后端 `audio_output_{linux,windows,macos,stub}.c`（CMake / build_windows.bat 按平台编译期选择）。枚举条目 `audio_output_entry` 同时含 `info`（给 UI）与 `ma_device_id`（给播放）；后端优先级由 provider 给出（Linux=pulse→alsa；Windows/macOS=NULL 即 miniaudio 平台默认，修复此前枚举为空），`audio_output_id_from_device` 增 wasapi（宽字符→UTF-8）/coreaudio 分支；flags = `DEFAULT|AVAILABLE|PLUGGED|VIRTUAL|MONITOR|LOW_QUALITY|HIDDEN`，class 增 `virtual`。
- 平台实现：**Linux** dlopen libpulse（不新增链接依赖）读 sink `proplist`（`device.form-factor`/`device.bus`/`device.class`/`bluetooth.codec`）与 `active_port` 可用性做精确分类/插拔，结果 3s 缓存（播放启动不做额外往返），libpulse 缺失回退名称启发式。**Windows** WASAPI（`IMMDeviceEnumerator` + `IPropertyStore`）读 `PKEY_AudioEndpoint_FormFactor` / `PKEY_Device_EnumeratorName`（BTHENUM/BTHHFENUM/USB/SWD…）与 `DEVICE_STATE_*`，分类 HFP/A2DP、HDMI/SPDIF、USB、内置、虚拟并判可用性；链接 `ole32.lib`（GUID/属性键源码内手写，不依赖 uuid.lib/propsys.lib）。**macOS** CoreAudio `AudioObjectGetPropertyData` 读 `kAudioDevicePropertyTransportType` / `DeviceIsAlive` / `DeviceUID`，分类 Bluetooth/HDMI/DisplayPort/USB/BuiltIn/Virtual/Aggregate；CMake 链接 `CoreAudio`/`CoreFoundation`。
- `list_sinks` JSON 增 `description`、`flags`；`class` 改由 provider 给出（旧名称启发式迁入 `audio_output_platform.c` 作基线）；默认设备永不置 HIDDEN。Dart：`_SinkDevice` 解析 `description/flags`，增 `hidden/isVirtual/unavailable`；设置页默认只列可用设备（不可用/未插拔/虚拟/monitor 折叠），底部「显示全部设备（N）/只看可用设备」展开；默认/当前选中始终可见；l10n ×9 增 2 key。验证：CMake 构建通过、`ctest` 18/18、`list_sinks` 冒烟（WSLg pulse `flags=15`、default 不隐藏）、`dart analyze lib` 0 issue；`audio_output_macos.c` 经 clang + MacOSX14.0 SDK 交叉编译 arm64/x86_64 通过；Windows 端（WASAPI）交 CI Windows runner 真机验证。

## 10. FLAC 提速 + 流式起播 + 简约进度触摸

- **FLAC 慢根因**：`kernel/io.zig` `.file` 形态**逐字节 positional read**（每字节一次 syscall，200s 文件 ~2700 万次）。修复：`.file` 加 16KB 前瞻缓存（seek/peek 语义不变，不预读越界字节，其它格式通用受益）。收益：kernel 直解 46×→~345×（200s 16-bit 4.30s→0.58s；600s 32-bit 10.39→1.10s）；引擎整链 200s flac 5.34s→1.35s（≈148×）；bit-exact 逐位（校验和一致）。596/596、ctest 4/4。
- **流式起播**：不再「整段解码完才播」。raw `ma_device` + SPSC 无锁 ring（2.7s 容量，满则背压≈实时），`pcm_out`（EQ/响度/限幅/tempo 后）经 ring 喂设备；非 48k/2ch 目标（如 HFP 16k/1ch）用 swr 原生适配。CLI(`--player-file`) 与 mediaengine FFI 均接入：首块 PCM 出声 ≈ 会话 30ms（旧路径要等全解码完成）；内容仍同步写 `stream.wav/.pcm`（SHA 与旧路径逐字节一致，Stable/EraAudio 双路径 PARITY）；seek=重建+跳转、暂停冻结、EOF 排空自然结束；旧文件播放路径保留作回退 / `ARCHOERA_STREAM_DISABLE=1` 调试。（2026-09-08 起桌面默认改为**内存播放模式**，本句「同步写 stream.wav/.pcm」的 PARITY SHA 语义仅适用于**文件模式**：设置「内存播放」关闭或 env `ARCHOERA_ENGINE_FILE_MODE=1`，见 §13。）
- **简约进度触摸**：进度细条（hover 才显 Slider）对触摸无 hover → 完全不可 seek。修复：细条自身挂横向点按/拖动（触摸+鼠标），onChanged 跟随 / onChangeEnd seek；点击跳转；命中区高 22→44px；不与竖直手势冲突；悬停/Slider 路径不变。

## 11. 回退与修复（当轮）

- **菜单动效回退**：SMenu 桌面菜单族（`lib/widgets/common/s_menu.dart`，含 `SMenu.show`/`SMenuItem`/`SMenuTrigger`/`SDropdownButton`，开=淡入+锚向 6px 位移+scale0.96→1、140ms easeOutCubic，关=反向 100ms）因观感不如原版被用户否决 → 逆向迁移回 Material 原风格（PopupMenuButton/DropdownButton/原右键 SContextMenu overlay+InkWell/TweenAnimationBuilder），删除 `s_menu.dart` 与测试；引擎选择/输出设备等新功能保留；播放条播放列表/托盘不动。
- **「播放全部」卡加载修复**：根因 = `_startSession` 以 `await engine.done` 为启动门槛，而**流式起播后 done 只在曲尾到达** → load 整曲不返回、按钮 loading 不收敛、也无法切其它曲。改为新门槛 `engine.started`（ready 事件即完成；stop()/error 放行 pending），done 仅作 EOF 标记。新增会话启动门槛回归测试（`playback_engine_session_gate_test` 4 例）；引擎 destroy 中断 7ms，非引擎阻塞。
- **冷启动断点续播修复**：引擎侧 Stable/EraAudio 的 offset 续播本就正确（本地/HTTP、双引擎、流式下均验证，~0.03s 精度），无需改 C/zig。Dart 根因：`restore()` 先写「暂停展示态」落盘 → 磁盘 `playing=true@pos` 在引擎真正起播前被降级为 `playing=false@pos`；续播成功会自愈，但 `started`(ready) 门槛让失败在就绪前收敛，若续播失败则降级快照被永久保留 → 之后每次冷启动都不再自动续播。修复：`_autoResumeInFlight` + `_retryableSnapshot` 保护（自动续播期间 `_persistSession` 遇 paused 一律写回「可续播」原快照，直到 EnginePlaying/Error/stop 等终态才解除）+ 尾部边界（pos==duration→从头）+ dispose 期 `ref.read` 生命周期 bug。回归 `playback_session_restore_test` 4 例（`ARCHOERA_DATA_DIR` 隔离）。

## 12. 引擎事件改事件驱动（去 50ms 轮询）+ 其它轮询清理

- **引擎事件**：原 Dart 每 50ms `Timer.periodic` → `pollEvent` 轮询 FIFO。改为 C 导出 `archoera_mediaengine_wait_event(handle,buf,cap,timeout_ms)`（condvar 睡眠非忙轮询；destroy 唤醒等待者；destroyed/waiters/drain 保证安全），Dart 用独立接收 isolate 阻塞 `wait_event(-1)`、事件经 SendPort 回主 isolate 走原分发（串行不丢），50ms Timer 移除。保留 `poll_event` 与 `ARCHOERA_EVENT_POLL_FALLBACK=1` 回退；testHarness 不变。验证：ready ~6–18ms 即时；空闲 CPU 0（无周期唤醒）；ctest 5/5（新增 wait 测试：阻塞/超时/销毁唤醒）；60s 本地曲 done 在曲尾实时到达、1200+ 事件无丢失；3 轮 start/stop 稳定；dart analyze 0；gate/session 12/12。（原 `online_playback_test` 网络曲目用例已随真实网络用例移除（2026-11-18）。）
- **其它轮询清理**：`pcm_uds` 5ms accept 轮询 → `poll(listen_fd)` 事件驱动（含单调时钟超时）；scraper 120ms `Timer` poll → 原生 `archoera_scraper_wait_event`（condvar/destroy 唤醒，同引擎契约）+ Dart 接收 isolate 事件泵，终态后一次性 isDone 复查（非周期），失败回退开关 `ARCHOERA_SCRAPER_POLL_FALLBACK`。验证：scraper ctest（入队/超时/销毁唤醒/空闲 CPU≈0）全过、`scraper_pump_test` 双模式过、dart analyze 0。**定性保留（合理）**：引擎流式 20ms 解码节拍（背压 pacing）、audio 事件泵 50ms 轮询（仅 isolate 握手失败回退）、nav_header 天气业务周期刷新、NT/KG 登录 1–2s QR 状态查询（外部协议）、subsonic poll 为文档示例无周期调用者。

## 13. 2026-09-08 内存播放（不落盘）模式：基准与双模式 PARITY 定稿

> 规格：`docs/audio-memory-playback.md`（S1 引擎 C / S2 Dart 接线+设置已实现；S3 本文定稿）。用户开关「内存播放」（`audio.engineMemory`，默认**开**）；策略 `audio.pcmMemPolicy`（auto / limit / unlimited，无上限须显式警告）。PCM 驻留进程内块列表（auto 32 MiB 硬上限 / 用户上限优先 / 查询故障回落 / append 记账强制淘汰），频谱经引擎内部取窗（`era_mediaengine_read_window`），不再写 `stream.wav/.pcm`；无设备 + 内存模式 → error（不文件回退）。

| 模式 | 触发 | PCM 输出形态 | PARITY/验证基线 |
|---|---|---|---|
| **内存模式**（默认） | `engineMemoryPlay=true` | 内存块列表（与 stream.pcm 同构） | 以同源解码的**内存窗口比对**：`era_mediaengine_read_window(pos)` 与参考解码 ≤1e-4（`test_memory_mode`）；不产生会话文件 |
| **文件模式**（legacy） | 设置关 / `ARCHOERA_ENGINE_FILE_MODE=1` | `stream.wav` + `stream.pcm` 落盘 | 现状字节级行为不变：Stable/EraAudio 双路径 SHA PARITY、FFT 文件拉模式全部原样 |

- Stable/EraAudio 的解码后端差异只在 pipeline 内部（Zig vs FFmpeg），与「写文件 or 内存」正交；§10「同步写 stream.wav/.pcm（双路径 PARITY）」在**文件模式**下保持，内存模式下改按窗口比对执行（无文件可 SHA）。**窗口比对约定**：同一输入同一 cfg（skip_encoder、DSP 默认一致）下，A=文件模式会话的 `stream.pcm` 作真值（SHA 基线保留），B=内存模式 `era_mediaengine_read_window(end_pos_ms, fftSize, l, r)`，断言 `max|A_window − B_window| ≤ 1e-4`（float；窗口语义 = 引擎频谱取窗：块内取整 / 前缀补零 / 越出保留窗或未解码 → null/-1）。headless 驱动 `ARCHOERA_MEMORY_HEADLESS=1` 走「无设备解码到内存」分支供无声 CI 跑通（生产路径不设该 env，无设备即 error）。
- 基准口径：`tests/bench/run_bench.py`（CLI/pipeline 解码基准）不涉及 player 落盘/内存形态，无需改动；需回放路径内存形态的指标（会话 RSS / 长播内存有界性）见 `docs/audio-memory-playback.md` §8：auto 模式 RSS 增量 ≈ cap + 池（不整曲驻留、≤40 MiB），`cap=-1` 用户显式知悉（含警告）。回归：引擎 ctest 7/7（新增 `test_memory_mode`：不落盘 / 窗口一致 / cap=-1 全量可回访 / cap=1MiB 滚动淘汰 / -2 参数错误）；`dart analyze lib` 0 issues。

## 14. 2026-12-14 Linux 原生 PipeWire 输出（PulseAudio 兼容回退保留）

> 目标：Linux 优先走 PipeWire 原生流，PulseAudio/ALSA 保持完整回退；不新增硬链接依赖，不硬编码 `libpipewire-0.3.so.0`（发行版 soname/路径不一致会直接失效）。

- **接入形态**：miniaudio **custom backend**（`src/audio_output_pipewire.{h,c}`），枚举 / `ma_engine` / `ma_device` / 流式环形缓冲 / 文件播放全部复用既有路径；`audio_output_platform` 的后端顺序改为 `custom → pulseaudio → alsa`（`audio_output_pipewire_compiled()` 为 0 时保持 `pulse → alsa`）。
- **运行期发现客户端库（不链接、不进 `DT_NEEDED`）**：`ARCHOERA_PIPEWIRE_LIB`（显式路径/库名，`off` 关闭）→ pkg-config 构建期 libdir → `LD_LIBRARY_PATH` → 可执行文件同目录/`lib`/`native` → 标准库目录（含 multiarch）。候选按 `libpipewire-<abi>.so[.version]` 筛选并对每个候选 `dlsym` 校验必需符号（`pw_init`/thread-loop/context/core/registry/node/metadata/stream），首个通过者常驻句柄（不 dlclose）；全部失败 → 回退 PulseAudio → ALSA。
- **枚举富化**：registry 发现 `Audio/Sink` 后绑定 `pw_node` 读完整属性（`audio.channels`/`device.form-factor`/`device.bus`/`device.class`/`api.bluez5.codec`/`api.bluez5.profile`/`device.api`），绑定 default metadata 读默认 sink（`default.audio.sink`，回退 `default.configured.audio.sink`）；分类/flags/description 与 PulseAudio 路径对等。设备 id 用 sink `node.name`，与 Pulse sink 名同源，既有 `audio.sink` 偏好可跨后端沿用。
- **播放**：每设备一条 `pw_stream`（F32LE 交错、请求 rate/channels），`PW_STREAM_FLAG_AUTOCONNECT|INACTIVE|MAP_BUFFERS`；显式 sink 用 `target.object=<node.name>` 且 `node.dont-reconnect=true`（设备消失不偷偷改道），默认 stream 不设 target（跟随系统默认）。`onDeviceStart/Stop` 走 `pw_stream_set_active`；process 回调从环形缓冲经 `ma_device_handle_backend_data_callback` 取 PCM（无自建数据线程）。
- **构建与 CI**：CMake `pkg_check_modules(PIPEWIRE QUIET libpipewire-0.3)` 仅决定是否编译（`ERA_HAVE_PIPEWIRE`）；头文件缺失/非 Linux 编 stub、行为回退原路径。CI 依赖：Ubuntu `libpipewire-0.3-dev`、Fedora `pipewire-devel`、Arch `pipewire`；Deepin 可选安装（缺失也能构建、只回退 PulseAudio）。Nix 的 audio-engine 用 `pipewire` 头文件，桌面 app 的 `buildInputs` 含 `pipewire` 供 autoPatchelf 写 RUNPATH（dlopen 搜索）。Flatpak 仅授权 `--socket=pulseaudio`：原生 context 连接失败 → 自动回退 PulseAudio（经 pipewire-pulse 仍落到 PipeWire），不阻断启动。
- **验证**（本机 PipeWire 1.6.12 + wireplumber，蓝牙 AAC 耳机 + 内置模拟双 sink）：`list_sinks` 2 项、默认=耳机、codec 显示 `aac`；显式选内置 sink/`set_sink` 切换、暂停冻结、seek 重建、15 次开合、WAV 文件播放均正常；`ARCHOERA_AUDIO_BACKEND=pulse` 与 `ARCHOERA_PIPEWIRE_LIB=off` 均回退 PulseAudio 且播放/进度正常；`ctest` 49/49（含新增库名候选单测：`libpipewire-*.so` 跨版本通过，module/spa/非 .so 拒绝）；`readelf -d libarchoera_mediaengine.so` 无 PipeWire NEEDED。
