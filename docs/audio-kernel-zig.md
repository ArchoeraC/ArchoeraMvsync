# 独立音频内核设计（FFmpeg 默认主引擎 · C 壳保留 · Zig 渐进替换 · 跨平台优先）

> 状态：**设计稿 v3 · 2026-08-16（累积修订至决策 #22）**
>
> 定位：用 **Zig** 逐步重写 `app/core/audio-engine/` 的解码 / DSP 内核，得到跨平台、自研优先的独立音频引擎；**FFmpeg 保持默认主解码引擎**（`-Duse-ffmpeg` 默认开启，LGPL 动态链接 + 合规说明；Linux/macOS LGPL-3.0+、Windows LGPL-2.1+；用户/构建方始终可选），Zig 内核逐格式成熟后**按格式渐进接管**；只做音频，不做视频解码。
>
> 三条既定决策：**FFmpeg 默认主引擎**；**C 调用壳保留**（`mediaengine_lib.c` / `main.c` / `pipeline.c` / `player.c` 不重写，`archoera_mediaengine.h` 符号面与 JSON 协议不变，Dart FFI 零改动）；**Zig 渐进替换**（格式级开关如 `-Dzig-flac=true`，全部 T0/T1 后可选 `-Dzig-main=true` 升主，§8.3）。
>
> **进程内模块化（决策 #16，§8.4）**：主控 Registry 按格式分发，每格式**模块全局只读一份** + **任意多轻量实例**（实例 = `decoder.Decoder`），目标 128 路并发，规避「N 路 = N×(完整引擎上下文)」爆炸；只覆盖 Zig 接管格式，FFmpeg 兜底维持 per-context（§8.3）。A/Sync 执行与调度属二次增强、后置可选（§8.4.1 / 决策 #17）。
>
> **能力扩张（决策 #21）**：五方向子计划（① 可听频段 DSP · ② 在线流/非本地源 · ③ 更多格式接管 · ④ 性能/内存 · ⑤ A/Sync，限非 Subsonic 区域）见 [`audio-kernel-expansion-plan.md`](audio-kernel-expansion-plan.md)；内核为**解码侧**内核、不含编码（决策 #22）。本文为架构/依赖/不变量权威。
>
> 替代：`docs/archive/audio-kernel-no-ffmpeg.md`（C11 方案，已废弃；其 FFmpeg 依赖点审计、时长/seek、容错、测试护栏结论仍适用）。依据：AGPL-3.0 项目，第三方须 Permissive 且与 AGPL 兼容（[docs/licensing.md](licensing.md)）；FFmpeg（LGPL）以**动态链接 + RUNPATH=$ORIGIN 内嵌运行库**保留（替换/重链权利见 `app/core/audio-engine/THIRD-PARTY-LICENSES.md`）。

---

## 1. 设计原则

按优先级排序，后续所有技术选型均以此为准绳：

| # | 原则 | 含义 |
|---|---|---|
| **P1** | **跨平台优先** | 一套源码、三平台（Linux / Windows / macOS，含 x86_64 / aarch64）；单一构建系统（`build.zig`），尽量**从任一宿主交叉编译**；平台差异只出现在边界层（音频输出、系统 SDK） |
| **P2** | **自研优先（最小外部依赖）** | 内核核心（IO / 探测 / 解复用 / 采样转换 / DSP / 封装 / **播放输出层**）**全部自研 Zig**；只有"数学复杂度确实无法自研"的编解码器才引入外部实现，且必须是 **Permissive 单文件或可 vendored 源码**（源码入库、零二进制依赖、零构建期下载）。规则见 §3.3、裁决表见 §3.7 |
| **P3** | **FFmpeg 默认主引擎，Zig 渐进替换** | 默认构建启用 FFmpeg 解码（`-Duse-ffmpeg` 默认开）；Zig 内核逐格式验收后**按格式接管**（如 `-Dzig-flac=true`）；未接管格式始终由 FFmpeg 提供；全部 T0/T1 验收后可选 `-Dzig-main=true` 升主（§8.3） |
| **P4** | **纯音频、无视频** | 视频轨不处理、不支持、不探测；容器只解析音频轨 |
| **P5** | **行为兼容（迁移护栏）** | `archoera_mediaengine.h` FFI 导出符号、事件/命令 JSON 协议、`stream.wav` / `stream.pcm` 落盘格式**不变**；Dart 侧仅新增"在线源预下载"一步。本条为**文件模式基线**不变量；桌面播放默认已改「内存播放（不落盘）模式」，属新增输出形态（`docs/audio-memory-playback.md`）。**例外（2026-11-04）**：频谱 v2 为破坏性更新；v1 拉模式与 `libfft` 已于 2026-11-05 全部删除，事件与 App 接收端按 `docs/spectrum-analyzer.md` 直接替换，不保留旧兼容 |
| **P6** | **格式广度（本地播放器兼容面）** | 兼容尽可能多的音频类型（含 Hi-Res/无损：FLAC/APE/WavPack/DSD/ALAC/AIFF 等），通过**格式插件化**（comptime 特性开关）实现：默认构建只含核心格式，需要时逐格式开启；每格式独立实现/独立许可审查 |

> **P2 与 P6 的调和**：P2 约束"依赖形态"（Permissive 单文件 / vendored 源码、源码入库、零构建期下载），不约束"格式数量"；P6 决定覆盖哪些格式；冷门格式许可审查不通过只禁用该格式开关，不影响其余。

---

## 2. 为什么用 Zig（跨平台论证）

| 维度 | 说明 |
|---|---|
| **交叉编译开箱即用 + 单一构建系统** | Zig 自带完整工具链（zig cc / 链接器 / 各目标 libc + mingw 头），`zig build -Dtarget=...` 即产出三平台产物，**不需要** MSVC / vcpkg / MinGW / 系统 GCC / CMake；`build.zig` 声明式（target/optimize/CSource/install），`zig build test` 内置测试运行器 |
| **libc 可选（freestanding）+ std 自足** | 内核核心可**不链接 libc**，CLI / 输出层需要时再 `linkLibC()`；自带 allocator、fs、thread/mutex/cond、哈希（含 CRC）、ArrayList，基础设施零三方库 |
| **可直接编译 C 单文件 + 导出 C ABI** | vendored 单文件 C（如 stb_vorbis）零改造编译进内核；以 `export fn ... callconv(.C)` 导出 `zk_*` 供 C 壳调用，Dart FFI（`engine_bindings.dart`）零改动 |
| **安全默认 + 性能** | 处理不可信媒体输入时边界/溢出检查（Debug/Safe）+ ReleaseFast 高性能 |
| **一个语言贯穿内核** | 解码 / 采样 / DSP / 容器 / 测试全用 Zig；C 壳仅保留 FFI/CLI 边界，tempo-rs 仅作过渡兜底（§9） |

> **为什么不选纯 C 重写**：C 方案仍依赖 CMake + 三平台脚本 + FFmpeg/vcpkg 打包链，且"复用 miniaudio 内嵌 dr_*"意味着依赖 miniaudio 单头整体（含输出层），与 P2 冲突。**为什么保留 C 壳**：FFI/CLI 边界（`mediaengine_lib.c` / `main.c`）已稳定运行（含 Windows MSVC + `compat/pthread.h`），Zig 只替代**内核**。

### 2.1 FFmpeg 参考实现（已克隆）

> 位于 **`ArchoeraMvsync/reference/FFmpeg/`**（浅克隆 `n9.0.1` tag，与系统 FFmpeg 9 同源）。用途：**解码器参考**（`libavcodec/apedec.c` / `alac.c` / `wavpack.c` / `flacdec.c` / `mpegaudiodec*.c` 等）作 Zig 自研无损解码器的逐位对照基准（§9、§17.2）；MP3 另以 **minimp3**（CC0，`ArchoeraMvsync/reference/mp3refs/minimp3/`）作标量路径逐位参考（仅参考、非编译依赖）；**容器/帧格式**（`libavformat/*`：Ogg CRC、MP4 box、WavPack 块头）；**行为还原**（probe、时长、seek、错误处理与 FFmpeg 对齐，P5）。**许可**：仅作参考对照，不拷贝代码进本仓库（AGPL/LGPL 隔离）；`libavcodec/version_major.h` MAJOR 63 → FFmpeg 9。

---

## 3. 技术选型总览：依赖账本

### 3.1 一句话结论

> **解码 / DSP 内核以 Zig 自研为主**：IO / 探测 / 解复用 / 采样 / DSP / 封装 / 播放输出层自研 Zig；编解码器自研（FLAC / APE / ALAC / WavPack / **MP3** / **AAC-LC**，均可用参考实现 bit-exact 校验，§3.7）；仅 Opus 引入 Permissive 实现；**C 壳保留**为 FFI/CLI 边界；**FFmpeg 保持默认主解码引擎**（§8.3），Zig 逐格式验收后接管；全部 T0/T1 接管后可选 `-Dzig-main=true`。

### 3.2 依赖账本

| 组件 | 形态 | 许可证 | 说明 |
|---|---|---|---|
| Zig 内核（容器 / 解复用 / 解码 / DSP / 封装） | 自研 + 部分按上游许可移植 | 逐文件 SPDX | 见 §9 与 `THIRD-PARTY-LICENSES.md` |
| Opus 编码 | vendored `libopus` | BSD-3-Clause | 编码器封装（§11） |
| Vorbis 解码 | vendored `stb_vorbis` | Public Domain / MIT-0 | §9 |
| AMR-NB 解码 | vendored OpenCORE | Apache-2.0 | §9 |
| FFmpeg（默认主引擎） | 动态链接 | LGPL-3.0+ / LGPL-2.1+ | 未接管格式兜底；随包内嵌（§8.3） |
| 音频输出 / 变速变调 | `miniaudio` / `signalsmith-stretch`（tempo-rs） | MIT-0 / PD；MIT | 过渡实现（§15 / §9） |

> **许可证以文件头 `SPDX-License-Identifier` 为准**；完整来源、版权与许可正文见 `app/core/audio-engine/THIRD-PARTY-LICENSES.md`。

### 3.3 "自研 vs 引入"决策规则（P2 落地方案）

```
1. 数学/算法复杂度自研可行（容器解析、采样数学、DSP、设备输出）→ 一律自研 Zig
2. 编解码器：自研工作量可控且有可对照参考实现（无损可 bit-exact 校验）→ 自研
3. 其余编解码（Opus）→ 引入 Permissive 实现，且须满足：单文件 C 或可 vendored 源码；
   源码入库（git）、构建期零下载；许可证 ∈ { MIT / MIT-0 / PD / BSD / Apache-2.0 } 且与 AGPL 兼容
4. 每个 vendored 组件必须登记"是否可自研"的裁决结论（§3.7）；新格式先按自研评估
5. FFmpeg（LGPL）保持为默认主解码引擎（-Duse-ffmpeg 默认开启，动态链接 + 内嵌运行库）；
   明确不引入：faad2（GPL）、libfdk-aac（非自由）、任何 GPL/SSPL/商业源可用（docs/licensing.md §2.2）
```

### 3.4 与已归档 C 方案（`archive/audio-kernel-no-ffmpeg.md`）的差异

→ 本稿取代该 C11 方案：语言/构建由「C11 + CMake + 三平台脚本」收敛为「Zig + 单一 `build.zig` + 交叉编译」，内核 freestanding，平台差异收敛到 target 与自研输出层；P0 解码器由复用 miniaudio 内嵌 dr_mp3/dr_flac 改为 FLAC/MP3 自研（minimp3 参考、dr_mp3 移除、miniaudio 仅输出层过渡）；FFmpeg 保持**默认主引擎**（§8.3），仅不可自研编解码器引入（§3.7）。

### 3.5 格式覆盖总表

> 容器（解复用）与编解码分离：容器尽量自研，编解码按 §3.3 选择；逐文件许可与来源见 `app/core/audio-engine/THIRD-PARTY-LICENSES.md`。

| 级别 | 格式 | 状态 |
|---|---|---|
| T0 核心 | MP3 / FLAC / WAV·AIFF·W64·RF64 / OGG(Opus·Vorbis) / AAC·M4A·ADTS | 已接管 |
| T1 无损 | ALAC / WavPack / APE / DSD(DSF·DFF) | 已接管 |
| T1 常见 | AMR / AMR-WB / AC-3·E-AC-3 / MLP·TrueHD / DTS / TTA·TAK·Shorten / Musepack / Speex / WMA | 已接管或按格式回退 |
| T2 长尾 | AU / CAF 等 | 由 FFmpeg 兜底 |

> 接管与否由 `kernel/probe.zig` 的编译期开关与 `kernel/takeover.zig` 决定；未接管格式始终由 FFmpeg 主引擎兜底，行为与旧版一致。

### 3.6 格式插件化（comptime 特性开关，P6 的落地）

Zig 在**编译期**按 `build.zig` 选项裁剪模块，默认构建含全部已验收格式，可按需关闭：

```zig
const formats = .{
    .wav = true, .flac = true, .mp3 = true, .ogg = true, .opus = true,
    .m4a = true, .alac = true, .wv = true, .ape = true, .dsd = true,
    .vorbis = true, .amr = true, .ac3 = true, .mlp = true, .truehd = true,
};
pub fn open(path: []const u8, info: *Info) !Decoder {
    inline for (std.meta.fields(@TypeOf(formats))) |f| {
        if (@field(formats, f.name)) {
            const Mod = @import("fmt/" ++ f.name ++ ".zig");
            if (Mod.matches(probe_result)) return Mod.open(path, info);
        }
    }
    return error.UnsupportedFormat;
}
```

- **默认产物体积**：默认含 FFmpeg（现状体积）；每接管一个格式后，对应 FFmpeg 路径转为对照/兜底（可 `-Dzig-<fmt>=false` 关闭）；
- **开启成本**：一条 `build.zig` 选项 + 对应 vendored 源码入库（自研模块无需外部源码）；**单一许可证审查**：每格式模块独立审查，`THIRD-PARTY-LICENSES.md` 按开关登记；后端 UI 可暴露"已编译解码器清单"（`format_name` 随 `ready` 事件带出）；
- **与 FFmpeg 主引擎的衔接**：未开启 Zig 的格式由 FFmpeg 提供（§8.3）；已接管格式优先 Zig，Zig 解码失败回退 FFmpeg，**任何格式开关组合都不丢失播放能力**；`-Duse-ffmpeg=false` 时才明确报 unsupported。

### 3.7 "自研 vs vendored"最终裁决表（P2 落定）

> 裁决三态：**自研**（AGPL）/ **自研目标 + vendored 兜底** / **vendored**（不可自研）。新增格式一律先按自研评估（§3.3 规则 4）。

| 组件 | 裁决 | 可自研依据 | 兜底 / 参考 |
|---|---|---|---|
| WAV/AIFF/W64/RF64、OGG、MP4/M4A/ADTS 容器 ｜ PCM 转换 / 下混 / SRC | ✅ 自研 | 纯表解析（~250 行 / 页·CRC·granule / box 表）；数学 + 表驱动 | libsamplerate 兜底（若 SRC 不达标） |
| DSP（EQ/loudness/limiter/FFT）、DSD→PCM | ✅ 自研（移植） | 现有 C 实现；1-bit 抽取 + 低通 | — |
| **FLAC / ALAC / WavPack 解码** | 🟡 自研目标 | 无损 bit-exact 校验 + FFmpeg/native 参考 | dr_flac / alac.c / libwavpack 兜底 |
| **APE 解码** | ✅ 自研（已验收） | 无损 bit-exact + FFmpeg `apedec.c` 参考 | 不依赖官方 SDK |
| **变速变调（tempo）/ 播放输出层** | 🟡 自研目标 | WSOLA 可实现；平台设备 API 直调（§15） | tempo-rs / miniaudio 兜底 |
| **MP3 / Opus 解码** | ✅ 自研（已验收） | MP3 Layer I/II/III 全链逐位对照 minimp3（CC0）；Opus 确定性解码可 bit-exact 对照 libopus/FFmpeg，CELT/SILK 自研完成 | minimp3（CC0）对照；libopus / FFmpeg `opusdec.c` 参考 |
| **Opus 编码** | 🔴 vendored（不可自研） | 心理声学模型 + 编码器 ~5 万行 | libopus（BSD，源码入库） |
| **AAC 解码** | 🟡 自研目标（AAC-LC 已验收） | 无损 bit-exact + FFmpeg `aacdec.c` 参考 | HE-AAC（SBR/PS）回退 FFmpeg |
| **Vorbis 解码** | 🟢 vendored stb_vorbis | 有损、无 bit-exact 参考（±1 LSB） | stb_vorbis（PD 单文件） |
| **AMR / WMA / 长尾** | 🔴 vendored 或砍（按需评估） | 低频格式 | 按 §3.3 评估 |

> **裁决判据**：是否无损（有无 bit-exact 校验闭环）+ 是否有可逐位对照的参考实现 + 自研量是否可控。**决策变更**：**MP3 由 🔴 vendored 改为 ✅ 自研**——有损但有 minimp3（CC0）标量参考可提供逐位对照闭环（PCM 精确一致，§17.2），自研量 ~3500 行可控；dr_mp3 不再需要。剩余"🔴"（Opus 编码 / Vorbis）是数学复杂度或 ROI 边界，vendored 仍是唯一解。

---

## 4. 架构与模块

### 4.1 目录结构（C 壳保留 + Zig 内核）

```
app/core/audio-engine/                # C 壳保留 + Zig 内核（FFmpeg 依赖为可选后端，§18）
├── build.zig / build.zig.zon         # 单一构建脚本（Zig 0.17，§5.1）/ 依赖声明（零包依赖）
├── include/                          # archoera_mediaengine.h（FFI 契约）/ audio_engine.h（EngineConfig·
│                                     #   pipeline API）/ kernel_bridge.h（zk_* 桥接，§16）/
│                                     #   miniaudio.h（v0.11.25 vendored）/ compat/pthread.h（MSVC）
├── src/                              # C 壳（保留，改动最小化）
│   ├── mediaengine_lib.c / main.c    # FFI 库（archoera_mediaengine_*）/ CLI（UDS·参数语义不变）
│   ├── pipeline.c / player.c         # 管线编排（统一后端接口）/ miniaudio 自播（唯一 IMPL 点）
│   ├── decoder_ffmpeg.c / resampler_ffmpeg.c   # 默认主后端：FFmpeg 解码 + SRC（§8.3）
│   ├── encoder.c / pcm_uds.c / spectrum_service.c / spectrum_dsp.c / spectrum_fft.c
│   ├── parametric_eq.c / lowfreq.c / reverb.c  # D1/D2 与混响 C 薄封装
│   └── equalizer.c / loudness.c / limiter.c    # DSP 移植为 Zig 前的过渡（§14）
├── kernel/                           # Zig 内核（重写主体）
│   ├── kernel.zig                    # 桥接导出 export zk_*（§16）
│   ├── io.zig / net.zig / uri.zig    # Reader 抽象；原生 HTTP(S)；file: URI（§6.1）
│   ├── probe.zig / takeover.zig      # 格式探测（魔数嗅探）/ 接管位图
│   ├── decoder.zig / engine.zig / error.zig   # 解码接口+工厂+MetadataSession / 编排 / 错误表
│   ├── fmt/ pcm/ dsp/ encode/ device/         # 格式模块（清单见 §9）；convert·downmix·resampler；
│   │                                 #   equalizer·loudness·limiter·spectrum·parametric·lowfreq·
│   │                                 #   channel_merge·stage·fft·reverb；opus_encoder·ogg_muxer；设备输出（§15）
│   ├── tempo.zig / runtime.zig / task.zig / session.zig / khost.zig   # WSOLA 自研（tempo-rs 兜底，§9）/ EraSync 常驻池（§8.4.1）
├── c/ tempo-rs/                      # vendored 单文件 C（源码入库，经 Zig 编译）/ WSOLA 过渡兜底
└── tests/                            # Zig test 源（黄金文件 + 一致性对比）
```

> **miniaudio 实例化点**：`include/miniaudio.h` 已 vendored，**不新建 `c/miniaudio.c`**——`src/player.c:22-23` 是当前唯一 `#define MINIAUDIO_IMPLEMENTATION` + `#include "miniaudio.h"` 处；C 壳保留后实例化点维持不变，Zig `device.zig` 完成后再替换（§15.2）。

### 4.2 数据流（与现状一致，解码经 Zig 桥接）

```
source（本地文件 / Dart 预下载临时文件）
  → C 壳（mediaengine_lib.c 引擎线程）→ pipeline.c → kernel_bridge.h（zk_*）
  → kernel.io.Reader → kernel.probe → kernel.decoder.open（未接管/未支持 → FFmpeg 主后端，§8.3）
  → fmt/*.read() → 原生格式交错 PCM
  → pcm.convert → float32 交错 → pcm.downmix → 目标声道 → pcm.resampler（passthrough 直通）
  → dsp: EQ → loudness → limiter → tempo → FFT
  → 桌面：PCM 落盘 float32 WAV → player.c（miniaudio；过渡期）自播（skip_encoder）
  → Web/批量：encode.opus_encoder + encode.ogg_muxer → OGG/Opus
```

### 4.3 不变量（迁移护栏，对齐 P5）

1. `archoera_mediaengine.h` 导出符号与语义不变（`create/command/poll_event/session_dir/is_done/destroy`）；
2. `audio_engine.h` 的 `EngineConfig` 字段与 `pipeline_*` 公开 API 语义不变；
3. 桌面输出：float32 WAV + `stream.pcm`（`[pos_ms|samples|channels]+float`）不变（**文件模式**基线；内存模式输出形态见 §4.3.6）；
4. 采样率语义：player 模式 `output_sample_rate<=0` 跟随源（Hi-Res 直通）；
5. DSP 顺序不变；
6. **内存播放（不落盘）模式**：桌面播放默认开启，解码 PCM 驻留进程内「全量块列表」（达 cap 才滚动淘汰），频谱由引擎频谱线程直接读块列表并 50ms 事件推送（旧 `pcm_window` 公开 FFI 已随 v2 删除、改内部取窗），不写 `stream.wav`/`stream.pcm`；无设备 + 内存模式直接 error（不文件回退）。属**新增可选输出形态**，不破坏文件模式基线；规格见 `docs/audio-memory-playback.md` 与 `docs/spectrum-analyzer.md`。

---

## 5. 构建系统：build.zig 与跨平台矩阵

### 5.1 `build.zig` 骨架（Zig 0.17 API；C 壳 + Zig 内核混合产出）

> **0.17 迁移要点**：`a ** b` 重复语法 → `@splat`；`@cImport` 已移除 → C 头经 `b.addTranslateC(.{ .root_source_file, .target, .optimize })` 生成模块，源码侧 `@import("c_amr")` / `@import("c_vorbis")`；`std.builtin.OptimizeMode` → `std.builtin.Optimize`（`.debug/.safe/.fast/.small`）；`std.meta.fields` / `Allocator.dupeZ` → `@typeInfo(T).@"enum".field_names` / `allocator.dupeSentinel(u8, s, 0)`；`b.addSharedLibrary` / `Compile.root_source_file` → `b.addLibrary(.{ .name, .linkage, .root_module })` + `b.createModule(...)`。

```zig
const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});          // -Dtarget=...
    const optimize = b.standardOptimizeOption(.{});       // -Doptimize=...
    const kernel = b.createModule(.{
        .root_source_file = b.path("kernel/kernel.zig"), .target = target, .optimize = optimize,
    });
    kernel.link_libc = true;
    kernel.addIncludePath(b.path("include"));
    kernel.addIncludePath(b.path("c"));
    kernel.addCSourceFiles(.{ .files = &.{"c/dr_flac.c"}, .flags = &.{ "-std=c11", "-O3", "-fno-sanitize=all" } });
    const mediaengine = b.addLibrary(.{ .name = "archoera_mediaengine", .linkage = .dynamic, .root_module = kernel });
    mediaengine.root_module.addCSourceFiles(.{ .files = &.{
        "src/mediaengine_lib.c", "src/main.c", "src/pipeline.c", "src/player.c", "src/tempo.c",
        "src/encoder.c", "src/pcm_uds.c",
    }, .flags = &.{ "-std=c11", "-O3", "-fno-sanitize=all" } });
    // FFmpeg 默认主引擎（默认开，§8.3；-Duse-ffmpeg=false 得纯 Zig 构建）
    if (b.option(bool, "use-ffmpeg", "build FFmpeg backend as default engine") orelse true) {
        for ([_][]const u8{ "avformat", "avcodec", "avutil", "swresample" }) |lib|
            mediaengine.root_module.linkSystemLibrary(lib, .{});
        mediaengine.root_module.addCSourceFiles(.{
            .files = &.{ "src/decoder_ffmpeg.c", "src/resampler_ffmpeg.c" }, .flags = &.{ "-std=c11", "-O3" },
        });
    }
    b.installArtifact(mediaengine);
    // 逐格式开关如 -Dzig-flac=true，全部接管后 -Dzig-main=true
    const tests = b.addTest(.{ .root_module = kernel });
    b.step("test", "Run kernel tests").dependOn(&tests.step);
}
```

> C 壳的 `main.c` 若需独立 CLI 二进制（Web/CLI 路径复用），再加 `b.addExecutable`（复用同一根模块）；桌面 FFI 客户端只加载共享库。

### 5.2 三平台产物与交叉编译矩阵

| 宿主 | 目标 | 命令 | 产物 | 备注 |
|---|---|---|---|---|
| Linux | Linux x86_64 / aarch64 | `zig build -Dtarget=x86_64-linux-gnu` | `libarchoera_mediaengine.so` / CLI | ✅ 主力 |
| Linux | Windows x86_64 | `zig build -Dtarget=x86_64-windows-gnu` | `archoera_mediaengine.dll` / `archoera-audio-engine.exe` | ✅ 无需 MSVC/vcpkg |
| Linux/macOS | macOS x86_64 / aarch64 | `zig build -Dtarget=aarch64-macos` | `.dylib` | ⚠️ 见下"macOS SDK 约束" |
| 任一 | 全部 | `zig build -Dtarget=... -Dtarget=...` | 批量产物 | CI 单宿主出三平台 |

**macOS SDK 约束（跨平台边界）**：内核部分（解码/DSP/编码/FFI）纯 Zig + 无平台头 → 从任何宿主可直接交叉编译 macOS 产物（Zig 自带 libc 与 zld）；**输出层（miniaudio CoreAudio 后端）需要 macOS SDK 头**（`AudioToolbox/CoreAudio`）→ macOS 全量构建须在 macOS 上执行或显式提供 SDK；CI 的 macOS job 负责全量构建，Linux 宿主只做"内核验证性交叉编译"（如 `-Dplayer=false`），边界见 §15。**FFmpeg（默认主引擎）的宿主约束**：默认构建需 FFmpeg 开发包，**仅在本机构建**（Linux pkg-config / Windows vcpkg triplet / macOS brew），不参与交叉编译矩阵；产物仍是同一 `libarchoera_mediaengine.*`；`-Duse-ffmpeg=false` 从任一宿主可交叉编译三平台。

### 5.3 与既有构建链的关系

→ `CMakeLists.txt` / `rebuild-engine.sh` / 预置 FFmpeg 构建目录一并删除，改用 `build.zig`（`-Duse-ffmpeg` 分支承担 FFmpeg 探测与链接，默认开；内嵌运行库逻辑迁入 build.zig/打包脚本）；`src/decoder.c / resampler.c` 拆为 `decoder_ffmpeg.c / resampler_ffmpeg.c`（默认主，§8.3）+ Zig 桥接；`app/core/build-linux.sh` / `build-macos.sh` / `build_windows.bat` 收敛为 `zig build` 包装（纯 Zig 加 `-Duse-ffmpeg=false`）；`app/vcpkg.json` 的 `ffmpeg` 保留为**默认必需**、`opus` 改走 vendored，其余依赖不动；workflow 默认 job 统一 `zig build -Dtarget=...`，另加 `-Duse-ffmpeg=false` 纯 Zig 回归 job（详见 §18）。

---

## 6. 输入与 IO 层

### 6.1 `kernel/io.zig`（Reader 抽象）

```zig
pub const Kind = enum { file, memory, callback };
pub const Reader = struct {
    kind: Kind, path: ?[]const u8, data: ?[]const u8,
    pos: u64, size_hint: u64,
    on_read: ?*const fn (ctx: *anyopaque, buf: []u8) usize,     // callback 形态（HTTP 直连/Store）
    on_seek: ?*const fn (ctx: *anyopaque, off: i64, whence: i32) bool,
    ctx: ?*anyopaque, aborted: std.atomic.Value(bool),
    pub fn openPath(path: []const u8) !Reader { ... }           // std.fs.File
    pub fn openMem(data: []const u8) Reader { ... }
    pub fn openCallback(cb: *const Callbacks, ctx: *anyopaque) !Reader { ... }
    pub fn peek(self: *Reader, buf: []u8) usize { ... }        // 不消耗
    pub fn read(self: *Reader, buf: []u8) !usize { ... }       // 消耗
    pub fn seek(self: *Reader, off: i64, whence: std.fs.File.SeekOrigin) !void { ... }
    pub fn size(self: *Reader) !u64 { ... }
    pub fn abort(self: *Reader) void { self.aborted.store(true, .seq_cst); }
};
```

- 内部带缓冲（16~64KB），`peek` 供探测回溯魔数；**freestanding**：`std.fs` 基于 Zig 系统调用层，不依赖 libc，三平台一致；`aborted` 原子标志由所有 `read/seek/peek` 检查（§13），亦为断流/seek 中断机制；
- **网络输入双路径**：① **预下载本地**（P5 保留为回退，仍是默认路径）；② **HTTP 直连流式**——经 `Reader.callback` 接入，`on_read` 读 socket / 解 chunked，`on_seek` 发 Range 重定位，`ctx` 由宿主提供。每路一个 callback Reader = 一路轻量实例，128 路共享同一格式模块，开销仅每路私有缓冲 + 解码状态（几十 KiB 级）；
- **网络栈边界（P2）**：默认可由宿主注入传输（内核零 curl/openssl 依赖）；**内核自带 EraAudio 原生 HTTP(S)**（`kernel/net.zig`）：`HttpStream` 自持 `std.Io.Threaded` 与连接，自研 URL 解析、TCP（`std.Io.net`）/ TLS（`std.crypto.tls.Client`，系统 CA）握手、HTTP/1.1 GET + `Range` + `Connection: close`、响应头解析（`Content-Length` / `Content-Range` / `Transfer-Encoding: chunked` / `Location`）、重定向跟随（≤6 跳）、chunked 正文解码、以 `Range` 重发的随机 `seek`（服务端忽略 Range 时前向丢弃兜底）。原生路径优先，失败回退宿主 AVIO 与 FFmpeg 主后端（可用性不变）；`ARCHOERA_ERA_NATIVE_HTTP=0` 关闭原生路径。

**原生 HTTP(S) 现状补充**：

- **ABI（加法式）**：`zk_decoder_open_url` / `zk_decoder_open_url_headers` / `zk_decoder_abort`、`zk_engine_open_url` / `zk_engine_open_url_headers` / `zk_engine_abort`；`engine.zkOpenUrl` 经 `io.Reader.openCallback` 把 `HttpStream` 桥接为内核 Reader；旧符号保留（委托空头）。
- **断流重连 / 读超时**（对齐 AVIO `rw_timeout`/`reconnect*`）：瞬时读错误 / 长度内提前 EOF / 读超时 → 自 `net_pos` 以 `Range` 续传，重试上限 + 指数退避；读超时经独立 watchdog 线程（std 不暴露 socket 超时，故不用 `SO_RCVTIMEO`）：超时即 `shutdown(.both)` 解阻塞。env：`ARCHOERA_ERA_HTTP_TIMEOUT_MS`（默认 15000；0 关闭）、`..._RECONNECT`（默认开）、`..._RECONNECT_MAX`（默认 3）、`..._RECONNECT_DELAY_MS`（默认 500）。
- **C 壳**：`native_decoder_open_url` + `pipeline_era_url_open` **优先**原生 HTTP，失败回退 FFmpeg AVIO 宿主传输、再回退 FFmpeg 主后端；`pipeline_signal_shutdown`/`pipeline_destroy` 经 `native_decoder_abort` 置位并 shutdown 连接，保证 stop/SIGTERM 不被阻塞读拖住。日志口径 `[backend=zig|ffmpeg transport=native-http|ffmpeg-avio|direct|ffmpeg]`；同一会话"接管…"与"管线就绪"两行必须一致。
- **常驻池 seam**：`zk_engine_open_url` 复用 session 的 cb seam（ctx=HttpStream、`cb_owner` 关流）；`ARCHOERA_ERA_POOL` 启用时优先走池，否则回退直连 `zk_decoder_open_url`；池化 URL 中断经 `zk_engine_abort`（`HttpStream.abort` + `Session.cancel`）。
- **请求头透传**：`HttpStream` 支持 `Options.headers`，`writeRequest` 规范化追加、自带 `User-Agent` 时不追加默认 UA（避免双头）、重定向原样保留；C 壳 `native_decoder_open_url(url, headers, …)`、`pipeline_create_with_headers`、`archoera_mediaengine_create_with_headers` + 公共 `decoder_apply_http_headers`；Dart `EngineBindings.create(headers)` → `AudioEngineProcess.start(headers)` → `engineHeadersForTrack(track)`（版本自 `pubspec.yaml` 读取、不硬编码；旧库缺 `_with_headers` 符号时自动回退）。
- **在线 TLS（FFmpeg 路径）**：Linux/macOS 由 `build-ffmpeg-minimal.sh` 构建自包含 mbedTLS（`--enable-mbedtls`、`https,tls`，旧前缀经 `.mbedtls-system-ca` 标记重建）；Windows 经 vcpkg ffmpeg 端口的 **Schannel**（保持 LGPL-2.1+）。
- **重定向安全（SEC-12）**：`HttpStream.start` 跟随 `Location` 前调纯函数 `checkRedirectPolicy(origin_local, base_url, new_url)`——① `https→http` → `error.InsecureRedirect`；② **公网源**指向回环 / 私网 / 链路本地 / CGNAT（`isLocalHost`/`isLocalAddr`，含 IPv4-mapped IPv6）→ `error.PrivateRedirect`。原始 URL 本身即内网服务（`origin_local == true`）时允许同域重定向，不误伤自托管 Subsonic/Jellyfin。已知边界：仅按主机字面量判定，不覆盖 DNS rebinding；证书校验失败 fail-closed；两个 `NetError` 变体经 `statusOf` 归入 `io_error`。
- **CA 信任源可诊断化**：CA bundle 为进程级单例（首次 https 惰性加载，失败不缓存），逐层降级、每层单点失败只 `catch {}`：① env（`SSL_CERT_FILE` / `NIX_SSL_CERT_FILE` / `CURL_CA_BUNDLE`、`SSL_CERT_DIR`，`:` 分隔）② 平台原生库（Windows CryptoAPI / macOS Keychain）③ 发行版 bundle ④ 管理员锚点目录 ⑤ 逐证书目录 ⑥ std `rescan()` 兜底。全空才报 `TlsNoCa`；握手把 `TlsCertificateNotVerified` 映射为 `NetError.TlsCertRejected`。跨语言契约：`Status.tls_cert_rejected = 9` / `tls_no_ca = 10`（`ZK_TLS_CERT_REJECTED` / `ZK_TLS_NO_CA`）；`pipeline.c` 遇 9/10 **不再回落 FFmpeg**，error 事件带 `status`；Dart `EngineStartError` 携带该码，播放链路遇 9/10 绕过 `streamDirectOnly`（如 B 站），改走 Dart 整曲下载（内置 Mozilla 根证书）重试一次。
- **Io 生命周期与 callback 形态**：原生 HTTP 的 Io 为**全进程单一常驻 Io**（`net.zig :: globalIo`，从不 deinit）——每路独立 `std.Io.Threaded` 的 `deinit` 会恢复旧 SIGIO handler，仍活跃实例触发 SIGIO 即令进程被信号终止。`io.Reader.openCallback` + `decoder.openReader` + `zk_decoder_open_cb`；C 回调经 `engine.CbAdapter` 桥接，peek 缓冲由内核分配、close 释放，`ctx` 归宿主。EraSync 常驻池覆盖 path/mem/cb/url（`zk_engine_open_mem/_cb/_url`）；`mediaengine` 池门控放宽为 `engine_mode==1 && (source || store)`。
- **验收**：`kernel/net.zig` 单测覆盖 URL/重定向解析、本地并发 HTTP 端到端（seek(start/current/end) / 重定向 / chunked / 恒 200 前向 seek / 断流续传 / 读超时 watchdog 重连 / 低进展连击上限 / 多路并存）；`tests/test_native_http.c`（URL 解码 == 路径后端逐字节、seek、断流续传、池化 seam、stop/SIGTERM 中断停滞读 <3s、失败回退契约）；`tests/test_native_callback.c`（flac/wav/mp3/opus 回调流 == 路径后端，逐样本 PCM 一致）；`tests/test_engine_pool.c`（`open_mem`/`open_cb` == sync 对照）。
- **已修缺陷**（均有回归）：① callback 大请求（≥ peek 缓冲）丢预读字节致数据损坏；② `seek` 后游标 `pos` 不同步；③ `zk_engine_close` 对 `.failed`/`.fatal` 会话未就地释放解码器；④ opus 解码非确定性（局部暂存声明 `undefined` 且按已写长度部分读取 → 已零初始化并补齐 SILK/CELT 静态表与历史态，`lib.zig` 确定性回归、`MALLOC_PERTURB_` 不影响输出）。

---

## 7. 格式探测

`kernel/probe.zig`：读前 64 字节（并解析/跳过 ID3v2 头）做魔数嗅探，返回 `Format` 枚举：

| 魔数 / 特征 | Format | 解码模块 |
|---|---|---|
| `OggS` + `OpusHead` / `vorbis` ｜ `fLaC` | `.ogg_opus` / `.ogg_vorbis` / `.flac` | `fmt/ogg.zig` + `fmt/opus.zig` / `fmt/vorbis.zig`；`fmt/flac.zig` |
| `RIFF`+`WAVE` / `RIFX` / `RF64` / `w64` / `FORM`+`AIFF` | `.wav` | `fmt/wav.zig`（AIFF 是 RIFF 变体） |
| `ID3` 或 MPEG sync（`0xFF Ex/Fx`） ｜ ADTS sync（`0xFF F1/F9`） | `.mp3` / `.aac` | `fmt/mp3/lib.zig`；`fmt/adts.zig` |
| `ftyp`（box size + brand） | `.m4a` | `fmt/m4a.zig`（AAC / ALAC 由 `moov/atoms` 内 codec 判定） |
| `MAC ` / `wvpk` / `DSD `·`FRM8`+`DSD `·`ID3`+`DSD ` / `#!AMR` | `.ape` / `.wv` / `.dsd` / `.amr` | `fmt/ape/`、`fmt/wv.zig`、`fmt/dsd.zig`、`fmt/amr.zig`（T1；`#!AMR-WB` 不认领，交 FFmpeg） |
| 其余 | `.unknown` | 返回带原因错误 |

> **M4A 容器内多编解码**：解析 `moov` 后按音频轨 `stsd` 的 codec 四字符码分发（`mp4a.40.2` → AAC、`alac` → ALAC），同一容器模块承载两者（§3.5 容器/编解码分离）。

- `probe` 返回 `error.UnsupportedFormat` 时，`engine.zig` 经 FFI 事件上报 `{"type":"error",...}`；
- 冲突消解：ADTS vs MP3 sync 需二次判定（校验 `layer` 位 + 帧长合法性）；未开启的格式开关（§3.6）在 `probe` 中直接判 `unsupported`（不误报"已支持"）；
- **与 FFmpeg 主引擎的衔接（§8.3）**：`probe` 判 `unsupported` 的源交 FFmpeg 主后端重试；已接管格式优先 Zig，Zig 失败回退 FFmpeg；`ready`/`error` 事件带 `backend` 字段（`"zig"` / `"ffmpeg"`）。

---

## 8. 解码层设计

### 8.1 统一接口 `kernel/decoder.zig`

```zig
pub const Info = struct {
    sample_rate: u32, channels: u8,
    bits_per_sample: u8,   // 原生位深
    is_float: bool,
    duration_us: i64,      // 精确>0；-1=未知
    duration_known: enum { exact, estimate, unknown },
    codec_name: []const u8, format_name: []const u8,
};
pub const Decoder = struct {
    vtable: *const VTable,
    ctx: *anyopaque,
    pub const VTable = struct {
        read: *const fn (ctx: *anyopaque, out: []u8, max_samples: usize, out_channels: *u8) Error!usize,
        seek_ms: *const fn (ctx: *anyopaque, ms: i64) Error!void,
        position_ms: *const fn (ctx: *anyopaque) i64,
        deinit: *const fn (ctx: *anyopaque) void,
    };
};
```

- 每个 `fmt/*.zig` 实现一个 `open` 返回上述 `Decoder`（data 区分配器统一用内核分配的 allocator）；
- **输出为原生格式交错 PCM**（保留位深），采样转换由 `pcm/*` 统一做——与现状 `resampler_set_input_format` 的"延迟初始化"语义对齐；
- `position_ms` 由各模块累计 `read` 输出样本数提供（替代现状 `resampler_get_output_samples`）。

### 8.2 解码器工厂

```zig
fn open(path, info) !Decoder {
    const io = try kernel.io.Reader.openPath(path);
    const fmt = kernel.probe.probe(&io);
    return switch (fmt) {
        .wav => fmt.wav.open(&io, info), .flac => fmt.flac.open(&io, info),
        .mp3 => fmt.mp3.open(&io, info), .ogg_opus => fmt.ogg.open(&io, info),
        .m4a => fmt.m4a.open(&io, info), .aac => fmt.adts.open(&io, info),
        else => error.UnsupportedFormat,
    };
}
```

- allocator：`engine.zig` 传入（`std.heap.c_allocator` 或自建 GPA），模块不自分配全局状态；无全局变量/静态注册表，天然可多实例并发（转码线程模型与现状一致）；
- 高并发（128 路）下该硬编码 `switch` 演进为显式**模块注册表 + 实例簿记**（主控），见 §8.4。

### 8.3 FFmpeg 默认主引擎与 Zig 渐进替换（`-Duse-ffmpeg` 默认开启）

> 定位：**FFmpeg 保持为默认主解码引擎**（零回归），保证 Zig 内核覆盖不到的格式（长尾、未来平台新编码）始终可播；Zig 内核逐格式成熟后**按格式接管**，全程可回退、可对照。

- **实现形态**：随 C 壳保留 `src/decoder_ffmpeg.c`（`avformat_open_input` + `avcodec`）与 `src/resampler_ffmpeg.c`（`swr_convert`），封装为 `pipeline.c` 内部统一"解码后端"接口；Zig 内核（`zk_*`）与 FFmpeg 后端对 `pipeline.c` 完全透明；
- **主/接管判定**：格式级 Zig 开关（如 `-Dzig-flac=true`）开启的格式**优先走 Zig**，其余走 FFmpeg；已接管格式 Zig 解码失败时自动回退 FFmpeg；未接管格式始终 FFmpeg（与现状完全一致）；
- **编译期开关**：`-Duse-ffmpeg`（默认 **true**，Linux pkg-config / Windows vcpkg triplet / macOS brew，仅本机构建，§5.2）；产物仍是同一 `libarchoera_mediaengine.so/.dll/.dylib`，Dart 侧零感知；`-Duse-ffmpeg=false` 得纯 Zig 构建（仅接管格式可播）；
- **Zig 升为主**：全部 T0/T1 验收后 `-Dzig-main=true` 使 Zig 成为默认后端（FFmpeg 仍保留为可选主引擎），**默认构建仍为 FFmpeg 主**，由用户/构建方决定；`ready` / `error` 事件带 `backend` 字段，监控接管率与回退率；每格式 Zig 验收（§17.2 对照）后按格式接管，FFmpeg 主引擎作为稳定默认持续保留。

### 8.4 进程内模块化引擎：1 主控 → N 模块 → M 实例（高并发，决策 #16）

> 动机：真实场景要求**同时 128 路**解码/解析（HTTP 直连多路、批量 tag、扫描/响度分析、批量转码、多路音效叠播）。FFmpeg 模型下每路都需一套完整 `AVFormatContext + AVCodecContext`，128 路开销爆炸；自研内核以**全局只读模块 + 轻量实例**规避该模型。

| 层 | 职责 | 现状载体 | 数量 |
|---|---|---|---|
| **模块 Module** | 一种格式的*能力*：probe / open / close 函数指针 + 全局只读表 | `fmt/*.zig`（纯函数 + `comptime const` 查表） | 每格式**进程内 1 份** |
| **实例 Instance** | 一路源（文件 / 内存 / HTTP callback）的*私有状态*：Reader、demux 游标、解码上下文、pts、缓冲、元数据 | `decoder.Decoder`（decoder.zig:152，vtable + ctx） | 每模块 **0..M** 份 |
| **主控 Registry** | 探测 → 按格式分派 → 开出/回收实例 → 簿记（实例计数、资源上限） | `decoder.open()` 的硬编码 `switch`（decoder.zig:194，待收敛） | 全局 **1 份** |

```
宿主 / C 壳（FFI 调用面；内核已自持 Master + Pool 线程，§16.1，
见 docs/archive/engine-master-pool-design.md）
   │  open(src: path | memory | http://…)
   ▼
kernel.Registry（主控：簿记 + 限额 + 懒加载，全局一份）
   │  ① probe 嗅探  ② 按格式分派  ③ 簿记 ++/--
   ├─ 模块 FLAC（只读表）──── 实例 1 … 实例 n
   └─ 模块 OGG/OPUS …         （每实例 = Decoder：Reader + 私有解码状态）
```

> 计时修正与默认关闭的合并首读实验见 [EraAudio 首块 PCM 启动与线程调度优化](eraaudio-startup-and-scheduling.md)；Worker 自治、任务终态和超时隔离的实施与验收要求见 [第二代调度内核设计稿](eraaudio-runtime-v2.md)。

**不变量（多路隔离的生命线）**：

1. **模块全局只读、实例私有可变**：模块只含函数指针与 `comptime const` 查表，零可变成员；一切运行时状态（比特流游标、预测器、pts、Reader 位置）只存在于实例 ctx。实例绝不写模块共享区，否则 128 路互相污染 → 杂音/崩溃。现状 `fmt/*` 已是该形态。
2. **内核自持调度线程**（取代原不变量 2"内核不持线程"）：主控 = Master 事件线程 + Pool worker，**全归 Zig 内核持有**（`docs/archive/engine-master-pool-design.md` §2.1/§3.1/§5.4）；主控只做"簿记 + 分派 + §5.5 容量调节"，运行期零堆分配、无失败路径、不做解码；并发执行在池内 M 线程，簿记用原子量、无需锁。sync 直通保留为回归基线。
3. **零拷贝边界**：`Sync-Direct` 单线程路径才可能零拷贝；一旦跨线程入队（实例输出移交宿主线程池消费者），packet 必须拷贝。主控不承诺跨线程零拷贝。
4. **资源上限护栏**：主控簿记 `opened` 计数与 `cap`（文件句柄 / 内存双护栏），超限报 `error.InstanceLimit`；宿主侧另行并发限流。HTTP 直连实例极轻（每路几十 KiB 级），瓶颈在 fd 与网络吞吐而非内存。
5. **实例生命周期即收即放**：批量 tag 属"开→解析→关"短生命周期，主控只登记不缓存；长生命周期实例才进簿记/限额。

**与 FFmpeg 兜底的关系**：模块化**只覆盖 Zig 接管格式**（§8.3）；未接管格式仍走 FFmpeg per-context 兜底，每按格式接管一份，可模块化并发的覆盖面扩大一份。**演进路径（Phase G，§19）**：`decoder.open()` 的 `switch` → 显式 `Module` 描述符表（probe/open/close 指针）+ Registry 簿记；`io.Reader` 已预留 `callback` 形态（io.zig:23），HTTP 直连即以其为新实例的数据通路（§6.1）。

### 8.4.1 A/Sync 执行与调度模型：主控 Async × 模块线 Sync（内核二次增强，决策 #17）

> 术语澄清：本小节「主控 Async」**不是语言级 async/await/协程**；内核采用阻塞 OS 线程 + 事件/状态驱动（`std.Io` condvar/信号 + 原子读格），解码恒 Sync。落地形态以 `docs/archive/engine-master-pool-design.md` §3.1/§5.1 为准。
>
> **定位：属内核「二次增强」，后置可选。** Phase G 核心（Registry + §8.4.2 优先子项 #1–#4）**不依赖**本小节——可先以"主控簿记 + 宿主 worker 池 + 纯 Sync 解码线"的最小形态跑通。执行/调度形态见 `docs/archive/engine-master-worker-scheduling.md`。

| 术语 | 含义 | 适用场景 | 注意 |
|---|---|---|---|
| **Sync 直解（Sync-Direct）** | 单线程、无队列、零拷贝：demux→decode→PCM 一步同步返回 | seek / 校验 / 单路精测 | 跨线程即失去零拷贝（不变量 3） |
| **Async 主控** | 事件驱动、非阻塞，只做派发 + 簿记 + §5.5 容量调节 | 高并发任务派发 | 落地为内核自持 Master 事件线程 |
| **Sync 模块线** | 分到流的 OS 线程上同步逐帧解码（`Decoder.read()` 循环） | 一切解码执行 | 单流帧级串行；不做帧内并行 |
| **完成即领（pull / eager-next）** | 短任务 Sync 线"干完一件立即向主控领下一件" | 批量 tag / 批量转码 / 扫描 | 需一次最小握手 |
| **按流分配 + 帧级分时驱动** | 长生命周期流每线持 1..K 路做帧级轮转 | 128 路播放 / HTTP 常驻 | 无"完成"事件；主控只管分配与回收 |

1. **主控 = Async**：不在解码路径上忙等，职责只有三件——把任务/流分给空闲线、接收"某线完工 / 某流待调度"事件、簿记；空闲时**等待事件**，不占用解码线程。
2. **模块工作线 = Sync**：每条线在自身线程内**同步**驱动实例逐帧解码。单流帧间有状态依赖（MP3 Huffman 上下文 / FLAC 预测 / Opus 内部状态），必须串行——Sync 循环天然正确、零跨线同步；拒绝在**单流内部**引入帧级 async/多线程。

**调度规则（按任务形态二选一）**：

| 任务类型 | 代表 | 调度 | 主控职责 |
|---|---|---|---|
| **短任务（有终点）** | 批量 tag/元数据、扫描/响度、批量转码 | **完成即领**：M 条常驻 Sync 线，干完一件立即领下一件 | 只维护 next 游标 / 空闲线集合；完工事件唤醒派发 → 无线程空转、无中心队列积压（并发上限天然 = 线数） |
| **长生命周期流（无终点）** | 128 路同时播放 / HTTP 直连常驻解码 | **按流分配 + 帧级分时驱动**：每线持 1..K 路，K 由负载/码率调节 | 只做流的分配与回收簿记，避免 1 流 = 1 线的 128 线程重模型 |

> **爆炸源定位**：当前生产路径的解码主力仍是 FFmpeg 兜底面（§8.3 默认主）——128 并发下"每路完整上下文 + 重复初始化"才是爆炸源。Zig 接管格式的实例是自研极简状态机（同步逐帧），单路开销线性且可忽略——**消除爆炸的唯一路径仍是逐格式接管**。

### 8.4.2 Phase G 优先子项：不依赖 Async/Sync 的性价比动作（决策 #18）

> 定位：在调度模型（§8.4.1）之外、按"收益/成本"排序的落地清单，让 128 并发**批量 tag/扫描**先于解码接管完成即可摆脱 FFmpeg。

| # | 子项 | 收益 | 成本/备注 | 现状依托 |
|---|---|---|---|---|
| 1 | **元数据专用快路径 `metadata.open()`**：只 probe + 容器 tag 解析，**不构造解码器状态**。**A/B 形态**：新增轻量 `zk_metadata_*` 只读导出；per-file 结果走**结构化 extern struct**（`ZkMetaInfo`：采样/时长/codec/format + 标准字段 + tags 数组 + 封面/歌词），**规避 JSON** | 把"每文件一个 FFmpeg 实例"变"每文件一个几十 KiB 的 Zig Reader"，128 场景单点收益最大 | `decoder.open`（decoder.zig:190）仍整体构造解码器；需把 metadata 解析拆出复用 | 各 `fmt/*` 已解析 tag（decoder.Metadata/Pictures/ReplayGain，decoder.zig:50-149） |
| 2 | **接管门控**：进程内静态"接管位图"（comptime 可导出），未接管格式**直接进 FFmpeg**、接管格式**不建 FFmpeg 上下文** | 消除"先试 Zig probe 失败再回退 FFmpeg"的双倍 open 成本与回退日志噪音（pipeline.c:104-124） | 仅 engine_mode=EraAudio 分支 | 格式开关（§3.6）+ `kernel/takeover.zig` |
| 3 | **N 实例并发 + 千文件批量 tag 基准**：量化单实例 open 微秒与峰值内存、批量 tag 吞吐 | 用数据判断是否真需复杂化主控，避免过度工程 | 扩 `kernel/tests/bench`（§17.3） | tests/bench |
| 4 | **实例内存池 + Reader 缓冲复用**：批量"开→解析→关"抖动用 arena / 复用缓冲 | 128 并发下消除每文件 malloc/free 风暴 | 保持已落地的 pread、无预读优点 | io.zig Reader |
| 5 | **FFmpeg 依赖文件拆分延后到 Phase F**：`decoder.c`→`decoder_ffmpeg.c` 属文件组织而非运行时问题 | 避免为它专门停线 | 消掉 FFmpeg 靠运行时门控（#2）+ 逐格式接管 | src/decoder.c（未拆分） |

**落地顺序**：#1（元数据快路径）→ #2（接管门控）→ #3（基准量化）→ #4（按基准结果打磨）；#5 放入 Phase F 顺手完成。**async 提交面**：`zk_submit_decode / zk_task_wait / zk_task_free` 已落地（§16.1），当前仅 `kind=decode` 一种载体，`kind/source/format` 完整结构化语义仍属接线面。

**#1 现状（元数据快路径）**：

- **机制**：`decoder.MetadataSession` + `registry.Module.meta` / `dispatchMeta`——有 `meta` 工厂的格式走 **probe-only**（只解析容器头/标签、持有其分配，**不构造解码器状态**），无则回退完整 `open`。
- **ABI**：`zk_metadata_open/close`（结构化 `ZkMetaInfo`/`ZkTag`，**无 JSON**）+ `zk_metadata_set/get_concurrency`（scanner 按 `AdaptiveConcurrency` 的 CPU/内存指标协商并行度）；内核新增动态库 `libarchoera_kernel.so`。scanner 侧 `KernelMetadata.cs` 经 P/Invoke 直桥，`ScannerEngine.ParseFile` 内核优先、TagLib 兜底，封面统一写 `${id}.img`；C 回归 `tests/test_metadata_abi.c`（ctest 14/14）。
- **已走 probe-only 的格式**：flac（`flac.openMeta`：STREAMINFO + 元数据块）、mp3（`mp3.MetaCtx`：ID3v2/v1 + 首帧 + Xing 时长）、wav（open 主体抽为 `parseAlloc` 共用）、m4a（`MetaCtx`，不含 ~9MB AAC/ALAC 解码状态）、Ogg 全家（vorbis 用 `ogg.Demux` 自解析；opus `MetaCtx`；ogg-flac 经内存 reader 调 `flac.openMeta`；speex `spx.MetaCtx`）、ape（共享 `fmt/apev2.zig`）、wv（`readBlock`+`parseBlock`）、mpc（sv7/sv8 `parse`）、dsd（DSF 偏移 20 的 u64 指针 / DFF 扫 `ID3 ` chunk）、tta（`offsets[nframes]` 定位尾部 ID3v2 + 末 128B ID3v1）、wma（`asf.parseTags`，UTF-16LE→UTF-8）、mka（只扫 Segment 顶层 Info/Tracks/Tags）、tak（`parseMetadata`+`scanFrames` + 尾部 APEv2）。
- **仍回退完整 open**（内核 metadata 为空，保持 TagLib）：amr/awb/aac/ac3/dts/shn 等；`KernelExts` 已修正误含 `wma/asf/amr/awb/aac` 导致的标签丢失。
- **实测**（1000 文件语料，含进程启动）：首版 37ms vs TagLib 38ms → flac 167ms vs 201ms（−17%）→ flac+mp3 174ms vs 200ms（−13%）→ flac/mp3/wav/m4a 184ms vs 248ms（−26%）。

> 逐格式**解码效率**专项（非并发/生命周期侧）单列 `docs/archive/decode-optimization.md`——era vs FFmpeg 逐格式 ×RT 差距、公共 PCM/convert 地板、MDCT/Huffman 等候选与 `perf` 定位流程，与 #3「基准先行」衔接。

---

## 9. 各格式实现（索引）

> 算法、上游对照与验收细节不在本文展开；实现位于 `kernel/fmt/*`，逐文件来源与许可见 `app/core/audio-engine/THIRD-PARTY-LICENSES.md` 与文件头 SPDX。

| 格式 | 模块 | 说明 |
|---|---|---|
| WAV / AIFF / W64 / RF64 ｜ OGG / Opus / Vorbis | `fmt/wav/`；`fmt/ogg.zig`、`fmt/opus/`、`fmt/vorbis/` | PCM / float / G.711 / ADPCM / GSM / MACE；解复用 + 解码（Vorbis 为 vendored） |
| FLAC / Ogg-FLAC / MP3 | `fmt/flac/`、`fmt/oggflac.zig`、`fmt/mp3/` | 帧解码 + 标签 + seek；MP3 Layer I/II/III |
| AAC / M4A / ADTS / LATM | `fmt/aac/`、`fmt/m4a.zig`、`fmt/adts.zig`、`fmt/latm.zig` | LC / SBR / PS，容器含 ALAC |
| ALAC / WavPack / APE ｜ DSD / DST | `fmt/alac/`、`fmt/wv/`、`fmt/ape/`；`fmt/dsd.zig`、`fmt/dst/` | 无损；DSF/DFF → PCM |
| AMR / AMR-WB ｜ AC-3 / E-AC-3 / MLP / TrueHD | `fmt/amr.zig`、`fmt/amrwb/`；`fmt/ac3/`、`fmt/mlp/` | AMR-NB（vendored）/ WB；多声道 + 下混 |
| DTS / TTA / TAK / Shorten / Musepack / Speex ｜ WMA / DVD-Audio AOB | `fmt/dts/`、`fmt/tta/`、`fmt/tak/`、`fmt/shn/`、`fmt/mpc/`、`fmt/spx/`；`fmt/wma/`、`fmt/mpegps.zig` | 按格式接管；WMA v1/v2/Pro/Lossless/Voice；MPEG-PS 私有流 0xA0 → `pcm_dvda`（16/24-bit，其余 Stream 回退 FFmpeg） |

## 10. 采样转换：格式转换 / 下混 / 重采样

全部自研 Zig（`kernel/pcm/*`），拆三个原语，各自可旁路（passthrough 时开销≈0）：

### 10.1 `convert.zig`：采样格式转换

- 原生样本（s16/s24/s32/f32/f64，交错）→ float32 交错；位深提升 + 归一化（s16 → /32768，s24 → /8388608，s32 → /2³¹），逐样本，无滤波器；始终执行（解码器输出非 float），成本 memcpy 级。

### 10.2 `downmix.zig`：声道下混

- 输入声道 > 目标声道时执行，否则直通；ITU-R BS.775 系数（对齐现状 fft 的下混）：5.1 → `L=FL+0.707·C+0.707·BL`，`R=FR+0.707·C+0.707·BR`，LFE 不入下混；未知布局回退等权。

### 10.3 `resampler.zig`：采样率转换（SRC）

- 旁路：`passthrough`（桌面默认）且输出采样率 == 源采样率 → 零成本直通；仅强制 48k（Web 兼容）或 DSP 要求统一采样率时执行；
- 自研 windowed-sinc（Kaiser 窗）多相 FIR：`2^n` 相位 + 链式 2× 升采样；目标阻带 ~100dB / 通带波动 <0.01dB（对齐 swr 默认质量）；极大倍率退化线性插值兜底；
- **备选**：质量/性能不达标时 vendored `libsamplerate`（BSD，单库源码）；基准对齐 `swr_convert`（44.1k↔48k / 44.1k→96k），要求自研 ≤ 2× swr 时间。

---

## 11. 编码器与 OGG 封装（可选模块）

> 桌面播放路径 `skip_encoder=true`（不编码），本模块仅 Web 兼容 / CLI 批量。

### 11.1 `encode/opus_encoder.zig`

- vendored `libopus`：`opus_encoder_create` / `opus_encode_float` / `opus_encoder_destroy`；配置对齐现状：48kHz 固定、`application=audio`、bitrate 按 QualityLevel 映射、frame=20ms（960 @48k）。

### 11.2 `encode/ogg_muxer.zig`（自研）

- RFC 3533 + RFC 7845：OggS 页头 / lacing / 页 CRC（非反射 CRC-32，自写表）/ OpusHead 头页 / OpusTags 元数据页；granule = `3840·(n-1) + pre-skip` 语义；输出保持 `OutputCallback`（`audio_engine.h`）签名，UDS/stdout 路径不变。

---

## 12. 时长 / 定位 / Seek 语义

### 12.1 统一时长模型

```
Info.duration_us + Info.duration_known ∈ { exact, estimate, unknown }
```

| 格式 | 时长来源 | 精度 |
|---|---|---|
| FLAC / WavPack / APE ｜ WAV/AIFF | 头 `total_samples` / `total_frames`×帧长；data 字节数 / 字节率 | exact |
| OGG/Opus、OGG/Vorbis | 尾页 granule（首帧先 estimate，后台扫描回填） | exact（回填后） |
| M4A（AAC / ALAC） / DSD（DSF/DFF） | `mvhd` duration / 头 `sample_count`·`marker` 总数 | exact |
| MP3 CBR / VBR（有 XING/Info 头） | 文件大小 / 比特率；XING 头 | exact 或 estimate |
| MP3 VBR（无头） ｜ ADTS | 首遍全扫建索引 | 首遍后 exact |
| AC-3 / E-AC-3 / TrueHD / AMR | open 时未知（帧同步流，无容器索引） | unknown |

### 12.2 位置跟踪

- `Decoder.position_ms()`（累计 read 输出样本）替代现状 `resampler_get_output_samples`；`start_offset_ms`（CUE）：`seek_ms(offset)` 后计数，语义一致。

### 12.3 各格式 seek 实现（已实现）

- **MP3**：按总帧数（Xing 精确 / 首帧估算）比例估算字节偏移，再帧同步扫描定位最近帧边界；bit reservoir 依赖帧自动跳过到最近可独立解码帧（minimp3 同款语义）；批量模式（不 seek）无额外开销。
- **Opus**：`Demux.seekToGranule` 逐页扫 granule（含 pre-skip）→ 字节定位目标页 → 清重组状态 → 解码丢弃到目标样本；**pre-skip 只在从头解码时消耗**（seek 不重置）。验证 5 位置 corr 1.0。
- **AC-3 / E-AC-3**：目标帧 = ms×rate/1536 → 从头逐帧 `decodeFrame` 跳过（跳过帧 out 丢弃，off-by-one 已修）；内部一致性 100%。
- **AMR**：帧头顺序跳过（读 ftype → seek 载荷，不解码）+ OpenCORE 解码器 `exit/init` 重置。
- **TrueHD / MLP**：回开头重解跳过 + positionMs 校准 + seek 后清 out_len=0；内部一致性 100%。

### 12.4 seek 语义约束

- 允许"近似"（MP3 帧对齐 / Opus granule 对齐），仅需 ≥ 现状精度（`AVSEEK_FLAG_BACKWARD` 同为帧级）；桌面实时 seek 走 miniaudio（WAV 即时），解码器 seek 仅用于 CLI/Web 兼容/CUE 起始偏移。

---

## 13. 中断、错误与容错

### 13.1 中断（替代 AVIOInterruptCB）

- `Reader.abort()` 置原子标志 → 所有 `read/seek/peek` 返回 `error.Aborted`；本地文件读取不阻塞，中断响应为"下一帧边界"，延迟 < 一帧时长；
- 引擎 SIGTERM / stop 命令 → `engine.zig` 调 `abort()`（对齐 `decoder_interrupt` + `pipeline_signal_shutdown`）。

### 13.2 错误模型（Zig error set）

```zig
pub const Error = error{
    UnsupportedFormat, OpenFailed, Corrupt, DecodeFailed,
    Aborted, SeekFailed, OutOfMemory, IoError,
};
```

- 模块内坏帧/坏包**跳过并计数**（连续 ~256 次放弃，对齐现状容错），不中断整体；
- FFI 边界把 Zig error 映射为 `{"type":"error","message":"..."}` → Dart `EngineError`（协议不变）。

### 13.3 安全

- Debug/Safe 模式下数组越界/整数溢出由编译器检查（处理不可信媒体输入的核心收益）；
- 解析器所有长度字段校验 `<= 输入大小`，循环有界（页数/帧数上限），防 zip-bomb/畸形文件 DoS；
- 变长条目 clamp：`smpl`/`cue ` 的条目计数 clamp 到 chunk 实际承载（`min(count, size/24)`），文件截断时保留已解析条目、不越界读；RIFX 大端按容器字节序读取。
- FLAC：ID3v2 前置标签按 synchsafe 28 位计算 size 后**有界跳过**（超窗时 probe seek 判定后再跳，位置不消耗）；未知元数据块类型（7..126 保留 + 127 INVALID）一律跳过不拒播；坏帧触发**重同步**（跳过损坏帧、复用同步码扫描定位下一合法帧，连续放弃计数）；REPLAYGAIN 畸形值（非数值 / 越界）保持 null 不崩溃。

---

## 14. DSP 移植（频谱 v2 / FFmpeg 后端）

> **状态**：地基 + **D1/D2 已落**——`kernel/dsp/parametric.zig`（参数化 EQ）与 `kernel/dsp/lowfreq.zig`（次声 HPF + bass shelf）经 `zk_dsp_peq_*` / `zk_dsp_lowfreq_*` 被 C 壳调用，C 回退保留；频谱 v2 已落，`resampler/tempo` 仍为接口占位。可听频段功能扩张（DRC / crossfeed / 等响度…）见 [`audio-kernel-expansion-plan.md`](audio-kernel-expansion-plan.md) §2（方向①）。
>
> **频谱 v2**：把频谱分析整体下沉为内核能力：`kernel/dsp/spectrum.zig`（纯计算）+ `zk_dsp_spectrum_*`（C 壳/引擎事件推送）。频率扩到 40–16kHz、VQT 可变 Q、引擎侧 50ms 推送；详见 [`spectrum-analyzer.md`](spectrum-analyzer.md)。**硬约束**：懒初始化、会话内表复用、独立频谱线程、零每帧分配，不得拖慢冷/热启动与解码线程池。v1 的 `src/fft.c` / `libfft.so` / Dart 拉模式已全部删除；纯 FFmpeg 构建改由 `src/spectrum_fft.c`（libavutil/tx 多分辨率 FFT）提供同一事件契约（`ARCHOERA_SPECTRUM_ANALYZER=auto|zig|fft`）。

- `equalizer/loudness/limiter` 三个 DSP 模块把现状 C 实现**逐函数移植到 Zig**（语义对照移植，配套测试复用 `tests/test_equalizer.c` 等黄金断言）；`src/equalizer.c/loudness.c/limiter.c` 在移植完成前保留为过渡实现，完成后删除；
- 频谱不走「逐函数照搬」：`kernel/dsp/spectrum.zig` 是 v2 纯计算核心（VQT / 对数带 / AGC / γ / 倾斜 / dB / 峰值 / 频谱通量）；移植后经 `kernel_bridge.h`（`zk_dsp_*`）被 `pipeline.c` 调用。入口只有 `zk_dsp_spectrum_*`（40–16kHz、VQT、AGC/γ/倾斜/峰值、-60..0dB；含 `set_peak_hold/set_agc/set_gamma/set_tilt` 运行时开关）；无内核构建用 `era_fft_spectrum_*`（libavutil/tx）镜像同一契约。
- **统一 DSP Stage**：`kernel/dsp/spectrum.zig` 提供 `era_spectrum_stage` / `era_spectrum_process_interleaved` / `era_spectrum_stage_frame`，按 `dsp/stage.zig` 的 `Stage` vtable 接收**交错 float32**（只读不改），与 `eq / limiter / loudness / parametric / lowfreq / channel_merge` 同级可挂进内核主处理链；交错声道直接在 VQT 核上按步长取值，不拆平面、零每帧分配。Stage 无返回值，结果留在实例内由 `era_spectrum_stage_frame`（128 带 + 节拍）与 `era_spectrum_peaks`（峰值线）读取。C 壳仍走 `zk_dsp_spectrum_*`，ABI 不变。**启动/线程约束**：频谱表在首次 `set_fft` 时懒建（每会话一次，<1ms），`reset` 只清状态；分析在独立频谱线程，不提交解码 worker 任务、不在音频回调做 FFT、零每帧分配；频谱关闭时零额外工作（详见 `spectrum-analyzer.md` §5）。

---

## 15. 播放器输出层（跨平台难点）

现状 `player.c` 用 miniaudio 播放引擎落盘的 float32 WAV（全解码、即时 seek）。Zig 方案（**自研目标**）：

### 15.1 目标：`kernel/device.zig` 自研设备抽象

```
kernel/device.zig                    # 跨平台抽象 + 后端选择
├── backend.zig                      # 后端注册/探测（编译期 + 运行期能力协商）
├── backend_linux_alsa.zig           # ALSA（或经 dlopen 动态加载，零头依赖）
├── backend_linux_pulse.zig          # PulseAudio/PipeWire（经 dlopen，零头依赖）
├── backend_windows_wasapi.zig       # WASAPI（Zig 自带 mingw 头，交叉最顺）
└── backend_macos_coreaudio.zig      # CoreAudio（需 macOS SDK，macOS CI job 构建）
```

- 职责对齐 miniaudio 用法：打开默认设备 → 播放 float32 PCM（全解码缓冲，即时 seek）→ 位置按音频帧驱动（50ms 事件）→ 音量/暂停/停止；播放语义不变：**仍是播放引擎落盘的 float32 WAV**（`stream.wav`），device 层只做"读 PCM 出声"；
- 后端按 `build.zig` target 编译期选择，能力协商（设备枚举/采样率/声道）做运行期探测；
- **增量落地**：先 Linux（ALSA 或 Pulse 动态加载），再 Windows WASAPI，最后 macOS CoreAudio——每后端独立验收（真机出声 + 位置事件正确）。

### 15.2 过渡期兜底：miniaudio

- `include/miniaudio.h` 已 vendored（v0.11.25，MIT-0/PD），`src/player.c:22-23` 是**唯一** `MINIAUDIO_IMPLEMENTATION` 实例化点（**不新建 `c/miniaudio.c`**）；自研 device 未完成的后端/平台，player.c 继续使用 miniaudio；`device.zig` 完成后对应后端经 `kernel_bridge.h` 替换 player.c 内的 miniaudio 调用，对上层零感知；
- **移除路径**：三平台后端全部验收后，删除 `include/miniaudio.h` 与 player.c 内的 `MINIAUDIO_IMPLEMENTATION` 分支——输出层 100% Zig/自研（P2 完全达成）。

### 15.3 跨平台边界（P1 原则的落地）

| 平台 | 构建期头依赖 | 说明 |
|---|---|---|
| Linux | **无**（ALSA/Pulse/PipeWire 全经 dlopen） | 零头依赖，从任何宿主可交叉编译含输出层的全量产物 |
| Windows | **无**（Zig `x86_64-windows-gnu` 自带 mingw WASAPI/winmm 头） | 交叉编译最顺 |
| macOS | 需 macOS SDK（AudioToolbox/CoreAudio 头） | 全量构建须在 macOS 上执行；Linux 宿主只做内核交叉编译 |

> 结论：**内核（解码/DSP/编码/FFI）完全平台无关且可从任意宿主交叉编译**；输出层收敛为"每平台一个 `backend_*.zig`"，是唯一依赖系统 SDK 的边界，按上表分派 CI，符合 P1「平台差异收敛到边界层」。

### 15.4 验收标准（每后端）

1. 真机出声（float32 PCM 播放 + 音量 + 暂停/恢复 + 停止）；位置事件按音频帧推进（50ms 语义，对齐 §16.1 事件协议）；
2. seek 即时（WAV 全解码缓冲，游标直接跳帧）；3. 无声卡环境优雅降级（`error.NoDevice` → 引擎 `{"type":"error"}`，不崩溃）。

---

## 16. FFI 边界与 CLI（C 壳保留，Zig 经桥接接入）

> **调用部分保留在 C**。`mediaengine_lib.c` / `main.c` 不作重写，Zig 内核以静态形式经 `kernel_bridge.h`（`zk_*` C ABI）被 C 壳调用，Dart / Web 契约零改动。

### 16.1 桥接 API：`include/kernel_bridge.h` + `kernel/kernel.zig`（导出）

```c
/* include/kernel_bridge.h —— C 壳 → Zig 内核的唯一入口（解码 / DSP 服务） */
typedef struct ZkDecoder ZkDecoder;
typedef struct ZkInfo {
    int sample_rate, channels, bits_per_sample;
    long long duration_us; int duration_known;   /* exact/estimate/unknown */
    const char *codec_name, *format_name;
    /* 标签元数据（缺失为 NULL；生命周期与 ZkDecoder 一致，C 侧只读不释放） */
    const char *title, *artist, *album, *date, *genre, *comment;
} ZkInfo;
ZkDecoder *zk_decoder_open(const char *path, ZkInfo *info, char *errbuf, int errbuf_size);
size_t     zk_decoder_read(ZkDecoder *d, float *out, size_t max_frames, int *out_channels);
int        zk_decoder_seek_ms(ZkDecoder *d, long long ms);
long long  zk_decoder_position_ms(ZkDecoder *d);
void       zk_decoder_close(ZkDecoder *d);
/* DSP（Zig 移植；运行期可调 EQ / tempo 等） */
typedef struct ZkDspChain ZkDspChain;
ZkDspChain *zk_dsp_create(const ZkDspConfig *cfg);
void        zk_dsp_process(ZkDspChain *d, float *buf, size_t frames, int channels);
void        zk_dsp_set_eq(ZkDspChain *d, const float gains[10], float preamp_db);
void        zk_dsp_set_tempo(ZkDspChain *d, float speed, float pitch);
void        zk_dsp_destroy(ZkDspChain *d);
```

- `kernel/capi/*.zig` 以 `export fn zk_* ... callconv(.C)` 实现上表符号（`kernel/kernel.zig` 负责聚合与测试），内部走 `engine.zig` → `decoder.zig` 工厂 → `pcm/*` → `dsp/*`；错误经 errbuf / 返回值区分。
- `ZkInfo.codec_name` 透传各格式实际编码器名（WAV 侧含 `gsm_ms`/`gsm`、`mace3`/`mace6`、`adpcm_ima_dk4`/`dk3`/`xbox`、`adpcm_sanyo`、`xan_dpcm`、`adpcm_zork`、`adpcm_swf`、`adpcm_g722`、`adpcm_g726`、`pcm_f16le`/`pcm_f16be` 等）；`decoder.Info` 另含 WAV `smpl`/`cue ` 循环点 `loops` / `cue_points` 与 FLAC `metadata` / `metadata.tags` / `replay_gain` / `cue_points` / `pictures`，当前为内核侧只读，需要时再扩展 `ZkInfo`（不破坏既有字段布局）。
- 线程模型（取代"内核本身不持线程"）：**Zig 内核自持调度线程**——Master 事件线程 + Pool worker 由 `kernel_init` 创建、`kernel_shutdown` join（`docs/archive/engine-master-pool-design.md` §2.1/§3.1/§6）。`mediaengine_lib.c` 引擎线程与事件/命令 FIFO 原样保留——它驱动的 `zk_*` **sync 直通**退为回归/调试基线（该文档 §7），生产播放迁池内流式会话（该文档 §6.3）；`fmt/*` 与 `Decoder` 仍保持纯 Sync 语义。
- `EngineConfig` 由 C 壳解析（`audio_engine.h`），桥接层只接收已映射的标量/结构参数，无需跨语言传 JSON 结构体。
- **结构化任务提交面**：`zk_submit_decode / zk_task_wait / zk_task_free`（`ZkTask` 不透明句柄；加法式）——非阻塞提交一次「open path → 解码至多 `max_frames` 帧 float32 交错到 `out` → 填 `info`」的池内任务，完工事件等待取结果（`task.Task`，无轮询）；返回语义与 `zk_engine_decode_once` 对齐（>=0 帧数（0=EOF）/ <0 = -ZkStatus），解码体共用 `decodeInto`。任务槽满 / 停机 / 参数非法 → NULL（`Host.submit` 满即拒 = `InstanceLimit`）；句柄用 `std.heap.c_allocator`，`zk_task_free` 释放（内部先 wait 收尾；同一句柄只可 free 一次）。
- **调度热点（默认配置）**：`Host` 任务槽改为定容 `free_slots` 空闲栈 O(1) 分配/回收（单临界区写 `TaskKey`，`active_count` O(1)）；`NodeCtx`/槽位定容预分配、`Runtime` 节点改用 `free_nodes` 池、`Session.StepJob` 复用；默认关闭期限监管时不取时钟、worker 完工不逐任务唤醒 Master；`Session.consumePrime` 去除每块整块清零（仅尾部补齐）；resampler 增加直通路径、`native_process_chunk` 稳态省去整块复制、DSP 默认旁路 C 侧早退、格式查询缓存。验收见 `docs/eraaudio-runtime-v2.md` §11.2。
- **温存导出（默认关闭）**：`zk_engine_idle_retainable` / `zk_engine_wait_idle_retainable`（池无流、无在途/隔离/创建中且无延迟销毁时可温存；后者在既有 `idle_cv` 上等待 `inflight/delivering` 尾部收敛，不 sleep 轮询），供 C 壳 `native_decoder_pool_end_ex(1)` 决策是否保留空闲池；语义见 `docs/eraaudio-elastic-warm-runtime.md`。

### 16.2 FFI 库：`mediaengine_lib.c`（保留，改动最小）

- `archoera_mediaengine_*` 6 个导出符号（`create/command/poll_event/session_dir/is_done/destroy`）**原样保留**，Dart `engine_bindings.dart` / `audio_engine_process.dart` **零改动**；
- `create` 内部：解析 `EngineConfig` → 构造 `ZkDspChain`（如启用）→ 引擎线程内 `zk_decoder_open` + `zk_decoder_read` 循环 → DSP → 落盘 `stream.wav`（player 模式）/ `stream.pcm`（文件模式）（**文件模式**基线；内存播放模式下产物驻留进程内内存块列表，频谱由引擎频谱线程直接读块列表并 50ms 事件推送，旧 `pcm_window` 公开 FFI 拉取随 v2 移除，见 `docs/audio-memory-playback.md` / `docs/spectrum-analyzer.md`）；
- 默认构建（`-Duse-ffmpeg` 默认开）时：`zk_decoder_open` 返回不可恢复错误（`UnsupportedFormat` / 持续失败）→ C 壳切 `decoder_ffmpeg.c` 后端（默认主，§8.3），事件带 `backend` 字段；Web/CLI 路径（`main.c` + UDS/stdout）保持现状，仅解码来源切换为桥接。

### 16.3 CLI：`main.c`（保留）

- 保留全部现状 CLI 参数与 UDS 语义（`--interactive/--control-uds/--pcm-uds/--stream-uds/--player-file/--eq/--tempo...`）；解码来源切到 `zk_*` 桥接；SIGTERM → 桥接 `abort` + 优雅退出，UDS 生命周期与现状一致；
- 不再需要 `cli.zig` / `std.getopts`（原设计作为 `main.c` 替代品，已取消）。

### 16.4 与 `archive/engine-event-push-plan.md` 的衔接

> 第一步「源头降频」（`set_event_interval` + position 合并）已落地；第二步「去轮询推送」（native port 唤醒替代 Dart 50ms 轮询）**尚未实施**。本次重构不改动事件 FIFO 与轮询契约（P5 不变量），第二步可在输出层自研（§15 `device.zig`）期间一并评估。

---

## 17. 测试与验证

### 17.1 单元测试（`zig build test`）

- `tests/` 每格式黄金文件（MP3/FLAC/OGG-OPUS/WAV/M4A **+ T1：ALAC/WavPack/DSD/AIFF/Vorbis** 小样本）+ 输出 PCM **MD5/SHA256 校验**；
- `probe.zig` 全表 + 混淆用例（ADTS vs MP3）；每个格式开关各编译一遍确认裁剪正确（`-Dape=false` 时 probe 判 unsupported）；
- `pcm/*` 逐样本校验 + 误差界；`ogg_muxer.zig` 输出可被 `opusinfo` / 系统播放器打开；DSP 移植复用现状 `tests/test_equalizer.c` 等的黄金断言。

### 17.2 一致性对比（迁移护栏，对齐旧方案 `archive/audio-kernel-no-ffmpeg.md` 的护栏结论）

- 默认构建即含 FFmpeg 主后端——**FFmpeg 输出是天然基准**；同一输入分别经 Zig 内核与 FFmpeg 后端转码 float32 WAV：无 DSP 路径 `MAX_DIFF < 1e-4`（float）或逐样本 bit-exact（int，无损格式），有 DSP 路径用响度/频谱统计断言；
- 参考实现：`reference/FFmpeg`（n9.0.1，§2.1）；接管判定：某格式 Zig 实现对照全绿（bit-exact/误差界）即开启 `-Dzig-<fmt>=true` 正式接管，全部 T0/T1 接管后可 `-Dzig-main=true` 升主（默认仍 FFmpeg，§8.3）。

**各格式对照结论**（均与 `ffmpeg -f s16le/s32le/f32le` 参考逐字节比对通过）：

| 格式 | 覆盖与结论 |
|---|---|
| FLAC | 16/24/32bit 正弦与白/粉/棕噪声、`flac -8`（LPC/fixed）、ffmpeg 编码器直出全 bit-exact；VORBIS_COMMENT（单字段限长 4KB）、CUESHEET（条目 clamp）、PICTURE（data 限长 64MiB）、全量标签、REPLAYGAIN（0.001dB / peak 0.00001，畸形值 null）、ID3v2 前置跳过、未知块跳过、坏帧重同步；与 `metaflac --list` 逐项一致；纯自研（dr_flac 仅兜底） |
| WAV / AIFF / W64 | PCM s16/s24/s32/u8、float f32/f64/f16（float24 拒绝 → FFmpeg 兜底）、G.711、MS ADPCM(tag 2)、IMA WAV(0x11)/IMA QT/`ima4`、DK3(0x62)/DK4(0x61)、OKI(0x10)、Yamaha(0x20)、Creative CT(0x200，step=511)、XBOX(0x69)、SANYO(0x125，3/5-bit)、XAN(0x594A)、ZORK、SWF(0x5346)、G.722(0x028F)、G.726(0x0045，code_size 2/3/4/5)、GSM 06.10(0x31)、AIFF-C GSM/MAC3/MAC6、WAVEFORMATEXTENSIBLE 多声道（MS ≤6ch 对照 ffmpeg）、`smpl`/`cue ` 循环点、LIST-INFO + AIFF NAME/AUTH/ANNO、采样率上限放宽至 4 MHz（DXD 768k 通过 / 超限拒绝）全 bit-exact；MACE 无官方 encoder，黄金数据由零依赖 Python 参考实现生成并经系统 FFmpeg 交叉验证（4 用例 0 mismatch）；G.722/G.726 全 Zig 自研 |
| ALAC / M4A / WavPack / APE | ALAC：16bit 单/立体声、16bit 6 声道 5.1（CPE/LFE element）、24bit 96k（32bit 输出左移 8 对齐 FFmpeg）全样本 bit-exact，上线 `probe.formats.m4a = true`，ADTS 裸流独立开关 `.aac` 不随 m4a 误启；WavPack：16bit 单/立体声（joint stereo + 负向/交叉 decorr）、32bit、32bit float（EXTRABITS 尾数补全）全 bit-exact，DSD 调制在 `fmt/wv` open 判 `error.UnsupportedFormat` 回退 FFmpeg；APE：FATE 样本（`samples.ffmpeg.org/fate-suite/lossless-audio/`，已入库 `app/core/audio-engine/samples/ape/`）v3.80–v3.99 共 9 例全 bit-exact，截断样本（luckynight）对照限定前 73728 样本（`-af atrim=end_sample=73728`），`luckynight_cover.ape` 音频轨损坏不纳入，版本 <3.80 / FAST(1000) / INSANE(5000) 样本缺失 → 后补验收（§20） |
| MP3 | 解码 PCM（float 中间态 → int16）与 minimp3（CC0，`MINIMP3_FLOAT_OUTPUT` + `MINIMP3_NO_SIMD`）逐位比对 worst = 0：官方向量 37/37 + 真实样本 18/18（mono/stereo、MPEG1/2/2.5、8k–320kbps、CBR/VBR）；标签 ID3v2（v2.2/2.3/2.4 + TXXX + APIC + UTF-8/16/Latin-1）、ID3v1、ReplayGain、Xing/Info 与 ffmpeg 写入逐项一致 |
| AAC-LC | mono/stereo × 正弦/粉噪、44.1k/48k 与**本地无优化参考构建**（`reference/FFmpeg` n9.0.1，`--disable-x86asm --disable-optimizations`）逐位一致（worst = 0）；系统 ffmpeg（LTO+AVX2）99.99%+（残留 ±1 LSB）；s16 转换对齐 swresample `av_clip_int16(lrintf(x*32768))`；覆盖 EIGHT_SHORT 短窗（群分组 `[1,3,3,1]`）、LONG_START/STOP、ONLY_LONG、TNS、PNS、MS/intensity、ESC 码本转义、VMUL4S 左对齐；上线 `probe.formats.aac = true`，**M4A 内 AAC 轨**已接线；HE-AAC/SBR、chan_config>2 回退 FFmpeg |
| Dolby / DSD / AMR | E-AC-3 参考为 float 解码器（s16 = round(f32×32768)）：`test.eac3`(44100) corr **1.0**、`eac3_48k` corr **1.0**、`csi_miami_stereo_128_spx_small` corr 0.9998；TrueHD `atmos.thd` **bit-exact 40960/40960**；Seek：Opus 5 位置 corr 1.0、AC-3 内部一致性 100%、E-AC-3 3 位置 corr 1.0、TrueHD seek50ms == 从头到 50ms（5120/5120）、AMR 51.5s 5 位置 position 精确 + corr 0.9991；标签 M4A ilst / Vorbis comment 正确提取；`#!AMR-WB\n` probe 不再认领 → UnsupportedFormat 交 FFmpeg |

- 本地 `*_dump` 工具（`kernel/flac_dump.zig` / `alac_dump.zig` / `wv_dump.zig` / `ape_dump.zig` / `wav_dump`）已按约定从仓库移除；各阶段 `zig build test --summary all` 全绿。

### 17.3 性能基线

- SRC：自研 FIR vs `swr_convert`，要求 ≤ 2× 时间且质量达标；解码吞吐：每格式单核实时因子 ≥ 5×；首帧耗时：探测 + open 对标现状 `probesize=1MB / analyzeduration=0.5s` 的启动体验。

### 17.4 集成冒烟与安全

- 桌面：本地 flac/mp3/wav/ogg + **T1 全格式（alac/wv/ape/dsd/aiff/vorbis）**播放 + seek + VQT 频谱事件 + EQ/tempo 实时调整（AUTOPLAY 回归）；在线：NT（mp3/flac）、KG（mp3/flac）、QM（P1：mp3 或 m4a）；中断：SIGTERM / stop 正确退出，ASan/LeakSanitizer（`-fsanitize` 或 Zig Debug 模式）回归；
- 畸形输入：截断文件 / 随机字节 / 超大长度字段 → 无崩溃（fuzz 用 `std.testing` 随机种子）。

---

## 18. 构建与打包变更

| 项 | 变更 |
|---|---|
| `app/core/audio-engine/` | **C 壳保留**；新增 `kernel/`（Zig 内核）与 `include/kernel_bridge.h`；FFmpeg 依赖代码拆至 `src/decoder_ffmpeg.c`/`resampler_ffmpeg.c`（默认编译，§8.3） |
| `CMakeLists.txt` / `rebuild-engine.sh` / 预置 FFmpeg 构建目录 | 删除（FFmpeg 探测与运行库内嵌迁入 build.zig 的 `-Duse-ffmpeg` 分支 + 打包脚本）；`app/core/build-linux.sh` / `build-macos.sh` / `build_windows.bat` 收敛为 `zig build -Dtarget=<三平台>` 包装（默认含 FFmpeg，纯 Zig 加 `-Duse-ffmpeg=false`） |
| `app/vcpkg.json` | `ffmpeg` 保留为**默认必需**；`opus` 走 vendored；`nlohmann-json`（scraper）、`taglib/curl/openssl/sqlite3`、`pkgconf`(host) 不动 |
| `.github/workflows/build-*.yml` | 默认 job 统一 `zig build -Dtarget=...`（含 FFmpeg）；新增 job 覆盖 `-Duse-ffmpeg=false` 纯 Zig 回归 |
| `app/linux\|windows\|macos/CMakeLists.txt` | 产物改名保持（`libarchoera_mediaengine.so/.dll/.dylib`、`archoera-audio-engine`），`native/` 平铺布局不变 |
| bundle 体积 / 打包（`packaging/linux/` 等） | **默认构建保留 FFmpeg 运行库**（Linux 内嵌，体积同现状），`-Duse-ffmpeg=false` 才显著下降（新增 vendored libopus ~1MB）；`native/` 布局与文件名不变、逻辑零改动，LGPL 合规说明（替换/重链权利）随发布版附带 |

---

## 19. 分阶段实施路线

| 阶段 | 内容 | 出口标准 |
|---|---|---|
| **Phase A** Zig 工程骨架 + 内核核心 + C 壳桥接 | `build.zig` 落地；`kernel/io.zig` `probe.zig` `decoder.zig` `pcm/*`；`fmt/wav.zig`（自研）；DSP 移植为 Zig（`zk_dsp_*`）；`kernel_bridge.h` + `kernel/kernel.zig` 桥接，`pipeline.c` 解码经统一后端接口 | 本地 wav 播放 + FFT + DSP 回归；`engine_bindings.dart` 零改动跑通；三平台 target 构建通过 |
| **Phase B** FLAC / MP3 / OGG-Opus | `fmt/flac.zig`（自研，dr_flac 兜底）、`fmt/mp3/`（自研完成）、`fmt/ogg.zig` + `fmt/opus.zig`；`encode/*`（libopus + 自研 OGG mux）；逐格式对照验收后开 `-Dzig-<fmt>=true` | 本地 flac/mp3/ogg/wav 播放 + seek + FFT；在线 mp3/flac 播放；CLI 批量 OGG/Opus 输出；对照全绿（§17.2） |
| **Phase C** AAC / M4A | `fmt/m4a.zig` `fmt/adts.zig`（自研容器）+ **`fmt/aac/` 自研 AAC-LC**；HE-AAC 回退 FFmpeg | 本地/在线 m4a/aac（LC）播放；未接管源由 FFmpeg 提供或明确错误 |
| **Phase D** T1 无损收藏 | **WavPack**、**ALAC**、**APE**、**DSD**、**AIFF**（并入 wav.zig）、**Vorbis**（vendored stb_vorbis） | 本地 wv/alac/dsd/ape/aiff/vorbis 播放 + seek + FFT；与 FFmpeg bit-exact 校验全绿后接管 |
| **Phase E** 输出层 + 变速自研 | **`kernel/device.zig`**：Linux（ALSA/Pulse 动态加载）→ Windows WASAPI → macOS CoreAudio（§15）；经桥接替换 `src/player.c` 内 miniaudio 调用；**WSOLA 变速**（`kernel/tempo.zig` 自研，tempo-rs 对照） | 三平台真机出声 + 位置事件正确；tempo A/B 对照通过；`include/miniaudio.h` 与 Rust 依赖删除 |
| **Phase F** 接管收尾（可选升主） | T0/T1 全部验收后各格式开关开启即完成接管，`-Dzig-main=true` 可选升主（**默认仍 FFmpeg 主**）；`THIRD-PARTY-LICENSES.md` 按开关登记；设置页显示已编译解码器清单与 `backend` 归属；可选 AMR/WMA/MP2 按 §3.3 评估 | **默认构建**三平台 `ldd`/`dumpbin` 含 FFmpeg；`-Duse-ffmpeg=false` 纯 Zig 构建可裁剪、各开关独立可控；`zig build test` 全绿 |
| **Phase G** 引擎模块化 + 高并发（可与 A–F 并行） | §8.4/§8.4.2：`switch` 收敛为 `Module` 描述符 + Registry；优先子项 ① 元数据快路径 → ② 接管门控 → ③ 并发/批量基准 → ④ 实例内存池；HTTP 直连经 `io.Reader.callback`（§6.1）；FFmpeg 依赖拆分延后 Phase F。**二次增强（§8.4.1，后置可选）**：主控 Async × 模块线 Sync + 完成即领 / 按流分配分时驱动 | Registry 分派与现状 `switch` 行为一致；实例计数/上限生效；128 路（同/异格式混合）fd 与内存受控、无状态污染；批量 tag 走内核元数据快路径且不建 FFmpeg 实例；HTTP 直连流式播放 + Range seek 正确 |
| **Phase H** 能力扩张 | 五方向子计划（[`audio-kernel-expansion-plan.md`](audio-kernel-expansion-plan.md)）：① **可听频段 DSP**；② **在线流/非本地源**；③ **更多格式接管**；④ **性能/内存**；⑤ **A/Sync 执行模型** | 各方向以其子计划验收门为准；不破坏 P5 不变量与解码正确性门禁 |

---

## 20. 风险与决策点

| 风险/决策 | 说明 | 对策 |
|---|---|---|
| **FLAC / ALAC / WavPack 自研复杂度** | 无损解码（LPC/Rice/校验）~2500 行；自适应预测 + Rice ~1800 行；块内预测/去相关 ~2500 行 | 目标自研；dr_flac（MIT-0/PD 单文件）/ `alac.c`（Apache-2.0）/ libwavpack（BSD）兜底 + bit-exact 校验，接口隔离无缝切换 |
| **MP3 seek/时长精度** | 无帧级 seek 表；VBR 无 XING 头 | **已实现**（§12.3）：Xing/Info → exact + 精确 seek；无头 → 首帧估算 + 帧同步扫描 |
| **AAC 集成** | AAC-LC 复杂度（ICS/TNS/PNS/MDCT 全链） | **已完成**：本地无优化参考构建逐位 100% 一致、系统 ffmpeg 99.99%+（±1 LSB）；HE-AAC 回退 FFmpeg |
| **APE 自研复杂度** | range coder + 多预测器（~1500 行），预测器更新须逐位复刻 | **已完成**：bit-exact 黄金文件 + `apedec.c` 对照 + 帧 CRC 三重校验；版本 <3.80 / FAST / INSANE 样本缺失待补验 |
| **WMA 生态 / Web 兼容路径存废** | 无干净 permissive 单文件 WMA 解码器；桌面不编码 | WMA 列 T2 低优先、Phase F 按需评估（不做承诺）；Web/CLI 编码路径 Phase A 临时禁用，确认废弃则删 `encode/` |
| **格式开关膨胀 / 在线源格式漂移** | 每个开关带来源码 + 测试 + 许可登记；平台可能新增编码 | 默认只开 T0、扩展格式独立开关与审查、未开格式 probe 判 unsupported；探测失败明确错误 + 音源降级（换 flac/mp3）并记录 `unsupported` 日志 |
| **DSD→PCM / SRC / WSOLA 质量** | 抽取与低通滤波决定听感；自研 FIR 需对标 swr；变速需对标 signalsmith | 自研 CIC/多级 IIR + 对照 `dsd2pcm`、耳听 + 频谱双验证；多相 FIR + 独立基准（不达标 vendored libsamplerate）；变速主观 A/B + 客观互相关对照（不达标保留 tempo-rs） |
| **输出层自研复杂度（含 macOS SDK）/ OGG 尾页扫描开销** | 三平台设备 API（ALSA/Pulse/PipeWire/WASAPI/CoreAudio）与 CoreAudio SDK 依赖；miniaudio 单文件 4MB 头；Opus 精确时长需读尾页 | §15 增量落地先 Linux 后 Windows/macOS + 真机验收，内核可交叉、全量在 macOS CI job 构建，miniaudio 仅过渡兜底（device.zig 完成即移除，§15.2）；OGG 先 estimate 后回填，position 事件不受影响 |
| **FFmpeg 双轨维护成本** | 两条解码路径并存 | FFmpeg 是稳定基线；Zig 接管以 §17.2 对照为门槛、按格式收敛；`backend` 字段监控接管率/回退率；可 `-Dzig-<fmt>=false` 回退 |
| **高并发资源失控 / 多路状态污染** | 128+ 路同时 open 打满 fd/内存/CPU；共享模块被某实例改写 → 杂音/崩溃 | §8.4 主控簿记 + `cap` 上限（fd/内存双护栏）报 `error.InstanceLimit` + 宿主 worker 池限流；模块只含函数指针 + `comptime const` 表（零可变成员），运行时状态存实例 ctx（§8.4 不变量 1） |
| **HTTP 直连依赖边界漂移** | 风险转为"内核网络栈可靠性/安全" | 原生传输集中在单一 `kernel/net.zig`（可整体替换/关闭）；TLS 仅用 std 密码学、系统 CA、fail-closed；`ARCHOERA_ERA_NATIVE_HTTP=0` 关闭并回退宿主 AVIO（§6.1） |

---

## 21. 决策记录

1. **语言：Zig**（`build.zig` 单一构建系统 + 交叉编译 + freestanding + `@cImport`），替代 C + CMake + 三平台脚本。
2. **跨平台优先（P1）**：内核核心零平台差异、可任意宿主交叉编译；平台差异仅在输出层（macOS 需 SDK，由 macOS CI job 全量构建）。
3. **自研优先（P2）**：容器/采样/DSP/封装/输出层全部自研 Zig；无损编解码（FLAC/APE/ALAC/WavPack）自研并 bit-exact 校验；MP3 亦自研（minimp3 CC0 参考逐位验收）；仅 Opus/AAC 因数学复杂度 vendored。裁决见 §3.7。
4. **依赖账本（最终形态）**：自研 = WAV/AIFF/OGG/MP4/ADTS/DSF/DFF/WV 容器 + 采样三件套/DSP/OGG 封装/DSD→PCM + **FLAC/APE/ALAC/WavPack/MP3 解码器** + **device.zig 输出层** + **WSOLA 变速**；vendored 单文件 = stb_vorbis + miniaudio（输出过渡兜底）+ dr_flac/alac.c/libwavpack（各自研兜底）；vendored 源码 = libopus（唯一正式库）+ OpenCORE（AAC）；tempo-rs 仅 WSOLA 过渡兜底。**不引入**：faad2 / libfdk-aac / WMA（生态待评估）；FFmpeg 保持默认主引擎（#5/#13）。
5. **FFmpeg 默认主引擎、Zig 渐进替换（P3）**：**默认构建启用 FFmpeg**（`libav*`/`libsw*`，零回归）；逐格式接管（`-Dzig-<fmt>=true`），全部 T0/T1 后可选 `-Dzig-main=true` 升主（默认仍 FFmpeg）；`-Duse-ffmpeg=false` 得纯 Zig 构建；视频解码不做（P4）。
6. **行为兼容（P5）**：`archoera_mediaengine.h` 导出符号与 JSON 协议、`stream.wav`/`stream.pcm` 落盘格式不变；Dart 侧仅新增"在线源预下载临时文件"。
7. **解码器统一接口 `kernel/decoder.zig`**：输出原生位深交错 PCM，采样转换为 `convert + downmix + resampler（多相 FIR）` 三件套。
8. **格式插件化（P6）**：comptime 特性开关逐格式编译/裁剪；未开格式 probe 判 unsupported（由 FFmpeg 提供，§3.6）；每格式独立许可审查并登记 `THIRD-PARTY-LICENSES.md`。
9. **时长/seek 分级**：exact/estimate/unknown；MP3 首遍索引 + XING；Opus 尾页回填。
10. **中断**：`Reader.abort()` 原子标志替代 AVIOInterruptCB；Zig error set 统一错误模型。
11. **许可合规**：新引入仅限 MIT-0/PD/BSD-3/Apache-2.0，逐一登记；**APE 解码器为自研 Zig 实现**（参考对照 FFmpeg `apedec.c`），不依赖 Monkey's Audio 官方 SDK。
12. **自研扩张原则**：凡"无损可 bit-exact 校验 + 有参考实现"的编解码器一律自研；输出层与变速变调亦自研（device.zig / WSOLA）；miniaudio、tempo-rs、dr_flac、alac.c、libwavpack 仅过渡/兜底，自研验收后移除；`-Duse-ffmpeg=false` 纯 Zig 构建最终内核 100% Zig/自研（仅 libopus 一个外部库）。
13. **架构调整：FFmpeg 默认主 + C 壳保留 + Zig 渐进替换**——C 调用壳（`mediaengine_lib.c` / `main.c` / `pipeline.c` / `player.c`）保留，经 `kernel_bridge.h`（`zk_*`）调用 Zig 内核，Dart FFI 符号面零改动；参考实现 `reference/FFmpeg`（n9.0.1，§2.1）。
14. **AAC 解码器自研**：由 🔴 vendored OpenCORE 改为 ✅ 自研 Zig（`fmt/aac/`，AAC-LC），参考 FFmpeg `aacdec*.c` 浮点路径 + 本地无优化参考构建作逐位基准（§17.2）。范围：AOT 2 (LC) 无 SBR/PS，SCE/CPE/DSE/FIL + MS/intensity/TNS/PNS/pulse 全支持，HE-AAC 回退 FFmpeg；验收：本地参考 s16 输出 **100% 逐位一致**（ADTS 裸流 + M4A 双路径），系统 ffmpeg 99.99%+（±1 LSB）；接线：`probe.formats.aac`、decoder 工厂、**M4A 内 AAC 轨**；ADTS/M4A seek 整帧对齐。
15. **内存播放（不落盘）模式**：桌面播放**默认内存模式**（独立开关，与 Stable/EraAudio、SongCache 均独立）。解码 PCM 驻留进程内**全量块列表**（与 stream.pcm 文件块同构；达 cap 才滚动淘汰），频谱由引擎频谱线程直接读块列表并 50ms 事件推送（旧 `pcm_window` / `_epoch` 公开 FFI 已删除），**不写 `stream.wav/.pcm`**；无设备 + 内存模式 → error（不文件回退）；`cap`：auto（**32 MiB 硬上限**：查询故障回落、append 后记账强制淘汰、绝不越过用户设限；驻留仅供频谱取帧，配 8 MiB 缓冲复用池）/ 自定义上限 / 无上限（须显式警告）。文件模式（设置关 / `ARCHOERA_ENGINE_FILE_MODE=1`）保留字节级现状。规格：`docs/audio-memory-playback.md`。
16. **进程内模块化引擎**：向"1 主控 Registry → N 格式模块 → M 轻量实例"演进（§8.4，Phase G）：模块 = `fmt/*`（全局只读一份）；实例 = 现有 `decoder.Decoder`；主控只做探测分派 + 实例簿记 + 资源上限（原子计数，超 `cap` 报错）。目标 **128 路并发**；仅覆盖 Zig 接管格式，FFmpeg per-context 兜底不变（§8.3）。零拷贝仅限单线程 Sync-Direct；HTTP 直连经 `io.Reader.callback`，另有 EraAudio 原生 HTTP(S)（`kernel/net.zig` + `zk_decoder_open_url`，§6.1）。**修订**：早期"主控不持线程"已被 `docs/archive/engine-master-pool-design.md` 取代——Master 事件线程 + Pool worker 内迁至 Zig 内核。
17. **执行与调度模型：主控 Async × 模块线 Sync + 完成即领**：**后置可选**，Phase G 核心（Registry + §8.4.2 优先子项 #1–#4）不依赖。短任务用 pull / eager-next（M 条常驻 Sync 线）；长生命周期流按流分配；单流内不做帧级 async/多线程。**修订**：落地为 Zig 内核内的 Master async 事件线程 + M 条 Sync worker；"长流每线 K 路帧级分时"取消，改 **pinned 1:1 流式会话**（该文档 §6.3）。
18. **Phase G 优先子项**（§8.4.2）：① 元数据快路径 `metadata.open()`；② 接管门控（静态接管位图）；③ N 实例并发 + 千文件批量 tag 基准先行量化，防过度工程；④ 实例内存池/Reader 缓冲复用。FFmpeg 依赖文件拆分（`decoder.c`→`decoder_ffmpeg.c`）属文件组织，**延后至 Phase F**。落地顺序 ①→②→③→④。
19. **消费方与线程参数策略**（详见 `archive/engine-master-worker-scheduling.md` §2.2/§2.3）：线程数 **M 运行时可配**——独立启动（CLI/批量）由 `--thread <n>` 指定；播放器内嵌**默认 1**；scanner 批量接线取较大值（经优先子项③基准定）。实例 cap 短任务批量 ≥ M、长流独立上限（fd/内存护栏）。**scanner 接线为 Phase G 试点**：批量 tag 改投 `kind=tag`，接线形式（native FFI / CLI-子进程）待定。
20. **scanner 接线与模块总线方向**（详见 `archive/engine-master-worker-scheduling.md` §2.3/§2.4）：scanner（NativeAOT C#，与引擎同进程）**模块间 C ABI 直连**引擎，不经 Dart 逐文件中转；A/B 形态 = 轻量 `zk_metadata_*`（probe+tag，不构造 decoder），结果走**结构化 extern struct**（`ZkMetaInfo`）且**规避 JSON**；**EraAudio 优先、TagLib 兜底（不抛弃）**，保留对照开关。规划进程内统一**模块通讯/遥测总线**（`bus_publish/subscribe` + 环形缓冲），低频遥测与日志走总线，per-file 高吞吐仍走直连 ABI。
21. **能力扩张五方向**：子计划 [`audio-kernel-expansion-plan.md`](audio-kernel-expansion-plan.md)——**① 可听频段 DSP**、**② 在线流/非本地源**、**③ 更多格式接管**、**④ 性能/内存**、**⑤ A/Sync 执行模型**（架构以 `archive/engine-master-pool-design.md` 为准）。架构与不变量仍以本文为准；对应 §19 **Phase H**。
22. **内核职责边界：只解码，不整体接管 Subsonic 服务端转码**：内核（EraAudio）为**解码侧**内核——解容器/编解码、采样转换、DSP 与可选封装，**不含 MP3 等编码能力**（§11 的 Opus 编码/OGG 封装为可选模块，桌面路径已停用）。原 Subsonic 服务端转码链路（Go `archoera_transcoder` + Rust cdylib + LAME）已随内置 Subsonic 服务端整体移除。详见 [`audio-kernel-expansion-plan.md`](audio-kernel-expansion-plan.md) §0。
