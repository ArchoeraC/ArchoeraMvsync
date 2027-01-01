# EraAudio 第二代调度内核：线程自治、主控裁决与安全回收

基线 `2bf96cc7`。下文文件路径相对 `app/core/audio-engine/`，新增类型和接口为 Zig 内部契约。M1–M6 已落地（见 §11），M7 试验 A 已实现但默认关闭（见 [M7 线程复用与启动延迟优化](eraaudio-elastic-warm-runtime.md)），**默认强回收与方案 A 仍保持关闭**，M6 放行条件中尚未收口项见 §11.3。

**决策摘要**：Worker 独占写入自己的执行状态；Master 决定谁可以执行、谁可以发布结果、何时停止接单和补建线程。超时可以立即撤销资格，不能据此认定线程已退出或内存已归还。先修复没有执行者时的任务去向，再做代际隔离；默认播放不新增常驻线程，不开启停滞强回收。

## 1. 范围与现状

本稿是[首块 PCM 启动方案](eraaudio-startup-and-scheduling.md)第 3、6 节的调度实施细则，沿用[内核架构](audio-kernel-zig.md)的同步 run-to-completion 和实例隔离原则；[原 Master 设计](archive/engine-master-pool-design.md)仅供查阅历史取舍。现状以代码行为为准：`src/mediaengine_lib.c:engine_thread`/`src/native_decoder.c` 由原生播放申请共享池（最小 1、最大 2、任务槽 16），最后一个持有者结束时停池——但池锁不能跨等待、回调或旧代回收；`kernel/khost.zig:Host` 任务槽与流配额分开、最后一路流关闭后可延迟销毁 Host——但持有 Host 的还可能有旧任务和回调；`kernel/runtime.zig` 已有全局 FIFO、专属单槽、独立专属唤醒、建池回滚、锁外 join、排空回收——但绑定方仍写 class/waiting，超时扫描仍代写 idle、扣在途并 detach；`kernel/task.zig`/`kernel/session.zig` 由 Task 持有事件和结果、Session 串行复用 `step`、Prime 有会话代际——但任务体仍可直接写结果，会话代际不能替代线程代际；`kernel/capi/stream.zig:zk_engine_read`/`include/kernel_bridge.h` 的流式读借用栈上 `raw`、通用提交可借用调用方输入输出及回调上下文——直接提前唤醒会让迟到线程继续访问失效地址；`tests/bench/bench_coldstart.c` 已分离冷池停机、流式 T7/T8 和批次计数，仍需区分线程就绪、排队、解码、DSP 与设备消费时间。

已修复的回滚漏唤醒、重复 join、解绑后待取任务、旧循环误清新绑定、全局积压时抢占执行者等行为必须继续通过回归。**仍有反向场景**：先绑定唯一 Worker，后提交全局任务，Master 补建失败，不能只记一次 `spawn_failed_count` 就停止处理。非目标：不替换解码算法，不改公开 C ABI、结构体布局和状态码，不引入 `await`、忙等、线程强杀、工作窃取或默认预热；音频设备回调不得分配、等待任务或承担回收。生产开关若新增，必须可在运行时控制，不用编译期注入。

## 2. 三条时间线与不可破坏的条件

```text
工作事实（Worker）    Ready → Running → WaitingIO → Running → Idle → Exiting → Returned
调度资格（Master）    Admit ───────────→ CancelRequested → Revoked → Quarantined → Reaped
任务结果（仲裁器）    Accepted → Claimed ────────────────→ TimedOut → 可安全通知调用方（逻辑结果确定 + 所有外部借用已归还）
```

图示为一次可恢复的超时，不要求三行同步推进；正常完成无需经过撤销和隔离。`Returned` 是线程入口最后一次发布，不是 OS 句柄已回收的证明。

1. 每个已发布的 Worker 代际只有该 Worker 可以更新执行事实（busy、idle、等待原因、进度）；Master 可初始化尚未发布的空记录，不能把活线程改写成空闲。
2. 任一任务最多一个执行者、一个不可变逻辑终态、一次面向等待者的完成发布；重复等待得到同一结果，提交被拒不产生日后回调。
3. 一个可变解码器在任意时刻只有一个使用者；撤销后不把旧解码器交给替补，不重放已开始且有副作用的任务。
4. 队列、执行者和终态登记之间的移交必须原子可观察，任何已接收任务都能定位责任方；事件是唤醒提示，受保护的谓词才是真实状态。
5. Master 不等待 Worker 私锁、不运行解码、不调用未知用户代码，不在共享锁内分配、阻塞 I/O、创建线程或 join；OS 线程创建可能阻塞，不把调度截止时间承诺为硬实时上限。
6. 逻辑排空、借用归还和物理静默必须分别可观察；重用、释放或卸载动态库都不能只看 `active == 0` 或 `inflight == 0`。

## 3. 数据模型与写权限

### 3.1 四个对象

| 对象 | 写入者 | 最少字段与规则 |
|---|---|---|
| `WorkerState` | 本代 Worker | `phase, current_task, execution_class, started_at, progress_seq, progress_at, wait_reason, wait_until`；普通字段留在线程私有区，外部只读已发布快照 |
| `WorkerControl` | Master 裁决；提交入口只能发请求 | `command_seq, retire_requested, cancel_key, revoked, shutdown_mode`；撤销对本代不可逆，Worker 只回报 `ack_seq`，不直接清主控命令 |
| `WorkerSlot` | bootstrap 独占创建，交接后 Master 独占生命周期 | `slot_id, generation, lifecycle, handle, admission, lease, record_ref`；句柄为空即所有权已取走；容量以已发布且可服务的记录为准 |
| `WorkerMailbox` | 授权提交入口写入，指定 Worker 取走 | `binding_key, pending, wake, closed`；单槽不覆盖，交接在调度锁内完成；绑定意图与实际任务类型分离 |

另设 `ExecutionRecord`（强引用、私有输出、退出通知、资源预算）与 `CompletionCell`（任务身份、不可变终态、完成事件）；两者不能借用下一代复用的槽内存。先采用预分配记录表和短临界区。

### 3.2 身份与失效

| 身份 | 更新点 | 必须校验的场合 |
|---|---|---|
| `PoolKey = pool_epoch` | 每次新建共享池 | 异步回调、跨池延迟通知 |
| `WorkerKey = (PoolKey, slot, generation)` | 每次尝试发布新线程，失败也不回滚旧编号 | ready、退出、撤销、结果和补位 |
| `BindingKey = (WorkerKey, bind_seq)` | 每次专属绑定 | 投递、解绑、回收；旧会话的 release 对新绑定无效 |
| `TaskKey = (PoolKey, task_slot, sequence)` | 每次租出任务记录 | 领取、截止事件、取消、完工、回收 |
| `StreamKey = (stream_id, epoch)` | seek、重建、关闭时使旧请求失效 | Prime、解码结果、位置、错误与回调 |

内部使用单调 64 位序号，零保留为无效；溢出时封闭对应槽并安全重建，不允许环绕命中旧对象。现有 C 不透明句柄不变，内部保存完整键。**校验代际与提交结果必须在同一个仲裁临界区**，不能检查后解锁再写公开结果。

### 3.3 发布与锁序

- Worker 在领取和完成任务的既有短临界区内发布一致快照；执行期进度用单个原子进度序号或受同锁保护的消息，不靠多个不一致的原子读拼出任务身份。Master 拿不到诊断信息时跳过该次采样，不等待 Worker 私锁。
- 保留 `master_mutex → mutex` 的既有嵌套顺序；持队列锁时只改谓词，释放后再请求 Master，不得反向拿锁。Host 预留槽、提交、回滚分段执行，Host 锁与运行时锁不嵌套；审查 `pool_lock` 下的 `zk_engine_shutdown`，先摘除全局引用，再锁外停旧池。原子发布用 release，读取有效载荷前 acquire；统计计数可 relaxed，但不能据其决定对象是否可释放。每个 `CompletionCell` 独立于可复用的 `Session.step`；状态锁不跨 `job.run`、外部回调、日志输出或唤醒后的等待，所有队列操作都要定义锁内线性化点。

## 4. 提交、领取和唯一终态

### 4.1 接受边界

```text
Submit → 预留任务记录、结果槽和必要资源 → 锁内复查准入
  ├─ 不可接收 → 回滚全部预留 → Rejected（无完成事件）
  └─ 发布到队列或邮箱 → Accepted → 领取前取消、停机或无执行者则直接仲裁终态（不调用任务体）
       领取并登记 WorkerKey → 执行 → 提交私有结果或被撤销
```

`Accepted` 的线性化点是任务已链接且计数已更新，不能在此之后再向同一调用返回「未提交」；任务可能在提交函数返回前就完成，调用方须先初始化完整上下文。队列定容，容量不足立即拒绝；`cap_tasks` 和 `max_streams` 仍分账，必须为已接收会话的收尾保留能力。现有 `runtime.Job` 只有 `run(ctx)`，无法告知「已接收但没有运行」，迁移先增加内部 `finishWithoutRun(ctx, cause)` 或等价类型化完成记录；对没有失败通知能力的旧 Job，只有确认存在可持续服务的执行者才允许接收。Host、Session 和直接 `task.spawnInto` 三条入口都要覆盖。

### 4.2 仲裁规则

| 内部终态 | 产生条件 | 外部兼容原则 |
|---|---|---|
| `Completed` | 有效代际成功提交结果 | `done`，保留原帧数或 EOF |
| `Failed` | 解码、资源、建线程等已知失败 | `failed`，保留原错误；真实内存不足才用 `ZK_OUT_OF_MEMORY` |
| `Fatal` | 原有会话级致命输入 | 保留 `fatal` 与 `ZK_SUBMIT_FATAL`，不吞并成取消 |
| `Cancelled` | 显式取消已生效、尚未完成 | 沿用 `Aborted` 和 `ZK_ABORTED` 的主动中止语义 |
| `TimedOut` | 截止策略决定撤销超时任务 | 内部保留超时原因；无专用公开码时走现有 IO 失败通道，不伪装正常 EOF |
| `Abandoned` | 宿主退出或隔离策略明确放弃结果 | 内部区分主动停止与资源故障，分别映射取消或 IO 失败 |

```text
resolve(task_key, producer, candidate):
    锁内取得有强引用的记录，验证身份和发布权限；已有终态或迟到的 Worker 只归还该执行者的资源，不触碰当前槽
    否则首次决议胜出，冻结结果，移出待办与期限表，逻辑在途减一
    所有外部借用已安全归还者认领唯一通知权，否则留给最后归还者；解锁后经独立完成记录交付，释放 Host 任务槽后再 signal
```

正常完成与撤销在同一锁下竞争，先决议者胜。`requestCancel` 是请求，不是第二个结果写入者；任务体只写私有草稿，`task.runBody`、`NodeCtx.run` 和 `Session` 不得各自再发一次成功事件。撤销必须同时冻结失败原因，不能先使所有生产者失效再等旧线程上报。`waitTimeout` 只表示等待预算耗尽，不自动取消任务或转移内存所有权。

### 4.3 借用决定何时可以返回

| 场景 | 允许提前返回的条件 | 否则如何处理 |
|---|---|---|
| `zk_engine_read` 的栈上 `raw`、调用方 `out` | 改为独立有界暂存；仅调用线程在有效结果交付时拷出 | 等最后一次借用结束，绝不能超时返回后仍写栈 |
| `ZK_SOURCE_MEM`、SegStore | 拷贝或取得底层不可变存储的明确强引用 | 保持原调用方寿命契约，不能只保留切片 |
| `ZK_SOURCE_CB`、HTTP 适配器 | 回调拥有者、连接、取消句柄和析构器全部受控，且能证明没有外部借用 | 仅合作式取消，不允许提前释放 `ctx` 或卸载代码 |
| `Session.step`、Prime、metadata | 每次执行独立记录，标签和封面指针由有效句柄持有 | 禁止重置旧事件、关闭旧 decoder 或把旧样本发布给新会话 |

对永久阻塞且持有外部借用的任务，**无法同时保证同步调用有界返回与调用方立即释放内存**；第一版明确选择内存安全：允许内部裁决，外部等待仍可能阻塞，这类入口不开启提前返回。

## 5. 派发、拉起、降容与故障兜底

### 5.1 全局与专属

全局保持 FIFO，Worker 完成即领；Master 只处理容量变化和异常，不逐帧转发。专属绑定是可拒绝的优化，不是保证：绑定只选已发布、可服务、无旧邮箱内容的空闲线程，存在全局积压时优先保证全局进度。解绑关闭旧邮箱入口，已接收任务先完成或显式取消，清空前禁止重绑与退役；初次进场和唤醒后的路由谓词必须相同。第一版优先采用**保守预留**：有全局工作需求时必须至少保留一个已就绪的全局执行者；若绑定会占用最后一个可服务线程，则请求扩容，本次绑定返回不可用并沿用现有全局回退，不在提交线程等待 `spawn`，不得把未创建的空槽当作已就绪线程。此策略可能降低小池的首次 pinned 命中率，需记录该指标并调整依赖首次必命中的测试夹具，不能悄悄改变公开保证。

```text
global_limit = max_workers - pinned_slots
demand = running_global + ceil(queue_global / max(1, load_factor)) + spare
target_global = min(global_limit, max(min_workers, demand))
gap = max(0, target_global - ready_or_running_global - starting_global)
```

`queue_global` 只计全局队列中尚未领取的任务；`ready_or_running_global` 不含 pinned、排队待退役、隔离、未发布槽，解绑后仍持有专属任务的线程不能提前计入；`starting_global` 只用于避免重复拉起，不算真实服务能力；`busy_peak_global` 只统计全局并发。所有减法防下溢，乘加和容量上限做溢出检查。

### 5.2 新建和复用

1. bootstrap 初始化定容表和事件，建立最小线程集；交接完成前 Master 不并发修改同一槽。部分初始化失败按成功顺序逆向释放，已启动的 Master 走正常停机谓词。
2. Master 锁内复核需求和预算，预留新代记录并标 `Starting`；锁外创建，入口经启动闸门等待句柄发布，只有收到匹配的 ready 才计入可服务容量；创建失败撤销预留并检查是否还有执行者。退役旧句柄只允许取走一次，新建失败留下空槽、不恢复已 join 的句柄；创建期间发生停机也要接收并收尾已成功创建的线程。
3. 达到 `grow_step` 后仍有缺口且本轮有进展，才保留下一轮请求；无进展不得循环自唤醒。排空回落保留真实全局并发峰、最小容量和死区；退役生效前同锁复查波次、队列、绑定与待取任务。正常退役由 Worker 在空闲边界发布退出意图，Master 只回收已交出且不再触碰共享状态的线程；join 必须锁外执行，退出清理可能长阻塞时交给受控回收执行者，先不增加常驻回收线程。

### 5.3 无执行者时的决定表

| 条件 | 必须执行的动作 |
|---|---|
| 尚未接收、没有执行者且没有可靠失败完成路径 | 同步拒绝，退还全部预留 |
| 已接收、至少一个全局执行者可继续服务 | 保留 FIFO，记录扩容失败，等待真实容量变化；不重复运行 |
| 已接收、无执行者但有正在创建的替补 | 等待其 ready、失败或启动期限事件，不能无限依赖下一次 submit |
| 最后一次创建失败、无执行者、无创建在途 | 同锁摘下无法服务的队列，锁外逐项 `finishWithoutRun`，归还 Host 和会话配额；下一次外部请求可重新尝试 |
| 专属线程被撤销 | 未领取的任务显式失败；只有确认未执行且不依赖旧 decoder 的任务才可按策略重新排队 |
| 旧任务已开始且执行进度不明 | 不自动重放。需要继续播放时由会话层以新实例、已确认位置重建 |

重点验证 `min=1,max=2` 的两种顺序，也要覆盖内部 `min=0` 懒启动。只保留测试用可注入的第 N 次创建失败，不把故障注入开放为用户策略。

## 6. 事件驱动与绝对截止时间

| 来源 | 触发条件 | Master 动作 |
|---|---|---|
| 提交、绑定、解绑、容量变化 | 当前供给不足或可回收 | 合并为一次容量重算，不逐任务唤醒 |
| Worker ready / returned | 状态首次发布 | 校验代际，更新资格或安排回收 |
| 开工、有效进度、进入或离开合法等待 | 监管开启且最近期限改变 | 更新对应期限；新期限更早时立即唤醒 |
| 完工 | 期限需删除、排空或隔离资源可归还 | 移除期限、回落或回收；正常结果直接交付 |
| 停机 | 入口关闭 | 停止新创建，处理排队任务，继续监督在途与退出 |

使用同源单调时钟，第一版沿用 `.awake`，因此系统挂起期间不累计执行预算。各预算独立：排队、启动、运行、合法等待上限、取消宽限、空闲回收；零表示关闭对应预算，不把零当立即到期。截止时间用饱和加法，判定 `now >= deadline`。运行硬上限不随进度刷新，无进展期限仅由可验证的字节或帧推进更新。

```text
loop: 持协调锁读取停机谓词、事件序列和最早有效截止时间
  无待办且未到期 → 锁内复位通知并复核序列，再解锁：无期限则阻塞等待，有期限只等 max(0, deadline - now)，唤醒后重判
  否则取走本轮事件，释放协调锁；先封闭停机入口，再处理到期项，再处理有界批次的容量和回收事件
```

生产者在同一协调锁下更新谓词和事件序号，然后发通知；通知可以合并，具体任务和退出记录不能丢失。默认双线程池用定容表按事件求最小期限，不设固定扫描周期；无任务、无期限时零定时唤醒。大池只有在剖析证明扫描成本显著后才采用带索引的最小堆，堆项带完整键。

## 7. 超时裁决、隔离和停机

### 7.1 五级处置

| 等级 | 进入条件 | 处置与退出 |
|---|---|---|
| L0 正常 | 已就绪、工作或正常空闲 | 只观察；正常提交结果后解除期限 |
| L1 合法等待 | 专属邮箱无任务、暂停、带明确原因的受控 I/O | 空邮箱不记执行超时；I/O 有独立上限，超限转 L2 |
| L2 请求取消 | 到达运行、无进展或 I/O 期限 | 记录原因，发一次合作式取消，合格的 abort 操作在锁外执行；设置唯一宽限截止时间 |
| L3 撤销隔离 | 宽限耗尽仍未安全收尾 | 原子撤销资格、仲裁结果、隔离旧记录，按预算补位；旧线程只可归还资源 |
| L4 降级 | 无隔离预算、不能补位或输入不可安全重建 | 停止接收受影响任务，给出明确失败，保留仍被引用的对象；不无限创建线程 |

`Abort Hook` 必须声明线程安全、可重复调用、持有目标引用且不会在 Master 上阻塞；不能满足时仅发取消位，或转交已有受控执行者，严禁回调再次等待本池任务。对正在执行的旧线程，不得强行销毁互斥量、文件、decoder、回调上下文或栈。

### 7.2 有界补位

`max_workers` 限制可服务与正在创建的总数。另设 `extra_thread_budget` 和 `retained_bytes_budget` 约束旧代残留；默认额外线程预算为 0，不暗中突破现有线程上限。单独统计真实未回收线程数（含未 join、正在创建及隔离记录）。补位前预留人数和字节，并发的池重建也受进程级预算约束；预算不足仍要撤销危险资格并保留原记录，不能因为隔离表满就释放旧代。每个活线程在创建之前就持有退出和隔离所需的最小记录；优先保留可 join 句柄，`detach` 不是退出证明。旧代最终返回时只向持有强引用的旧记录发退出通知，回收方锁外 join 一次，释放持有资源和预算，再触发容量重算；禁止按裸 `id` 回写当前槽。

### 7.3 排空与停机顺序

| 等待点 | 精确定义 | 不能据此做的事 |
|---|---|---|
| `waitLogicalIdle`（新增内部） | 所有已接收工作均已决议 | 释放借用或卸载模块 |
| `waitIdle`（保守契约） | 逻辑排空且所有任务体、完成交付和外部借用均结束 | 认定空闲线程本身已退出 |
| `waitReaped`（新增内部） | 入口封闭、所有线程回收、回调和外部引用归零 | 在需要本线程才能完成的回调中等待自身 |

1. `Running → Closing`：关闭提交、绑定和新流，摘除共享池入口，唤醒所有等待者；正常停机优先排空已接受任务，无法执行的项按 §5.3 结算。
2. `Closing → Draining`：Master 保持期限监督和取消能力；不得先 join Master 再无限等待可能卡死的 Worker，逐项收回任务、会话和执行引用。
3. `Draining → Reaping → Closed`：已退出线程锁外回收；仍隔离的独立记录须有真实存活的回收所有者，没有该所有者时停机不能宣告物理完成，禁止预算到期后直接 `deinit`；退出事件、句柄、流、任务和借用均结清后再释放 Runtime 与 Host，`zk_engine_shutdown` 不新增隐含的提前释放许可，支持流晚关时延续 Host 延迟销毁。

现有 `runtime_tests.zig` 中「放弃长转任务后 `waitIdle` 返回」的测试必须迁到 `waitLogicalIdle`，再放行旧线程、等待 `waitIdle` 和物理回收；不能只改断言名称并保留旧的提前释放行为。

## 8. 实施批次与回退边界

每一步独立审查和验证；没有完成安全前置条件时，不通过环境变量提前开放危险路径。

| 批次 | 主要文件 | 交付物与放行条件 |
|---|---|---|
| M0 记录基线 | `tests/bench/bench_coldstart.c`、`runtime_tests.zig` | 固定夹具、配置、编译模式、开关和测试结果；保留现有普通派发对照 |
| M1 任务兜底 | `runtime.zig`、`task.zig`、`khost.zig`、`session.zig` | 可拒绝提交、未执行失败回传、无执行者处理；两种绑定顺序均可结束，配额无泄漏 |
| M2 状态与身份 | `tables.zig`、`runtime.zig`、`session.zig` | 分离四对象、引入完整键和专属租约；无外部改写活 Worker 状态，旧 release 不影响新绑定 |
| M3 截止时间 | `runtime_support.zig`、`runtime.zig` | 可注入时钟、事件序列和绝对期限，先只观察及合作式取消；持续事件不得饿死期限 |
| M4 资源所有权 | `task.zig`、`khost.zig`、`kernel/capi/`、`src/native_decoder.c` | 结果与执行记录分离，逐入口证明输入、输出、回调和模块寿命；未证明者禁止提前返回 |
| M5 隔离与回收 | `runtime.zig`、`khost.zig`、`src/native_decoder.c` | 代际撤销、隔离预算、退出事件和两阶段销毁；注入迟到返回和预算耗尽，无重复 join 或悬垂引用 |
| M6 放行评估 | Zig/C 回归、启动基准、播放端采样 | 先验证默认配置，再测受控策略；性能改动与异常处理分开提交，本轮不默认打开 Prime 或强回收。热点优化见 §11.2，§11.3 未收口项仍在 |

如需拆文件，按完成仲裁、线程记录、期限计算分别拆分，不让 `runtime.zig` 继续承担全部细节。回退时先关闭新策略并停止新代准入，保留旧代完成与回收逻辑直至物理静默；不能热切回旧实现后丢弃已隔离记录。调度身份与内存安全修复不做可关闭选项。

## 9. 验收矩阵

用事件屏障、故障注入和虚拟单调时钟明确控制交错。测试超时仅作防挂保护，不把睡眠、重试或忙轮询当成证明；断言只落在同一快照、稳定边界或任意时刻成立的约束上。

| 编号 | 构造的交错或故障 | 必须观察到 |
|---|---|---|
| R01 | 逐分配点失败、Master 或第 N 个 Worker 创建失败 | 无丢唤醒，所有成功创建的句柄只消费一次，分配回到基线 |
| R02 | 懒池首任务已接收后 spawn 失败 | 一次明确失败，Host 槽可再次使用，等待者退出 |
| R03 | `1/2` 池先提交后绑定、先绑定后提交并注入补建失败 | 不存在无人负责的全局任务；验证拒绑、回退及失败三条路径 |
| R04 | 两个专属槽交错投递，首次取走前解绑并立即重绑 | 不错醒、不覆盖、不重复执行；旧释放不清新绑定 |
| R05 | 解绑时任务仍执行，随后触发超时 | 按执行类型扣账一次，绑定和执行计数分别守恒 |
| R06 | 完工、取消、超时和停机在同一屏障竞争 | 结果不可改写、通知一次、重复等待一致 |
| R07 | 普通事件不断到达，插入更早期限、撤销旧期限 | 准时进入到期处理；无期限时不产生周期唤醒 |
| R08 | 专属空等、暂停、IO 无进展、持续有效进度 | 合法空等不误杀，进度只刷新允许的预算，硬上限仍有效 |
| R09 | 旧代被隔离，替补同槽运行，再放行旧代 | 新代 PCM、状态、计数和绑定均未污染；旧资源只释放一次 |
| R10 | 栈输出、借用内存、回调源及晚关流分别跨过停机 | 借用安全前不允许返回；旧引用存在时 Host 不销毁 |
| R11 | 隔离预算耗尽、重复建池和停池 | 不突破进程预算，不无限补建，降级路径有终态 |
| R12 | 排空时新任务入队、退役后 join 成功但重建失败 | 复核波次，不重复 join，不发布空句柄 |
| R13 | Prime 部分消费、立即 seek、close、EOF、读错、取消 | 首尾样本、总帧数、位置、错误顺序与原路径一致 |
| R14 | 关闭后回调晚到、重复等待、复用 Host 槽 | 旧 `TaskKey` 不能覆盖新结果；完成后无调用方指针访问 |

同锁核验：`accepted_total = unresolved + resolved_total`；`resolved_total = 已发布完成数 + 等待安全交付数`；`unresolved = 全局待取 + 专属待取 + 已领取未决议`。物理仍在执行的隔离任务可能已逻辑结束，不重复计入未决议数。累计量按池代际统计，跨池另计进程预算；记录取消原因、建线程失败、隔离峰值、迟到结果、退役到回收延迟和积压峰值，不记录原始音频、路径、凭据或带签名 URL。

### 本地验证命令

以下在 `app/core/audio-engine/` 内分步执行。仅在改动 Zig 时移除旧的构建副本，不删除源码、夹具或整个缓存目录。

```bash
rm -f build/libarchoera_kernel.a
zig build -Doptimize=ReleaseFast
zig build test
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j4
ctest --test-dir build --output-on-failure
ARCHOERA_ERA_PRIME=1 ARCHOERA_ERA_POOL_PINNED=1 ctest --test-dir build --output-on-failure -R 'engine_pool|pool_pipeline|task_cancel|native_seek|source_switch|takeover_gate'
ARCHOERA_ERA_PRIME=0 build/tests/bench_coldstart tests/native_seek_fixture.flac 40 verbose
ARCHOERA_ERA_PRIME=1 build/tests/bench_coldstart tests/native_seek_fixture.flac 40 verbose
```

沿用仓库 [AGENTS.md](../AGENTS.md) 的提交前 Flutter 门禁和平台约束。网络走本地假服务；Windows、macOS 分别验证线程句柄和取消路径，不以 Linux 成绩替代。测试只在本地执行，不改 CI；长基准不属于本轮门禁。

## 10. 第二批：拿到证据再优化

现有[交错复测](eraaudio-startup-and-scheduling.md)中三组夹具均减少一次首块派发，但只有 FLAC 的冷池 P50 达到初设的 10% 目标；T7 与 T8 相同只说明首块已够 20 ms，不证明设备首声提前。调度改造以不退化为目标，不以达到 10% 作为安全修复前提。下一步实验按观察结果分派（对照条件不变：全局 FIFO、任务唯一归属、同一 Worker 独占 decoder、等量交付与全量 PCM）：冷池差异集中在线程入口前 → 试验 D（首 Worker 带任务启动，Master 并行接管）；T2→T3 排队与锁等待占比高 → 缩短临界区，再试分锁或按缓存行分隔热字段；格式就绪后 DSP 与解码均耗时 → 试验 B（元信息就绪与首块完成双事件，首帧仍完整 DSP）；T7 早而 T8/T9 不早 → 查预缓冲、批次与设备启动，再试 C 的首块大小；只有某种格式改善 → 扩大该格式多文件、多采样率与跨平台样本，不以单个夹具硬编码格式策略。

每批先 40 次交错筛选，入围后分批累计至少 200 次，报告每组 P50、P95、失败及回退数；新进程、同进程冷池、热池和连续切歌分报。任一格式 T7 P95 或 T8 P50 退化超过 5% 先定位，差异落在基线波动内标为未证实。零新增欠载、零样本错位、零失联任务是硬条件。无锁全局队列、自旋唤醒、工作窃取和默认大量预热不在当前计划内。

**最终放行条件**：M1 至 M5 各自通过对应故障场景；所有支持提前返回的入口都有可核查的所有权证明；默认和可选路径通过本地回归；平台限制及未通过项明确记录。只完成计时优化、测试全绿或逻辑撤销中的任一项，都不能单独作为开启生产强回收的依据。调度只服务及时、连续、正确交付 PCM，不为偶发启动回收让每块付费——M6 据此在默认配置落地（§11.2），只缩短常驻热路径，不改异常安全边界；强回收、Prime 与温存仍默认关闭。默认配置已用公平 harness（`--ffmpeg-f32 --ffmpeg-threads 1`）重跑 FFmpeg=100 全量基准，详见 [startup §8](eraaudio-startup-and-scheduling.md)。

## 11. 实施状态（2026-12-31）

M1–M6 的修复与热点优化已落在本地工作区，公开 C ABI、结构体布局和错误码未改；默认配置 `stall_timeout_ns = run_timeout_ns = cancel_grace_ns = idle_timeout_ns = 0`，`ARCHOERA_ERA_PRIME` 与 `ARCHOERA_ERA_WARM_MS` 默认关闭，未开启停滞强回收。M6 默认配置回归通过，但放行条件**尚未全部满足**（§11.3）。下一周期：[M7 线程复用与启动延迟优化](eraaudio-elastic-warm-runtime.md) 试验 A 已实现、默认关闭（`ARCHOERA_ERA_WARM_MS` 未设置或为 0、且未调用 `native_decoder_pool_set_warm_ms(>0)` 时完全走原路径）；试验 B 仍待实测。

已落地要点：M1 `Job.fail`/`Cause`、定容 `cap_jobs`、无执行者显式失败结算、Host 任务槽回收复用与预留回滚；M2 `tables.zig` 四对象分离与完整键、Session 独立 `StepJob` 完成单元、Host `TaskKey` 防旧槽回调清除新任务；M3 `runtime_support.Clock` 可注入单调时钟与 `event_seq`、`run_timeout_ns`/`cancel_grace_ns` 实现 L2→L3（取消钩子锁外执行、`cancel_calling` 钉住调用方上下文）、未退隔离线程时置 `deinit_deferred`；M4 Session 步骤带失败回调的 `spawn`、`startPrime` 回滚、`zk_task_wait`/`decode_once` 负码失败、`p.e->p` 由 `p_lock` 保护、`native_decoder.c` 临时引用避免 `pool_acquire` TOCTOU；M5 `respawnRetired` 事件驱动同锁置 `.starting` 后锁外 join、隔离撤销归还 `inflight`/pinned 计数、`maybeReclaim` 同锁复核、隔离未退时 Host 延迟销毁。

### 11.1 借用契约与所有权说明

- `ZK_SOURCE_MEM`、`ZK_SOURCE_CB`、`out`、`info`、`errbuf` 均为调用方借用，**不复制**；必须保持有效到任务**已完工**：`zk_task_wait` 返回，或 `zk_task_wait_timeout` 返回 1。`zk_task_cancel` 与 `wait_timeout` 返回 0（超时）都不代表 Worker 已停止访问，不得提前释放；该契约已在 `include/kernel_bridge.h` 明确，`zk_task_free` 内部先阻塞 `wait` 到完工。`zk_engine_open_mem/cb/url` 的借用由调用方保持到 `zk_engine_close` 完成；`zk_engine_abort` 可并发于 Worker 解码，但**不得与 close/read/seek 并发同一句柄**，该串行化由调用方保证并在头文件声明。
- `e->p` 的读取（destroy 线程的 shutdown signal、频谱线程 position）与引擎线程的创建/切换/销毁在 `p_lock` 下串行，锁不跨 `pipeline_process`/阻塞 IO；内核侧删除路径以 `Stream`/`Session`/`StepJob` 的完整键或代际校验为准。

### 11.2 M6 热点优化落地点与验证（本地，Linux）

以下均为默认配置下的热路径收敛，不放开强回收/Prime，与异常安全边界分开记录：① `Host.submit` 由 O(cap_tasks) 扫表 + 3~4 次加锁改为定容空闲槽栈 O(1) + 单临界区，`Host.active` O(1)，`Runtime.submit` 仅在裸 Job 或无执行者结算时延迟扫描；② `pinnedCountLocked` 读原子镜像免全表扫描，`revokeLocked` 两次 `satSub` 合并为 `satSubN`，唤醒条件为 `was_empty` 或 `queued_now>1`；③ 默认 timeout=0 时 `tracksRunTime`/`needsIdleWake`/`hasTimedTick` 守卫关闭超时监管，worker 开工不写 `started_at`、空闲按 `idle_order` 序号不读钟（注入计数时钟断言 `clock.calls==0`、`event_seq==0`）；④ worker 完工不锁 `master_mutex`/broadcast/`Event.set`，回收请求只在 drained 且 `serving_global > min_workers` 时经 `reclaim_pending` 合并通知一次；⑤ `Session.consumePrime` 删除每块 `@memset`，仅在 `convert.toFloat` 返回 `n<samples` 时补尾部；⑥ resampler 增加直通路径（f32 交错、同采样率同声道不建 swr、同址零拷贝、flush 无残留），`pipeline.c:native_process_chunk` 稳态直接读 `pcm_temp`，DSP 默认旁路时 C 侧早退不再每块进 Zig FFI；⑦ `StepJob.resetStep` 复用、`NodeCtx`/`Host` 槽定容预分配、`Runtime` `free_nodes` 池、`zk_engine_read` 每流仅首次分配 `read_stage`。证据边界：M6 默认配置回归通过但 §11.3 未收口项仍在，默认强回收与 Prime 仍关闭。

验证结果：

- `zig build test`：875/875 通过（含懒启动拒绝、失败交付、跨任务取消、无可回收期限、唯一执行者隔离与解绑配额、计数时钟零取钟回归）；`ctest`：52/52 通过（含 `test_pool_warm`/`test_pool_warm_env`），`ARCHOERA_ERA_PRIME=1 ARCHOERA_ERA_POOL_PINNED=1` 子集 21/21 通过。
- Dart 门禁：`dart analyze lib` 0 issue；`flutter test` 约 1590 通过、失败 0（新增 `era_warm_keeper_test` 15/15）。
- 真实路径 `test_pool_warm`：100/100 启用温存并命中复用（99 次命中）；`bench_coldstart` 默认/Prime 冒烟 ok；`git diff --check` 通过。
- FFmpeg=100 全量基准（默认配置）与 M6 前后同 harness 对比：总体几何 **113.8** / 算术 **121.4**，M6 前后几何 **−2.9%**（1.030×）/ 算术 **−3.0%**（1.031×）；15 格式门禁全 PASS（无损 bit-exact、有损 `|corr|≥0.999`、`len_abs=0`、帧数对齐）。分格式数字与复现命令见 [startup §8](eraaudio-startup-and-scheduling.md)。
- 冷/温启动冒烟（`bench_coldstart` 40 次、未 pin）：默认 hot/cold T7 p50 191/366µs、PRIME=1 178/340µs、旧 baseline 210/434µs；全部 ok=40/40、backend_zig=40(era)/0(stable)；仅冒烟，不替代设备 T9。

### 11.3 尚未收口（M6 后仍需处理/记录）

- §7.2 的进程级隔离预算（`extra_thread_budget`/`retained_bytes_budget`）与跨池预算尚未实现；默认预算为 0、强回收关闭，故当前不开放该路径。`SegStore` 的 retain/release 与流关闭后的引用生命周期尚未改为强引用，当前仍按调用方持有契约运行。
- `zk_engine_abort` 与 close 的并发安全目前是**调用方串行化契约**，不是内核内部锁保护；`native_decoder.c` 尚无进程级隔离/延迟销毁预算。
- R09–R12 的部分交错（旧代同槽替补、晚关流跨停机、预算耗尽降级、退役后重建失败）仍缺独立事件屏障用例；Windows/macOS 线程与取消路径尚未在真机复验。
- M7 试验 A 默认关闭且只做确定性/默认配置验证：真实声卡/设备首声 T9、macOS/Windows 温存时序未验证；过期待收尾旧池仅支持一个 retired 槽位，极端并发第二个 begin 返回 -1 回退非池路径；非 Dart 宿主启用 warm 须显式驱动 `reap_due`；试验 B 未做。温存收益尚未按真实会话间隙/T9 正式对比——本轮 FFmpeg=100 全量基准为默认 warm=0 配置，不能归因温存。以上未收口项完成前，不开启默认强回收、不默认启用 Prime；受控策略（Prime/强回收/温存）收益仍未测。
