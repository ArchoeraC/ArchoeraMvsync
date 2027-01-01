# 音频内核能力扩张规划（五方向）

> 状态：**规划稿 v1（2026-09-22）**；批次一/二已落项见 §7。定位：在 `docs/audio-kernel-zig.md`（内核权威设计 / 逐格式接管路线）的「解码接管」主线之外，规划下一阶段扩张的**五项内和能力**——**① 可听频段 DSP · ② 在线流/非本地源 · ③ 更多格式接管 · ④ 性能/内存 · ⑤ A/Sync 执行模型**。本文只定**目标、现状、候选清单与验收门**；架构、依赖账本、逐格式裁决、不变量仍以 `audio-kernel-zig.md` 为准（本文是它 §19 路线之外的子计划，冲突处以其为准）。**范围**：只面向**非 Subsonic 区域**（App 播放路径：本地曲库 / 内存播放 / 在线源直连）。

---

## 0. 范围与职责边界：为什么是「非 Subsonic 区域」

- 本内核（`app/core/audio-engine`，Zig EraAudio）是**解码侧内核**：解容器 / 编解码、采样转换、DSP、可选封装；**不做转码（编码）**——§11 的 Opus 编码 / OGG 封装为可选模块，桌面路径已停用（`audio-kernel-zig.md` §20「Web 兼容路径存废」）。**内置 Subsonic 服务端与 Rust 转码器已整体移除**，该独立链路不再存在。
- 结论：内核**不适合整体接管 Subsonic 服务端**（缺编码侧），五方向因此**聚焦 App 播放侧**。Subsonic 侧若将来只想复用内核**解码**能力（保留其 LAME 编码不动），属独立议题；本计划不为其新增编码能力，也不把「接管服务端」列为目标。

---

## 1. 五方向总览

| # | 方向 | 一句话目标 | 现状 | 主要依托 |
|---|---|---|---|---|
| ① | **可听频段 DSP** | 把 C DSP 下沉 Zig 内核，并在**非次声（可听）频段**提供更丰富的处理 | 地基 + D1/D2 已落（`kernel/dsp/`）；`resampler/tempo` 仅接口占位 | `audio-kernel-zig.md` §14；`spectrum-analyzer.md` |
| ② | **在线流 / 非本地源** | 自研内核直接消费远端流，覆盖 Subsonic 之外的音源 | `zk_decoder_open_cb` + `Reader.callback`、内核原生 HTTP(S) 已落地；应用侧接线/Range seek/断流恢复见 §3 | `audio-kernel-zig.md` §6.1 / §8.4；`audio-memory-source.md` |
| ③ · ④ | **更多格式接管** ｜ **性能 / 内存** | 补齐长尾格式、拉高生产引擎接管率、打通曲库白名单；在「零新增缓冲」纪律下继续砍指令、收口常驻内存与启动 | L1 已清零、SV7/Shorten 已接入、L2/L3 有缺口；A 档已吃尽、B 档暂停、TTA/DTS RSS 已收口 | `format-support-matrix.md`；`archive/decode-optimization.md`；`archive/engine-master-pool-design.md` |
| ⑤ | **A/Sync 执行模型** | 把内核常驻池（EraSync）完整接入生产线并增强调度/容量/容错 | 核内已落地（runtime/task/session/khost），播放池化在 `ARCHOERA_ERA_POOL` 门控后 | `archive/engine-master-pool-design.md`；`audio-kernel-zig.md` §8.4.1 |

> **「非 subsonic 区域」的界定（方向①）**：音频链常见的低频管理是先用**次声/高通滤波器**（subsonic，约 <20 Hz 去隆隆声）打底，再在**其余可听频段**做处理；本方向即在「subsonic 打底之外的可听频段」提供更多 DSP 能力（EQ / 动态 / 立体声 / 等响度等）。

---

## 2. 方向① 可听频段 DSP

### 2.1 现状

| 模块 | 现状实现 | 位置 |
|---|---|---|
| 均衡器 / 响度 / 限幅 | C：固定 10 段 ISO 频点（31.25…16k）+ preamp、±12 dB；EBU R128（扫描/应用两模式）；阈值可设（默认 −1 dB） | `src/equalizer.c/.h`（`EQ_BANDS=10`）、`src/loudness.c/.h`、`src/limiter.c/.h` |
| 频谱 / 变速 / 重采样 | v2：内核实 VQT + 引擎 50ms 事件推送（UI 纯接收），纯 FFmpeg 构建用 libavutil/tx，v1 拉模式/libfft 已删除；变速 Rust `tempo-rs`（signalsmith-stretch）过渡；重采样 FFmpeg `libswresample` | `kernel/dsp/spectrum.zig`、`src/spectrum_service.c`、`src/spectrum_dsp.c`、`src/spectrum_fft.c`、`src/tempo.c/.h`、`src/resampler.c/.h` |
| 内核侧 | ✅ **地基 + D1/D2 已落**：`kernel/dsp/`（EQ/limiter/loudness 逐位一致）+ 参数化 EQ（`parametric.zig`：peak/low-shelf/high-shelf、freq/Q/gain）+ 次声低频管理（`lowfreq.zig`：HPF + bass shelf），经 `zk_dsp_peq_*` / `zk_dsp_lowfreq_*` 被 C 壳调用 | `include/kernel_bridge.h`、`src/parametric_eq.c` / `src/lowfreq.c` |

App 侧只暴露「EQ 开关 / 10 段增益 / preamp」（`app/lib/stores/prefs_audio_fx.dart`），链路为解码 → EQ → 变速 → 响度 → 限幅 → 输出。**目标**：地基（`equalizer/loudness/limiter` 逐函数移植进 `kernel/dsp/`，经 `zk_dsp_*` 被 C 壳调用；频谱按 v2 重写，App 播放路径不再用旧 `libfft.so` ABI 与拉窗——破坏性更新）已在推进；扩张项为在既有 EQ/响度/限幅之上按需增加处理块（候选见 §2.2）。

### 2.2 候选功能清单（下一批内核实现候选，待定优先级）

| # | 候选 | 说明 | 价值 / 备选参考 |
|---|---|---|---|
| D1 · D2（已完成） | 参数化 EQ ｜ 次声/低频管理 | `parametric.zig` + `src/parametric_eq.c`（peak/low-shelf/high-shelf + Q，与 C 参考对拍）；`lowfreq.zig` + `src/lowfreq.c`（HPF 1/2 阶，默认 20 Hz + bass shelf，方向①的「打底」） | 可调空间大、保护扬声器｜RBJ Cookbook / 通用一二阶高通 |
| D3 · D4 · D5 | 动态/DRC ｜ 耳机 crossfeed ｜ 立体声宽度·M-S | 压缩器（阈值/比率/起停）+ makeup，扩展响度链；交叉馈送改善耳机声场；中侧宽度与声道平衡 | 小音量听感·夜间模式 / 耳机声场 / 简单且听感明显｜EBU R128 动态门限 / Bauer·BS2B / 通用 M/S |
| D6 · D7 | 等响度 contour ｜ Gapless / crossfade | 随音量补偿低/高频；曲间无缝/淡入淡出（偏管线，常与 DSP 同议） | 小音量补偿 / 专辑连贯性｜ISO 226 / — |
| D8（v2.1 已落地） | 频谱可视化增强 | 40–16kHz、VQT 可变 Q、128 对数带、AGC/γ/倾斜/峰值、软膝 dB、频谱通量节拍；引擎 50ms 事件推送、UI 纯接收；内核补统一 `Stage` 形态（与 EQ/限幅/响度同级）；详见 [`spectrum-analyzer.md`](spectrum-analyzer.md) | 播放页观感 + UI 线程减负｜主流播放器频谱 / VQT |

### 2.3 约束与验收

- **P5 护栏（频谱除外）**：`zk_dsp_*` 契约、`stream.wav/.pcm` 格式不变；频谱 v2 为**破坏性更新**（`libfft.so` ABI / 事件 / 前端接收端按 `spectrum-analyzer.md` 直接替换，不保留旧拉模式兼容）。
- **精度与验收**：无损链路逐位；有损按 `archive/decode-optimization.md` §4.2 门禁（`|corr|≥0.999` 且 ±≤1 LSB）；DSP 在解码侧 worker 完成，禁止回到 Dart 主 isolate 逐样本处理；每块单独单测 + `tests/test_equalizer.c` 等黄金断言复用 + 与 C 实现逐位/逐块对照，移植完成后删除对应 `src/*.c` 过渡实现。

---

## 3. 方向② 在线流 / 非本地源支持

### 3.1 现状与待做

已落地：`Reader.callback` + `decoder.openReader` + `zk_decoder_open_cb`（C 壳以 **FFmpeg AVIO** 作宿主传输，EraAudio 模式下 http(s) 源直接进自研内核）；`Reader.callback` 两处缺陷（大请求丢预读、seek 后游标不同步）已修并有单测；EraSync 常驻池覆盖 path/mem/cb/**url**；**内核原生 HTTP(S)**（`kernel/net.zig`：URL 解析 / TCP / TLS / Range / 重定向 / chunked）为在线直链**优先**路径（`native-http`），失败回退宿主 AVIO（`ffmpeg-avio`）再回退 FFmpeg，`ARCHOERA_ERA_NATIVE_HTTP=0` 可关闭；详见 `audio-kernel-zig.md` §6.1。

| # | 待做事项 | 说明 |
|---|---|---|
| N1 · N2 · N3 | 应用侧接线 ｜ Range seek 完整化 ｜ 断流·超时·重连 | 在线音源接入 cb/直连路径而非一律「Dart 预下载→本地文件」（`ARCHOERA_STREAM_DIRECT` 灰度开关，默认未改）✅；`on_seek` 发 Range 重定位、远端 seek 与本地逐样本一致（含 EOF 后 seek）✅（`Reader.seek` 重写）；`Reader.abort()` 中断、缓冲欠载、宿主重试语义与错误上报 ✅（有界重连 + 传输错误改判 `ZK_IO_ERROR`） |
| N4 · N6 | 缓冲策略 ｜ 格式覆盖 | `kernel/streambuf.zig` 原子记账 + 预算 + 每路 peek 尺寸（默认 16 KiB，夹取 [16,64] KiB；`ARCHOERA_STREAM_BUDGET` / `ARCHOERA_STREAM_PEEK_BYTES`），对齐 `audio-memory-source.md` ✅；cb 路径下各接管格式（flac/wav/mp3/opus…）seek/时长语义一致 ✅（cb 流 ogg 时长） |
| N5 · N7 | 去 FFmpeg 传输依赖（可选） ｜ `file:` URI 本地源 | ✅ 在线直链部分已落（内核原生 HTTP 优先），可选后续：本地/封装侧是否也摆脱 FFmpeg 传输栈；内核原生解析 `file://` → 绝对路径（`kernel/uri.zig`：百分号解码 / 盘符 / localhost / UNC），`Reader.openSource[With]` 接入 `decoder.open`/`openHinted`/`openMeta`，C 壳 `source_is_url` 仅认 http(s)、`file:` 走本地分支 ✅ |

### 3.2 红线

- **宿主注入是回退基线**：`Reader.callback`（on_read/on_seek + Range）由宿主（C 壳 FFmpeg AVIO）注入字节流，任何组合都不丢播放能力——**必须保留**；不支持网络栈时退回「预下载本地」（现状默认路径）。
- **内核原生网络已主动扩展（非红线）**：早期 P2「内核零网络栈、传输一律宿主注入」**不再是硬红线**，改为「宿主注入为默认回退、原生 HTTP 为可选优先」（`zk_decoder_open_url` / `zk_engine_open_url`）。

---

## 4. 方向③ 更多格式接管

### 4.1 现状与候选（见 `format-support-matrix.md`）

- **L1 内核自研解码**：常见格式已全覆盖；MP4 容器 codec 面扩展、DST/TAK/ALS 已接入；Musepack **SV7** 与 **Shorten（.shn）** 已接入（与 FFmpeg 逐位一致、`era_` 命名合规），残余仅小众圈（DTS-LBR 多声道真实样本、wmavoice 浮点对拍等）。
- **L2 生产引擎接管率**：以 FFmpeg 兜底为主，Zig 已接管格式优先；接管门控已落（`kernel/takeover.zig` 静态位图 + `zk_takeover_bitmap/of_format/of_ext` + 接管 hit/miss 计数 + ready 事件 `backend` 字段）。
- **L3 曲库白名单**：`.mp2/.mp1/.wavpack 家族/.tta` 等部分 TagLib 不支持或未入白名单，存在「能播不能收藏」的隐性缺口；「内核 Info 兜底」为**产品决策项**（未实施）。

| # | 候选 | 归属 | 说明 |
|---|---|---|---|
| F1 · F2（已完成） | Musepack SV7 ｜ Shorten（.shn） | L1 | ✅ 已接入，与 FFmpeg 逐位一致、命名已 `era_` 合规（参考 `mpc7.c` / `shorten.c`） |
| F3 · F5 | MP2/MP1 落库 ｜ 接管门控 + 接管率监控 | L3 / L2 | 内核已可解，补 scanner 白名单即可（非内核工作），`mp1` 已补；静态位图 + `backend` 字段监控（`audio-kernel-zig.md` §8.4.2）✅ |
| F4 · F6 | 内核 Info 兜底 ｜ 残余长尾 | L3 / L1 | tta/spx/shn/dts/ac3/… 无 TagLib 元数据者，经内核 probe→Info 取时长/位深入库（产品决策项）；DTS-LBR 多声道、wmavoice 浮点对拍等按 §3/P2 处理 |

### 4.2 纪律

- 新增格式一律走 `audio-kernel-zig.md` §3.3「自研 vs 引入」裁决与 §3.7 裁决表；**命名自有化**：内核符号 `era_` 前缀，禁止照搬 FFmpeg/libspeex 等上游标识符；**验收**：无损 bit-exact / 有损 corr golden，每格式独立许可审查并登记 `THIRD-PARTY-LICENSES.md`。

---

## 5. 方向④ 性能 / 内存

### 5.1 现状与待做（见 `archive/decode-optimization.md`）

**A 档（精度中性）已基本吃尽**：flac 位流 −23%、aac Huffman −8% 等，零新增缓冲、逐位一致；**B 档（浮点重排/SIMD/快速变换）暂停**，仅在明确授权 + 有损 corr 门禁下启动，无损类绝不允许；**内存侧已收口**：TTA 35→9 MB、DTS 65→10 MB；**启动**：m4a `open` 4.5 ms→~0.2 ms（stsz 整块读），冷启动三格式快于 FFmpeg。

| # | 事项 | 说明 |
|---|---|---|
| P1 · P3 | 公共 PCM/convert 地板 ｜ 实例内存池 + Reader 复用 | 连 wav 都比 FFmpeg 慢 ~1.8×，一改全格式受益（✅ wav 指令数 −75.4%、mp3 −33.4%）；`audio-kernel-zig.md` §8.4.2 #4，128 并发下消 malloc/free 风暴（✅ −78.9%） |
| P2 | B 档提速（需授权） | mp3 `synthGranule`/`imdct36`、aac MDCT 等；每步过 corr 门禁与启动硬约束；未做 |
| P4 · P5 | 冷/热首帧与常驻 RSS 看护 ｜ 并发/批量基准 | 每次改动复测，回退即回滚，`tests/bench/guard_release.py` 守卫（`archive/decode-optimization.md` §4.2）；128 路混合格式的 fd/内存/CPU 受控（`archive/engine-master-pool-design.md`） |

### 5.2 纪律

- **零新增缓冲**（不加大块预读/位流宽缓冲/持久中间缓冲）；预计算限定「全局 comptime 表 / 每实例 O(小) prepare / 派发 hint」三层；主指标为 `perf stat` **指令数下降**，且**冷/热首帧与常驻开销不劣于 FFmpeg 基线**；无损逐位、有损 `|corr|≥0.999` 且 ±≤1 LSB。

---

## 6. 方向⑤ A/Sync 执行模型加强

> 架构权威见 [`audio-kernel-zig.md`](audio-kernel-zig.md) §8.4.1（历史设计稿： [`archive/engine-master-pool-design.md`](archive/engine-master-pool-design.md)——Master async × Pool Sync、完成即领、容量调节器、流式会话）。本节只列**加强项与接线收尾**。

### 6.1 现状（核内已落地，生产线部分接入）

- **核内**：`kernel/runtime.zig`（EraSync 常驻池：Master 停机/懒就绪协调、同质 worker、完成即领、弹性扩容骨架、worker 状态注册表、停滞检测 + 槽位容量恢复 + 纯事件 hybrid 回收）；`kernel/task.zig`（done|error|fatal + 保证的 timed wait）；`kernel/session.zig`（长流分块串行会话 + seek + 会话故障）；`kernel/khost.zig`（宿主入口 init/submit(Handle, cap 满即拒)/wait/shutdown，关键路径零分配）。
- **接线**：`zk_engine_init/shutdown/decode_once` + 流式 `zk_engine_open/read/seek_ms/position_ms/close` 已在 `kernel_bridge.h`；播放侧可在 `ARCHOERA_ERA_POOL` 门控下切流式 seam（headless A/B 逐位一致）；scanner 元数据快路径 `zk_metadata_*` 已直桥。
- **未完成**（`archive/engine-master-pool-design.md` §9 明细）：wait_event 推 + 每线程独立 Io 语义；长流的 worker 亲和（pinned 1:1）/ ring 直推 / waiting 停滞排除；§5.5 完整容量调节器；§5.3 对抗性任务防御；128 路批量 tag 与「播放 + 批量混杂」压测；`zk_submit` 结构化语义补全；Windows/MSVC 链接验证。

### 6.2 加强候选

| # | 候选 | 说明 | 价值 |
|---|---|---|---|
| AS1 · AS4 | 结构化任务提交面 `zk_submit` ｜ 调度增强 | `kind/source/format/hint` + 句柄，wait_event 推模式取代轮询（`zk_submit_decode/zk_task_wait/zk_task_free` 已落，`kind=decode` 单载体）；`ZkFormatHint` + `hintToFormat` + `decoder.openHinted` 免 probe（已落）+ 任务分类（pinned/elastic）隔离与优先级/QoS（播放不被批量拖累） | 生产线统一入口、免 probe；混杂负载稳定性 |
| AS2 · AS3 | 长流池化收尾 ｜ 容量调节器完整化 | worker 亲和 pinned 1:1 + ring 直推宿主 + waiting 停滞排除，替换 C 壳「1 会话 1 引擎线程」；§5.5 双水位 + 步长 + 滞后死区 + 空闲回收降容（retiring + 锁外 join） | 播放走池、去掉专用线程；批量风暴后自然回落 |
| AS5 · AS6 · AS7 | 容错/对抗 ｜ 可观测性 ｜ 压测闭环 | §5.3 黑名单/危险等级/难度预留替换；`zk_task_cancel` 协作取消（chunk 边界 → `error.Aborted`，未启动任务 fail-fast）+ 超时/停滞闭环；`zk_engine_stats`（已落）+ worker/队列/停滞/回收遥测走模块总线、暴露设置页日志面板；128 路批量 tag、播放+批量混杂、pinned 不抖动与启动门禁（冷/热首帧快于 FFmpeg） | 不可信输入不拖垮内核；排障与容量验证；结论可量化 |

### 6.3 不变量（加强不得破坏）

- **run-to-completion**：worker↔任务绑定运行至完成，换任务仅在**完全空闲边界**（无抢占/时间片）；**单流内不做帧级 async/多线程**（状态依赖 + CPU 密集），长流是**分块串行 await**；**Master 只做不会失败的定容簿记**：运行期零堆分配、满即拒、结构上不 panic；线程创建/正常退出归 Master async 独占；**sync 直通保留**为回归/对照基线（`zk_decoder_*`），不因走池而删除。

### 6.4 验收

- `zig build test`（ReleaseFast 全量）+ 引擎 ctest 无回归；headless A/B：`sync == stream == decode_once` 逐位一致、失败语义对齐；启动门禁：冷/热首帧 wall 快于 FFmpeg 对应口径；压测：128 路批量 + 混杂负载 fd/内存受控、无状态污染、播放无抖动。

---

## 7. 优先级与执行顺序

默认顺序「先地基后扩张、先测量后优化」：**方向② 应用侧接线 + Range seek** → **方向① 地基（DSP 下沉 Zig）** → **方向④ P1 公共地板 + P3 内存池** → **方向⑤ AS1–AS3 接线收尾 + 调节器** → **方向③ F3/F4 白名单快赢 + F1/F2 长尾**。批次一（地基）与批次二（五方向并行，一个 PR）已落项：

1. **方向②** ✅ N1–N4/N6/N7 已落（见 §3.1）；**方向③** ✅ F1/F2 已接入并做命名合规化、✅ F3/F5 已落，**F4/F6 未做**。
2. **方向①** ✅ 地基已落（`kernel/dsp/`：EQ/限幅/响度与 C 参考**逐位一致**，17 个 `zk_dsp_*`，C 壳可路由且保留回退）；✅ D1/D2 已落（新增 13 个 `zk_dsp_peq_*` / `zk_dsp_lowfreq_*`；管线链 `lowfreq → peq → 固定 EQ → loudness → limiter → tempo → FFT`，`process_dsp_chain` 与 `pipeline_run` flush 两路共用 `process_pre_tempo`；`set_peq` / `set_lowfreq` 运行时命令 + 设置页/偏好/下发接线；禁用/零增益**逐位旁通**；既有 10 段 EQ 路径不变）；`fft/resampler/tempo` 仅接口占位。**D3–D8 未做**（待定项；D8 已按 v2.1 落地）。
3. **方向④** ✅ P1/P3 已落（精度中性；wav 指令数 −75.4%、mp3 −33.4%、128 路 malloc/free −78.9%）；**P2/B 档无授权未做**；P4 采用「每次改动复测」+ `tests/bench/guard_release.py` 守卫；FLAC `decoded33_buf` 惰性分配已落。
4. **方向⑤** ✅ AS1/AS3–AS6 已落（结构化 `zk_submit`、容量调节器、长流 pinned 亲和门控、`ZkFormatHint` 免 probe、`zk_task_cancel`、`zk_engine_stats`；headless `sync==stream==decode_once` 逐位一致）；**AS7 未做**；AS2 的 ring 直推宿主 / 替换 C 壳「1 会话 1 引擎线程」未做。

> 仍待定/未做：D3–D8 功能取舍、B 档是否授权、F4 是否把影视音轨当曲目与 F6 长尾真实样本、方向⑤ AS7 混杂压测与 AS2 收尾、N5 去 FFmpeg 传输栈（本地/封装侧）、方向④ 按格式实例 ctx arena（跨 `fmt/**` 大重构，见 `archive/decode-optimization.md` §11）。方向④ 实测数据回填见 `archive/decode-optimization.md` §9。

---

## 8. 不变量与红线（汇总）

- `archoera_mediaengine.h` 导出符号 / JSON 协议 / `stream.wav/.pcm` 格式**不变**（P5）；**例外**：频谱 v2 为破坏性更新，v1 拉模式与 `libfft` 已全部删除，事件与前端接收端按 `spectrum-analyzer.md` 直接替换。
- 在线传输：宿主注入（FFmpeg AVIO）为**回退基线**，内核原生 HTTP(S)（`kernel/net.zig`）为**可选优先**，`ARCHOERA_ERA_NATIVE_HTTP=0` 可关闭；视频解码不做（P4）。
- 无损逐位、有损 corr 门禁；零新增缓冲；B 档需授权；内核符号 `era_` 前缀，不照搬上游标识符；系统调用走 `app/native/platform` 桥接，Dart 不直连平台。

---

## 9. 关联文档

- [audio-kernel-zig.md](audio-kernel-zig.md) —— 内核权威设计与逐格式接管路线（§14 DSP、§6.1 在线流、§19 路线）
- [archive/decode-optimization.md](archive/decode-optimization.md) —— 解码提速专项（方向④）
- [format-support-matrix.md](format-support-matrix.md) —— 格式支持三维矩阵（方向③）
- [audio-memory-playback.md](audio-memory-playback.md) / [audio-memory-source.md](audio-memory-source.md) —— 内存播放与源（方向②④）
- [archive/engine-master-pool-design.md](archive/engine-master-pool-design.md) —— 主控/线程池架构（方向⑤ A/Sync 权威）
- [archive/benchmark-2026-09-21.md](archive/benchmark-2026-09-21.md) —— 最新基准
