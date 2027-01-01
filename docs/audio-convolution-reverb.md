# 卷积混响（EraAudio 内核方案）设计与实施计划

> 状态：已实现（P0–P6；尾音降采样处理仍为可选未做项）范围：EraAudio 内核自研分区卷积 + FFT、IR 管理与分区缓存、播放边界设计、FFI / 设置 / UI 全链路，以及面向本仓库的运算优化。相关文档：[audio-kernel-zig.md](audio-kernel-zig.md) §14、[audio-kernel-expansion-plan.md](audio-kernel-expansion-plan.md) 方向①、[architecture.md](architecture.md) §5、[audio-memory-playback.md](audio-memory-playback.md)、[ui-design-baseline.md](ui-design-baseline.md)。

## 1. 目标与非目标

### 1.1 目标

1. **内核自研**：在 `app/core/audio-engine/kernel/dsp/` 新增 FFT 与分区卷积混响，实现统一 `Stage` 接口，经 `zk_dsp_reverb_*` C ABI 暴露给 C 壳。
2. **IR 子系统**：内置程序化 IR 预设 + 用户 IR 导入，统一做解码、声道校验、重采样、能量归一化、尾音截断与按采样率的分区频谱缓存。
3. **边界优先**：把 EOF 尾音、seek、切歌、切 sink、采样率变化、tempo 交互作为核心设计对象，而非实现完卷积后再打补丁。
4. **全链路贯通**：`pipeline.c`（引擎线程 DSP 链）→ `mediaengine_lib.c` 运行时命令 → Dart 偏好与下发 → 设置页 / l10n / 搜索索引；**可测量的优化**：均匀分区 FFT、频域延迟线、预计算 IR 频谱、实数 FFT、立体声打包、SIMD 友好布局、热路径零分配。

### 1.2 非目标

- 不做算法混响（Schroeder / Freeverb / FDN），不与其混用；不做 HRTF / 双耳空间渲染、不做 3D 定位（独立卷积层，后续另议）；不做随机扰动。不重写成可配置效果图 / 插件系统；沿用固定顺序 DSP 链，只增加一级 `Stage`；不为纯 FFmpeg（未链接 Zig 内核）构建维护第二套 C 卷积实现（见 §7）。

## 2. 总体架构与数据流

```
解码（FFmpeg 默认 / EraAudio 内核）
  → resampler → process_pre_tempo → tempo → pcm_out（流式 ring / 内存块 / WAV / 编码器）→ 播放设备
```

`process_pre_tempo` 插入点：`lowfreq → peq → eq → loudness → channel_merge → 【reverb】 → limiter`。选择理由：在 `channel_merge` 之后（作用在最终输出声道布局上，避免多声道合并语义歧义）；在 `limiter` 之前（湿声叠加的峰值由现有 limiter 兜底）；在 `tempo` 之前（不改动现有链序，交互语义见 §6.3）。

### 2.1 分层职责

| 层 | 文件 | 职责 |
|---|---|---|
| FFT / 卷积混响 | `kernel/dsp/fft.zig`、`kernel/dsp/reverb.zig` | 自研实数 FFT、旋转因子表、就地变换（`process` 零分配）；均匀分区 overlap-save、频域延迟线、湿干混合、尾音、重置 |
| 内核聚合 / C ABI | `kernel/dsp/lib.zig`、`kernel/capi/dsp.zig`、`include/kernel_bridge.h` | 导入并测试 `fft`/`reverb`；导出 `zk_dsp_reverb_*` / `zk_dsp_reverb_ir_*`；不透明句柄、函数声明与所有权/线程契约 |
| C 薄封装 / 管线 / 会话 | `src/reverb.{h,c}`、`src/pipeline.c`、`include/audio_engine.h`、`src/mediaengine_lib.c` | 配置缓存、IR 句柄包装、内核路由（无内核时旁通）；链中插入、尾音 flush、公开 setter；`set_reverb` 命令、`apply_engine_effects` 复放 |
| Dart 偏好/下发 · UI · 索引 | `app/lib/stores/prefs_audio_fx.dart`、`app_prefs/playback.dart`、`playback_notifier.dart`、`settings_sections/audio_fx/…`、`app/lib/l10n/*.arb`、`settings_search_index.g.dart` | 持久化与 `sendCommand('set_reverb', …)`；开关/预设/湿比/预延迟/导入/重置；索引由 `dart run tool/gen_settings_search_index.dart` 生成 |

## 3. 内核设计

### 3.1 自研 FFT（`kernel/dsp/fft.zig`）

- 仅做实数 FFT（RFFT）：内部 N/2 复数 FFT + 拆分；长度 2 的幂（64…4096）。基 2/4 混合或 Stockham 结构，避免额外位反转重排；旋转因子表在 `create` 时一次性计算并按长度缓存/常驻实例。
- 接口：`era_rfft_create` / `era_rfft_destroy` / `era_rfft_forward`（原地正变换：`in` 实数 n 点 → `out` 打包 n/2 复频点）/ `era_rfft_inverse`。`forward/inverse` 不分配、不加锁、无分支热路径；复数乘用 3 乘 3 加；`-Doptimize=ReleaseFast` 下允许浮点优化，但测试用容差断言；允许把两路实信号打包进一次复 FFT（见 §8）。

### 3.2 分区卷积算法（`kernel/dsp/reverb.zig`）

默认采用**均匀分区 + 频域延迟线（FDL）**：

- 分区长度 `B` 默认 512 帧（可配 256 / 512 / 1024），FFT 长度 `N = 2B`；IR 按 `B` 分块，每块补零到 `N` 后预计算频谱；共 `P = ceil((ir_frames + predelay_frames) / B)` 个分区。
- 每输入块：① 取最近 `N` 帧（上一块 `B` + 当前 `B`）做一次正向 FFT（立体声打包 L/R）；② 输入谱写入环形频谱延迟线（`P` 个槽）；③ 对 `p ∈ [0, P)` 累加 `X_delay[p] * H[p]`（复频域乘加，立体声按声道矩阵展开）；④ 对累加结果做一次反向 FFT，取后半段 `B` 帧作为湿声输出。
- 任意长度输入块由内部固定分块 FIFO 衔接：`process(pcm, frames)` 可接受任意帧数，内部攒够 `B` 帧触发一次卷积，不足时输出上一块结果（或旁通延迟线），由此引入 `B` 帧固定延迟（48 kHz / 512 ≈ 10.7 ms）。
- 混响实例状态 `EraReverb`：`allocator/sample_rate/channels`、`partition_frames/fft_len`、`enabled/wet/predelay_frames`、`ir`（引用计数不可变 IR，§4）、`input_fifo`（未攒满 B 的输入）、`input_ring`（时间域历史 B 帧，overlap-save 需要）、`fdl`（频域延迟线 P × (N/2+1) × 声道）、`acc`、`scratch`、`pending_blocks`、`tail_remaining`。
- 旁路纪律：`enabled == false`、`wet <= 0` 或 `ir == null` 时 `process` **逐位不改**输入（不写延迟线、不推进状态）。开启/关闭与参数变更做短斜坡（约 10–20 ms）避免 zipper noise；IR 切换做约 20–50 ms 交叉淡化（新旧 IR 各持引用，淡化完成后释放旧引用）。湿干混合 `out = dry * (1 - wet) + wet_signal * wet`；能量归一化后的 IR 保证不同预设湿声电平可比；预延迟通过分区对齐或输入环形偏移实现，纯零前导不参与计算。

### 3.3 尾音 flush（内核）

- `zk_dsp_reverb_flush(rv, out, max_frames)`：内部喂零输入推进卷积块，输出纯湿声尾音帧；无尾音/旁通返回 0。`max_frames` 为每声道帧数上限，返回实际写入帧数（0 = 排空完毕）。
- 尾音长度上限 = 有效 IR 长度（§4 已截断）+ 预延迟 + 固定块延迟；剩余尾部能量低于阈值（如 −90 dB）时提前结束。尾音内容不加干声；调用方负责把尾音送入与 `process` 相同的下游路径（`pcm_out` / tempo / ring / WAV），详见 §6.1。

## 4. IR 子系统与分区缓存

### 4.1 IR 规格与预处理

- 输入：单声道或立体声（1/2 声道）float32 PCM；用户导入支持常见格式（WAV / FLAC / OGG 等，由 C 壳复用既有解码器 / FFmpeg 解码，不进入内核）。重采样统一到当前管线输出采样率（用于加载/缓存键），由 C 壳控制路径用既有重采样能力完成；内核不依赖 FFmpeg、不做文件 I/O。
- 预处理（加载时一次完成）：① 非有限值清理，声道数 1/2 校验（1 声道复制到左右）；② 长度限制：最小约 32 帧，默认上限 8 s（超出截断并在事件/日志提示）；③ 尾音截断：从尾部回退到累计能量 ≥ 99.9% 且低于 −60 dB 的位置；④ 能量归一化（保证湿声电平一致，避免切预设爆音）；⑤ 可选去除前导静音（预延迟由独立参数控制）。

### 4.2 内置预设（程序化合成，固定种子）

早期版本仅用 `xorshift32` 白噪声 + 单级一阶低通 + 指数包络，音色单薄、缺少高频更快衰减与扩散起音，问题不在种子本身而是合成模型。现行实现（`src/reverb.c · synth_preset_pcm`）：

- **高质量确定性 PRNG**：SplitMix64 展开种子 + xoshiro256** 输出（64 位周期，算法属公共领域；代码使用自有命名，仅生成阶段使用）。每预设固定种子（π 小数十六进制展开的 64 位分块，共 12 个），每声道再经不同盐值派生独立流，保证左右去相关且可复现。
- **12 个内置预设**（`booth / studio / room / chamber / club / stage / hall / cathedral / cave / plate / plate_bright / arena`），覆盖 RT60 约 0.14 s（隔音间）到约 3.6 s（教堂）及紧凑/宽阔、明亮/昏暗、板式等性格；参数表以常见空间 RT60 参考（隔音间 0.1–0.2 s、控制室 0.2–0.3 s、起居室 0.4–0.5 s、音乐厅 1.4–2.0 s、教堂 4 s+）为锚点。
- **4 频带频率相关衰减**：白噪声依次经 3 个一阶低通（截止随预设 200 Hz–7 kHz），差分得低/中/中高/高频带，各按自身 T60 独立指数衰减（低频略长、高频更快，模拟空气与壁面吸收）。
- **扩散淡入 / 稀疏早期反射 / 小空间模态层**：尾音以 `diff_ms`（0.55–55 ms）为时间常数从 0 平滑升起（预延迟由用户参数独立控制）；每声道独立早期反射簇（时间分布、随机符号/幅度、声道 ITD 微错位）经预设相关截止（3.2–10 kHz）的一阶低通整形后叠加，大空间更疏、板式更密；`booth / studio / room / chamber / club` 叠加 4–8 个阻尼正弦模态（75–420 Hz，随机相位/幅度/衰减，约 1.5 ms 短淡入）。
- **立体声宽度与高通**：独立声道噪声与公共噪声按 `width`（0.35–0.98）混合控制相关性与声场宽度；输出经预设低频高通（20–55 Hz）去除次声与直流漂移，再走统一预处理（截断、能量归一化）。
- **随机数只存在于生成阶段**；运行时是固定 IR 的分区 FFT 卷积，结果确定可复现。不在仓库内置第三方实测 IR（许可与体积）；用户可在设置中导入自备/开放许可 IR（如 OpenAIR 的 CC-BY 4.0、Reverb.js 的 Public Domain），导入即视为用户自担许可义务；若未来打包外部 IR 须逐条登记 `docs/acknowledgements.md`。

### 4.3 用户导入与持久化

- 控制在 App 数据目录（不进入引擎运行目录）；保存原始 IR 文件 + 元数据（名称、声道、源采样率、哈希）。导入流程：Dart 选择文件 → 传路径给引擎控制路径（`set_reverb` 带 `ir_path` 或独立导入命令）→ 引擎解码/重采样/预处理 → 生成 `ZkReverbIr` 并注册缓存 → 事件返回结果 → Dart 更新偏好与设置列表。
- 失败（格式不支持、声道非法、过大、OOM）不得影响当前播放，保留原 IR 并回报错误。

### 4.4 分区缓存（跨歌曲 / 跨 seek 复用）

- 内核导出不可变、引用计数的 `ZkReverbIr`：创建时完成全部 FFT 预计算；`retain/release` 管理生命周期，可被多个混响实例/多次管线重建共享。C 壳维护进程级 IR 缓存：键 = `(IR 内容哈希或预设 id, 输出采样率, 声道数, B, 预延迟对齐策略)`；容量按 LRU 限制（建议默认 32 MiB，纳入引擎内存预算）。seek / 切歌 / 重建管线只需 `set_ir` 指针切换，不重复做 IR FFT。
- 容量估算：`B=512, N=1024` 时每分区单路频谱约 `513 × 8 B ≈ 4 KiB`；2 s @ 48 kHz ≈ 188 个分区 ≈ 0.75 MiB/路，立体声两路约 1.5 MiB；运行时另有同量级 FDL。3 个预设 × 常见采样率应控制在数十 MiB 内。

## 5. C ABI 与引擎接口

### 5.1 `kernel_bridge.h`（契约，命名 `zk_dsp_reverb_*`）

```c
typedef struct ZkDspReverb ZkDspReverb;
typedef struct ZkReverbIr ZkReverbIr;
/* 质量档位：ZK_REVERB_QUALITY_ECO=0 / BALANCED=1 / LOW_LATENCY=2（运行时可选） */
ZkDspReverb *zk_dsp_reverb_create(int sample_rate, int channels); /* 默认 BALANCED */
ZkDspReverb *zk_dsp_reverb_create_ex(int sample_rate, int channels, int quality);
ZkReverbIr *zk_dsp_reverb_ir_create(int sample_rate, int channels, int partition_frames,
                                    int frames, const float *ir_interleaved);
ZkReverbIr *zk_dsp_reverb_ir_create_ex(int sample_rate, int channels, int quality,
                                       int frames, const float *ir_interleaved);
void zk_dsp_reverb_ir_retain(const ZkReverbIr *ir);
void zk_dsp_reverb_ir_release(const ZkReverbIr *ir);
int  zk_dsp_reverb_set_ir(ZkDspReverb *rv, const ZkReverbIr *ir);
void zk_dsp_reverb_set_enabled(ZkDspReverb *rv, int enabled);
void zk_dsp_reverb_set_wet(ZkDspReverb *rv, float wet);
void zk_dsp_reverb_set_predelay(ZkDspReverb *rv, float predelay_ms);
void zk_dsp_reverb_reset(ZkDspReverb *rv);
void zk_dsp_reverb_process(ZkDspReverb *rv, float *pcm, int samples);
int  zk_dsp_reverb_flush(ZkDspReverb *rv, float *out, int max_frames);
int  zk_dsp_reverb_latency(const ZkDspReverb *rv);
int  zk_dsp_reverb_tail_frames(const ZkDspReverb *rv);
void zk_dsp_reverb_destroy(ZkDspReverb *rv);
```

约定：IR 预编译输入交错 float32（`frames × channels`），预处理由调用方完成、内核只做分区 FFT，失败返回 NULL；旧接口 `partition_frames` 仅 512/1024 可绑定内置档位，新接口按档位编译、分区频谱随档位变化，必须绑定同档位实例；`set_ir` 内部 retain、不接管调用方引用，采样率/声道不匹配返回 <0 且须与 `process` 串行；`set_*` 参数范围 enabled != 0、`wet∈[0,1]`、`predelay_ms∈[0,500]`；`reset` 清空延迟线/状态但保留 IR 与参数（seek/切歌/格式变化）；`process` 就地处理交错 float32（`samples` = 每声道帧数，任意长度合法）；`flush` 向 `out` 写纯湿声尾音最多 `max_frames` 帧，返回写入帧数（0 = 排空/旁通/无 IR）；`latency` 为固定块延迟（帧，随档位 1024/512/128）、`tail_frames` 为尾音总帧数。`create` 非法参数/OOM 返回 NULL；`NULL` 句柄空操作；错误状态码复用 `enum ZkStatus`；所有符号与内部常量用自有 `era_` 前缀。

### 5.2 `src/reverb.{h,c}` 与管线接口

- `Reverb` C 薄封装持有内核句柄（`HAS_ARCHOERA_KERNEL` 时可用）、当前参数（enabled / wet / predelay）、IR 包装句柄与能力标志。无内核构建下 `reverb_create` 仍返回对象，但 `reverb_available()==0`、`process` 旁通，避免每条调用点判空。
- `audio_engine.h` 新增：`pipeline_reverb_available`、`pipeline_set_reverb_enabled`、`pipeline_set_reverb_wet`、`pipeline_set_reverb_predelay_ms`、`pipeline_set_reverb_ir`（内部 retain；采样率/声道不匹配返回 <0）、`pipeline_reverb_flush_step`（向 pcm_out 写下一块尾音，返回写入帧数，0 = 排空完毕或旁通）、`pipeline_reset_reverb`；`process_pre_tempo` 中在 `channel_merge` 后、`limiter` 前调用 `reverb_process`；`pipeline_destroy` 释放混响并 release IR；`pipeline_create_impl` 按配置创建。

### 5.3 会话命令与状态复放（`mediaengine_lib.c`）

```json
{"type":"set_reverb","enabled":true,"preset":"hall",
 "quality":"balanced","wet":0.25,"pre_delay_ms":20,"ir_path":null}
```

- `preset` 引用内置预设或已注册的用户 IR id；`ir_path` 非空时先走 §4.3 导入流程再切换（失败保留原 IR 并回报事件）。`quality` 取 `"eco"` / `"balanced"` / `"low_latency"`（缺省保持原值，非法值报错）；切换档位按新分区方案重建内核实例与 IR，缓存键含档位。字段缺省保持原值；数值夹取到合法范围；变更写回 `e->...` 缓存字段。
- **关键**：`mediaengine_stream_rebuild` / 新建管线后调用 `apply_engine_effects` 时必须同步复放 reverb 参数与 IR（与 PEQ / lowfreq / channel_merge 同等待遇，否则 seek 后混响静默消失）。CLI 模式（`src/main.c`）若保留 `handle_command`，同步支持以保持行为一致（纯兼容路径，可后置）。

## 6. 边界状态设计（核心）

| 场景 | 行为 | 关键点 |
|---|---|---|
| 启用 / 关闭 | 短斜坡过渡；关闭后旁通且重置状态；开启从干净状态淡入 | 旁通逐位不变；无 zipper noise |
| 曲尾 EOF / seek / 切歌 | 解码 EOF → resampler flush → tempo → flush 尾音块；seek 重建管线 → 新混响实例零状态 | 尾音不被截断（§6.1）；旧尾音立即丢弃；不重复 IR FFT |
| 切 sink / 采样率变化 | 设备格式未变：ring 复用，混响无需重置；格式变化：重建管线、混响重建；IR 缓存键含采样率，失配重编译 | 由 `player_stream_switch_sink` 返回值驱动；不匹配拒绝绑定并回退 |
| tempo / 暂停恢复 / 运行时改参 | 混响位于 tempo 之前，变速时尾音随内容时间等比拉伸；暂停时状态保留、设备不消费即不推进；湿比/预延迟线性斜坡，切 IR 交叉淡化 | 见 §6.3；不重置；均在引擎线程执行 |
| 管线 / 引擎销毁 | 释放混响、release 缓存引用；不触达已失效对象 | 线程契约见 §9 |

### 6.1 尾音的引擎集成（重点）

- **流式/内存播放（默认）**：解码 EOF 后原路径执行 `pipeline_run` flush 并 `player_stream_end`；现调整为先经 `pipeline_reverb_flush_step` 循环产出尾音块（走 `pcm_out`，相当于正常内容的后续块），排空后再 `player_stream_end`，设备按正常节奏播完 ring 中尾音后自然结束。
- **进度/时长语义**：尾音不计入曲目时长；进度事件在曲末钳制在 `duration_ms`（建议在 `on_pcm_out`/时间线更新处识别尾音块或钳制位置，并在 `pipeline` 暴露"当前处于尾音"查询），UI 不出现进度回退或超长。
- **命令响应**：尾音可能长达数秒，不能一次性阻塞写入 ring；应在引擎主循环按块推进并在块间轮询命令，保证排空期间 seek / 切歌 / 停止仍可响应（必要时给 `player_stream_write` 增加可取消/非阻塞水位查询）。
- **文件播放模式（显式开关 / 兼容回退）**：尾音块直接经 encoder/落盘写入 `stream.wav`，时长事件以实际 WAV 为准（best-effort）。旁通（关闭或 wet=0）时 `flush` 立即返回 0。

### 6.2 seek / 切歌 / 切 sink / 采样率

- `mediaengine_stream_rebuild` 每次 seek 创建新管线，混响天然从零状态开始，旧尾音/旧 ring 已清空；需确保 **flush 尾音期间收到 seek 时可中断排空并重建新管线**，不等待尾音播完。切 sink 的无缝路径（设备格式不变、ring 复用）不触碰管线与混响状态；需重建管线时走与 seek 相同的"新实例 + 复放参数"路径。输出采样率锁定逻辑不变；IR 缓存/绑定以该输出采样率为准，采样率变化时重编译分区频谱，旧采样率缓存按 LRU 保留或释放。

### 6.3 与 tempo 的交互（明确取舍）

- 既有链序 `… → limiter → tempo → pcm_out`；混响插入在 `limiter` 前，即**混响位于 tempo 之前**：优点是不改动已有 DSP 顺序与黄金测试、湿声峰值由 limiter 兜底；行为上 tempo 启用时混响尾巴随干声一起被 WSOLA 变速/变调（降速变长、升速变短），与「把带混响的录音整体变速播放」一致，可接受并写入行为文档。
- 若未来需要"尾音不随 tempo 变形"，需在 tempo 之后新增后级并重排 limiter，属破坏性调整，单独立项。无论是否启用 tempo，尾音 flush 的零输入块都必须经过 `process_pre_tempo` → tempo 同一通路，确保输出节奏一致。

## 7. FFmpeg 路径支持边界（best-effort）

| 构建 / 路径 | 解码 | 混响支持 | 说明 |
|---|---|---|---|
| 默认主构建（`HAS_ARCHOERA_KERNEL`）· FFmpeg 解码（`engine_mode=0`） | FFmpeg | **完整支持** | C 壳管线调用同一套 `zk_dsp_reverb_*`，输出与 EraAudio 解码路径一致 |
| 默认主构建 · EraAudio 解码（`engine_mode=1`） | Zig 内核 | **完整支持** | 基准路径；内核 DSP 不依赖 FFmpeg |
| 纯 FFmpeg 构建（无内核） | FFmpeg | **降级旁通** | `reverb_available()==0`；UI 置灰/提示不可用，不崩溃、不影响其他效果；不维护第二套 C 卷积实现 |
| 文件播放模式（兼容回退） | 任一路径 | best-effort | 尾音写入 WAV（见 §6.1） |

- FFmpeg 能力只用于外围：**用户 IR 文件解码与重采样**（控制线程、加载阶段）可复用既有 FFmpeg / `libswresample`；内核 `reverb.zig` / `fft.zig` 不包含任何 FFmpeg 头或调用。若未来要求纯 FFmpeg 构建也具备混响，再评估轻量 C 实现，并承担双实现漂移与逐位对照成本；当前明确不做。

## 8. 运算优化清单（对应本仓库落点）

| 优先级 | 技巧 | 落点 | 说明 |
|---|---|---|---|
| P0 | 均匀分区 + 频域延迟线（FDL） ｜ IR 分区频谱预计算 + 跨管线缓存 | `reverb.zig`；`zk_dsp_reverb_ir_*` + C 壳 IR 缓存 | 输入块 FFT 一次复用所有分区、频域累加后单次 IFFT；运行时零 IR FFT，seek/切歌不重算 |
| P0 | 旁路零开销 ｜ 热路径零分配/零加锁 ｜ 实数 FFT + 固定长度预计算 twiddle | `reverb_process` 入口；`process`/`flush`；`fft.zig` | 关闭或 wet=0 直接返回且逐位不变；缓冲全在 `create` 分配、不调系统调用；比复 FFT 省一半计算与内存 |
| P1 ✅ | 立体声打包 L/R 进一次复 FFT ｜ SIMD 复数乘加 ｜ 静音输入块快速处理 | `fft.zig` / `reverb.zig` | `forward_pair_soa` / `inverse_pair_soa` 使每块正/逆 FFT 次数减半；SoA + `@Vector` 显式向量化 `era_complex_mac_soa`；全零块跳过正向 FFT、槽位清零、乘加从 p=1 起算 |
| P1 | IR 尾音能量截断 ｜ 预延迟零前导跳过 ｜ denormal 防护 | 预处理（`reverb.c`/IR 工厂）；`reverb.zig`；`fft.zig`/`reverb.zig` | 去掉 −60 dB 以下无效分区以减少 P 与内存；预延迟经偏移/分区对齐实现；FTZ/DAZ 或小偏置 + 尾音阈值截断 |
| P2 ✅ | 非均匀分区 / 短首分区 ｜ 质量档位（运行时可选） | `reverb.zig`、`kernel_bridge.h`、`set_reverb.quality`、Dart 偏好/设置 | `low_latency` 档：首 512 帧 IR 拆 4×128 短分区，其后 512 帧长分区，延迟约 2.7 ms @48k；`eco`(1024) / `balanced`(512 默认) / `low_latency`(非均匀)，IR 按档位预编译、运行时切换 |
| P2 ⏳ | 尾音降采样处理（可选） | 未做 | 低端设备可选降采样；运行时用户可控，非编译期写死 |

补充约定：分块长度 `B` 是延迟与效率的折中——播放默认 512 帧（约 10.7 ms @ 48k）、`eco` 1024 帧（约 21 ms，CPU 最低）、`low_latency` 128×4 + 512 非均匀分区（约 2.7 ms，CPU 略高）；档位均为运行时可选，默认 `balanced` 保持既有语义与输出不变。不采用逐分区单独 IFFT、不在设备回调里做 FFT、不在 `process` 里 `malloc`。性能目标（本地实测填报，不进 CI 测试）：参考桌面 CPU 上 2 s 立体声 IR、48 kHz、`B=512`、单线程的每块平均耗时显著低于一个块周期（10.7 ms），结果记录进本节/基准文档；先测基线再决定是否引入 P2 项与多线程。

## 9. 内存、并发与实时纪律

- **线程归属**：`process` / `flush` / 状态重置只在管线线程调用；参数 setter 与 IR 绑定须与 `process` 串行（遵循现有 `zk_dsp_*` 与 AGENTS「Zig 内核同步 run-to-completion」）。`ZkReverbIr` 可在控制线程创建，引用计数保证跨管线/缓存共享安全；`set_ir` 内部 retain，切换完成后释放旧引用。
- **FDL / 缓冲预分配**：按最大分区数与声道数一次分配；初始化时写零预触页，避免音频处理中首次缺页。
- **内存预算与降级**：IR 频谱缓存 + 各混响实例 FDL/临时谱计入引擎内存监控，超限按 LRU 淘汰未使用 IR 缓存、不影响正在播放的实例；内核 create / IR 创建失败 → `reverb.c` 返回不可用并按旁通运行，不阻塞播放（日志记录原因）。
- **线程安全边界**：不在 `process` 内释放内存；旧 IR 引用在安全点（切换完成后/下一块边界）释放。

## 10. Dart / 设置 / UI 全链路

### 10.1 偏好键（`app/lib/stores/prefs_audio_fx.dart`）

| 键 | 类型 | 默认 | 范围/说明 |
|---|---|---|---|
| `audio.reverb.enabled` | bool | `false` | 总开关 |
| `audio.reverb.preset` | String | `'hall'` | 内置预设 id 或用户 IR id |
| `audio.reverb.wet` | double | `0.25` | `[0, 1]`，干湿比 |
| `audio.reverb.predelay_ms` | double | `20` | `[0, 200]` ms |
| `audio.reverb.quality` | String | `'balanced'` | `'eco'` / `'balanced'` / `'low_latency'` 运行时质量档位 |
| `audio.reverb.ir_path` | String | `''` | 用户导入 IR 文件路径（空 = 内置预设） |

配套：`copyWithReverb`、`AppPrefs` 读取归一化、`PlaybackPrefsNotifier.setReverb`；高湿比/长 IR 的资源后果按 chorus 的做法在设置页给出提示。

### 10.2 下发与复放

- `playback_notifier.dart · applyAudioEffects()` 增加 `sendCommand('set_reverb', {enabled, preset, quality, wet: p.reverbEnabled ? p.reverbWet : 0.0, pre_delay_ms})`；会话创建后与每次偏好变更时下发，引擎侧缓存状态并在 `apply_engine_effects` 中复放（保证 seek/重建后仍生效）。
- 不改 `EngineConfig` 结构体（沿用 PEQ / lowfreq 的运行时命令模式），避免 FFI 结构布局与 `engine_bindings.dart` 不必要变更；如确需首块出声前即生效，按现有"会话创建后、首块前下发"流程保证。

### 10.3 设置 UI 与 i18n

- 在 `settings_audio_fx_build.dart` 新增卷积混响分区：开关、预设下拉（12 个内置空间/板式预设：隔音间 / 录音棚 / 房间 / 室内乐厅 / 俱乐部 / 舞台 / 大厅 / 教堂 / 洞穴 / 板式 / 亮板 / 体育馆 + 已导入 IR）、质量档位下拉（省电 / 均衡 / 低延迟）、湿比滑杆、预延迟滑杆、导入 IR 按钮、重置按钮；`_apply()` 后即时生效。
- 文案新增至全部 `app/lib/l10n/app_*.arb` 并运行 `flutter gen-l10n`；改设置项后运行 `cd app && dart run tool/gen_settings_search_index.dart`。视觉与交互按 `docs/ui-design-baseline.md` 与 `archoera-music-ui` 基线执行，提交说明注明所依据 commit/tag；事件驱动，不做常驻轮询。

## 11. 分阶段实施与文件清单

| 阶段 | 内容 | 涉及文件 | 验收 |
|---|---|---|---|
| P0 | FFT 基础与单测 | `kernel/dsp/fft.zig`、`kernel/dsp/lib.zig` | 与直接 DFT 误差达标；不同长度/打包用例全绿 |
| P1 | 均匀分区混响 + IR 编译 | `kernel/dsp/reverb.zig`、`capi/dsp.zig`、`kernel_bridge.h` | 脉冲→IR、分块大小无关、旁路逐位、reset、尾音长度单测/ctest |
| P2 | C 封装 + 管线接入 + 尾音 | `src/reverb.{h,c}`、`src/pipeline.c`、`include/audio_engine.h`、`tests/test_reverb.c` | 管线输出可听；旁通/开启行为正确；尾音不截断 |
| P3 | 边界与会话命令 | `src/mediaengine_lib.c`、`src/pipeline.c`（尾音步进/查询） | seek/切歌/切 sink/采样率/tempo 场景回归；`apply_engine_effects` 复放 |
| P4 | 偏好 + FFI + UI + l10n/索引 | `prefs_audio_fx.dart`、`playback.dart`、`playback_notifier.dart`、设置页、ARB、搜索索引 | 设置即时生效、持久化、搜索可达；`dart analyze` / `flutter test` 绿 |
| P5 | 内置程序化预设 + 用户 IR 导入 + 缓存容量/LRU | IR 工厂、缓存模块、导入命令/UI | 导入失败不伤播放；缓存命中无重复 FFT |
| P6 ✅ | 可选优化（真立体声打包 FFT、SIMD 调优、非均匀分区、质量档位） | `fft.zig`、`reverb.zig`、`capi/dsp.zig`、`reverb.{h,c}`、`pipeline.c`、`mediaengine_lib.c`、Dart 偏好/UI/l10n | 三档题材 ztest/ctest 全绿；默认 balanced 行为语义与既有测试不变；运行时切换档位即时生效 |

## 12. 测试与验收门

### 12.1 内核与引擎测试（本地执行；CI 不跑测试）

- `fft.zig`：正逆变换往返误差、与朴素 DFT 幅相误差、打包双实信号分离、零输入/满幅/非规格化输入。`reverb.zig`：δ 脉冲 → 输出等于 IR（含分区/预延迟对齐）；同一输入按不同 `process` 帧切分（1/7/64/512/1000 帧）输出在容差内一致；旁路逐位一致、`wet=0` 旁路、reset 后与新建实例一致；预延迟增加对应帧数；立体声/单声道；尾音长度与能量衰减；打包双实信号 FFT 与逐路 RFFT 等价；三档质量脉冲响应均对齐各自延迟（512 / 1024 / 128 帧），跨档位 IR 绑定被拒绝；`process` / `flush` 无分配（测试分配器/守卫断言）。
- C 集成（`tests/test_reverb.c` 加入 `tests/CMakeLists.txt`）：内核路由与不可用降级；`pipeline` 中插入位置与 limiter 前置关系；尾音经 `pcm_out` 输出且不截断；采样率不匹配回退；内置预设 × 三档质量生成/绑定/跨档拒绝与档位切换。
- 既有回归：`test_dsp_kernel.c`、`test_equalizer.c`、`test_parametric_eq.c`、`test_lowfreq.c`、`test_source_switch.c`、`test_chorus_mix.c` 等保持全绿。

### 12.2 门禁命令（遵循 AGENTS.md）

```bash
# 内核 / 音频引擎
(cd app/core/audio-engine && zig build -Doptimize=ReleaseFast && zig build test)
cmake -S app/core/audio-engine -B app/core/audio-engine/build -DCMAKE_BUILD_TYPE=Release
cmake --build app/core/audio-engine/build -j
(cd app/core/audio-engine/build && ctest)

# Flutter
cd app && flutter pub get && dart analyze lib && flutter test
# 若改 ARB：flutter gen-l10n；若改设置项：dart run tool/gen_settings_search_index.dart
```

> 改 Zig 内核后，构建前先 `rm -f app/core/audio-engine/build/libarchoera_kernel.a`（AGENTS.md）；测试一律只在本地跑，不写入 `.github/workflows`。

### 12.3 验收标准（功能）

1. 开启混响后，脉冲/音乐输出可听且湿干比、预延迟、IR 切换即时生效，切换无明显爆音；关闭或湿比为 0 时输出与未启用逐位一致。
2. 曲尾尾音完整排空不被截断；流式播放进度不因尾音异常延长或回退；尾音排空期间 seek/停止可响应。
3. seek、切歌、切 sink、采样率变化后无旧曲残响泄漏、无挂起/崩溃；tempo 启用时行为符合 §6.3，不崩溃、不静音。
4. FFmpeg 解码路径与 EraAudio 解码路径在相同输入/参数下重采样后输出一致（容差内）；纯 FFmpeg 无内核构建安全旁通并明确不可用；设置项持久化、搜索可检索、全部语言 ARB 生成通过、`dart analyze` 0 issue。

## 13. 风险与开放决策

| 项 | 风险/取舍 | 当前建议 |
|---|---|---|
| 尾音是否计入时长/进度 ｜ 尾音排空阻塞命令 ｜ tempo 与混响顺序 | 计入会改变既有语义与切歌节奏；长尾可能拖慢 seek/停止；尾巴随变速拉伸 vs 重排链路回归风险 | 不计入，进度钳制在曲末（§6.1）；引擎主循环按块推进 + 可中断；首期保持 tempo 前，未来如需独立再立项 |
| IR 许可 ｜ 预设音质/种子 | 实测 IR 有版权；早期 xorshift32 模型与 3 个预设过于简单 | 内置用固定种子程序化合成（不捆绑外部 IR），用户导入自担、外部 IR 逐条登记；已改 64 位 PRNG + 4 频带衰减 + 扩散起音 + 早期反射 + 模态层 + 高通 + 立体声宽度，扩至 12 个预设（独立 π 分块种子） |
| 采样率切换成本 ｜ 延迟 ｜ 纯 FFmpeg 构建 ｜ 真立体声/HRTF | 需重编译分区频谱；无内核时功能不可用；4 路卷积与空间渲染复杂度 | 缓存按采样率 + 声道 + 质量档位键控，LRU + 内存上限；默认 balanced 约 10.7 ms、`low_latency` 约 2.7 ms；明确旁通与 UI 提示、不写双实现；首期单声道/立体声 IR，真立体声与 HRTF 后续独立评估 |
