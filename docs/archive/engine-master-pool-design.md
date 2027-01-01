# 引擎主控 + 调度池设计（完整 Zig 内核）

> 状态：**设计定稿（2026-09-08）· 未实现**，2026-09-09 按代码实况与 Zig 0.16 stdlib 定点修订。用户定：播放迁池（流式会话）+ 池同质（保底 = min_floor 数量下限，无专属保底线程）。
>
> 定位：把「进程内模块化引擎」从「纯函数内核 + C 壳外挂线程」演进为**完整 Zig 内核**——主控（Master）+ 调度池（Pool）+ 模块注册表（Registry）全在 Zig 内、自持线程。取代 `docs/archive/engine-master-worker-scheduling.md` 的线程模型（回收/伸缩语义重定为 eager+lazy+hybrid 三态 init + worker 状态注册表）；落地 `docs/audio-kernel-zig.md` §8.4 / §8.4.1 / §8.4.2（Phase G）；修订其 §16.1「内核不持线程」不变量（§2.1）。

---

## 1. 核心定位

- **Master = 大师型单点**（能力归 Master async 事件线程独占）。**线程生命周期**：`kernel_init` 引导阶段按 `cfg.eager` 同步建 Master 事件线程与 `min_floor` 个同质 worker，否则按需就绪（首个并发任务才补建）；此后**创建与正常退出全部由 Master 事件循环执行**——扩容就地 `spawn`，回收走「worker 自报已返回 → Master reap-join（非阻塞）」，停机 join 可 join 者；线程生命周期只有一个执行者。**任务派发**：同一事件线程做 submit 受理 → Registry 查能力/簿记 → 分派 → 簿记（cap/护栏）→ 完工处理 → 伸缩决策。Master 自身不做解码。
- **分工锚点**：**凡可能失败 / panic / 卡死的活交给 worker（解码 / probe+实例 open / 缓冲分配）；Master 只做不会失败的最小簿记（位图查槽 / registry 读写 / 带超时 wait）**。`spawn` 执行归 Master async 独占，失败（`SpawnError`）作非致命处理（记日志 + 任务排队）。脏活崩了换 worker；Master 会崩的唯一理由是内核 bug → 宿主重建。
- **调度池**：M 条 Sync worker（OS 线程 `std.Thread`，**同质可互换**），分到任务后在线程内同步逐帧解码（单流帧级串行，天然正确）。
- **Registry**：只读 Module 能力表（fmt/* 每格式 1 份）+ 实例簿记（计数 / cap / fd·内存护栏）；probe + 实例 open 在 worker 侧，Registry 只查表与登记，不在 Master 路径做文件 IO。
- **init 三态**（workqueue 式；eager = 数量下限非专属线程）：eager = `min_floor` 常驻 + 模块能力表就位（覆盖单流播放等「必在」路径）；lazy = 短任务（批量 tag / metadata）按需开实例、即收即放；hybrid = 池随负载动态伸缩，由 Master 容量调节器定容（§5.5）。
- **同步直通保留**：`zk_decoder_open/read/seek/close` 保留作回归 / 单流稳定基线，Async Master/Pool 为并发主干；两者共享同一 Module/Instance/fmt 只读层，仅「谁驱动实例」不同（§7）。
- 子任务种类**不预设**：decode / transcode / metadata 首批，可扩展。

---

## 2. 不变量与既有约束的修订

### 2.1 修订「内核不持线程」（§16.1）

`docs/audio-kernel-zig.md` §16.1「Zig 内核本身不持线程，仅被 C 壳调用」及 `kernel/engine.zig` 头注释 → **修订为**：内核自持调度线程（Master 事件线程 + Pool worker 由 `kernel_init` 创建、`kernel_shutdown` 统一 join 可 join 者；detach 者凭共享 shutdown 标志自退）。`fmt/*` 与 `Decoder` 仍保持**纯 Sync 语义**（无内部线程、无 async 状态机），由 Pool worker 或 sync 直通调用线程驱动。**保底 = 池 worker 数量下限 min_floor**，池同质可互换。

保留的（不修订）：模块**全局只读**、实例**私有可变**（128 路互不污染的根基）；单流内**不做帧级并行**（MP3 Huffman / FLAC 预测 / Opus 状态依赖串行）；**零拷贝边界**（仅 Sync-Direct 单线程内可能零拷贝，跨线程移交 packet 必须拷贝）。

**任务切换只发生在「完全空闲」边界（run-to-completion）**：worker 接到任务即独占跑到 done / error / abort，无抢占、无时间片、无中途换任务；并行唯一单位是 OS 线程。换任务的安全窗口只有「worker 完工置 idle 后的派发点」一个；pinned 流式会话「等 host 消费/暂停」（`waiting=true`）**并非空闲**，绝不被改派。卡死重派不靠中途切换，靠 abort + 从头重跑 / 会话级故障（§6.2）。

### 2.2 与 `archive/engine-master-worker-scheduling.md` 的关系

旧稿「主控 Async × 模块线 Sync + 完成即领」仍是执行形态语义，本文件沿用；增量是**资源生命周期**（eager/lazy/hybrid）与**回收决策结构**（worker 状态注册表 + Master 询问），并把线程实现在内核内。旧稿 §2.2（M/线程参数）、§2.3（scanner 接线）、§2.4（Bus）继续有效。

---

## 3. 总体架构

```
宿主 / C 壳（Dart FFI 面基本不变）
   │  kernel_init(cfg) / submit(Task) / wait_event / kernel_shutdown
   ▼
Zig 内核（常驻；自持线程）
  Master（Async 事件线程 ×1）
    受理 submit → 簿记(cap/护栏) → 查 Registry 派发；收完工/可回收事件；容量调节 + 伸缩决策
    ├── Registry（只读 Module 能力表 + Instance 簿记）
    └── worker 状态注册表 registry[worker_id]（§5，含 class）
  Pool（M 条 Sync worker，M 由 cfg + §5.5 调节，同质可互换）
    ├─ 短任务：完成即领（向 Master 报完工 → 领下一件）
    └─ 长流/播放：pinned 会话 1 worker : 1 流（§6.3），PCM 经 ring 直推宿主，不经 Master 逐帧
```

- 启动：`kernel_init(cfg)` 建 Registry + 定容表；线程按 `cfg.eager` 同步建或按需懒拉起。退出：停收 → 置共享 shutdown 标志 → 通知 worker → join 可 join 线程 → 释放表。
- 通道：Master ↔ 宿主事件**复刻现有 wait_event 推模式**（condvar/ring）；Master ↔ worker 用内部 condvar / 空闲栈 / 原子，一次最小握手（不做零同步）。
- Zig 0.16 原语：`Mutex`/`Condition` 已迁至 **`std.Io`**；Master 带超时等待 = `std.Io.Event.waitTimeout` + `set/reset`（「零轮询」的直接实现）；worker 阻塞 = `std.Io.Condition.wait`（0.16 为 `Cancelable!void`，shutdown / 回收 / `Reader.abort` 唤醒路径据此落地）；线程 = `std.Thread.spawn(SpawnConfig, …) → SpawnError`，`SpawnConfig.stack_size` **必须显式设**（m4a Debug 曾有约 60MB 栈帧史）。**worker 每线程持有自己的 `std.Io.Threaded`**，`kernel/io.zig` 的 `Reader.io` 需参数化（文件位置读 pread 跨线程安全，Condition/Event 等待是 per-Io 的）。

**启动与首帧延迟预算**

- 口径：**冷启动（headline）**= 下发指令到第一帧 PCM 的 wall（FFmpeg 与自研同口径：`--player-file` 起动 / 会话 open → 首个可听帧，不得拿「池已热」充数）；**热启动**= 池就绪后 `open_stream`→首帧 wall（FFmpeg 无热池、每请求都 probe+init；我们热路径多付 µs 级查表 + 分发，目标：**仍快于 FFmpeg 每次会话冷开**）。
- **按操作分级启动**：版本/帮助等纯 CLI **不碰 kernel、不建线程**（Zig 版本常量导出即用，零启动成本）；tag 拆分/批量元数据/单发 decode 只须 Registry + 惰性 worker（min_floor=0 起，首个 submit 触发补建）；播放/需立刻并发在首个 `open_stream` 时补建到 min_floor。
- **`kernel_init` 自身**：定容表预分配（S = max_streams + max_cap_elastic，几十~几百 KB）+ spawn Master 与 min_floor worker；**不读任何文件、不预建解码器实例**（Zig comptime 使 fmt/* 能力表零加载成本，「eager 预建模块」只指能力表已就位）。
- **验收**：ReleaseFast 下冷启动指令→首帧 wall 须**快于 FFmpeg**；热启动亦须快于 FFmpeg 每次会话冷开；`--version` 零内核成本与 `kernel_init` 就绪子项作分解明细；数值随 decode-optimization.md §6 同口径落表。

### 3.1 Master 双能力：线程生命周期 × 任务派发

> 术语：内核**不使用 async/await/协程/绿线程**——并发 = 阻塞 OS 线程 + 事件/状态驱动（`std.Io` condvar/signal + 原子读格）。文中「async / 事件循环」一律指 Master 事件线程的事件驱动编排；解码恒 Sync。

- **能力 A（生命周期归 Master async 独占）**：创建与正常退出由 Master 事件线程执行（硬性，不存在第二个执行者；旧稿「spawn 可由低优后台执行」「join 踢出事件线程」已取消）。`kernel_init` 按 `cfg.eager` 同步建或懒拉起；此后新建/退出全在事件循环内，不委托低优后台、不交宿主。hybrid 扩容的决策 + `spawn` 都就地发生在事件线程内，spawn 失败不 panic（记日志、任务排队），`min_floor` 下限保证新任务不受影响。正常退出：Master 发 `retiring` → worker 收尾返回 → **worker 先自报「已返回」** → Master reap-join，**永不去 join 尚未退出的线程**。`kernel_shutdown` 为终止性动作（停收 → 置标志 → 通知 → join 可 join 者；终止期可阻塞：事件线程已无服务对象）。worker **不自建、不自杀**（不自行 `exit`）。
- **能力 B（派发与伸缩决策）**：事件线程等待事件（submit / worker 完工 / 可回收 / 超时），到来才受理 → 查 Registry 能力/簿记 → 派发 → 簿记 cap → 决定扩容/回收；空闲时 condvar/ring 阻塞不忙等。
- **表面同步、内里异步**：宿主 `submit(…)` 立即返回 → Master 异步派发 → worker 并行解 → 完工事件经 wait_event 推回 → 宿主阻塞 `wait` 到完工，对外封装成一次「看似同步」的解码请求；但解码本身恒 Sync（worker 内 `Decoder.read()` 同步逐帧），异步只存在于 Master 编排层。

---

## 4. init 三态与线程伸缩

| 态 | 含义 | 应用 | worker/实例生命周期 |
|---|---|---|---|
| **eager** | 数量下限常驻 | 单流播放必在、模块表预载 | 池容量恒 ≥ min_floor（非专属线程）；模块表进程内 1 份 |
| **lazy** | 按需开、即收即放 | 短任务（批量 tag/metadata/decode 单发） | 实例「开→解析→关」，Master 只登记不缓存 |
| **hybrid** | 动态伸缩（workqueue 式） | 批量/128 路高峰 vs 低谷 | 容量调节器定容（§5.5）；总容量 ≥ min_floor 恒成立 |

hybrid 不再用「负载高新建 / 长闲回收」的朴素表述，「建多少 / 收多少」由 §5.5 调节器量化界定，超时退居兜底。三种 init 状态**可同时并存**（播放长流 + 弹性批任务），故统计先按 `class: pinned | elastic` 分开，长短任务互不污染伸缩决策。

**播放路径覆盖（播放迁池）**：播放 = 长流会话（§6.3），作为 pinned 任务挂在池上，**1 流 : 1 pinned worker**。`min_floor` 保证新会话总能拿到 worker（等价旧 C 壳「1 会话 1 引擎线程」的替代，但它是**数量下限**不是专属线程：pinned 流占走 worker 时批量 elastic deficit 自动补建，互不挤兑）。**sync 直通（zk_*）退为回归基线 / 单流调试路径**（§7），不再是生产播放通道。

---

## 5. Worker 回收：注册表 + Master 询问

> 两个「格子」的分工：**registry[i]**（worker/线程为键）记线程状态（idle/busy/retiring），供回收决策与空闲集合查询；**slots[s]**（任务执行位为键）记任务/实例绑定，供派发与重派。回收线程动 registry，重派任务动 slots（换线程不换槽）。

- `registry[i]` 一条记录，**该 worker 独占写**（自提交），Master 只读聚合。字段：`state: idle | busy | retiring`、`idle_since_us`、`reclaimable`、`task_ref?`、`class: pinned | elastic`（混杂 init 后必须按任务类统计）、`waiting: bool`（pinned 会话在合法消费等待/暂停中置位，停滞判定排除）。
- 读：Master 每次被事件唤醒或带超时 wait 到点时**询问**注册表，聚合 idle/busy/retiring 计数 + 最老空闲 id（§5.5 调节器输入，原子读 O(1)）。
- 语义：**回收不统一进行**（不做「全部空闲后一起收」）；由 §5.5 调节器按「盈余数量」逐个指定（从最老空闲起）→ 发 `retire` → worker 收尾 → join。「长时间空闲」褪为兜底上限。
- **为何不做「全部线程无任务后统一回收」**：统一回收把「线程数」当整体开关，无法表达「数量下限常驻 + 弹性伸缩」；每 worker 自提交 + Master 询问才能精确表达三态混合需求。

### 5.1 状态同步与唤醒协议

> 注册表只回答「**对方现在是什么状态**」；不回答「**什么时候变了、该叫醒谁**」。后者由事件通道与两处有界等待补齐。

| 通道 | 内容 | 写 | 读 | 语义 |
|---|---|---|---|---|
| **状态格** registry[i] | state / idle_since / task_ref / reclaimable / class / waiting | 该 worker 独占写 | Master 只读聚合 | 「现在是什么」——决策依据 |
| **事件通道**（condvar/信号） | 完工 / 我空闲了 / 可回收 / 派发 / retiring | 任一方 | 另一方 | 「发生了什么、该叫醒谁」 |

- Master **不主动盯格**：worker 完工/空闲时发事件叫醒它，醒后才读格决策。**两处有界等待**：worker 空闲阻塞在自己的 `cv` 等 Master 消息（派发 / retiring / shutdown），**不设超时、不轮询、不自杀**；Master 空闲阻塞在 `master_cv`，带超时 = 距「最早可回收点」的时刻。实现现状：Master 循环为**纯事件**（不设超时），`std.Io.Event.waitTimeout` 已由 `kernel/task.zig` 保证但热路径未用；定时兜底待回收专项时接。
- **回收触发非周期 tick**：`next_check = min(idle_since + idle_timeout)`，只睡到那一刻，**零轮询**（「下个事件必然发生的时刻」的带超时等待，不是周期扫描）。这只是最底层兜底——正确性、时效与数量由 §5.5 调节器随每次事件唤醒 + 临界区即时裁决保证。
- **不回收正在运行的线程**：worker 开工前先置 `busy`，空闲前先置 `idle + idle_since`；Master 只把 `state == idle` 的 **elastic** worker 放进候选，`busy` 与 `pinned` 永不进候选。回收单一所有者 = Master，无「两个回收者抢同一 worker」竞态。**等待原则**：状态驱动（读格 + 信号唤醒），热路径尽量避免 timed wait（无事件即真睡眠）；timed wait 仅低频兜底（停机看门狗、next_check），能力已由 `kernel/task.zig` `waitEventTimeout`（`Io.Event.waitTimeout` + `Clock.awake` = CLOCK_MONOTONIC）保证。
- **派发**：worker 完工 → 写格 idle → 发「空闲」事件；Master 收到后若有排队任务，选任意空闲 worker → 写格 `busy + task_ref` → signal 其 cv。若 submit 时无空闲 worker：未达 max M 且积压 → Master 在事件循环内**同步 spawn** 新 worker 再派。「建多少/何时建」统一由 §5.5 按 deficit 提前建。
- **「完成即领」与「等 cv」是同一模型的省唤醒两步**：worker 完工先无锁 peek 一次是否有排队任务——有则直接写格 busy 继续（省一次 Master→worker 唤醒往返），无则进自己的 cv；Master 此后收事件 → 从 idle 集合取 worker → 写格 + signal。peek 只读位图/游标，O(1)、零分配。**「自领」与「被回收」竞态消解**：peek 自领与 idle 置位用同一把短锁/原子段（Master 读 idle 判回收也走同一临界区），二者互斥，结果唯一：拿到任务 / 进 cv 等被派 / 收 retiring 收尾。保底：同质池无专属保底线程——**回收永不让池线程总数低于 min_floor**。

### 5.2 故障模型：崩溃 / 卡死 / 主控失联

> 首要设计约束：**「Master 事件线程永不阻塞」**。

**层 1 · 崩溃（panic）——正解是「不让 panic 发生」**

- Zig panic 默认 **abort 整进程**，进程内无法安全恢复单线程（可能正持锁 / 写共享态）→ 不做「panic 线程回收」。**解码路径零 panic**：畸形/截断/恶意输入走 error 返回，绝不 `panic` / `unreachable`；结果带 error 回报 Master → 正常回收 worker、上报宿主。
- 落地前 panic 审计结论：35 处生产 `unreachable`/`@panic` **全部可证安全**（穷举完备 / 控制流·分派门控），关键字清单 0 输入可达；另定位并修复 **2 处非关键字的输入可达 panic**——`fmt/als/core.zig` `ra_flag` 保留值 3 → `@enumFromInt` panic（改 error.Corrupt，恶意 m4a ALS 轨可达）、`zkRead` 位深护栏（convert 仅接受 8/16/24/32/64）。剩余可证安全项保留并纳入 fuzz 清单。
- **FATAL 逃生舱**：对**不可预知 / 无法按正常错误归类**的文件，允许任务以 **FATAL error 收尾**——语义是**会话级错误上报**（宿主收 `Event{kind: fatal}` → 跳过该文件 / 重建会话），**不是进程 abort**；且**不做 FFmpeg 无限回退**（可分类错误走现有回退；FATAL = 「别重试」）。它只是错误归类体系最粗一级，进程存活、Master 正常回收 worker。panic 视为**内核 bug** → 保持 abort 语义，由**宿主级重建**兜底（层 3）；防线前移 = 零 panic 纪律 + fuzz 保证。

**层 2 · 卡死——锁纪律消除主因，last-activity 判定 + 放弃兜底**

- 设计上不死锁：模块只读 + 实例私有 → 解码路径几乎零共享锁，共享区仅 registry/簿记（短临界区、单一锁序）。IO 阻塞可断：卡在 `Reader` → `Reader.abort()` 中断（§13.1）。
- 残余长任务 / 真死锁：**判定不是「完成时限 deadline」**（同类任务耗时差异大会误杀慢线程），而是**「长时间无推进」**——worker 每次推进（事件 / PCM / 位置）写槽位 `last_activity` 原子时间戳（一次 store，近零成本）；Master 带超时醒时扫 `stalled = now − last_activity > stall_timeout`。停滞判定**只适用于「应当持续推进却没推进」**：pinned 播放/长流的无推进常是**合法消费等待**（host 暂停、缓冲满暂缓拉帧、seek 间隙），此类置 `waiting=true` 并显式排除。
- 判死后：实例私有 → 放弃即泄漏该实例内存（单次可接受），registry 格复位，新 worker 就地 spawn 顶替。真死锁线程**不能 join（会永久 block Master）、也不能在锁内 cancel（UB）** → **detach**；代价是占一个 OS 线程（锁纪律保证不会普遍发生）。detach ↔ shutdown 一致性：全局共享 **shutdown 原子标志**，detach 线程每轮检查自行收尾返回；`kernel_shutdown` 只 join **可 join** 线程，detach 者留给宿主 `kernel_shutdown_force` 兜底；验收加「detach 后复用一个 OS 线程的压测计数」。

**层 3 · 主控失联——不做「重启 Master」，做「重建整个常驻内核」**

- 首要防护仍是 Master 永不阻塞：不 join 未退出线程、不做解码、不做大分配，临界区只读格 + 短簿记 → 自身低危、不自死锁。事件线程设高调度优先级（RT / 最高 nice 档），保证唤醒及时、不被饿死。
- 兜底看门狗在**宿主侧**（非内核周期心跳）：`kernel_ping(timeout)` 超时查询（宿主主动查）。宿主发现失联 → `kernel_shutdown_force` + `kernel_init` **整库重建**。进程内极限 = 重建常驻内核实例。
- **为什么不用独立心跳 / 统一 deadline**：心跳是周期资源，而扫描本就在 Master 带超时 wait 里做，嵌进去零新增周期成本；统一 deadline 误杀慢线程，用「无推进超时」更准。汇总见下表。

| 故障 | 判定 | 处理 |
|---|---|---|
| panic | 解码路径零 panic（只 error） | error 回报→正常回收；真 panic=bug→abort+宿主重建 |
| IO 卡死 | worker 不回报 | `Reader.abort()` 中断 |
| 死锁/长任务 | `now − last_activity > stall_timeout`（排除 waiting） | 放弃实例 + detach worker + spawn 顶替 |
| Master 失联 | 宿主 `kernel_ping` 超时 | `kernel_shutdown_force` + 整库重建 |

### 5.3 对抗性任务防御（post-MVP 预留）

> 范围：排到 §9 phase 4 之后。首批只落层1（error 纪律）+ 层3（宿主 ping 重建）；普通卡死由层2 兜住已够。未定稿前不写入实现验收清单。

- **黑名单 / 危险等级**：键 = 任务指纹 `{source(path/URL/memory hash), kind, format}`，命中即拦，杜绝同一恶性任务重派。每次故障给该指纹等级 +1 并记冷却，复发升级、达阈值永封并上报宿主；等级决定分派策略（低危照常但冷却期不接同源 / 中危一次性观察 / 高危拒绝 + 上报）。规模=坏任务数、schema 固定 → 通常**无需通用数据库**；倾向自写极轻量并发存储（指纹哈希 → 记录，无锁/原子 + 分片），备选宿主侧持久化、内核只持进程内热表。Master 受理 submit 先查黑名单。
- **难度预留替换**：坏线程替换不能等「现场 spawn」（延迟窗口 = 攻击面）。按任务难度维护**预留水位**（常备少量 idle worker），detach 后**直接取预留顶替**；水位随难度/负载自动伸缩。开放项：黑名单存储最终形态、危险等级阈值 / 冷却时长 / 预留水位系数（真机校准后以常量落库）。

### 5.4 Master 无失败定容簿记

> 担忧：主控可能因「过多任务 / 无法分配 / 无法启动 / 不知怎么分配」自己 panic → 整个内核挂掉，看门狗也难救。解法不是「让主控更健壮地 panic」，而是让主控处于**结构上不可能做危险操作**的位置——对齐 Linux 调度器（`schedule()` 只搬指针不分配、核心对象预分配常驻、满即拒不扩容、O(1) 确定决策、复杂活踢后台）。

- **只做簿记**：解码全在 worker；Master 只做「查槽 + 簿记读写 + 带超时 wait」，worker 崩/坏由 §5.2/§5.3 处理，不伤 Master。
- **一次性预分配定容簿记（no-alloc / no-fail）**：槽位表 / 任务表 / registry / 空闲位图全部**固定容量**（cap = 实例上限），`kernel_init` 一次分配；运行期 Master 关键路径**零堆分配**。
- **满即拒、不扩容**：表满 → `submit` 返回 `InstanceLimit` / 队列满，**绝不扩容**（扩容 = 分配 = 失败点）。「任务过多」变成「拒新任务 + 簿记」的正常路径。
- **启动可能失败 → 非致命**：worker spawn、实例 open、reader 缓冲分配失败 → 回报 error / 记日志（任务排队等空闲 worker），**绝不 panic**。
- **O(1) 确定决策、无递归**：选槽 = 固定空闲位图 / 游标最低优先；`next_check` = 简单算术。
- **复杂活踢后台（join 不在其列）**：`join` 是对已返回线程的近零阻塞 reap，且**必须由 Master 事件线程执行**；踢后台的只有离线重活（黑名单持久化、预留水位重算、跨会话指标聚合）。结果：Master 只剩「位图查槽 + 簿记读写 + 带超时 wait」，结构上不可能失败；worker 批量爆炸时也只是「表满 → 拒任务」。

### 5.5 目标容量调节器

> 缘起：纯事件+超时驱动有盲区——(a) 空闲 worker 可能滞留到 `idle_timeout`（长期占 OS 线程/栈）；(b) 创建只在「无空闲且积压」时追需求，「建多少 / 收多少」无量化依据。解法：确定性 O(1) 目标容量调节器，正确性挂**每次事件唤醒 + §5.1 临界区即时裁决**，`next_check` 降为兜底。

**混杂 init 是根因**：一批同类短任务确实同时完工、事件成片到达（Master-Async 最擅长的波形）；真正难点是**允许 eager / lazy / hybrid 混杂**——播放长流的结束由宿主任意驱动（暂停/切歌/seek/播完）、与其它任务**不同步**，其完工不是「容量信号」只是释放一个 worker。长短混进同一 busy/idle 统计会让长流一直占 busy 却不可收，长流结束又伪装成「空闲波」→ **先按任务类分统计，再算容量**。

**输入**（Master 每唤醒 O(1) 聚合，全原子读 / 位图计数）：registry 每格带 `class`，回收候选只从 elastic idle 取；聚合 `pinned` / `elastic_idle` / `elastic_busy` / `retiring` 计数、最老 `idle_since`、队列深 `backlog_elastic`、每类预估 `avg_service`。

**目标容量**（elastic 走调节器，pinned 走宿主界定的并发流上限）

- `elastic_busy = busy − pinned`；`deficit = C_elastic − (elastic_idle + elastic_busy)`
- `C_elastic = clamp(elastic_busy + ceil(backlog_elastic / load_factor), 0, max_cap_elastic)`
- `surplus = elastic_idle − spare`（`spare` = 预留安全垫 §5.3；首批可为 0）
- `pinned ≤ max_streams`；`total = pinned + elastic_idle + elastic_busy ≥ min_floor`（回收不跌破）
- **总量定容**：`pinned + elastic ≤ S`，`S = max_streams + max_cap_elastic`——`kernel_init` 定容表 / 槽位表 / 护栏按 S 预分配（表满即拒返回 `InstanceLimit`）。`max_streams` 由宿主并发播放承诺决定，`max_cap_elastic` 覆盖 128 路批量，二者在 cfg 里独立可调。
- **class 随任务变**：elastic worker 被派成播放/长流 → 升 pinned（受 max_streams 约束）；流结束回落 elastic idle。pinned 完工只释放 worker，不当作 elastic 容量信号。

**决策（临界区 / 每唤醒即时执行，不带超时）**

- **创建**：`deficit > 建水位` 且未达 max_cap_elastic → 就地 spawn `min(deficit, 建步长)` 个 elastic。**提前建**（供应领先需求），不被动等积压追需求。
- **回收**：`surplus > 收水位` → 最老空闲 elastic `min(surplus, 收步长)` 个标 `retiring`。弹性波次完工（done 成片到达）时在同临界区即时裁决、整批回落，不等超时；混杂态下 pinned 长流继续跑，其 worker 不因 elastic 空闲被误收。
- **滞后死区**：`收水位 ≤ C_elastic ≤ 建水位` 内不动作，防「建一个收一个」抖振；每事件轮至多建/收「步长」个。常量 `load_factor` / `spare` / 双水位 / 步长 / `max_streams` 真机校准后以常量落库（§6.1 式）。
- 与 §5.1 关系（不推翻，只升级裁决）：worker 仍自提交 idle + 先 peek 自领；Master 裁决从「再派 or retiring(等超时)」扩为「再派 or 就地 retiring（surplus>阈值）or 进 cv」；回收所有者仍只有 Master，worker 仍不自建、不自杀。首批带最简常数版（保守初值），真机基准后替换常量。

---

## 6. 线程 init 与回收归 Master 管

- **init**：`kernel_init(cfg)` 按 `cfg.eager` 同步建 Master 事件线程 + `min_floor` 个同质 worker（否则懒就绪，首任务才补建）；hybrid 扩容决策在事件线程内做，`spawn` 就地、失败不 panic。
- **回收（worker 不自杀）**：Master 询问注册表 → 决定回收 → 通知该 worker `retiring` → worker 完成当前实例收尾后**从线程函数返回**（而非自行 `exit`）并自报已返回 → Master reap 并回收其格。**线程内存**：每 worker 栈/上下文生命周期归 Master 簿记；实例内存归各 fmt/Decoder（allocator = c_allocator），即收即放。

### 6.1 任务提交面与句柄（草案）

- `Task { id: u64, kind: decode|transcode|metadata|stream, format?, source }`；`Source = union { path, memory, store: SegStoreHandle }`；`Handle = u64`（Master 簿记表键：task_id → {state, worker_id, instance, event_seq}）。
- 宿主 `submit(Task) → Handle`（非阻塞；超 cap 返回 `InstanceLimit`）；Master 完工 → 经 wait_event 推 `Event{ handle, kind: done|error|fatal }`，宿主 `wait` 阻塞收事件。`fatal` = 不可预知输入 → 会话级收尾（宿主跳过文件/重建，内核不 abort、不无限回退 FFmpeg）。
- 宿主可 `cancel(Handle)`（仅未开工/排队态）；已开工由 worker 经 `Reader.abort` 中断（§13.1）。
- 短任务完工即领；**`kind=stream`（播放/长流）= 会话**：句柄常驻、pinned worker 1:1、PCM 经 ring 直推宿主（不经 Master 逐帧），seek/cancel/pause 凭句柄（§6.3）。

### 6.2 worker 槽位表与任务重派（固定槽位 · 线程可换）

> 解码无 checkpoint，无法断点续跑 → **短任务 = 从头重跑；流式播放卡死 = 会话级故障**（切歌 / 重建，不重跑）。

- 常驻 `slots[0..S]`（S = 池容量），槽位 = 任务执行位，**槽位与 OS 线程解耦**：槽位簿记 `{task_ref, instance, epoch}` 由 Master 写；线程挂槽执行，线程坏则**换线程不换槽**。重派只改 `slot.task_ref` 绑定，不搬解码状态；槽位容量即并发上限。
- **一致性**：线程开工前 Master 先写 `slot.task_ref + epoch`，再写该线程 registry `busy`，worker 读到 `busy` 才动实例；收尾时 worker 先写 registry `idle/retiring` 并**清自身 slot 引用**再进 cv / 返回，Master 见 `idle` 才把 slot 视为可再派或可回收。任一时刻「某 slot 有实例在跑」⇔「其线程 registry == busy」。
- **卡死重派流程**：worker 停滞（`now − last_activity > stall_timeout`；pinned 流须先排除 waiting/暂停静默）→ 解绑 slot、标槽故障 → 任务分流（短任务重新入队，Master 按 §5.5 deficit 指派/spawn 新线程**从头重跑**；流式播放拆会话级故障 §6.3）→ 旧线程 abort 唤醒可 join 则 join，否则 detach → 补线程就地 spawn 挂到该 slot（预留池为 post-MVP 备选）。
- 「立刻强制回收 panic 线程」的现实化表述：真 panic（段错误/abort）= 整进程崩溃，无回收窗口 → 宿主重建；进程内能「立刻回收」的只有挂死（hang）线程：标记退役 → abort 唤醒 → join；不可 join 则 detach → 槽位换线程。不采用锁内信号级取消（UB，毁共享态）。

### 6.3 流式会话（播放迁池）

> 决定：生产播放 = 池内**长流会话**（pinned worker 1:1）；`zk_*` sync 直通退为回归 / 调试路径。submit→done 事件模型服务不了实时播放，故补会话级流式路径。

- **生命周期**：`open_stream(source, fmt_hint?) → Handle` → Master 从 elastic idle 取 worker（不足则按 §5.5 spawn，class 升 pinned）→ worker probe+open 实例 → playing。存活期该 worker `class=pinned`、不入回收候选、不参与 elastic 伸缩。
- **帧通路（不绕 Master）**：worker 解码 → **宿主侧 ring buffer 直推**（C 壳管线消费，沿用现 wait_event 推/ring 语义）；Master 只在会话边界（open / seek / cancel / error / ended）经手，**逐块不触发 Master 事件**——批量风暴不会给播放引入抖动。
- **控制**：seek / pause / resume / cancel 凭 Handle；已开工中断经 `Reader.abort()`；`paused` / 缓冲满暂缓置 `waiting=true`，停滞判定排除。
- **会话级故障**：pinned 流卡死 = 会话故障 → 收尾句柄 → 宿主收 error/ended → 切歌/重建，不重跑解码；真退出（挂死）走 §5.2 层2 detach 路径。
- **容量归属**：pinned 计入 total（≤ S），不计入 elastic；`max_streams` = 宿主并发播放承诺，超限 `open_stream` 拒绝；会话结束 worker 回落 elastic idle。
- **首批节奏**：先支持 `max_streams = 1`（单播放会话）+ 并发批量，验证互不干扰后放开。**实时约束**：事件线程设高调度优先级，保证会话边界控制（seek/cancel）不被批量簿记延迟；ring 生产/消费在 worker↔宿主直接完成，Master 不在逐帧路径上。

---

## 7. 同步直通 vs Async 主干的取舍

| 路径 | 结构 | 用途 |
|---|---|---|
| **sync 直通** | 保留 `zk_decoder_open/read/seek_ms/position_ms/close`，调用线程同步驱动 1 实例 | 回归基线、单流调试、对照测试（**非生产播放通道**；播放走 §6.3） |
| **async 主干** | Master + Pool 提交面（新增 `zk_submit / zk_open_stream / …` FFI） | 批量/128 路异构任务 + 流式播放会话 |

sync 直通等价「每路一次同步调用 = 一个独立解码会话」，与 FFmpeg per-context 思路一致（**EraAudio 相对 FFmpeg 的对称**）；async 主干才能「单主控同时执行不同任务」。二者共享 Module/Instance 层，不重复实现解码。

---

## 8. 文档间引用（更新或新建时核对）

- `docs/audio-kernel-zig.md` §8.4（三层模型/不变量）、§8.4.1（A/Sync 语义、调度规则）、§8.4.2（优先子项 ①–④）、§16.1（线程不变量——**待本设计落地时修订**）、§19 Phase G。
- `docs/archive/engine-master-worker-scheduling.md`（调度语义说明，本文件取代其「线程模型」章；保留 §2.2/§2.3/§2.4 有效）；`docs/architecture.md` §9 引擎/线程现状（「1 会话 1 引擎线程」——落地后更新为常驻内核描述）。
- `kernel/engine.zig` 头注释、`kernel/io.zig`（callback 形态）、`kernel/decoder.zig`（Decoder/Module 收敛点）、`app/core/audio-engine/build.zig`（静态库入口挂载点）。

---

## 9. 落地顺序（建议；尚未定稿）

> 能力扩张接线（2026-09-22）：本设计剩余接线/增强项已收进 [`audio-kernel-expansion-plan.md`](audio-kernel-expansion-plan.md) **§6 方向⑤ A/Sync 执行模型加强**（AS1–AS7：结构化 `zk_submit` / 长流池化收尾 / 容量调节器 / 调度增强 / 容错 / 可观测 / 压测），作为 Phase H 的一部分排期；本节仍为架构与明细权威。

1. `decoder.open()` 的硬编码 switch 收敛为 `Module` 描述符表 + Registry 簿记（纯结构不改线程；`zig build test` 全绿为准），**验收含 panic 审计**（fmt/* 逐处 `unreachable`/`@panic` 改 error）。
2. 引入 `kernel_init/shutdown` 与 Master 事件线程 + Pool（播放档 `cfg.eager=true`、min_floor=1；批量/单发档懒就绪），事件通道复刻 wait_event 推模式；旧 zk_* 直通保留对照。**落地即定**：worker/Master 各持自己的 `std.Io.Threaded`、`Reader.io` 参数化、`SpawnConfig.stack_size` 显式设；shutdown 置共享标志、join 可 join 者。
3. **单播放会话迁池**（§6.3，`max_streams=1`）：`open_stream` 会话 + pinned 记账 + ring 直推 + `waiting` 停滞排除——替换 C 壳「1 会话 1 引擎线程」播放路径，sync 直通转回归对照。
4. hybrid：**§5.5 目标容量调节器**（elastic 伸缩 + min_floor 总量下限 + 双水位 + 步长 + 滞后死区；定容 S = max_streams + max_cap_elastic）+ worker 状态注册表 + 空闲回收 + 动态新建。
5. 接入 scanner 批量 tag（**已完成**：内核 `zk_metadata_*` 直桥 scanner，probe-only 覆盖全部可解析标签格式，并发按 scanner 指标协商）。**待办**：128 路批量 tag 压测 + **播放 + 批量混杂压测**（pinned 不被批量干扰、批量风暴不引入播放抖动）。§5.3 黑名单/危险等级/难度预留为 post-MVP。

> 每步均需 `zig build test`（ReleaseFast 全量）+ 引擎 ctest 无回归后进下一阶段。**启动门禁**：每引入线程的一步（②③）加测**冷启动指令→首帧 wall**（headline）与**热启动 open_stream→首帧 wall**——两者均须快于 FFmpeg 对应口径；`kernel_init` 就绪时间作分解明细。

**实施状态速记（2026-09-09）**：① 完成（registry.zig + decoder 表驱动 + panic 审计）；② 内部打磨完成（runtime.zig：Master 停机/懒就绪协调 + 同质 worker + 完成即领 + 大 batch 排空；worker 状态注册表接入、弹性扩容骨架；接缝加固含 128 路混合格式并发实例隔离零 panic）；③ 流式会话落 `kernel/session.zig`（长流分块串行解码 + seek + 会话故障 error/fatal，分块 == 一次性验证）；宿主入口面落 `kernel/khost.zig`（init/submit/shutdown、cap 满即拒、关键路径零分配）；另有 `WorkerTable` / `SlotTable` / `task.zig`（done|error|fatal + 保证的 timed wait `waitEventTimeout`）/ `Reader.io` 参数化 / zkRead 位深护栏。接入侧 `zk_engine_init/shutdown/decode_once` + 流式 `zk_engine_open/read/seek_ms/position_ms/close` 已开第一刀（`kernel_bridge.h` 加法式，C 侧 `test_engine_pool` == sync 逐样本）；播放迁池 S1（`native_decoder` 解码源换流式 seam，`ARCHOERA_ERA_POOL` 门控默认关，headless A/B 逐位 + 失败语义对齐）。**遗留**：§5.5 完整回收/调节器（教训：Master join 须在锁外，曾定位持锁 join 旧线程死锁）、ring 直推 / worker 亲和 / waiting 停滞排除、scanner 128 路批量接入、冷/热启动 wall 基准落表、Windows/MSVC 链接验证（归 CI）。

---

## 10. 术语速查

| 术语 | 含义 |
|---|---|
| Master（主控） | 大师型单点：线程生命周期与任务派发均由 **Master async 事件线程独占执行**（§3.1） |
| 目标容量调节器 | 先按 `class: pinned\|elastic` 分统计，再对 elastic 算 `C_elastic` + 双水位滞后 + 步长；每唤醒/临界区即时裁决，超时仅兜底（§5.5） |
| Pool（调度池） | M 条 Sync worker（OS 线程，**同质可互换**）；短任务完成即领 / 长流 pinned 会话 1:1 |
| Registry（模块注册表） | 只读 Module 能力表 + 实例簿记（cap/护栏）；probe+open 在 worker 侧 |
| 流式会话 | 播放/长流的池内形态：pinned worker 1:1、ring 直推宿主、seek/cancel 凭句柄、max_streams 上限（§6.3） |
| worker 状态注册表 | `registry[i]` 每 worker 一格（线程键），worker 自写、Master 读（§5） |
| worker 槽位表 | `slots[s]` 固定任务位（任务键），线程可换；管派发/重派（§6.2） |
| last-activity 停滞判定 | worker 推进时写槽位时间戳；`now − last_activity > stall_timeout` 判卡死（非完成时限，§5.2 层2） |
| Master 无失败定容簿记 | 定容预分配、零堆分配、满即拒、O(1) 决策、重活踢后台——结构上不 panic（§5.4） |
| 分工锚点 | 可能失败/panic/卡死的活交给 worker；Master 只做不会失败的最小簿记；spawn 归 Master、失败非致命 |
| eager / lazy / hybrid | 数量下限常驻 / 实例即开即关 / 动态伸缩（同质池，eager = min_floor 非专属线程） |
| min_floor / max_streams / max_cap_elastic | 池线程总数下限 / 播放长流并发上限 / 弹性批量上限；`S = max_streams + max_cap_elastic` |
| 完成即领（统一模型） | 完工先无锁 peek 一次：有排队即自领（省唤醒），无则进 cv 等派发/回收（§5.1） |
| 热切换 / 完全空闲边界 | worker↔任务绑定运行至完成；换任务唯一安全窗口 = worker 完全空闲的派发点（§2.1） |

---

> 本文件为设计定稿；动工前需同步修订 `docs/audio-kernel-zig.md` §16.1 与 `kernel/engine.zig` 头注释（§2.1），并在 `docs/architecture.md` 落地后更新引擎线程现状描述（§8）。
