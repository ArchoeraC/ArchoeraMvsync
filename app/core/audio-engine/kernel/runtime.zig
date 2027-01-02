// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

//! 常驻内核 runtime：Master 停机/懒就绪协调 + 同质 worker 池（docs/archive/engine-master-pool-design.md §9 ②）
//!
//! 范围（用户定 2026-09-09：先完整修好内部、测试层可测，不接生产线）：
//!   - `init(cfg)`：bootstrap 同步建 Master 事件线程；`min_workers>0` 同时建对应个
//!     同质 worker（播放档 eager），`min_workers=0` 为懒就绪（§3 启动预算：首个任务由
//!     **Master 事件线程** spawn——§3.1 能力 A：线程创建执行者 = Master async）；
//!   - worker：阻塞在自身 cv 等任务（完成即领），**不自建、不自杀**；
//!   - **弹性扩容（§5.5 骨架）**：backlog 压 worker 时 Master 补建至 `max_workers`（cap），
//!     低负载不扩；worker 状态注册表（tables.WorkerTable）接入：开工 busy/完工 idle 单写自格，
//!     Master/测试 `summarize` 读状态；
//!   - Master：等待「需要补 worker」/「停机」信号；停机时置 worker_shutdown + broadcast，
//!     驱动 worker 收尾；生命周期所有者 = Master；
//!   - `shutdown()`：请求 → join Master → join 全部可 join worker（先排空队列）。
//!
//! 原语（§3 Zig 0.16）：`std.Io` 的 Mutex/Condition *Uncancelable 变体（无取消点）；
//! io 暂取 `Io.Threaded.global_single_threaded`（futex 进程内安全）。每线程独立 Io 由
//! 使用方经 `decoder.openWithIo` 传入（Reader.io 已参数化，io.zig `openPathWith`）。
//! 任务切换只在完全空闲边界（§2.1 run-to-completion）。
//!
//! §5.5 目标容量调节器（完整化）：`desired = min(running + ceil(backlog/load_factor) + spare,
//! max_workers)`；排空回落 = `max(min_workers, min(并发达峰, max_workers))` + 滞后死区
//! `keep_watermark` + 收步长 `shrink_step`；`grow_step` 限每事件扩建；`idle_timeout_ns>0`
//! 时空闲 elastic 超时降容（retiring + 锁外 join 复用槽）。**默认常量复刻既有 F1 纯事件
//! 行为**（load_factor=1 / spare=0 / 步长=0 / 死区=0 / idle=0），新能力按需显式开启。
//!
//! §5.2 层2 停滞兜底（`cfg.stall_timeout_ns > 0` 才启用，默认关 = 行为与纯事件版完全一致）：
//!   - worker 开工写 `started_ns[id]`（单调 ns），完工清零；
//!   - Master 空闲改为带超时 wait（`master_event` + `waitTimeout`，§5.1「零轮询」），超时到点
//!     做停滞扫描：busy 且开工超时的 worker → 判停滞 → **detach 线程句柄**（停机跳过其 join，
//!     绝不 join 卡死线程）+ 复位其 reg/started/inflight + `stall_count` 计数；卡死（永不返）
//!     的槽持续退役（遗留 OS 线程数 = detach 数，单次可接受并文档化）。
//!   - 被放弃 worker 若任务自返（如 stop 标志任务）：走 workerMain 停滞分支，只销毁自取节点、
//!     置 exited 即退，**不再写任何共享簿记**（Master 已代为收尾）；`shutdown` 对停滞 worker
//!     有界等待其退出，真卡死（永不返）不阻塞、留给宿主 `kernel_shutdown_force` 兜底。
//! F3（槽位容量恢复，2026-09-09）：停滞线程若随后自返（置 `exited[id]`），Master 在超时
//! 兜底 tick（`respawnRetired`）与 `appendWorker` 复用扫描中把该槽**重新拉起**：新线程覆写
//! 已 detach 句柄（**绝不 join**）、复位 reg/stalled/exited/started_ns，池恢复满编；真正卡死
//! （永不退出）的槽仍退役。公开 `busyCount()` 记账在役（reg busy）worker 数。
//! F1（hybrid 纯事件回落，2026-09-09）：worker 完工把 `inflight` 减到 0（排空）后向 Master
//! 发回收事件（唯一回收触发，正确性不依赖定时器）。Master `maybeReclaim` 只在此刻评估：
//! 目标容量 `target = max(min_workers, min(本波并发达峰, max_workers))`——**并发达峰**而非
//! 队列深度（波次真实需要的并行度；微小任务风暴即使排起长队，同时 busy 的 worker 峰值也低
//! → 排空后回落；真需要 N 路并行才保留 N）。盈余（服役数 > target）→ 对**最老空闲的**
//! worker 置 `retire[id]` 并广播唤醒；worker 在空闲边界执行 Master 命令：二次确认队列仍空
//! 后置 `retiring`/`exited` 即退（不自杀）。**防 churn**：被 retire 标记的 worker 若因新队列
//! 转忙则自清 retire（重新有用），Master 只在下个排空事件重估；退役只在排空（无任务在途）
//! 后发起 → 波次中途绝无退出→再扩容抖动。退役槽复用：`retire && exited` 锁外 join 后覆写
//! 句柄（绝不持锁 join）；`stalled && exited` 已 detach 绝不 join。`active`（原子）记账
//! 「可服役」worker 数（非 `workers.items.len`——该表从不收缩，含退役/停滞槽），submit 增长
//! 与回收判断都按它读一致容量；stall_timeout_ns==0 且无退役场景时行为与既往字节一致。

const std = @import("std");
const Thread = std.Thread;
const Io = std.Io;
const tables = @import("tables.zig");
const era_log = @import("log.zig");
const runtime_support = @import("runtime_support.zig");
const reclaimBudget = runtime_support.reclaimBudget;
const node_pool_cap = runtime_support.node_pool_cap;
const waitEventTimeout = runtime_support.waitEventTimeout;
const ioSleep = runtime_support.ioSleep;

/// runtime 配置
pub const Cfg = struct {
    /// 引导期同步建的 worker 数（>0 = eager；0 = 懒就绪，首任务由 Master spawn）
    min_workers: u16 = 1,
    /// worker 数量上限（定容；§5.4 cap，registry 表容量按此预分配）
    max_workers: u16 = 64,
    /// 每 worker 栈大小（显式设——m4a Debug 曾有约 60MB 栈帧史，勿信默认值）
    stack_size: usize = 16 * 1024 * 1024,
    /// 停滞判定阈值（§5.2 层2）：busy worker 开工超过该时长未完工 → 判停滞并 detach。
    /// 0 = 关闭（默认）：Master 保持纯事件 Condition 等待、零定时器，行为与既往完全一致。
    stall_timeout_ns: u64 = 0,

    // ---- §5.5 目标容量调节器常量（默认与既有 F1 纯事件行为逐字节兼容）----
    /// 排队任务 → 弹性需求折算：每 `load_factor` 个积压需要 1 个 worker（0/1 = 一对一）
    load_factor: u16 = 1,
    /// 预留安全垫（§5.3；空闲 elastic 保留数，提前建供应领先需求）。0 = 不留
    spare: u16 = 0,
    /// 建步长：每事件（submit 补建轮）至多新建数；0 = 不限（既有一次性补建）
    grow_step: u16 = 0,
    /// 收步长：每事件至多标 retire 数；0 = 不限（既有整波回落）
    shrink_step: u16 = 0,
    /// 滞后死区上水位：`serving > target + keep_watermark` 才回收，防「建一个收一个」抖振。
    /// 0 = 无死区（既有行为）
    keep_watermark: u16 = 0,
    /// 空闲回收降容（§5.1 next_check / §5.5 兜底）：>0 时 Master 带超时唤醒，
    /// 空闲 elastic worker 闲置超过该时长且在役数 > min_workers → 标 retiring 收尾。
    /// 0 = 关闭（默认）：纯事件、零定时器，回收仍由排空事件触发（既有行为）。
    idle_timeout_ns: u64 = 0,
    /// 测试/故障注入：第 N 次线程 spawn 尝试（1 起计，含 Master）失败为
    /// error.SystemResources。0 = 关闭（默认，不影响生产路径）。用于确定性验证
    /// 初始化回滚、复用槽 spawn 失败留空槽等清理语义。
    fault_spawn_fail_at: usize = 0,
    /// 已接收任务（排队+在途）上限（定容队列；满即拒绝，不产生完成事件）。
    /// 默认 4096；Host 按 cap_tasks + max_streams + 余量 传入，保证已接收会话的
    /// 收尾步骤（read/seek/close）在任务槽占满时仍能入队。
    cap_jobs: usize = 4096,
    /// M3 运行期限（0 = 关闭）：开工超过该时长先发一次合作式取消并进入宽限期。
    run_timeout_ns: u64 = 0,
    /// M3 取消宽限期（0 = 不自动升级；与 run_timeout_ns 配合 L2→L3）。
    cancel_grace_ns: u64 = 0,
    /// 可注入单调时钟（§6）：默认 `.awake` 真实时钟；测试可注入虚拟时钟。
    clock: runtime_support.Clock = .{ .ctx = null, .now_ns = &realNowNs },
};

/// 默认单调时钟：`.awake`（系统挂起期间不累计执行预算）。
pub fn realNowNs(_: ?*anyopaque) u64 {
    return @intCast(Io.Timestamp.now(Io.Threaded.global_single_threaded.io(), .awake).nanoseconds);
}

/// 任务未执行即终结的原因（§4.2 内部终态映射：资源失败 → IO 失败；主动中止 → Aborted）。
pub const Cause = tables.Cause;

/// 任务（phase ② 通用可执行体；Task/句柄层见 kernel/task.zig，测试与批任务用）
/// `fail` 是「已接收但未运行」的失败通知能力；null 表示旧 Job 无失败通知能力，
/// 仅在确认存在可持续服务的执行者时才允许接收（不能把普通 run 当成失败通知）。
pub const Job = tables.Job;

/// 专属绑定令牌（BindingKey = (PoolKey, slot, generation, bind_seq)）：
/// 旧会话的 release 对新绑定无效；完整键含池代际与槽代际，不只裸槽号。
pub const PinnedBinding = tables.BindingKey;

/// AS6：内核池可观测聚合快照（`stats()` 单次只读返回；字段语义见该函数）。
pub const Stats = struct {
    active: usize = 0,
    running: usize = 0,
    idle: usize = 0,
    pinned: usize = 0,
    inflight: usize = 0,
    stall_count: usize = 0,
    spawn_count: usize = 0,
    spawn_failed_count: usize = 0,
};

const Node = struct {
    key: tables.TaskKey = .{},
    job: Job,
    next: ?*Node = null,
};

var pool_epoch_seq = std.atomic.Value(u64).init(1);
var binding_seq = std.atomic.Value(u64).init(1);

pub const Runtime = struct {
    allocator: std.mem.Allocator,
    io: Io,
    cfg: Cfg,

    // ---- 任务队列（worker 自取；完成即领）----
    mutex: Io.Mutex = .init,
    queue_head: ?*Node = null,
    queue_tail: ?*Node = null,
    jobs_avail: Io.Condition = .init,
    /// 在途任务计数（submit +1，worker 跑完 -1；waitIdle 用）
    inflight: usize = 0,
    idle_cv: Io.Condition = .init,
    // 已逻辑结算但锁外失败回调仍持有 ctx 的任务。
    delivering: usize = 0,
    /// 任务节点自由表（P3 实例内存池）：worker 完工把节点归还而非销毁，submit 优先复用，
    /// 消除「每任务一次 malloc/free」——128 并发流式播放/批量 tag 每 chunk 一次的抖动。
    /// 容量有界 `node_pool_cap`，超出销毁。**与任务队列同一 mutex 保护**（acquire/release
    /// 均在已持锁的 submit / worker 收尾临界区内），不引入新的同步原语。
    free_nodes: ?*Node = null,
    free_count: usize = 0,

    // ---- Master 协调 ----
    master_mutex: Io.Mutex = .init,
    master_cv: Io.Condition = .init,
    shutdown_requested: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// 请 Master 补建 worker（submit 在积压 > 现 worker 数时置位）
    need_worker: bool = false,
    /// 请 Master 评估回收（worker 完工把 inflight 减到 0 = 排空事件时置位；唯一回收触发）。
    /// 与 need_worker 同受 master_mutex 保护、由 Master 消费清零。
    need_reclaim: bool = false,
    /// 隔离/退役槽旧线程已退出 → 请 Master 补位回收（§5.2/§7.2）。
    need_respawn: bool = false,
    /// Master 驱动 worker 退出（置位后 worker 收尾返回）
    worker_shutdown: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    /// 四个分离对象（docs/eraaudio-runtime-v2.md §3.1）：slots=WorkerSlot，
    /// controls=WorkerControl，mailboxes=WorkerMailbox，reg.entries=WorkerState。
    slots: []tables.WorkerSlot = &.{},
    controls: []tables.WorkerControl = &.{},
    mailboxes: []tables.WorkerMailbox = &.{},
    /// 已启用槽位高水位（取代 workers.items.len；槽表定容）。
    slot_count: usize = 0,
    /// spawn 尝试计数（含失败；fault_spawn_fail_at 注入用）。
    spawn_attempts: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    master: ?Thread = null,

    /// worker 状态注册表（§5：每 worker 一格、单写者；Master 只读聚合）。
    /// 容量 = cfg.max_workers，init 定容预分配（§5.4 no-alloc）。
    reg: tables.WorkerTable = .{ .entries = &.{} },

    /// 可服役（在役）worker 计数：线程活着且未停滞/未 exited（含已标 retire 但尚未退出的
    /// worker——它们仍是真实容量，新队列来了会留下服役）。退役 -1（worker 实际退出）、
    /// 复用/新建 +1（Master）；停滞撤销 -1、停滞槽 respawn +1。submit 增长与 maybeReclaim
    /// 都按它判断容量（slot_count 含退役/停滞槽，不能用）。
    active: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    /// 当前并发在跑任务数（worker 开工 +1 / 完工 -1；== 服役中 busy worker 数，run-to-completion）。
    /// 与 `inflight`（排队+在途）互补；全在 mutex 内维护。停滞 abandon 也 -1。
    running: usize = 0,
    /// 其中 pinned（长流专属）任务的在途/在跑计数；全局队列容量裁决须扣除它们
    /// （全局目标 = running_global + ceil(queue_global/load_factor) + spare）。
    /// 原子以便 submit 热路径无锁读取；写入仍在 mutex 内。
    pinned_inflight: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    pinned_running: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    /// 当前 pinned 槽数（原子镜像；acquirePinned/releasePinned/停滞退役维护）。
    pinned_slots: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    /// 本波并发达峰：worker 开工时 `running > busy_peak` 则更新；排空后 maybeReclaim 读后清零
    /// （新波次开始）。target 的容量依据（用户定 2026-09-09：峰值=实际并发度，非队列深度）。
    busy_peak: usize = 0,
    /// 停滞放弃计数（测试/可观测）。
    stall_count: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    /// spawn/respawn 失败计数（测试/可观测；真失败（OOM/线程配额/cap）才允许出现，且不得风暴）。
    spawn_failed_count: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    /// 累计成功创建的 worker 线程数（append 新格 + 复用槽 respawn）。压测里若远超「首波
    /// 扩容 + 复用」的量级 → churn（波波重建）复现，据此断言有界。
    spawn_count: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),
    /// Master 带超时兜底唤醒 latch（§5.1：`waitTimeout` + set/reset）。仅
    /// `stall_timeout_ns>0` 时被等待；只有 Master 线程 wait/reset。
    master_event: Io.Event = .unset,

    /// 池代际（PoolKey）：每次新建 Runtime 单调递增，零保留无效。
    pool_epoch: u64 = 1,
    /// 任务记录序号（TaskKey 使用；单调非零）。
    task_seq: std.atomic.Value(u64) = std.atomic.Value(u64).init(1),
    /// 事件序列（§6）：生产者在协调锁下递增；Master 据此确认唤醒不丢。
    event_seq: u64 = 0,
    /// 当前执行任务的合作式取消钩子（仅 Worker 写；Master 在锁内取快照、锁外调用一次）。
    run_cancel_fn: []?*const fn (ctx: *anyopaque) void = &.{},
    run_cancel_ctx: []?*anyopaque = &.{},
    /// 取消钩子正在锁外执行：Worker 必须等回调返回后才发布终态/释放调用方上下文。
    cancel_calling: []bool = &.{},
    /// 停机后仍有隔离线程持有 Runtime 引用：deinit 必须延迟/放弃释放（§7.3）。
    deinit_deferred: bool = false,
    /// 正在创建中的全局替补数（不算真实服务能力；用于「无执行者但有创建在途」判定）。
    starting_global: usize = 0,
    /// 保守预留：拒绝「占满最后全局执行者」的绑定后，至少保留的全局可服务线程数。
    global_reserve: usize = 0,

    /// M6：空闲序号（mutex 内递增；关闭空闲超时监管时不读时钟，仅靠序号排序「最老空闲」）。
    idle_seq: u64 = 0,
    /// M6：回收请求合并 latch（同一波内多个 Worker 排空只通知 Master 一次）。
    reclaim_pending: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    /// 生成新任务身份（TaskKey：池代际 + 槽位 + 单调序号，零保留无效）。
    pub fn nextTaskKey(self: *Runtime, slot: usize) tables.TaskKey {
        const seq = self.task_seq.fetchAdd(1, .monotonic);
        return .{
            .pool_epoch = self.pool_epoch,
            .task_slot = @intCast(slot),
            .sequence = if (seq == 0) self.task_seq.fetchAdd(1, .monotonic) else seq,
        };
    }

    /// 槽控制序号递增（撤销/退役/停机控制位改变时调用）。
    pub fn noteEventForTest(self: *Runtime) void {
        self.noteEvent();
    }

    /// Worker/提交侧在锁外通知 Master：期限变化或隔离退出需要重算/补位（§6）。
    fn wakeMasterTimed(self: *Runtime) void {
        if (!self.hasTimedTick()) return;
        self.master_mutex.lockUncancelable(self.io);
        if (!self.shutdown_requested.load(.acquire)) self.noteEvent();
        self.master_mutex.unlock(self.io);
        Io.Condition.broadcast(&self.master_cv, self.io);
        Io.Event.set(&self.master_event, self.io);
    }

    fn wakeMasterRespawn(self: *Runtime) void {
        self.master_mutex.lockUncancelable(self.io);
        if (!self.shutdown_requested.load(.acquire)) {
            self.need_respawn = true;
            self.noteEvent();
        }
        self.master_mutex.unlock(self.io);
        Io.Condition.broadcast(&self.master_cv, self.io);
        if (self.hasTimedTick()) Io.Event.set(&self.master_event, self.io);
    }

    fn noteEvent(self: *Runtime) void {
        self.event_seq +%= 1;
        if (self.event_seq == 0) self.event_seq = 1;
    }

    pub fn eventSeq(self: *Runtime) u64 {
        self.master_mutex.lockUncancelable(self.io);
        defer self.master_mutex.unlock(self.io);
        return self.event_seq;
    }

    fn bumpControl(self: *Runtime, id: usize) void {
        const c = &self.controls[id];
        c.command_seq +%= 1;
        if (c.command_seq == 0) c.command_seq = 1;
    }

    /// 原子计数饱和减 `n`（单次 RMW；不足时保持 0）。
    inline fn satSubN(v: *std.atomic.Value(usize), n: usize) void {
        const prev = v.fetchSub(n, .monotonic);
        if (prev < n) _ = v.fetchAdd(n - prev, .monotonic);
    }

    /// 原子计数饱和减一（单次 RMW；0 时保持 0）。
    inline fn satSub(v: *std.atomic.Value(usize)) void {
        satSubN(v, 1);
    }

    /// 取下一个空闲序号（调用方持 mutex；仅关闭空闲超时监管时使用，不读时钟）。
    fn nextIdleOrderLocked(self: *Runtime) u64 {
        self.idle_seq +%= 1;
        if (self.idle_seq == 0) self.idle_seq = 1;
        return self.idle_seq;
    }

    /// 记录进入空闲（M6：关闭空闲超时监管时不读时钟；仅用序号排序最老空闲）。
    fn markIdleLocked(self: *Runtime, id: usize) void {
        const me = &self.reg.entries[id];
        if (self.cfg.idle_timeout_ns > 0) {
            me.beginIdle(self.nowUs());
        } else {
            me.beginIdleOrder(self.nextIdleOrderLocked());
        }
    }

    /// 锁内判断：是否还有「真实可继续服务全局任务」的线程。
    /// 口径：已发布、未停滞、未退出、未退休、非 pinned 且在役（reg 可服务，含刚开工者）。
    /// 不含排队待退役、隔离、未发布槽、starting_global、pinned。
    fn hasServableGlobalLocked(self: *const Runtime) bool {
        for (self.slots[0..self.slot_count], 0..) |*sl, id| {
            if (sl.handle == null) continue;
            if (sl.lifecycle == .quarantined or sl.lifecycle == .closed) continue;
            if (self.mailboxes[id].pending != null) continue; // 待取专属任务占住该槽
            if (self.mailboxes[id].binding_key != null) continue; // pinned 槽不算全局执行者
            if (self.controls[id].revoked) continue;
            const st = self.reg.entries[id].state;
            if (st == .idle or st == .busy) return true;
        }
        return false;
    }

    /// 锁内判断是否还有可补建空间（cap 未满或有可复用退役槽）。
    fn canSpawnLocked(self: *const Runtime) bool {
        if (self.slot_count < self.cfg.max_workers) return true;
        return self.hasReusableSlotLocked();
    }

    /// 锁内摘下无法服务的整个队列：inflight 扣减并通知等待者。
    /// 返回链表头供锁外逐项 finishWithoutRun（不持锁执行用户代码）。
    fn detachUnservableQueueLocked(self: *Runtime) ?*Node {
        const head = self.queue_head orelse return null;
        self.queue_head = null;
        self.queue_tail = null;
        var count: usize = 0;
        var cur: ?*Node = head;
        while (cur) |n| {
            count += 1;
            cur = n.next;
        }
        self.inflight -|= count;
        self.delivering += count;
        if (self.inflight == 0) Io.Condition.broadcast(&self.idle_cv, self.io);
        return head;
    }

    /// 锁外逐个通知 fail 并归还节点（不持 mutex；节点归池）。
    fn notifyDetachedFailures(self: *Runtime, head: ?*Node, cause: Cause) void {
        var cur = head;
        while (cur) |n| {
            const next = n.next;
            if (n.job.fail) |f| f(n.job.ctx, cause);
            self.mutex.lockUncancelable(self.io);
            self.releaseNodeLocked(n);
            self.finishDeliveryLocked();
            self.mutex.unlock(self.io);
            cur = next;
        }
    }

    fn finishDeliveryLocked(self: *Runtime) void {
        self.delivering -= 1;
        if (self.delivering == 0) Io.Condition.broadcast(&self.idle_cv, self.io);
    }

    /// 引导阶段（bootstrap）：建 Master；`cfg.min_workers>0` 时同步建同质 worker。
    pub fn init(allocator: std.mem.Allocator, cfg: Cfg) !*Runtime {
        if (cfg.min_workers > cfg.max_workers) return error.InvalidCfg; // 接线不匹配提前拒
        const self = try allocator.create(Runtime);
        self.* = .{
            .allocator = allocator,
            .io = Io.Threaded.global_single_threaded.io(),
            .cfg = cfg,
            .pool_epoch = pool_epoch_seq.fetchAdd(1, .monotonic),
        };
        errdefer {
            // 引导失败回滚（按成功顺序逆向释放）：先请求 Master 停机并 join，
            // 再让已建 Worker 退出并 join，最后释放表与自身——绝不能在 Master
            // 仍运行时释放 reg/数组（Master 会读它们）。
            self.stopMaster();
            self.worker_shutdown.store(true, .release);
            self.ioLockedBroadcastWorkers();
            for (self.slots[0..self.slot_count], 0..) |*sl, id| {
                if (sl.handle) |w| w.join();
                sl.handle = null;
                _ = id;
            }
            self.reg.deinit(allocator);
            if (self.slots.len > 0) allocator.free(self.slots);
            if (self.controls.len > 0) allocator.free(self.controls);
            if (self.mailboxes.len > 0) allocator.free(self.mailboxes);
            if (self.run_cancel_fn.len > 0) allocator.free(self.run_cancel_fn);
            if (self.run_cancel_ctx.len > 0) allocator.free(self.run_cancel_ctx);
            if (self.cancel_calling.len > 0) allocator.free(self.cancel_calling);
            allocator.destroy(self);
        }
        self.reg = try tables.WorkerTable.init(allocator, cfg.max_workers);
        self.slots = try allocator.alloc(tables.WorkerSlot, cfg.max_workers);
        for (self.slots, 0..) |*sl, i| sl.* = .{ .slot_id = @intCast(i) };
        self.controls = try allocator.alloc(tables.WorkerControl, cfg.max_workers);
        for (self.controls) |*c| c.* = .{};
        self.mailboxes = try allocator.alloc(tables.WorkerMailbox, cfg.max_workers);
        for (self.mailboxes) |*m| m.* = .{};
        self.run_cancel_fn = try allocator.alloc(?*const fn (ctx: *anyopaque) void, cfg.max_workers);
        @memset(self.run_cancel_fn, null);
        self.run_cancel_ctx = try allocator.alloc(?*anyopaque, cfg.max_workers);
        @memset(self.run_cancel_ctx, null);
        self.cancel_calling = try allocator.alloc(bool, cfg.max_workers);
        @memset(self.cancel_calling, false);

        // Master 先建（此后线程生命周期归它）
        self.master = try self.spawnThread(masterMain, .{self});

        if (cfg.min_workers > 0) {
            var i: usize = 0;
            while (i < cfg.min_workers) : (i += 1) {
                try self.appendWorker();
            }
        }
        return self;
    }

    /// 线程创建统一入口（含故障注入点；生产默认无失败注入）。
    fn spawnThread(self: *Runtime, comptime f: anytype, args: anytype) !Thread {
        const attempt = self.spawn_attempts.fetchAdd(1, .monotonic) + 1;
        if (self.cfg.fault_spawn_fail_at != 0 and attempt == self.cfg.fault_spawn_fail_at) {
            return error.SystemResources;
        }
        return Thread.spawn(.{
            .allocator = self.allocator,
            .stack_size = self.cfg.stack_size,
        }, f, args);
    }

    /// 由 Master 事件线程执行的 worker 创建（§3.1）。槽生命周期与可空句柄由 Master
    /// 独占；旧线程已 exited 方可复用，旧句柄锁外 join 一次后置空，不恢复已消费句柄。
    pub fn appendWorker(self: *Runtime) !void {
        var reuse_id: ?usize = null;
        var old_handle: ?Thread = null;
        var new_id: ?usize = null;
        self.mutex.lockUncancelable(self.io);
        const n = self.slot_count;
        for (self.slots[0..n], 0..) |*sl, id| {
            if (sl.lifecycle == .quarantined and self.reg.entries[id].exited.load(.acquire)) {
                reuse_id = id; // 隔离槽仅在旧线程已 exited 后复用，且仍须 join 旧句柄一次
                break;
            }
        }
        if (reuse_id == null) {
            for (self.slots[0..n], 0..) |*sl, id| {
                if (sl.lifecycle == .closed and self.reg.entries[id].exited.load(.acquire)) {
                    reuse_id = id; // 正常退役复用：须锁外 join
                    break;
                }
            }
        }
        var reused_was_quarantined = false;
        if (reuse_id) |id| {
            reused_was_quarantined = self.slots[id].lifecycle == .quarantined;
            self.slots[id].lifecycle = .starting; // 同锁预留：防并发第二次选中同槽
            self.slots[id].admission = false;
            old_handle = self.slots[id].takeHandle(); // 锁内取走旧句柄（幂等），锁外 join
        } else {
            if (n >= self.cfg.max_workers) {
                self.mutex.unlock(self.io);
                return error.NoCapacity;
            }
            new_id = n;
            self.slot_count = n + 1;
        }
        self.mutex.unlock(self.io);

        if (reuse_id) |id| {
            if (old_handle) |o| o.join(); // 锁外 join（旧线程已返回，立即返回）
            try self.respawnInto(id, reused_was_quarantined);
            return;
        }
        const id = new_id.?;
        self.mutex.lockUncancelable(self.io);
        if (!self.slots[id].advanceGeneration()) {
            if (self.slot_count == id + 1) self.slot_count = id;
            self.mutex.unlock(self.io);
            return error.NoCapacity;
        }
        const gen_this = self.slots[id].generation;
        self.slots[id].lifecycle = .starting;
        self.slots[id].admission = false;
        self.mutex.unlock(self.io);
        errdefer {
            self.mutex.lockUncancelable(self.io);
            self.slots[id].lifecycle = .empty;
            self.slots[id].admission = false;
            self.slots[id].handle = null;
            if (self.slot_count == id + 1) self.slot_count = id; // 回滚未发布的末槽
            Io.Condition.broadcast(&self.idle_cv, self.io); // 唤醒等待 starting 收敛者
            self.mutex.unlock(self.io);
        }
        const w = try self.spawnThread(workerMain, .{ self, id, gen_this });
        self.mutex.lockUncancelable(self.io);
        self.slots[id].handle = w; // 锁内发布句柄（可空所有权）
        self.slots[id].lifecycle = .serving;
        self.slots[id].admission = true;
        _ = self.active.fetchAdd(1, .monotonic);
        _ = self.spawn_count.fetchAdd(1, .monotonic);
        Io.Condition.broadcast(&self.jobs_avail, self.io);
        Io.Condition.broadcast(&self.mailboxes[id].wake, self.io);
        Io.Condition.broadcast(&self.idle_cv, self.io);
        self.mutex.unlock(self.io);
    }

    /// F1/F3：把已退役/隔离槽（旧线程已 exited）重新拉起为服役 worker。
    fn respawnInto(self: *Runtime, id: usize, was_quarantined: bool) !void {
        self.mutex.lockUncancelable(self.io);
        if (!self.slots[id].advanceGeneration()) {
            self.slots[id].lifecycle = if (was_quarantined) .quarantined else .closed;
            Io.Condition.broadcast(&self.idle_cv, self.io);
            self.mutex.unlock(self.io);
            return error.NoCapacity;
        }
        const gen_this = self.slots[id].generation;
        const was_retire = self.controls[id].retire_requested;
        self.reg.entries[id] = .{};
        self.slots[id].lifecycle = .starting;
        self.slots[id].admission = false;
        self.slots[id].lease = null;
        self.slots[id].bind_seq = 0;
        self.controls[id] = .{};
        self.mailboxes[id].binding_key = null;
        self.mailboxes[id].pending = null;
        self.mailboxes[id].closed = true;
        self.slots[id].handle = null;
        self.mutex.unlock(self.io);
        errdefer {
            self.mutex.lockUncancelable(self.io);
            self.slots[id].lifecycle = if (was_quarantined) .quarantined else .closed;
            self.controls[id].retire_requested = was_retire;
            self.reg.entries[id].exited.store(true, .release);
            self.slots[id].handle = null;
            Io.Condition.broadcast(&self.idle_cv, self.io);
            self.mutex.unlock(self.io);
        }
        const w = try self.spawnThread(workerMain, .{ self, id, gen_this });
        self.mutex.lockUncancelable(self.io);
        self.slots[id].handle = w;
        self.slots[id].lifecycle = .serving;
        self.slots[id].admission = true;
        _ = self.active.fetchAdd(1, .monotonic);
        _ = self.spawn_count.fetchAdd(1, .monotonic);
        Io.Condition.broadcast(&self.jobs_avail, self.io);
        Io.Condition.broadcast(&self.mailboxes[id].wake, self.io);
        Io.Condition.broadcast(&self.idle_cv, self.io);
        self.mutex.unlock(self.io);
    }

    /// F3/R09：Master 回收隔离且旧线程已退出的槽（不依赖 stall_timeout 配置）。
    /// 同锁把槽标 `.starting` 并取走句柄，再锁外 join 一次后重新拉起；失败保留可复用空槽。
    pub fn respawnRetired(self: *Runtime) void {
        var id: usize = 0;
        while (true) {
            var old_handle: ?Thread = null;
            self.mutex.lockUncancelable(self.io);
            var found: ?usize = null;
            while (id < self.slot_count) : (id += 1) {
                const sl = &self.slots[id];
                if (sl.lifecycle == .quarantined and self.reg.entries[id].exited.load(.acquire)) {
                    found = id;
                    sl.lifecycle = .starting; // 预留，防并发二次选中
                    sl.admission = false;
                    old_handle = sl.takeHandle();
                    break;
                }
            }
            self.mutex.unlock(self.io);
            const rid = found orelse return;
            if (old_handle) |o| o.join();
            self.respawnInto(rid, true) catch {
                _ = self.spawn_failed_count.fetchAdd(1, .monotonic);
                era_log.emit(2, "kernel:runtime", "worker respawn failed (oom/thread quota/cap)", .{});
            };
            id += 1;
        }
    }

    fn hasReusableSlotLocked(self: *const Runtime) bool {
        for (self.slots[0..self.slot_count], 0..) |*sl, id| {
            // 先判服役态（普通内存）再读 exited 原子：在役槽不付一次 acquire 读。
            if (sl.lifecycle != .quarantined and sl.lifecycle != .closed) continue;
            if (self.reg.entries[id].exited.load(.acquire)) return true;
        }
        return false;
    }

    fn canSpawn(self: *Runtime) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.slot_count < self.cfg.max_workers) return true;
        return self.hasReusableSlotLocked();
    }

    pub fn workerCount(self: *Runtime) usize {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.slot_count;
    }

    pub fn slotStalled(self: *Runtime, id: usize) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return id < self.slot_count and self.slots[id].lifecycle == .quarantined;
    }

    pub fn firstBusySlot(self: *Runtime) ?usize {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (self.reg.entries[0..self.slot_count], 0..) |*e, id| {
            if (self.slots[id].lifecycle == .quarantined) continue;
            if (e.exited.load(.acquire)) continue;
            if (e.state == tables.WState.busy) return id;
        }
        return null;
    }

    pub fn slotRetire(self: *Runtime, id: usize) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return id < self.slot_count and self.controls[id].retire_requested;
    }

    /// 取一个任务节点（P3 池化；调用方须持 mutex）：优先复用自由表，空则分配。
    fn acquireNodeLocked(self: *Runtime) !*Node {
        if (self.free_nodes) |n| {
            self.free_nodes = n.next;
            self.free_count -= 1;
            return n;
        }
        return self.allocator.create(Node);
    }

    /// 归还任务节点（P3 池化；调用方须持 mutex）：容量内入自由表复用，超出销毁。
    fn releaseNodeLocked(self: *Runtime, n: *Node) void {
        if (self.free_count < node_pool_cap) {
            n.next = self.free_nodes;
            self.free_nodes = n;
            self.free_count += 1;
        } else {
            self.allocator.destroy(n);
        }
    }

    /// 提交任务（非阻塞；OOM/容量满返回 false）。worker 被唤醒自取（完成即领，§5.1）。
    /// 停机后调用 → false（防停机后入队→无 worker→悬挂 inflight 的接线不匹配）。
    /// 接受边界（§4.1）：定容队列满即拒；已接收但无执行者且无创建在途时，按 §5.3
    /// 在锁外逐项 finishWithoutRun，不让等待者无限等待。
    pub fn submit(self: *Runtime, job: Job) bool {
        if (self.shutdown_requested.load(.acquire)) return false;
        var unservable_head: ?*Node = null;
        self.mutex.lockUncancelable(self.io);
        // 二次检查（停机竞态窗口内到达也拒绝）
        const shutting_down = self.shutdown_requested.load(.acquire);
        if (shutting_down) {
            self.mutex.unlock(self.io);
            return false;
        }
        if (self.inflight >= self.cfg.cap_jobs) {
            self.mutex.unlock(self.io);
            return false;
        }
        // M6：可服务执行者判定延迟到必要时才做（槽表扫描不再是每个任务的固定成本）：
        //   - 裸 Job（无 fail 回调）必须在入队前确认有执行者；
        //   - 无执行者结算只在「无创建在途且已无可补建空间」时才需要判定。
        var has_servable: ?bool = null;
        if (job.fail == null) {
            const hs = self.hasServableGlobalLocked();
            if (!hs) {
                self.mutex.unlock(self.io);
                return false;
            }
            has_servable = hs;
        }
        // 节点取自池（同临界区，见 free_nodes 注释）；分配失败须在改队列前回滚。
        const node = self.acquireNodeLocked() catch {
            self.mutex.unlock(self.io);
            return false;
        };
        node.* = .{ .key = self.nextTaskKey(self.slot_count), .job = job };
        const was_empty = (self.queue_head == null);
        const tail = self.queue_tail;
        if (tail) |t| {
            t.next = node;
        } else {
            self.queue_head = node;
        }
        self.queue_tail = node;
        // 新波次边界：上一波已排空（inflight==0）后的首个 submit 重开一「波」——并发达峰
        // 重新起算。否则两波紧邻（排空→回收尚未跑、新任务已入队）会合并成一个峰、永不回落。
        if (self.inflight == 0) self.busy_peak = 0;
        self.inflight += 1;
        // 当前待取任务数（锁内取快照；含 pinned 待取——只会造成一次无害的额外 signal）。
        const queued_now = self.inflight -| self.running;
        const queued_est = self.inflight; // 排队+在途 ≈ backlog 压力
        const pinned_inflight = self.pinned_inflight.load(.monotonic);
        const queued_global = queued_est -| pinned_inflight;
        // 已接收、无任何全局执行者、无创建在途且无法再补建（例如唯一槽被 pinned 占用）：
        // 同锁摘下队列，锁外逐项 finishWithoutRun（§5.3）。有补建空间时不误杀，
        // 由 Master 补建后服务；补建失败再由 processGrow 结算。
        if (self.starting_global == 0 and !self.canSpawnLocked()) {
            const hs = has_servable orelse self.hasServableGlobalLocked();
            if (!hs) unservable_head = self.detachUnservableQueueLocked();
        }
        self.mutex.unlock(self.io);

        if (unservable_head != null) {
            self.notifyDetachedFailures(unservable_head, .no_executor);
        }

        // 扩容提示（F1：容量按 `active` 可服役数，不是从不收缩的 workers.items.len）：
        // 积压 > 可服役数 且还有可建容量（未达 cap 或存在可复用退役槽）→ 请 Master 补建。
        // 热路径优化：先用纯原子读判「是否可能积压」（单流常态 queued_est ≤ active → 免锁
        // master_mutex）；确有积压才取锁查容量，避免每次 submit 都付一次 master_mutex。
        const serving_global = self.active.load(.acquire) -| self.pinned_slots.load(.monotonic);
        const maybe_grow = unservable_head == null and !shutting_down and
            queued_global > serving_global;
        if (maybe_grow) {
            self.master_mutex.lockUncancelable(self.io);
            const serving_global2 = self.active.load(.acquire) -| self.pinned_slots.load(.monotonic);
            const grow = !self.shutdown_requested.load(.acquire) and
                queued_global > serving_global2 and
                self.canSpawn();
            if (grow) {
                self.need_worker = true;
                self.noteEvent();
            }
            self.master_mutex.unlock(self.io);
            if (grow) {
                Io.Condition.broadcast(&self.master_cv, self.io);
                // 仅在带期限模式唤醒 Event 等待者；纯事件模式不设置 latch。
                if (self.hasTimedTick()) Io.Event.set(&self.master_event, self.io);
            }
        }

        // M6：仅当队列由空转非空，或确实积压了不止一个待取任务（可能还有第二个空闲
        // 等待者）才唤醒 Worker——单流串行每块都是「由空转非空」，恰好一次 signal；
        // 无等待者时 signal 只是一次原子读+比较，不发 futex。
        if (was_empty or queued_now > 1) Io.Condition.signal(&self.jobs_avail, self.io);
        return true;
    }

    /// 逻辑排空（§7.3 waitLogicalIdle）：所有已接收工作均已决议（inflight==0），
    /// 不保证隔离/迟到线程已退出或借用全部归还。内部接口，不得据此释放模块或卸载库。
    pub fn waitLogicalIdle(self: *Runtime) void {
        self.mutex.lockUncancelable(self.io);
        while (self.inflight > 0) {
            Io.Condition.waitUncancelable(&self.idle_cv, self.io, &self.mutex);
        }
        self.mutex.unlock(self.io);
    }

    /// 保守排空（§7.3 waitIdle）：逻辑排空且无隔离线程仍在运行/持有外部借用。
    /// 停用停滞强回收后与 waitLogicalIdle 等价；启用时等待所有隔离线程 exited。
    pub fn waitIdle(self: *Runtime) void {
        self.mutex.lockUncancelable(self.io);
        while (self.inflight != 0 or self.delivering != 0 or self.hasLiveQuarantinedLocked()) {
            Io.Condition.waitUncancelable(&self.idle_cv, self.io, &self.mutex);
        }
        self.mutex.unlock(self.io);
    }

    fn hasLiveQuarantinedLocked(self: *const Runtime) bool {
        for (self.slots[0..self.slot_count], 0..) |*sl, id| {
            if (sl.lifecycle == .quarantined and !self.reg.entries[id].exited.load(.acquire)) return true;
        }
        return false;
    }

    pub fn busyCount(self: *Runtime) usize {
        self.mutex.lockUncancelable(self.io);
        var n: usize = 0;
        for (self.reg.entries[0..self.slot_count], 0..) |*e, id| {
            if (self.slots[id].lifecycle == .quarantined) continue;
            if (e.exited.load(.acquire)) continue;
            if (e.state == tables.WState.busy) n += 1;
        }
        self.mutex.unlock(self.io);
        return n;
    }

    /// M7 试验 A：池是否处于可安全温存（空闲保留）状态。
    /// 口径：未请求停机、无排队/在途任务（inflight==0）、无待交付失败回调
    /// （delivering==0）、无仍存活的隔离线程、无正在创建的 worker（starting）、
    /// 无 pinned 残留、running/pinned 归零。仅供宿主在最后一路业务引用归还时
    /// 决定是否保留池；不据此假设线程已退出，也不替代 shutdown 的排空/join。
    pub fn idleRetainable(self: *Runtime) bool {
        if (self.shutdown_requested.load(.acquire)) return false;
        if (self.worker_shutdown.load(.acquire)) return false;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.idleRetainableLocked();
    }

    /// 锁内复核完整空闲保留谓词（调用方持 mutex）。
    fn idleRetainableLocked(self: *const Runtime) bool {
        if (self.inflight != 0 or self.delivering != 0 or self.running != 0) return false;
        if (self.queue_head != null) return false;
        if (self.starting_global != 0) return false;
        if (self.pinned_inflight.load(.monotonic) != 0) return false;
        if (self.pinned_slots.load(.monotonic) != 0) return false;
        if (self.hasStartingSlotLocked()) return false;
        for (self.slots[0..self.slot_count], 0..) |*sl, id| {
            if (sl.lifecycle == .quarantined and !self.reg.entries[id].exited.load(.acquire)) return false;
            if (self.mailboxes[id].pending != null) return false;
        }
        return true;
    }

    /// 锁内判断是否有正在创建中的 worker 槽（appendWorker/respawnInto 的 .starting 过渡）。
    fn hasStartingSlotLocked(self: *const Runtime) bool {
        for (self.slots[0..self.slot_count]) |*sl| {
            if (sl.lifecycle == .starting) return true;
        }
        return false;
    }

    /// M7 试验 A：等待任务完工通知后的**瞬态尾部簿记**收敛（inflight/delivering 归零）
    /// 与本次任务引发的 worker 创建过渡（starting_global / .starting 槽）结束。
    /// 背景：task.wait/NodCtx 在任务体 signal 时返回，早于 worker 循环递减 inflight；
    /// 调用方在「无流/无业务引用/无新提交」前提下（C 侧持池锁），这里在既有
    /// mutex + idle_cv 上等待该尾部完成，再复核完整空闲保留谓词。不会等待隔离线程
    /// /新任务（真正的非空闲直接返回 false），并在停机意图出现时立即返回 false。
    pub fn waitIdleRetainable(self: *Runtime) bool {
        if (self.shutdown_requested.load(.acquire)) return false;
        if (self.worker_shutdown.load(.acquire)) return false;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        while (self.inflight != 0 or self.delivering != 0 or
            self.starting_global != 0 or self.hasStartingSlotLocked())
        {
            if (self.shutdown_requested.load(.acquire) or self.worker_shutdown.load(.acquire)) return false;
            Io.Condition.waitUncancelable(&self.idle_cv, self.io, &self.mutex);
        }
        return self.idleRetainableLocked();
    }

    pub fn stats(self: *Runtime) Stats {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        var idle: usize = 0;
        var pin: usize = 0;
        for (self.reg.entries[0..self.slot_count], 0..) |*e, id| {
            if (self.slots[id].lifecycle == .quarantined) continue;
            if (e.exited.load(.acquire)) continue;
            if (self.mailboxes[id].binding_key != null) pin += 1;
            if (e.state == tables.WState.idle) idle += 1;
        }
        return .{
            .active = self.active.load(.monotonic),
            .running = self.running,
            .idle = idle,
            .pinned = pin,
            .inflight = self.inflight,
            .stall_count = self.stall_count.load(.monotonic),
            .spawn_count = self.spawn_count.load(.monotonic),
            .spawn_failed_count = self.spawn_failed_count.load(.monotonic),
        };
    }

    // ---- AS2 长流池化：worker 亲和 pinned 1:1 ----

    pub fn acquirePinned(self: *Runtime) ?usize {
        const b = self.acquirePinnedEx() orelse return null;
        return b.slotId();
    }

    pub fn acquirePinnedEx(self: *Runtime) ?PinnedBinding {
        var need_grow = false;
        self.mutex.lockUncancelable(self.io);
        const id = self.acquirePinnedLocked(&need_grow);
        const b = if (id) |vid| self.slots[vid].lease else null;
        self.mutex.unlock(self.io);
        if (need_grow) self.requestGrow();
        return b;
    }

    fn requestGrow(self: *Runtime) void {
        self.master_mutex.lockUncancelable(self.io);
        if (!self.shutdown_requested.load(.acquire)) {
            self.need_worker = true;
            self.noteEvent();
        }
        self.master_mutex.unlock(self.io);
        Io.Condition.broadcast(&self.master_cv, self.io);
        if (self.hasTimedTick()) Io.Event.set(&self.master_event, self.io);
    }

    fn acquirePinnedLocked(self: *Runtime, need_grow: *bool) ?usize {
        need_grow.* = false;
        if (self.shutdown_requested.load(.acquire)) return null;
        if (self.queue_head != null) return null;
        const pinned_n = self.pinnedCountLocked();
        if (pinned_n + 1 >= @as(usize, self.cfg.max_workers)) return null;
        const serving = self.active.load(.monotonic);
        const serving_after = serving -| pinned_n;
        if (serving_after <= 1) {
            if (self.canSpawnLocked()) {
                need_grow.* = true;
                self.global_reserve = @max(self.global_reserve, 2);
            }
            return null;
        }
        for (self.slots[0..self.slot_count], 0..) |*sl, id| {
            if (sl.handle == null) continue;
            if (sl.lifecycle != .serving) continue;
            if (!sl.admission) continue;
            if (self.controls[id].revoked) continue;
            if (self.controls[id].retire_requested) continue;
            if (self.reg.entries[id].exited.load(.acquire)) continue;
            const e = &self.reg.entries[id];
            if (e.state != .idle) continue;
            if (!self.canBindMailbox(id)) continue;
            sl.bind_seq +%= 1;
            if (sl.bind_seq == 0) sl.bind_seq = 1;
            const key = tables.BindingKey{
                .worker = .{
                    .pool_epoch = self.pool_epoch,
                    .slot = @intCast(id),
                    .generation = sl.generation,
                },
                .bind_seq = sl.bind_seq,
            };
            sl.lease = key;
            self.mailboxes[id].binding_key = key;
            self.mailboxes[id].closed = false;
            _ = self.pinned_slots.fetchAdd(1, .monotonic);
            Io.Condition.broadcast(&self.jobs_avail, self.io);
            return id;
        }
        return null;
    }

    fn canBindMailbox(self: *const Runtime, id: usize) bool {
        return self.mailboxes[id].pending == null and
            self.mailboxes[id].binding_key == null and
            self.mailboxes[id].closed;
    }

    fn bindingMatchesLocked(self: *const Runtime, b: PinnedBinding) bool {
        if (!b.isValid()) return false;
        const id = b.slotId();
        if (id >= self.slot_count) return false;
        const sl = &self.slots[id];
        const tok = sl.lease orelse return false;
        if (!tok.eql(b)) return false;
        if (sl.lifecycle != .serving) return false;
        if (!sl.admission) return false;
        if (self.mailboxes[id].closed) return false;
        if (self.mailboxes[id].binding_key == null) return false;
        if (sl.generation != b.worker.generation) return false;
        if (sl.bind_seq != b.bind_seq) return false;
        if (b.worker.pool_epoch != self.pool_epoch) return false;
        return true;
    }

    pub fn submitPinned(self: *Runtime, id: usize, job: Job) bool {
        if (id >= self.slot_count) return false;
        self.mutex.lockUncancelable(self.io);
        const b = self.slots[id].lease orelse {
            self.mutex.unlock(self.io);
            return false;
        };
        self.mutex.unlock(self.io);
        return self.submitPinnedEx(b, job);
    }

    pub fn submitPinnedEx(self: *Runtime, b: PinnedBinding, job: Job) bool {
        const id = b.slotId();
        if (id >= self.slot_count) return false;
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (!self.bindingMatchesLocked(b)) return false;
        if (self.controls[id].revoked or self.controls[id].retire_requested) return false;
        if (self.shutdown_requested.load(.acquire)) return false;
        if (self.mailboxes[id].pending != null) return false;
        if (self.inflight == 0) self.busy_peak = 0;
        self.inflight += 1;
        _ = self.pinned_inflight.fetchAdd(1, .monotonic);
        self.mailboxes[id].pending = .{ .key = self.nextTaskKey(id), .job = job };
        Io.Condition.signal(&self.mailboxes[id].wake, self.io);
        return true;
    }

    pub fn releasePinned(self: *Runtime, id: usize) void {
        if (id >= self.slot_count) return;
        self.mutex.lockUncancelable(self.io);
        const b = self.slots[id].lease orelse {
            self.mutex.unlock(self.io);
            return;
        };
        self.mutex.unlock(self.io);
        self.releasePinnedEx(b);
    }

    pub fn releasePinnedEx(self: *Runtime, b: PinnedBinding) void {
        if (!b.isValid()) return;
        const id = b.slotId();
        if (id >= self.slot_count) return;
        var need_grow_after = false;
        self.mutex.lockUncancelable(self.io);
        if (!self.bindingMatchesLocked(b)) {
            self.mutex.unlock(self.io);
            return;
        }
        _ = self.pinned_slots.fetchSub(1, .monotonic);
        self.slots[id].lease = null;
        self.mailboxes[id].binding_key = null;
        if (self.mailboxes[id].pending == null) {
            self.mailboxes[id].closed = true;
        }
        Io.Condition.signal(&self.mailboxes[id].wake, self.io);
        if (self.mailboxes[id].pending != null) {
            Io.Condition.broadcast(&self.jobs_avail, self.io);
        } else if (self.needsMoreLocked()) {
            need_grow_after = true;
        }
        self.mutex.unlock(self.io);
        if (need_grow_after) {
            Io.Condition.broadcast(&self.jobs_avail, self.io);
            self.requestGrow();
        }
    }

    fn stopMaster(self: *Runtime) void {
        const master = self.master orelse return;
        self.master_mutex.lockUncancelable(self.io);
        self.shutdown_requested.store(true, .release);
        self.noteEvent();
        self.master_mutex.unlock(self.io);
        Io.Condition.broadcast(&self.master_cv, self.io);
        Io.Event.set(&self.master_event, self.io);
        master.join();
        self.master = null;
    }

    /// 停机：请求 → join Master → join 全部可 join worker。
    /// 停机期可阻塞 join（事件线程已无服务对象；§3.1 能力 A）。已提交任务先排空完成。
    /// §5.2 层2：停滞（已 detach）worker 跳过 join——绝不 join 卡死线程；先有界等待其自退
    /// （stop 标志任务会很快返回并置 exited），真卡死（永不返回）不阻塞、留给宿主
    /// `kernel_shutdown_force` / 进程退出兜底（文档化遗留 OS 线程）。
    pub fn shutdown(self: *Runtime) void {
        if (self.master == null) return;
        self.stopMaster();
        // 停机后排空已接受任务；无法执行者先按 §5.3 结算（在 join 之前，worker 已收到
        // worker_shutdown，不会再领取队列任务）。仍在被 worker 执行的任务由 join 排空。
        self.settleUnservable(.shutting_down);
        // 封闭入口后，通知仍阻塞在 I/O 的任务配合取消（best-effort）；它们仍由各自
        // 负责方收尾，绝不强行释放其上下文。
        self.waitStalledExits();
        var deferred = false;
        for (self.slots[0..self.slot_count], 0..) |*sl, id| {
            const h = sl.takeHandle();
            const w = h orelse continue;
            if (sl.lifecycle == .quarantined and !self.reg.entries[id].exited.load(.acquire)) {
                // 隔离线程仍未返回：绝不 detach/释放其仍在访问的 Runtime；保留句柄，
                // 不把 Runtime 声明为已回收（由进程退出兜底，§7.2/§7.3）。
                sl.handle = w;
                deferred = true;
                continue;
            }
            w.join();
        }
        self.settleUnservable(.shutting_down);
        if (deferred) {
            self.deinit_deferred = true;
        } else {
            self.slot_count = 0;
        }
    }

    /// 释放 runtime 本体（须在 shutdown 之后）
    pub fn deinit(self: *Runtime) void {
        std.debug.assert(self.master == null);
        // 仍有隔离线程持有本 Runtime 引用时不得释放其字段/壳（§7.3）；安全地留给进程退出。
        if (self.deinit_deferred) return;
        // P3：释放自由表全部驻留节点（须在 shutdown 排空、无并发 submit/release 后）
        while (self.free_nodes) |n| {
            self.free_nodes = n.next;
            self.allocator.destroy(n);
        }
        self.free_count = 0;
        self.reg.deinit(self.allocator);
        self.allocator.free(self.slots);
        self.allocator.free(self.controls);
        self.allocator.free(self.mailboxes);
        self.allocator.free(self.run_cancel_fn);
        self.allocator.free(self.run_cancel_ctx);
        self.allocator.free(self.cancel_calling);
        self.allocator.destroy(self);
    }

    // ---- Master / worker 线程函数 ----

    fn masterMain(self: *Runtime) void {
        while (true) {
            var deadline_tick = false;
            self.master_mutex.lockUncancelable(self.io);
            while (!self.shutdown_requested.load(.acquire)) {
                // 即使每轮都有普通请求，也必须先检查并消费到期项。
                const earliest = if (self.hasTimedTick()) self.earliestDeadlineLocked() else null;
                const now = if (earliest != null) self.nowNs() else 0;
                deadline_tick = runtime_support.deadlineDue(now, earliest);
                if (deadline_tick or self.need_worker or self.need_reclaim or self.need_respawn) break;
                if (earliest == null) {
                    Io.Condition.waitUncancelable(&self.master_cv, self.io, &self.master_mutex);
                    continue;
                }
                // 不得持 master_mutex 睡 Event → 先放锁再 wait 到绝对期限。
                self.master_mutex.unlock(self.io);
                const woke = waitEventTimeout(&self.master_event, self.io, earliest.? - now);
                self.master_mutex.lockUncancelable(self.io);
                if (woke) {
                    Io.Event.reset(&self.master_event); // 消费 latch（仅 Master wait/reset）
                    continue;
                }
            }
            const shutting_down = self.shutdown_requested.load(.acquire);
            var do_grow = false;
            var do_reclaim = false;
            var do_respawn = false;
            if (!shutting_down) {
                do_grow = self.need_worker;
                self.need_worker = false;
                do_reclaim = self.need_reclaim;
                self.need_reclaim = false;
                do_respawn = self.need_respawn;
                self.need_respawn = false;
                // M6：在消费回收请求时先清合并 latch，处理期间的新排空会重新置位并再次请求。
                if (do_reclaim) self.reclaim_pending.store(false, .release);
            }
            self.master_mutex.unlock(self.io);

            if (shutting_down) break;

            // 每批后重读时钟：到期项优先处理，不能因持续普通事件跳过（§6）。
            if (deadline_tick) {
                self.scanStalled();
                self.respawnRetired();
                self.maybeReclaim();
                self.reclaimIdle();
            }
            if (do_respawn) self.respawnRetired();
            if (do_reclaim) self.maybeReclaim();
            if (do_grow) self.processGrow();
        }
        self.worker_shutdown.store(true, .release);
        self.mutex.lockUncancelable(self.io);
        Io.Condition.broadcast(&self.jobs_avail, self.io);
        for (self.mailboxes[0..self.slot_count]) |*m| Io.Condition.signal(&m.wake, self.io);
        self.mutex.unlock(self.io);
    }

    /// 补建 worker（§3.1：spawn 执行者 = Master）。锁内复核需求/预算/预留，锁外创建；
    /// starting_global 只用于避免重复拉起，不算真实服务能力。全部创建失败且无执行者时
    /// 摘队列并逐项 finishWithoutRun（§5.3），下一次外部请求可重新尝试。
    fn processGrow(self: *Runtime) void {
        var built: usize = 0;
        const grow_step = @as(usize, self.cfg.grow_step);
        var spawn_failed = false;
        var no_capacity = false;
        while (true) {
            if (grow_step > 0 and built >= grow_step) break;
            self.mutex.lockUncancelable(self.io);
            if (!self.needsMoreLocked() or !self.canSpawnLocked()) {
                self.mutex.unlock(self.io);
                break;
            }
            self.starting_global += 1;
            self.mutex.unlock(self.io);
            var spawn_ok = true;
            self.appendWorker() catch |e| {
                spawn_ok = false;
                switch (e) {
                    error.NoCapacity => {
                        // 竞态中容量被耗尽（并发回收/复用）：下轮请求可重新尝试，不在这里空转。
                        no_capacity = true;
                    },
                    else => {
                        _ = self.spawn_failed_count.fetchAdd(1, .monotonic);
                        era_log.emit(2, "kernel:runtime", "worker spawn failed (oom/thread quota)", .{});
                        spawn_failed = true;
                    },
                }
            };
            // M6：`starting_global` 归还与下一轮「是否仍有缺口」判定合并到同一临界区，
            // 成功路径少一次 mutex 往返（失败路径仍只取一次锁）。
            self.mutex.lockUncancelable(self.io);
            self.starting_global -|= 1;
            const more = spawn_ok and self.needsMoreLocked();
            Io.Condition.broadcast(&self.idle_cv, self.io); // 创建在途计数变化，唤醒温存等待
            self.mutex.unlock(self.io);
            if (!spawn_ok) break;
            built += 1;
            // 有进展：把下一轮请求保留在 need_worker 中，避免只建一个就停。
            if (more) {
                self.master_mutex.lockUncancelable(self.io);
                if (!self.shutdown_requested.load(.acquire)) self.need_worker = true;
                self.master_mutex.unlock(self.io);
            }
        }
        // 无执行者兜底（§5.3）：最后一次创建失败且无执行者、无创建在途 → 摘队列并失败
        // 回传；若只是竞态容量耗尽（NoCapacity）或本无缺口，只在确实无容量可补建时结算。
        if (spawn_failed) {
            self.settleUnservable(.no_executor);
        } else if (no_capacity) {
            self.settleUnservableIfNoCapacity(.no_executor);
        }
    }

    /// §5.3 结算：若队列非空、无任何全局执行者、无创建在途且没有可补建空间，
    /// 同锁摘下整个队列，锁外逐项 finishWithoutRun，归还 inflight 并通知 waitIdle。
    fn settleUnservable(self: *Runtime, cause: Cause) void {
        self.mutex.lockUncancelable(self.io);
        const can_settle = self.queue_head != null and self.starting_global == 0 and
            !self.hasServableGlobalLocked();
        const head = if (can_settle) self.detachUnservableQueueLocked() else null;
        self.mutex.unlock(self.io);
        if (head != null) self.notifyDetachedFailures(head, cause);
    }

    fn settleUnservableIfNoCapacity(self: *Runtime, cause: Cause) void {
        self.mutex.lockUncancelable(self.io);
        const can_settle = self.queue_head != null and self.starting_global == 0 and
            !self.hasServableGlobalLocked() and !self.canSpawnLocked();
        const head = if (can_settle) self.detachUnservableQueueLocked() else null;
        self.mutex.unlock(self.io);
        if (head != null) self.notifyDetachedFailures(head, cause);
    }

    /// 退出发布：校验代际后记录 exited 并唤醒等待者（不按裸 id 回写当前槽）。
    fn publishExited(self: *Runtime, id: usize, gen: u64) void {
        if (id < self.slot_count and self.slots[id].generation == gen) {
            self.reg.entries[id].exited.store(true, .release);
        }
        if (id < self.slot_count) Io.Condition.broadcast(&self.mailboxes[id].wake, self.io);
        Io.Condition.broadcast(&self.jobs_avail, self.io);
        Io.Condition.broadcast(&self.idle_cv, self.io);
    }

    fn workerMain(self: *Runtime, id: usize, gen: u64) void {
        // 启动闸门：入口等待句柄/代际发布，之前不访问槽。
        self.mutex.lockUncancelable(self.io);
        while (self.slots[id].generation == gen and self.slots[id].lifecycle == .starting and !self.worker_shutdown.load(.acquire)) {
            Io.Condition.waitUncancelable(&self.mailboxes[id].wake, self.io, &self.mutex);
        }
        if (self.slots[id].generation != gen) {
            self.mutex.unlock(self.io);
            return;
        }
        self.mutex.unlock(self.io);
        const me = &self.reg.entries[id];
        const box = &self.mailboxes[id];
        while (true) {
            self.mutex.lockUncancelable(self.io);
            while (self.queue_head == null and
                !self.worker_shutdown.load(.acquire) and
                !self.controls[id].retire_requested and
                !self.controls[id].revoked and
                box.binding_key == null and
                box.pending == null)
            {
                if (!me.hasIdleMark()) {
                    self.markIdleLocked(id);
                    if (self.cfg.idle_timeout_ns > 0 and me.idle_since_us != 0) {
                        self.mutex.unlock(self.io);
                        self.wakeMasterTimed();
                        self.mutex.lockUncancelable(self.io);
                        continue;
                    }
                }
                me.wait_reason = .queue;
                Io.Condition.waitUncancelable(&self.jobs_avail, self.io, &self.mutex);
            }
            me.wait_reason = .none;
            // 路由谓词：初次进场与唤醒返回一致；已接收任务优先执行。
            if (box.binding_key != null or box.pending != null) {
                self.mutex.unlock(self.io);
                if (self.pinnedLoop(id, gen)) return;
                continue;
            }
            if (self.queue_head) |head| {
                self.queue_head = head.next;
                if (self.queue_head == null) self.queue_tail = null;
                me.markBusy();
                me.current_task = head.key;
                // M6：关闭超时监管时不读时钟（开工时刻仅 stall/run 期限需要）。
                if (self.tracksRunTime()) me.started_at.store(self.nowNs(), .monotonic);
                self.run_cancel_fn[id] = head.job.cancel;
                self.run_cancel_ctx[id] = head.job.ctx;
                self.controls[id].retire_requested = false;
                self.running += 1;
                if (self.running > self.busy_peak) self.busy_peak = self.running;
                self.mutex.unlock(self.io);
                // 仅开启期限监管时需让 Master 进入开工期限时间轴（默认关闭时为空操作）。
                self.wakeMasterTimed();

                head.job.run(head.job.ctx);

                self.mutex.lockUncancelable(self.io);
                while (self.cancel_calling[id]) {
                    Io.Condition.waitUncancelable(&self.mailboxes[id].wake, self.io, &self.mutex);
                }
                if (self.slots[id].lifecycle == .quarantined) {
                    // 已被撤销资格：不再写共享簿记，只归还节点并发布本代退出。
                    self.run_cancel_fn[id] = null;
                    self.run_cancel_ctx[id] = null;
                    self.mutex.unlock(self.io);
                    self.allocator.destroy(head);
                    self.mutex.lockUncancelable(self.io);
                    self.publishExited(id, gen);
                    self.mutex.unlock(self.io);
                    self.wakeMasterRespawn(); // 旧线程已退出，请 Master 补位回收
                    return;
                }
                self.clearRunDeadlineLocked(id);
                if (self.tracksRunTime()) me.started_at.store(0, .monotonic);
                self.run_cancel_fn[id] = null;
                self.run_cancel_ctx[id] = null;
                self.markIdleLocked(id);
                self.running -= 1;
                self.inflight -= 1;
                self.releaseNodeLocked(head);
                const drained = (self.inflight == 0);
                // M6：仅在真正排空（波次结束）时读在役/pinned 镜像；非排空完工不读原子计数。
                // 仅全局在役数高于 min_workers 才有回落空间（pinned 槽不算可回收盈余）。
                var might_reclaim = false;
                if (drained) {
                    const serving_global = self.active.load(.acquire) -|
                        self.pinned_slots.load(.monotonic);
                    might_reclaim = serving_global > @as(usize, self.cfg.min_workers);
                }
                self.mutex.unlock(self.io);
                if (drained) Io.Condition.broadcast(&self.idle_cv, self.io);
                // M6：只在期限监管开启时通知 Master 重算绝对期限；正常完工不逐任务唤醒。
                if (self.needsIdleWake()) self.wakeMasterTimed();
                // M6：回收请求合并（同一波内只发一次）；latch 由 Master 消费清零。
                if (might_reclaim and self.reclaim_pending.swap(true, .acq_rel) == false) {
                    self.requestReclaim();
                }
                continue;
            }
            if (box.pending != null or box.binding_key != null) {
                self.mutex.unlock(self.io);
                continue;
            }
            // 空闲边界：退役/停机生效，Worker 只能发布自己的退出事实。
            if (self.worker_shutdown.load(.acquire) or self.controls[id].retire_requested or self.controls[id].revoked) {
                me.beginRetiring();
                self.reg.entries[id].ack_seq = self.controls[id].command_seq;
                self.slots[id].admission = false;
                self.slots[id].lifecycle = .closed;
                self.slots[id].admission = false;
                _ = self.active.fetchSub(1, .monotonic);
                self.publishExited(id, gen);
                self.mutex.unlock(self.io);
                return;
            }
            self.mutex.unlock(self.io);
            continue;
        }
    }

    /// AS2：pinned worker 主循环。只接本会话邮箱任务，不接全局队列。
    fn pinnedLoop(self: *Runtime, id: usize, gen: u64) bool {
        const me = &self.reg.entries[id];
        const box = &self.mailboxes[id];
        {
            self.mutex.lockUncancelable(self.io);
            me.class = .pinned;
            me.waiting = true;
            me.wait_reason = .mailbox;
            self.mutex.unlock(self.io);
        }
        while (true) {
            self.mutex.lockUncancelable(self.io);
            if (box.pending) |pending| {
                box.pending = null;
                me.markBusy();
                me.class = .pinned;
                me.current_task = pending.key;
                if (self.tracksRunTime()) me.started_at.store(self.nowNs(), .monotonic);
                self.run_cancel_fn[id] = pending.job.cancel;
                self.run_cancel_ctx[id] = pending.job.ctx;
                self.running += 1;
                _ = self.pinned_running.fetchAdd(1, .monotonic);
                self.mutex.unlock(self.io);
                self.wakeMasterTimed();

                pending.job.run(pending.job.ctx);

                self.mutex.lockUncancelable(self.io);
                while (self.cancel_calling[id]) {
                    Io.Condition.waitUncancelable(&self.mailboxes[id].wake, self.io, &self.mutex);
                }
                if (self.slots[id].lifecycle == .quarantined) {
                    self.run_cancel_fn[id] = null;
                    self.run_cancel_ctx[id] = null;
                    self.publishExited(id, gen);
                    self.mutex.unlock(self.io);
                    self.wakeMasterRespawn();
                    return true;
                }
                const keep_pinned = box.binding_key != null;
                self.clearRunDeadlineLocked(id);
                if (self.tracksRunTime()) me.started_at.store(0, .monotonic);
                self.run_cancel_fn[id] = null;
                self.run_cancel_ctx[id] = null;
                self.markIdleLocked(id);
                me.class = if (keep_pinned) .pinned else .elastic;
                me.waiting = keep_pinned;
                me.wait_reason = if (keep_pinned) .mailbox else .none;
                self.running -= 1;
                satSub(&self.pinned_running);
                self.inflight -= 1;
                satSub(&self.pinned_inflight);
                if (!keep_pinned and box.pending == null) {
                    box.closed = true;
                    self.slots[id].lease = null;
                }
                const drained = (self.inflight == 0);
                // M6：仅在排空时读在役/pinned 镜像（与全局任务完工路径同口径）。
                var might_reclaim = false;
                if (drained) {
                    const serving_global = self.active.load(.acquire) -|
                        self.pinned_slots.load(.monotonic);
                    might_reclaim = serving_global > @as(usize, self.cfg.min_workers);
                }
                self.mutex.unlock(self.io);
                if (drained) Io.Condition.broadcast(&self.idle_cv, self.io);
                if (self.needsIdleWake()) self.wakeMasterTimed();
                if (might_reclaim) {
                    if (self.reclaim_pending.swap(true, .acq_rel) == false) self.requestReclaim();
                }
                if (!keep_pinned) return false;
                continue;
            }
            if (box.binding_key == null) {
                me.class = .elastic;
                me.waiting = false;
                me.wait_reason = .none;
                box.closed = true;
                self.slots[id].lease = null;
                self.mutex.unlock(self.io);
                if (self.needsIdleWake()) self.wakeMasterTimed();
                return false;
            }
            if (self.controls[id].retire_requested or self.worker_shutdown.load(.acquire) or self.controls[id].revoked) {
                satSub(&self.pinned_slots);
                box.binding_key = null;
                box.closed = true;
                self.slots[id].lease = null;
                me.beginRetiring();
                self.reg.entries[id].ack_seq = self.controls[id].command_seq;
                if (self.tracksRunTime()) me.started_at.store(0, .monotonic);
                self.slots[id].lifecycle = .closed;
                self.slots[id].admission = false;
                _ = self.active.fetchSub(1, .monotonic);
                self.publishExited(id, gen);
                self.mutex.unlock(self.io);
                return true;
            }
            me.waiting = true;
            me.wait_reason = .mailbox;
            if (!me.hasIdleMark()) self.markIdleLocked(id);
            Io.Condition.waitUncancelable(&box.wake, self.io, &self.mutex);
            self.mutex.unlock(self.io);
        }
    }

    fn clearRunDeadlineLocked(self: *Runtime, id: usize) void {
        const c = &self.controls[id];
        c.cancel_key = null;
        c.cancel_requested = false;
        c.cancel_deadline_ns = 0;
    }

    /// 单调纳秒（worker 开工时刻 / 停滞扫描用；同源同钟，差即有界）。
    pub fn nowNs(self: *const Runtime) u64 {
        return self.cfg.clock.now_ns(self.cfg.clock.ctx);
    }

    /// 单调微秒（worker 空闲起点 idle_since_us / 空闲回收判定用；同源同钟）。
    fn nowUs(self: *const Runtime) u64 {
        return @divTrunc(self.nowNs(), std.time.ns_per_us);
    }

    /// §5.5 目标容量调节器：在役数是否仍不足以消化积压（供 Master 补建循环）。
    /// `desired = min(running + ceil(backlog / load_factor) + spare, max_workers)`——
    /// 供应领先需求；默认 load_factor=1 / spare=0 时等价既有 `inflight > active`。
    /// 调用方持 mutex。
    /// 内部 API（仅为 `runtime_tests.zig` 外移用例而公开）：非测试代码勿调用。
    pub fn needsMoreLocked(self: *Runtime) bool {
        // 全局排队与运行计数不含 pinned（pinned 槽不接全局任务）：
        const pinned_running = self.pinned_running.load(.monotonic);
        const pinned_inflight = self.pinned_inflight.load(.monotonic);
        const running_global = self.running -| pinned_running;
        // 排队 = inflight - running；其中 pinned 排队 = pinned_inflight - pinned_running
        // （pinned_inflight 含在跑 pinned，不能直接从排队里扣）。
        const queued_pinned = pinned_inflight -| pinned_running;
        const queue_global = (self.inflight -| self.running) -| queued_pinned;
        const lf = @max(@as(usize, self.cfg.load_factor), 1);
        const demand = (queue_global + lf - 1) / lf;
        const desired = @min(
            running_global + demand + @as(usize, self.cfg.spare),
            @as(usize, self.cfg.max_workers),
        );
        const pinned_n = self.pinnedCountLocked();
        const serving_global = self.active.load(.monotonic) -| pinned_n;
        if (self.global_reserve > 0 and serving_global >= self.global_reserve) {
            self.global_reserve = 0;
        }
        if (serving_global < self.global_reserve) return true;
        return serving_global < desired;
    }

    /// 当前 pinned 槽数（调用方持 mutex；M6：直接用原子镜像，免全表扫描）。
    fn pinnedCountLocked(self: *const Runtime) usize {
        return self.pinned_slots.load(.monotonic);
    }

    fn idleFloorLocked(self: *const Runtime) usize {
        return @min(self.pinnedCountLocked() + self.cfg.min_workers, self.cfg.max_workers);
    }

    fn remainingServingLocked(self: *const Runtime) usize {
        var serving = self.active.load(.monotonic);
        for (self.slots[0..self.slot_count], 0..) |*sl, id| {
            if (sl.lifecycle == .quarantined) continue;
            if (self.controls[id].retire_requested and !self.reg.entries[id].exited.load(.acquire)) serving -|= 1;
        }
        return serving;
    }

    fn idleCandidateLocked(self: *const Runtime, id: usize) bool {
        const e = &self.reg.entries[id];
        const box = &self.mailboxes[id];
        return self.slots[id].lifecycle == .serving and !e.exited.load(.acquire) and
            !self.controls[id].retire_requested and box.binding_key == null and box.pending == null and
            e.state == .idle and e.class != .pinned and e.hasIdleMark();
    }

    /// §5.5 回收候选：持 mutex 把「最老空闲的 elastic worker」标 `retire`，
    /// 至多 `max_mark` 个，且不使在役数跌破 `floor`（min_workers 总量下限）。
    /// `min_age_us > 0` 时只挑空闲已满该时长者（空闲回收）；0 = 任意空闲（排空回落）。
    /// 返回标记数；只挑选 `workers.items` 范围内的活槽（未启用后缀格不参与）。
    /// 调用方负责广播唤醒（锁外）。
    /// 内部 API（仅为 `runtime_tests.zig` 外移用例而公开）：非测试代码勿调用。
    pub fn markOldestIdleLocked(
        self: *Runtime,
        floor: usize,
        max_mark: usize,
        min_age_us: u64,
        now_us: u64,
    ) usize {
        if (self.queue_head != null) return 0;
        var serving = self.remainingServingLocked();
        var marked: usize = 0;
        while (marked < max_mark and serving > floor) {
            var pick: ?usize = null;
            var best: u64 = std.math.maxInt(u64);
            for (0..self.slot_count) |id| {
                if (!self.idleCandidateLocked(id)) continue;
                const e = &self.reg.entries[id];
                if (min_age_us > 0) {
                    if (e.idle_since_us == 0) continue;
                    if (now_us -| e.idle_since_us < min_age_us) continue;
                }
                // M6：关闭空闲超时监管时无时钟戳，以单调空闲序号排序最老空闲
                // （idle_since_us 与 idle_order 皆 0 = 尚未记录空闲起点 → 视为最新）。
                const since: u64 = if (e.idle_since_us != 0)
                    e.idle_since_us
                else if (e.idle_order != 0)
                    e.idle_order
                else
                    std.math.maxInt(u64);
                if (since < best) {
                    best = since;
                    pick = id;
                }
            }
            const id = pick orelse break;
            self.controls[id].retire_requested = true;
            self.bumpControl(id);
            serving -= 1;
            marked += 1;
        }
        return marked;
    }

    /// §5.5 空闲回收降容（`idle_timeout_ns>0` 时由 Master 兜底 tick 调用）：
    /// 最老空闲 elastic 闲置超时且在役数 > min_workers → 标 retiring（worker 在空闲
    /// 边界自退，Master 锁外 join 复用槽）。步长受 `shrink_step` 限（0=不限）。
    fn reclaimIdle(self: *Runtime) void {
        if (self.cfg.idle_timeout_ns == 0) return;
        const timeout_us = @max(@as(u64, 1), self.cfg.idle_timeout_ns / std.time.ns_per_us);
        const now_us = self.nowUs();
        const max_mark = if (self.cfg.shrink_step > 0)
            @as(usize, self.cfg.shrink_step)
        else
            std.math.maxInt(usize);
        self.mutex.lockUncancelable(self.io);
        if (self.queue_head != null) {
            self.mutex.unlock(self.io);
            return;
        }
        const floor = self.idleFloorLocked();
        const marked = self.markOldestIdleLocked(floor, max_mark, timeout_us, now_us);
        self.mutex.unlock(self.io);
        if (marked > 0) Io.Condition.broadcast(&self.jobs_avail, self.io);
    }

    /// §5.5/F1：排空事件后的容量收敛（Master 唯一回收触发，纯事件、零定时器依赖）。
    /// 目标 = max(min_workers, min(本波并发达峰 busy_peak, max_workers))——并发峰值是真实
    /// 需要的并行度：微小任务风暴即使排起长队、同时 busy 峰值也低 → 排空后可回落；真需要
    /// N 路并行才保留 N。盈余（可服役 > target）→ 对**最老空闲的 elastic** worker 置
    /// retire 并广播唤醒（worker 空闲边界自退；期间来了任务则转忙自清，绝不中途误退）。
    /// §5.5 完整化：滞后死区 `keep_watermark`（serving ≤ target+keep 不动作，防抖振）+
    /// 收步长 `shrink_step`（每事件至多收 step 个，0=整波回落）。默认常量与既往一致。
    fn maybeReclaim(self: *Runtime) void {
        self.mutex.lockUncancelable(self.io);
        if (self.inflight != 0 or self.queue_head != null) {
            // 排空请求到达时已有新任务入队 → 波次未真正结束：保留峰，下个真排空再评估
            self.mutex.unlock(self.io);
            return;
        }
        const peak = self.busy_peak;
        self.busy_peak = 0;
        const pinned_n = self.pinnedCountLocked();
        const global_target = @max(
            @as(usize, self.cfg.min_workers),
            @min(peak, @as(usize, self.cfg.max_workers) -| pinned_n),
        );
        const target = @min(
            pinned_n + global_target,
            @as(usize, self.cfg.max_workers),
        );
        const serving = self.active.load(.monotonic);
        const keep = @as(usize, self.cfg.keep_watermark);
        const over = reclaimBudget(serving, target, keep, @as(usize, self.cfg.shrink_step));
        const marked = if (over == 0) 0 else self.markOldestIdleLocked(target, over, 0, 0);
        self.mutex.unlock(self.io);
        if (marked > 0) Io.Condition.broadcast(&self.jobs_avail, self.io);
    }

    /// F1：worker 完工把 `inflight` 减到 0（排空事件）后、锁外请求 Master 评估回收。
    /// 唯一回收触发——正确性不依赖定时器（stall_timeout_ns==0 的纯事件模式同样收敛）。
    fn requestReclaim(self: *Runtime) void {
        self.master_mutex.lockUncancelable(self.io);
        if (!self.shutdown_requested.load(.acquire)) {
            self.need_reclaim = true;
            self.noteEvent();
        }
        self.master_mutex.unlock(self.io);
        Io.Condition.broadcast(&self.master_cv, self.io);
        if (self.hasTimedTick()) Io.Event.set(&self.master_event, self.io); // timed 兜底模式
    }

    /// 是否需要 Master 带超时兜底 tick（停滞/运行期限/空闲回收/温存任一启用）。
    /// 全 0 = 纯事件模式：Master 睡 Condition，零定时器，无周期唤醒。
    pub fn hasTimedTick(self: *const Runtime) bool {
        return self.cfg.stall_timeout_ns > 0 or
            self.cfg.idle_timeout_ns > 0 or
            self.cfg.run_timeout_ns > 0;
    }

    /// 关闭超时监管时是否仍需记录开工时刻（仅 stall/run 期限需要；空闲期限不需要）。
    fn tracksRunTime(self: *const Runtime) bool {
        return self.cfg.stall_timeout_ns > 0 or self.cfg.run_timeout_ns > 0;
    }

    /// 关闭超时监管时是否仍需在完工边界唤醒 Master（仅期限变化需要；纯事件模式不唤醒）。
    fn needsIdleWake(self: *const Runtime) bool {
        return self.cfg.stall_timeout_ns > 0 or
            self.cfg.idle_timeout_ns > 0 or
            self.cfg.run_timeout_ns > 0;
    }

    /// §6 计算 Master 最早有效绝对期限（调用方持 master_mutex；内部锁 mutex）。
    /// 无任何期限返回 null（零周期唤醒）。
    pub fn earliestDeadlineLocked(self: *Runtime) ?u64 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.earliestDeadlineWithMutexLocked();
    }

    fn earliestDeadlineWithMutexLocked(self: *const Runtime) ?u64 {
        var best: ?u64 = null;
        const can_shrink = self.cfg.idle_timeout_ns > 0 and self.queue_head == null and
            self.remainingServingLocked() > self.idleFloorLocked();
        for (self.slots[0..self.slot_count], 0..) |*sl, id| {
            if (sl.lifecycle == .quarantined or sl.lifecycle == .closed) continue;
            const e = &self.reg.entries[id];
            const c = &self.controls[id];
            if (e.state == .busy) {
                const started = e.started_at.load(.monotonic);
                if (started != 0) {
                    if (self.cfg.stall_timeout_ns > 0 and !c.revoked) {
                        const d = started +| self.cfg.stall_timeout_ns;
                        best = runtime_support.earlierDeadline(best, d);
                    }
                    if (self.cfg.run_timeout_ns > 0 and !c.revoked and !c.cancel_requested) {
                        const d = started +| self.cfg.run_timeout_ns;
                        best = runtime_support.earlierDeadline(best, d);
                    }
                    if (!c.revoked and c.cancel_requested and c.cancel_deadline_ns != 0) {
                        best = runtime_support.earlierDeadline(best, c.cancel_deadline_ns);
                    }
                }
            } else if (can_shrink and self.idleCandidateLocked(id)) {
                const idle_ns = e.idle_since_us *| std.time.ns_per_us;
                const d = idle_ns +| @max(self.cfg.idle_timeout_ns, std.time.ns_per_us);
                best = runtime_support.earlierDeadline(best, d);
            }
        }
        return best;
    }

    const CancelCall = struct {
        slot: usize,
        f: *const fn (ctx: *anyopaque) void,
        ctx: *anyopaque,
    };

    fn revokeLocked(self: *Runtime, id: usize, now: u64, pending_out: *?tables.PendingJob) void {
        _ = now;
        const e = &self.reg.entries[id];
        const bound = self.mailboxes[id].binding_key != null;
        const ran_pinned = e.class == .pinned or bound;
        pending_out.* = self.mailboxes[id].pending;
        self.mailboxes[id].pending = null;
        self.slots[id].lifecycle = .quarantined;
        self.slots[id].admission = false;
        self.controls[id].revoke(e.current_task);
        if (self.inflight > 0) self.inflight -= 1;
        if (pending_out.* != null) {
            self.inflight -|= 1;
            self.delivering += 1;
        }
        if (self.running > 0) self.running -= 1;
        if (ran_pinned) {
            self.mailboxes[id].binding_key = null;
            self.mailboxes[id].closed = true;
            self.slots[id].lease = null;
            if (bound) satSub(&self.pinned_slots);
            // 在跑的 pinned 任务与已接收未取走的 pinned 步骤（若有）各计一次，
            // 合并为一次 RMW 扣清（够扣才多减，避免中间态越过 0）。
            satSubN(&self.pinned_inflight, if (pending_out.* != null) 2 else 1);
            satSub(&self.pinned_running);
        }
        _ = self.active.fetchSub(1, .monotonic);
        _ = self.stall_count.fetchAdd(1, .monotonic);
    }

    /// §5.2/§7.1 期限处理：运行期限先请求一次合作式取消并进入宽限期；
    /// 宽限到期或旧 stall_timeout 触发时只撤销资格（L3），不改写 Worker 执行状态。
    /// 取消钩子在锁外调用。内部 API：测试与 Master 调用。
    pub fn scanStalled(self: *Runtime) void {
        if (!self.hasTimedTick()) return;
        var calls: [64]CancelCall = undefined;
        var call_n: usize = 0;
        var pending_fails: [64]tables.PendingJob = undefined;
        var pending_n: usize = 0;
        var abandoned = false;
        self.mutex.lockUncancelable(self.io);
        const now = self.nowNs();
        for (self.slots[0..self.slot_count], 0..) |*sl, id| {
            if (sl.lifecycle == .quarantined or sl.lifecycle == .closed) continue;
            const e = &self.reg.entries[id];
            const c = &self.controls[id];
            if (e.state == .busy) {
                const started = e.started_at.load(.monotonic);
                if (started == 0) continue;
                var revoke_now = false;
                // 旧停滞预算作为硬上限保留（兼容既有测试）；M3 取消宽限独立于它。
                if (self.cfg.stall_timeout_ns > 0 and now >= started +| self.cfg.stall_timeout_ns) {
                    revoke_now = true;
                }
                if (self.cfg.run_timeout_ns > 0 and !c.revoked and !c.cancel_requested and
                    now >= started +| self.cfg.run_timeout_ns)
                {
                    if (self.run_cancel_fn[id] != null and call_n >= calls.len) continue;
                    c.cancel_requested = true;
                    c.cancel_key = e.current_task;
                    c.cancel_deadline_ns = if (self.cfg.cancel_grace_ns > 0) now +| self.cfg.cancel_grace_ns else 0;
                    self.bumpControl(id);
                    if (self.run_cancel_fn[id]) |f| {
                        self.cancel_calling[id] = true;
                        calls[call_n] = .{ .slot = id, .f = f, .ctx = self.run_cancel_ctx[id].? };
                        call_n += 1;
                    }
                    if (self.cfg.cancel_grace_ns == 0) revoke_now = true;
                } else if (!c.revoked and c.cancel_requested and c.cancel_deadline_ns != 0 and now >= c.cancel_deadline_ns) {
                    revoke_now = true;
                }
                if (revoke_now) {
                    if (self.mailboxes[id].pending != null and pending_n >= pending_fails.len) continue;
                    var pending: ?tables.PendingJob = null;
                    self.revokeLocked(id, now, &pending);
                    if (pending) |p| {
                        pending_fails[pending_n] = p;
                        pending_n += 1;
                    }
                    abandoned = true;
                }
            } else if (e.state == .idle and self.cfg.idle_timeout_ns > 0) {
                // 空闲回收由 reclaimIdle 处理（保持既有语义）；这里仅保留期限入口。
            }
        }
        self.mutex.unlock(self.io);
        for (calls[0..call_n]) |call| call.f(call.ctx);
        if (call_n > 0) {
            self.mutex.lockUncancelable(self.io);
            for (calls[0..call_n]) |call| {
                self.cancel_calling[call.slot] = false;
                Io.Condition.broadcast(&self.mailboxes[call.slot].wake, self.io);
            }
            self.mutex.unlock(self.io);
        }
        for (pending_fails[0..pending_n]) |p| {
            if (p.job.fail) |f| f(p.job.ctx, .abandoned);
            self.mutex.lockUncancelable(self.io);
            self.finishDeliveryLocked();
            self.mutex.unlock(self.io);
        }
        if (abandoned) {
            Io.Condition.broadcast(&self.idle_cv, self.io);
            // 无需等待下一次 submit 或旧代退出才能推进队列。
            self.mutex.lockUncancelable(self.io);
            const backlog = self.queue_head != null;
            self.mutex.unlock(self.io);
            if (backlog) {
                self.settleUnservableIfNoCapacity(.no_executor);
                self.requestGrow();
            }
        }
    }

    /// 有界等待停滞（已 detach）worker 自退：给 stop-标志任务退出窗口，避免 deinit 后其
    /// 返回路径触碰已释放 runtime。真卡死（永不返）在预算内不阻塞、直接放行（宿主/进程兜底）。
    fn waitStalledExits(self: *Runtime) void {
        const timeout = self.cfg.stall_timeout_ns;
        if (timeout == 0) return; // 无停滞可能
        var has_stalled = false;
        for (self.slots[0..self.slot_count], 0..) |*sl, id| {
            _ = id;
            if (sl.lifecycle == .quarantined) {
                has_stalled = true;
                break;
            }
        }
        if (!has_stalled) return;
        const budget = @min(@max(@as(u64, 20) * std.time.ns_per_ms, timeout), @as(u64, 200) * std.time.ns_per_ms);
        const step = 2 * std.time.ns_per_ms;
        const max_iters: usize = @intCast(@max(@as(u64, 1), budget / step));
        var iter: usize = 0;
        while (iter < max_iters) : (iter += 1) {
            var all_done = true;
            for (self.slots[0..self.slot_count], 0..) |*sl, id| {
                if (sl.lifecycle == .quarantined and !self.reg.entries[id].exited.load(.acquire)) {
                    all_done = false;
                    break;
                }
            }
            if (all_done) return;
            ioSleep(self.io, step);
        }
    }

    fn ioLockedBroadcastWorkers(self: *Runtime) void {
        self.mutex.lockUncancelable(self.io);
        Io.Condition.broadcast(&self.jobs_avail, self.io);
        for (self.mailboxes[0..self.slot_count]) |*m| Io.Condition.signal(&m.wake, self.io);
        self.mutex.unlock(self.io);
    }
};

// ---------------------------------------------------------------------------
// 测试（拆分至 runtime_tests.zig；此处仅纳入测试发现）
// ---------------------------------------------------------------------------

test "runtime: a global backlog before pickup and unbound residual tasks both refuse rebinding" {
    const rt = try Runtime.init(std.testing.allocator, .{ .min_workers = 2, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    var done: Io.Event = .unset;
    const job: Job = .{ .ctx = &done, .run = struct {
        fn run(ctx: *anyopaque) void {
            const event: *Io.Event = @ptrCast(@alignCast(ctx));
            event.set(Io.Threaded.global_single_threaded.io());
        }
    }.run };
    {
        rt.mutex.lockUncancelable(rt.io);
        defer rt.mutex.unlock(rt.io);
        var node: Node = .{ .job = job };
        rt.queue_head = &node;
        var ng = false;
        const binding = rt.acquirePinnedLocked(&ng);
        rt.queue_head = null;
        try std.testing.expect(binding == null);
        // 同锁构造任务已接收、已解绑、尚未领取的瞬间。
        rt.mailboxes[0].pending = .{ .key = rt.nextTaskKey(0), .job = job };
        rt.inflight = 1;
        rt.pinned_inflight.store(1, .monotonic);
        rt.reg.entries[0].beginIdle(1);
        // 另一槽模拟被全局任务占用：只有槽 0 可能成为重绑候选。
        rt.reg.entries[1].state = tables.WState.busy;
        var ng2 = false;
        try std.testing.expect(rt.acquirePinnedLocked(&ng2) == null);
        try std.testing.expectEqual(@as(usize, 0), rt.markOldestIdleLocked(0, 1, 0, 0));
        rt.jobs_avail.broadcast(rt.io);
    }
    rt.waitIdle();
    try std.testing.expect(done.isSet());
    try std.testing.expectEqual(@as(usize, 0), rt.pinned_inflight.load(.monotonic));
    // 残留任务已被消费，邮箱清空后才允许重绑（保守预留：仍有足够可服务线程）。
    // 构造占用的槽 1 恢复空闲后，重绑应命中槽 0（邮箱已清空）。
    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[1].beginIdle(0);
    rt.mutex.unlock(rt.io);
    const rebind = rt.acquirePinned() orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 0), rebind);
    rt.releasePinned(rebind);
}

comptime {
    if (@import("builtin").is_test) _ = @import("runtime_tests.zig");
}
