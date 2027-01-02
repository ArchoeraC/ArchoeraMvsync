// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

//! 调度簿记内部表（docs/archive/engine-master-pool-design.md §5 / §6.2）
//!
//! 两套"格子"的分工（§5，避免混淆）：
//!   - `WorkerTable`（worker 状态注册表，键 = worker/线程）：state / idle_since /
//!     reclaimable / task_ref / class / waiting。**该 worker 独占写**（单写者），Master
//!     只读聚合 → 回收决策与空闲集合查询；
//!   - `SlotTable`（槽位表，键 = 任务执行位）：{task_ref, epoch}。槽位固定、线程可换 →
//!     派发与重派（换线程不换槽，§6.2）。
//!
//! 范围（用户定 2026-09-09）：**数据结构 + 单测，不接调度**。字段当前为普通内存——
//! 生产接线时按 §5「每格自写 + Master 读」改为单写者原子/无锁语义，并并入 kernel_init
//! 定容预分配（§5.4 no-alloc）。本文件固定容量由调用方 allocator 提供。

const std = @import("std");

/// worker 当前状态（§5 记录字段草案）
pub const WState = enum(u8) {
    idle,
    busy,
    retiring,
};

/// worker 任务类（§5.5：pinned = 挂着长流/播放；elastic = 短任务或空闲，参与伸缩）
pub const Class = enum(u8) {
    pinned,
    elastic,
};

/// 任务未执行即终结的原因（§4.2 内部终态映射：资源失败 → IO 失败；主动中止 → Aborted）。
pub const Cause = enum(u8) {
    cancelled,
    timed_out,
    abandoned,
    no_executor,
    shutting_down,
};

/// 已接收任务（phase ② 通用可执行体）。
/// `fail` 是「已接收但未运行」的失败通知能力；null 表示旧 Job 无失败通知能力。
pub const Job = struct {
    run: *const fn (ctx: *anyopaque) void,
    ctx: *anyopaque,
    fail: ?*const fn (ctx: *anyopaque, cause: Cause) void = null,
    /// 可选合作式取消钩子（§7.1 L2）：必须在调用方生命周期内有效、线程安全、
    /// 可重复调用、不阻塞。M3 不据此提前释放任何上下文；未提供者仅观察/撤销资格。
    cancel: ?*const fn (ctx: *anyopaque) void = null,
};

/// 池代际身份（零保留无效）。
pub const PoolKey = u64;

/// `TaskKey = (PoolKey, task_slot, sequence)`：每次租出任务记录。
pub const TaskKey = struct {
    pool_epoch: PoolKey = 0,
    task_slot: u32 = 0,
    sequence: u64 = 0,

    pub fn isValid(self: TaskKey) bool {
        return self.pool_epoch != 0 and self.sequence != 0;
    }

    pub fn eql(self: TaskKey, other: TaskKey) bool {
        return self.pool_epoch == other.pool_epoch and
            self.task_slot == other.task_slot and
            self.sequence == other.sequence;
    }
};

/// `WorkerKey = (PoolKey, slot, generation)`：每次尝试发布新线程（失败也不回滚旧编号）。
pub const WorkerKey = struct {
    pool_epoch: PoolKey = 0,
    slot: u32 = 0,
    generation: u64 = 0,

    pub fn isValid(self: WorkerKey) bool {
        return self.pool_epoch != 0 and self.generation != 0;
    }

    pub fn eql(self: WorkerKey, other: WorkerKey) bool {
        return self.pool_epoch == other.pool_epoch and
            self.slot == other.slot and
            self.generation == other.generation;
    }
};

/// `BindingKey = (WorkerKey, bind_seq)`：每次专属绑定；旧会话 release 对新绑定无效。
pub const BindingKey = struct {
    worker: WorkerKey = .{},
    bind_seq: u64 = 0,

    pub fn isValid(self: BindingKey) bool {
        return self.worker.isValid() and self.bind_seq != 0;
    }

    pub fn eql(self: BindingKey, other: BindingKey) bool {
        return self.worker.eql(other.worker) and self.bind_seq == other.bind_seq;
    }

    pub fn slotId(self: BindingKey) usize {
        return @intCast(self.worker.slot);
    }

    pub fn bindSeq(self: BindingKey) u64 {
        return self.bind_seq;
    }
};

/// `StreamKey = (stream_id, epoch)`：seek/重建/关闭使旧请求失效。
pub const StreamKey = struct {
    stream_id: u64 = 0,
    epoch: u64 = 0,

    pub fn isValid(self: StreamKey) bool {
        return self.stream_id != 0 and self.epoch != 0;
    }

    pub fn eql(self: StreamKey, other: StreamKey) bool {
        return self.stream_id == other.stream_id and self.epoch == other.epoch;
    }
};

/// Worker 公开的执行事实（本代 Worker 独占写；外部只读已发布快照）。
pub const WaitReason = enum(u8) {
    none,
    queue,
    mailbox,
    retire,
    shutdown,
};

/// worker 状态注册表一格（§5：该 worker 独占写，Master 只读聚合）
pub const WorkerState = struct {
    state: WState = .idle,
    /// 进入 idle 的时刻（µs 时钟源由调用方定；回收判据之一，§5.1 兜底）
    idle_since_us: u64 = 0,
    /// 空闲序号（仅关闭超时监管时用于「最老空闲」排序；不读时钟，每轮空闲递增）
    idle_order: u64 = 0,
    /// 是否可回收（pinned 及总量 ≤ min_floor 之下为 false）
    reclaimable: bool = true,
    /// 当前绑定任务（句柄；长流会话常驻）
    task_ref: ?u32 = null,
    /// pinned = 长流/播放会话；elastic = 短任务或空闲
    class: Class = .elastic,
    /// pinned 会话在合法消费等待/暂停中置位（§5.2 层2：停滞判定须排除）
    waiting: bool = false,
    /// 当前任务身份（领取时发布，完工/让出后清空；仅 Worker 写）。
    current_task: ?TaskKey = null,
    /// 已发布开工时刻（单调 ns；0 = 未开工；原子快照供监管只读）。
    started_at: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),
    /// 进度序号与最近有效进度时刻（仅由可验证推进刷新）。
    progress_seq: u64 = 0,
    progress_at: u64 = 0,
    /// 等待原因与上限（0 = 无上限）。
    wait_reason: WaitReason = .none,
    wait_until: u64 = 0,
    /// 已确认的 Master 控制序号（Worker 回报，不清主控命令）。
    ack_seq: u64 = 0,
    /// 本代线程退出发布（worker 写，Master/回收方原子读；代际校验后写）。
    exited: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    /// worker 自提交：开工（§5.1 state 先行更新——先 busy 再执行）
    pub fn beginBusy(self: *WorkerEntry, task_ref: u32, class: Class) void {
        self.state = .busy;
        self.task_ref = task_ref;
        self.class = class;
        self.waiting = false;
        self.wait_reason = .none;
        self.wait_until = 0;
    }

    /// worker 自提交：开工但未绑定任务句柄（runtime 通用 Job 层用；task 接线后走 beginBusy）
    pub fn markBusy(self: *WorkerEntry) void {
        self.state = .busy;
        self.waiting = false;
        self.wait_reason = .none;
        self.wait_until = 0;
    }

    /// worker 自提交：转空闲（§5.1：先置 idle + idle_since 再进 cv）
    pub fn beginIdle(self: *WorkerEntry, now_us: u64) void {
        self.state = .idle;
        self.idle_since_us = now_us;
        self.idle_order = 0;
        self.task_ref = null;
        self.class = .elastic;
        self.waiting = false;
        self.current_task = null;
        self.wait_reason = .none;
        self.wait_until = 0;
    }

    /// worker 自提交：转空闲但不读时钟（关闭空闲超时监管时用；以单调序号排序「最老空闲」）。
    pub fn beginIdleOrder(self: *WorkerEntry, order: u64) void {
        self.state = .idle;
        self.idle_since_us = 0;
        self.idle_order = order;
        self.task_ref = null;
        self.class = .elastic;
        self.waiting = false;
        self.current_task = null;
        self.wait_reason = .none;
        self.wait_until = 0;
    }

    /// 是否有空闲标记（idle_since_us 或 idle_order 非零；两者皆 0 = 尚未记录空闲起点）。
    pub fn hasIdleMark(self: *const WorkerEntry) bool {
        return self.idle_since_us != 0 or self.idle_order != 0;
    }

    /// worker 自提交：将退役（收尾后从线程函数返回，不自杀；Master join）
    pub fn beginRetiring(self: *WorkerEntry) void {
        self.state = .retiring;
        self.reclaimable = false;
        self.current_task = null;
        self.wait_reason = .retire;
        self.wait_until = 0;
    }

    /// Master 只读判定：是否进入回收候选（state==idle 且可回收，busy/pinned 永不入）
    pub fn isReclaimCandidate(self: *const WorkerEntry) bool {
        return self.state == .idle and self.reclaimable;
    }
};

/// 兼容旧名：WorkerEntry 即公开的 WorkerState。
pub const WorkerEntry = WorkerState;

/// `WorkerControl`：Master 裁决；提交入口只能发请求。撤销对本代不可逆。
pub const ShutdownMode = enum(u8) {
    none,
    drain,
};

pub const WorkerControl = struct {
    command_seq: u64 = 0,
    retire_requested: bool = false,
    cancel_key: ?TaskKey = null,
    /// 已发一次合作式取消（不重复回调）；取消宽限到期后才进入撤销隔离。
    cancel_requested: bool = false,
    cancel_deadline_ns: u64 = 0,
    revoked: bool = false,
    shutdown_mode: ShutdownMode = .none,

    pub fn requestRetire(self: *WorkerControl) void {
        self.command_seq +%= 1;
        if (self.command_seq == 0) self.command_seq = 1;
        self.retire_requested = true;
    }

    pub fn revoke(self: *WorkerControl, key: ?TaskKey) void {
        self.command_seq +%= 1;
        if (self.command_seq == 0) self.command_seq = 1;
        self.revoked = true;
        self.cancel_key = key;
    }

    pub fn requestShutdown(self: *WorkerControl) void {
        self.command_seq +%= 1;
        if (self.command_seq == 0) self.command_seq = 1;
        self.shutdown_mode = .drain;
    }
};

/// `WorkerSlot`：bootstrap 独占创建，交接后 Master 独占生命周期。
pub const SlotLifecycle = enum(u8) {
    empty,
    starting,
    serving,
    quarantined,
    closed,
};

pub const WorkerSlot = struct {
    slot_id: u32 = 0,
    generation: u64 = 0,
    lifecycle: SlotLifecycle = .empty,
    /// 可空所有权：取走即置空；join 一次后不恢复。
    handle: ?std.Thread = null,
    admission: bool = false,
    lease: ?BindingKey = null,
    record_ref: ?*anyopaque = null,
    bind_seq: u64 = 0,

    /// 递增代际；溢出时封闭槽（返回 false），不允许环绕命中旧对象。
    pub fn advanceGeneration(self: *WorkerSlot) bool {
        if (self.generation == std.math.maxInt(u64)) return false;
        self.generation += 1;
        return true;
    }

    pub fn takeHandle(self: *WorkerSlot) ?std.Thread {
        const h = self.handle;
        self.handle = null;
        return h;
    }
};

/// `WorkerMailbox`：授权提交入口写入，指定 Worker 取走；单槽不覆盖。
pub const PendingJob = struct {
    key: TaskKey,
    job: Job,
};

pub const WorkerMailbox = struct {
    binding_key: ?BindingKey = null,
    pending: ?PendingJob = null,
    wake: std.Io.Condition = .init,
    closed: bool = true,
};

/// 聚合摘要（Master 每次事件唤醒/带超时到点时的 O(1) 读，§5.5 调节器输入）
pub const Summary = struct {
    idle: usize = 0,
    busy: usize = 0,
    retiring: usize = 0,
    pinned: usize = 0,
    /// 最老空闲 worker 下标（无空闲 = null）
    oldest_idle: ?usize = null,
};

/// worker 状态注册表：集中一块，每 worker 一格
pub const WorkerTable = struct {
    entries: []WorkerState,

    pub fn init(allocator: std.mem.Allocator, cap: usize) !WorkerTable {
        const entries = try allocator.alloc(WorkerState, cap);
        for (entries) |*e| e.* = .{};
        return .{ .entries = entries };
    }

    pub fn deinit(self: *WorkerTable, allocator: std.mem.Allocator) void {
        allocator.free(self.entries);
        self.entries = &.{};
    }

    pub fn len(self: *const WorkerTable) usize {
        return self.entries.len;
    }

    /// 只读聚合（原子读/位图语义生产接线时落；骨架为单线程确定性扫描）
    pub fn summarize(self: *const WorkerTable) Summary {
        var s = Summary{};
        for (self.entries, 0..) |*e, i| {
            switch (e.state) {
                .idle => {
                    s.idle += 1;
                    if (s.oldest_idle == null or e.idle_since_us < self.entries[s.oldest_idle.?].idle_since_us) {
                        s.oldest_idle = i;
                    }
                },
                .busy => s.busy += 1,
                .retiring => s.retiring += 1,
            }
            if (e.class == .pinned) s.pinned += 1;
        }
        return s;
    }
};

/// 槽位一格（任务执行位；槽固定、线程可换，§6.2）
pub const SlotEntry = struct {
    task_ref: ?u32 = null,
    /// 世代号：换线程不换槽时递增，旧线程凭 epoch 检测自己被解绑（§6.2 一致性）
    epoch: u32 = 0,
    /// 是否已被占用（acquire 预留即置位；未绑任务 = 保留位，满即拒面计数）
    occupied: bool = false,
};

/// 槽位表：固定任务位，容量即并发上限（§5.5 S = max_streams + max_cap_elastic）
pub const SlotTable = struct {
    slots: []SlotEntry,

    pub fn init(allocator: std.mem.Allocator, cap: usize) !SlotTable {
        const slots = try allocator.alloc(SlotEntry, cap);
        @memset(slots, .{});
        return .{ .slots = slots };
    }

    pub fn deinit(self: *SlotTable, allocator: std.mem.Allocator) void {
        allocator.free(self.slots);
        self.slots = &.{};
    }

    /// 取一个空闲槽并**预留**（确定性：最低空闲位；满 = null → InstanceLimit 面，§5.4 满即拒）。
    /// 预留后须在临界区立即 bind(task_ref) 或 unbind 归还。
    pub fn acquire(self: *SlotTable) ?usize {
        for (self.slots, 0..) |*sl, i| {
            if (!sl.occupied) {
                sl.occupied = true;
                return i;
            }
        }
        return null;
    }

    /// 绑定任务到已预留槽（Master 写），返回新 epoch（线程开工前先写槽再写自身 busy，§6.2）
    pub fn bind(self: *SlotTable, idx: usize, task_ref: u32) u32 {
        std.debug.assert(self.slots[idx].occupied);
        const sl = &self.slots[idx];
        sl.task_ref = task_ref;
        sl.epoch +%= 1;
        return sl.epoch;
    }

    /// 归还槽（卡死重派/任务完成：清 task_ref、释放预留，槽空可再 acquire，§6.2）
    pub fn unbind(self: *SlotTable, idx: usize) ?u32 {
        const sl = &self.slots[idx];
        const t = sl.task_ref;
        sl.task_ref = null;
        sl.occupied = false;
        return t;
    }

    pub fn isBound(self: *const SlotTable, idx: usize) bool {
        return self.slots[idx].task_ref != null;
    }

    pub fn isOccupied(self: *const SlotTable, idx: usize) bool {
        return self.slots[idx].occupied;
    }
};

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

test "tables: worker lifecycle transitions and aggregation (busy/idle/retiring/pinned)" {
    var wt = try WorkerTable.init(testing.allocator, 4);
    defer wt.deinit(testing.allocator);

    // 初始全 idle（reclaimable）
    var s = wt.summarize();
    try testing.expectEqual(@as(usize, 4), s.idle);
    try testing.expectEqual(@as(usize, 0), s.busy);

    // 2 个开工（elastic 短任务），1 个变 pinned 长流
    wt.entries[0].beginBusy(10, .elastic);
    wt.entries[1].beginBusy(11, .elastic);
    wt.entries[2].beginBusy(12, .pinned);
    // busy 永不入回收候选
    try testing.expect(!wt.entries[0].isReclaimCandidate());

    s = wt.summarize();
    try testing.expectEqual(@as(usize, 1), s.idle);
    try testing.expectEqual(@as(usize, 3), s.busy);
    try testing.expectEqual(@as(usize, 1), s.pinned);

    // pinned 完工回 idle（§5.5：class 回落 elastic）
    wt.entries[2].beginIdle(1000);
    try testing.expectEqual(@as(usize, 0), wt.summarize().pinned);
    try testing.expect(wt.entries[2].isReclaimCandidate());

    // 一个转 retiring（Master 决定回收后）
    wt.entries[0].beginRetiring();
    s = wt.summarize();
    try testing.expectEqual(@as(usize, 1), s.retiring);
    try testing.expect(!wt.entries[0].isReclaimCandidate());

    // oldest_idle 指向最老空闲
    wt.entries[1].beginIdle(5000); // 比 entries[2] 的 1000 更晚
    wt.entries[3].beginIdle(50);
    try testing.expectEqual(@as(?usize, 3), wt.summarize().oldest_idle);
}

test "tables: slot acquire/bind/epoch/unbind and rejection when full" {
    var st = try SlotTable.init(testing.allocator, 3);
    defer st.deinit(testing.allocator);

    _ = st.acquire().?;
    const a = st.acquire().?;
    _ = st.acquire().?;
    try testing.expect(st.acquire() == null); // 满（3/3 已取）

    const e1 = st.bind(a, 101);
    try testing.expect(st.isBound(a));
    // 换线程不换槽：同槽重派（epoch 递增，旧线程可检测解绑）
    const e2 = st.bind(a, 102);
    try testing.expect(e2 != e1);
    try testing.expectEqual(@as(?u32, 102), st.slots[a].task_ref);

    // 卡死重派：解绑 → 槽空 → 可再 acquire
    try testing.expectEqual(@as(?u32, 102), st.unbind(a));
    try testing.expect(!st.isBound(a));
    _ = st.acquire().?;
}

test "tables: M2/M5 WorkerControl revocation is irreversible, WorkerSlot handle and generation, WorkerMailbox single slot" {
    var c = WorkerControl{};
    const t = TaskKey{ .pool_epoch = 1, .task_slot = 2, .sequence = 3 };
    c.revoke(t);
    try testing.expect(c.revoked);
    try testing.expectEqual(t, c.cancel_key.?);
    const seq = c.command_seq;
    c.requestRetire();
    try testing.expect(c.revoked); // 撤销后仍保持不可逆
    try testing.expect(c.retire_requested);
    try testing.expect(c.command_seq > seq);

    var sl = WorkerSlot{ .slot_id = 7 };
    try testing.expect(sl.advanceGeneration());
    try testing.expectEqual(@as(u64, 1), sl.generation);
    // 代际溢出封闭槽，不环绕命中旧对象。
    sl.generation = std.math.maxInt(u64);
    try testing.expect(!sl.advanceGeneration());
    try testing.expectEqual(std.math.maxInt(u64), sl.generation);
    try testing.expect(sl.takeHandle() == null); // 空句柄取走仍为空

    var mb = WorkerMailbox{};
    try testing.expect(mb.closed);
    try testing.expect(mb.pending == null);
    const key = BindingKey{ .worker = .{ .pool_epoch = 1, .slot = 0, .generation = 1 }, .bind_seq = 1 };
    mb.binding_key = key;
    mb.closed = false;
    const job = Job{ .run = struct {
        fn f(_: *anyopaque) void {}
    }.f, .ctx = undefined };
    mb.pending = .{ .key = t, .job = job };
    try testing.expect(mb.pending != null); // 单槽 pending，不覆盖队列
    try testing.expect(mb.binding_key.?.eql(key));
}
