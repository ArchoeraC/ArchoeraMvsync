# 引擎事件推送与降频协商规划

> 状态：规划稿 · 2026-08-12。定位：下一代音频引擎通信模型——从「Dart 定时轮询」改为「C 主动推送 + 降频协商协议」，从源头削减 Dart 侧固定负载，避免降频切换时的请求过载、崩溃与溢出。

## 1. 背景与动机

**现状链路**：C 引擎线程按音频位置每 50ms 产 1 帧 position 事件（`player.c` 的 `POSITION_INTERVAL_MS 50`，`step = sample_rate / (1000 / interval)`，不是定时器）→ `ev_enqueue`（线程安全有界 FIFO，`EV_CAP 512`，满则静默丢弃）→ Dart 侧 `Timer.periodic(50ms)` 轮询 `pollEvent` 排空 FIFO 并逐条解析 JSON → `PlaybackNotifier._onEngineEvent` → `state.copyWith(position)` → `_pollSpectrum()`。Dart 侧是**固定 50ms 轮询**（`_pollInterval`），无论 FIFO 有无事件每次轮询都是一次 FFI 调用。 **现存降频层次**：渲染帧节流（`PowerSavingFrameBinding` 覆写 `scheduleFrame`：最小化/托盘直接停帧、失焦/熄屏 1FPS）；FFT 取帧节流（`_pollSpectrum` 时间戳节流，100ms 基线 / 节能 300ms）；FFT 异常帧防御（`_finite()` 归一化 NaN/Inf/负值）。

**问题**：降频都发生在 Dart 侧（渲染层合并、取帧节流），但 **C 引擎仍每 50ms 推事件、Dart 仍每 50ms 轮询**：① Dart 每 50ms 处理一条 position 事件（渲染请求虽被帧节流合并，Dart 逻辑照跑）；② Dart 每 50ms 固定轮询一次（FFI 调用 + FIFO 排空 + JSON 解析），与事件多少无关。降频期间窗口不可见，position 对 UI 无意义却持续消耗 Dart CPU。

## 2. 目标

① **砍掉 Dart 定时轮询**，改 C 主动推送（事件驱动唤醒 Dart，无事件即零开销）；② **保留双向按需通信**（Dart → C 命令通道不变：play/pause/seek/set_volume/降频信号等）；③ 正常态 50ms 推送，行为与现在等价；④ **降频协商协议**：Dart 发降频信号 → C 与 Dart 协商下一帧间隔 → 按协商节奏推送；⑤ 档位任意切换都能协商对齐，不出现请求过载、FIFO 溢出、位置回退崩溃。

## 3. 设计：C 主动推送（去轮询）

- **事件通道改造**：保留线程安全 FIFO 作事件缓冲（有界），但**去掉 Dart 侧 50ms 轮询 Timer**，改为「唤醒式排空」——Dart 创建 `ReceivePort`，经 `NativeCallable.listener`（`dart:ffi`）把端口句柄传给 C；C 线程每次 `ev_enqueue` 后用 `Dart_PostCObject` 向该端口投递空通知（或「新事件计数」）；Dart 被唤醒后一次性排空 FIFO（沿用现有 `while (true) pollEvent`），无事件时不执行任何轮询逻辑；`Timer.periodic` 与 `_drainEvents` 的轮询驱动整体移除。这依赖 Dart 原生端口能力（FFI 层已具备，跨 Win/macOS/Linux 一致）。
- **控制命令通道不变**：Dart → C 的 `sendCommand`（JSON 行 → 命令 FIFO）继续作为双向按需通信的唯一控制通道，降频信号也走这条。

## 4. 降频协商协议

**档位定义**：`normal` 50ms（前台正常，与现状等价）／`minimized` 500ms（最小化/托盘隐藏，2Hz 保底）／`unfocused` 1000ms（失焦/熄屏锁屏，1Hz 保底）。档位映射复用 `PowerSaverService._reason` 的既有判定（window_manager 窗口事件 + Linux D-Bus `ActiveChanged`）。

**协商流程（降频）**：① `PowerSaverService._apply()` 判定档位变化；② 经 `sendCommand('set_event_interval', {'interval_ms': 500})` 发信号；③ C 侧 `handle_command` 更新 `player.position_interval_ms`（运行期字段替代编译期常量）并**立即回执**一次协商结果（如 `{"type":"event_interval","interval_ms":500}`）；④ Dart 收到回执后确认生效，后续 position 按新间隔到达。**恢复**同理（发 50ms → 收 C 回执 → Dart 主动发一次 `get_status` 拉精确位置，进度条/歌词立即对齐，不等下一个 position）。**要点**：档位切换以「C 回执」为准，Dart 不假设已生效，避免半切换状态下的请求过载与事件堆积。

**防溢出与丢帧**：FIFO 有界 512 条，降频时事件量低不会满；恢复 50ms 前若有极小概率积压，靠 C 侧 `ev_enqueue` 对 position 事件做**「只保留最新」合并**（队列中已有 position 时覆盖而非追加）从源头消除突发；降频期间中间帧绘制请求由渲染帧节流与 FFT 取帧节流兜底（本协议只负责**事件源头减量**，三层不冲突）；协商失败兜底——C 回执超时时 Dart 降级为「按当前档位本地节流取帧」，不阻塞播放。

**位置对齐**：降频期间 UI 不可见、position 精度不敏感；恢复前台时用一次 `get_status` 精确对齐，歌词/进度条无感知跳变。

## 5. 改动点清单

- **C 侧**：`src/player.c` 把 `POSITION_INTERVAL_MS` 编译期常量改为运行期字段 `position_interval_ms`（默认 50，`step` 引用它）；`src/mediaengine_lib.c` 新增 `set_event_interval` 命令分支 + `event_interval` 回执 + position「只保留最新」合并 + 入队后 `Dart_PostCObject` 唤醒；`include/archoera_mediaengine.h` 新增事件监听端口注册导出（如 `archoera_mediaengine_attach_event_port`）。
- **Dart 侧**：`engine_bindings.dart` 加事件端口注册绑定；`audio_engine_process.dart` 移除 `Timer.periodic` 轮询改 native port 唤醒排空、保留 `sendCommand`、新增 `setEventInterval(ms)`；`power_saver.dart` 的 `_apply()` 按 `_reason` 联动（minimized→500 / unfocused、screenOff→1000 / none→50）并在收回执后置 `get_status` 对齐；`playback_notifier.dart` 处理 `event_interval` 回执、`_fftPollIntervalMs` 与档位联动（可选）。

**实施进度（2026-08-14）**：**第一步「源头降频」已落地 ✅**（协商协议完整，含恢复前台对齐）——`player.c` 新增运行期字段 `position_interval_ms` + `player_set_position_interval`（下限钳制 20ms）、`player_poll` 的 `step` 引用该字段；`mediaengine_lib.c` 新增 `set_event_interval` 命令（转码期协商记于 `pos_interval_ms`，播放器启动后应用）+ `event_interval` 回执 + position「只保留最新」合并；`audio_engine_process.dart` 新增 `EngineEventInterval` 事件类与回执分发、`setEventInterval(ms)` / `requestStatus()`；`power_saver.dart` 按 `_reason` 联动协商（仅档位变化时发送）+ `resync()` 覆盖降频期切歌场景；`playback_notifier.dart` 记录 `_engineIntervalMs`，`_fftPollIntervalMs = max(基线, _engineIntervalMs)`，`setEngineEventInterval(≤50)` 时顺带 `get_status` 对齐。**第二步「去轮询推送」（native port 唤醒）未实施 ⏳**：Dart 侧仍为 50ms 轮询 + C 侧 FIFO，native port 跨线程投递待三平台验证，作为后续独立改动。

## 6. 风险与权衡

- **native port 唤醒依赖 FFI 跨线程投递**：Win/macOS/Linux 均由 Dart VM 提供 `Dart_PostCObject`，行为一致；先在 Linux 验证再全平台回归。
- **唤醒信号丢失导致事件断流**：保留低频兜底（如 1s 健康检查轮询，仅异常恢复，正常路径零开销），实现时按需取舍。
- **档位切换竞态（回执与事件交错）**：以回执为准的协商制；position 事件本身幂等（绝对位置），乱序无副作用。
- **改动跨 C 与 Dart 两层**：拆两步落地——第一步「源头降频」（小改动）、第二步「去轮询推送」（native port 唤醒）。

## 7. 验证计划

① Linux 本地完整编译（C 引擎 + Flutter）验证链路；② 正常播放 50ms 事件节奏与现状等价（进度条、FFT、歌词无回归）；③ 最小化 / 失焦 / 熄屏：事件间隔切至 500ms / 1000ms，`power_saver` 日志确认回执；④ 恢复前台 `get_status` 对齐，进度与真实位置一致；⑤ 快速切换档位（50→1000→50→500→50）：无崩溃、无 FIFO 溢出、无位置回退冻结；⑥ 三平台（Win / macOS / Linux）CI 构建验证。
