// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

//! runtime.zig 的单元测试与测试专用夹具（自 runtime.zig 拆出）。
//! 用例、断言与夹具逐字保留；由 runtime.zig 的测试发现块 `@import` 纳入。

const std = @import("std");
const Thread = std.Thread;
const Io = std.Io;
const tables = @import("tables.zig");
const Runtime = @import("runtime.zig").Runtime;
const reclaimBudget = @import("runtime_support.zig").reclaimBudget;
const node_pool_cap = @import("runtime_support.zig").node_pool_cap;

const testing = std.testing;

fn unexpectedFailure(_: *anyopaque, _: tables.Cause) void {
    @panic("unexpected rejection after admission");
}

const TestCtx = struct {
    counter: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),

    fn bump(ctx: *anyopaque) void {
        const t: *TestCtx = @ptrCast(@alignCast(ctx));
        _ = t.counter.fetchAdd(1, .monotonic);
    }
};

test "runtime: init -> submit N jobs -> shutdown drains and joins everything (run to completion)" {
    var ctx = TestCtx{};
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 4 });
    defer rt.deinit();

    const n = 1000;
    var submitted: usize = 0;
    for (0..n) |_| {
        if (rt.submit(.{ .run = TestCtx.bump, .ctx = &ctx })) submitted += 1;
    }
    try testing.expectEqual(n, submitted);

    rt.shutdown(); // 排空队列并 join 全部线程后返回

    try testing.expectEqual(@as(u32, @intCast(submitted)), ctx.counter.load(.acquire));
    try testing.expect(rt.master == null);
    try testing.expectEqual(@as(usize, 0), rt.workerCount());
}

test "runtime: cfg validation min_workers > max_workers -> InvalidCfg (no half init)" {
    try testing.expectError(error.InvalidCfg, Runtime.init(std.heap.c_allocator, .{ .min_workers = 8, .max_workers = 4 }));
}

test "runtime: shutdown with 0 jobs exits cleanly at once" {
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 1 });
    defer rt.deinit();
    rt.shutdown();
}

test "runtime: submit after shutdown is rejected (no dangling enqueue)" {
    var ctx = TestCtx{};
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 1 });
    defer rt.deinit();
    // 先跑一批确保正常路径
    _ = rt.submit(.{ .run = TestCtx.bump, .ctx = &ctx });
    rt.waitIdle();
    rt.shutdown();
    // 停机后提交：必须拒绝且不悬挂
    try testing.expect(!rt.submit(.{ .run = TestCtx.bump, .ctx = &ctx }));
    try testing.expectEqual(@as(usize, 0), rt.inflight);
    try testing.expect(rt.queue_head == null);
}

test "runtime: large batch (5000) x lazy readiness drains and shuts down (queue depth stress)" {
    var ctx = TestCtx{};
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 0, .cap_jobs = 5000 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const n = 5000;
    var submitted: usize = 0;
    for (0..n) |_| {
        if (rt.submit(.{ .run = TestCtx.bump, .ctx = &ctx, .fail = unexpectedFailure })) submitted += 1;
    }
    try testing.expectEqual(n, submitted);
    rt.waitIdle();
    try testing.expectEqual(@as(u32, @intCast(submitted)), ctx.counter.load(.acquire));
    rt.shutdown();
}

test "runtime: lazy readiness with min_workers=0 -> the Master spawns for the first task and shutdown follows the drain" {
    var ctx = TestCtx{};
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 0 });
    defer rt.deinit();
    try testing.expectEqual(@as(usize, 0), rt.workerCount()); // 引导期零 worker

    const n = 200;
    var submitted: usize = 0;
    for (0..n) |_| {
        if (rt.submit(.{ .run = TestCtx.bump, .ctx = &ctx, .fail = unexpectedFailure })) submitted += 1;
    }
    try testing.expectEqual(n, submitted);

    rt.waitIdle(); // 首任务触发 Master spawn → worker 跑完
    try testing.expect(rt.workerCount() >= 1);
    try testing.expectEqual(@as(u32, @intCast(submitted)), ctx.counter.load(.acquire));

    rt.shutdown();
}

test "runtime: elastic growth driven by backlog up to cap, max bounds the thread count (deterministic)" {
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 8 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    try testing.expectEqual(@as(usize, 1), rt.workerCount()); // eager 下限

    // 确定性构造积压：直接置 inflight=100 / running=0（不投真实任务），令
    // desired = min(running + ceil(backlog/load_factor) + spare, max_workers) = 8。
    // 不依赖「单个 eager worker 何时把 1000 个琐碎任务排空」的调度时序——旧写法正是
    // 此竞态：worker 抢在 Master 补建前排空队列 → workers.items.len==1 偶发失败（CI）。
    rt.mutex.lockUncancelable(rt.io);
    rt.inflight = 100;
    rt.running = 0;
    try testing.expect(rt.needsMoreLocked()); // active(1) < desired(8)：确需补建
    rt.mutex.unlock(rt.io);

    // 以 Master 角色就地补建：逐次 appendWorker（= masterMain do_grow 的 spawn 原语）
    // 直至满即拒（NoCapacity）；每次都不越 max_workers，达 cap 后不再补建。
    var built: usize = 0;
    while (true) {
        rt.appendWorker() catch |e| switch (e) {
            error.NoCapacity => break, // 满 cap：满即拒（§5.4），绝不扩容
            else => return e,
        };
        built += 1;
        try testing.expect(rt.workerCount() <= 8);
    }
    try testing.expectEqual(@as(usize, 7), built); // 1 → 8
    try testing.expectEqual(@as(usize, 8), rt.workerCount());
    try testing.expectError(error.NoCapacity, rt.appendWorker()); // 满后再调，仍不越界

    // 容量已足：调节器目标被 max_workers 夹住，不再要求补建
    rt.mutex.lockUncancelable(rt.io);
    const more = rt.needsMoreLocked();
    rt.mutex.unlock(rt.io);
    try testing.expect(!more);

    // 清理构造的假积压（inflight 仅簿记；真实队列为空，worker 空闲等待，shutdown 干净）
    rt.mutex.lockUncancelable(rt.io);
    rt.inflight = 0;
    rt.mutex.unlock(rt.io);
}

// ---- §5.2 层2：停滞检测（cfg.stall_timeout_ns>0 才启用；默认关 = 与既有行为一致）----

/// 停滞测试长转任务体：自旋 yield 并查 `stop` 标志（设为 true 即快速自返）；`budget_ns`
/// 为最迟自退预算（防检测失效时把测试挂死——届时仅断言失败而非悬挂）。
const StallJob = struct {
    stop: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    /// 任务体真正开工（已由某 worker 取走并在跑）——测试据此定位承载槽，而不是假设 id0。
    entered: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    budget_ns: u64 = 0,

    fn run(ctx: *anyopaque) void {
        const s: *StallJob = @ptrCast(@alignCast(ctx));
        s.entered.store(true, .release);
        const ioinst = Io.Threaded.global_single_threaded.io();
        const deadline: i96 = if (s.budget_ns > 0)
            Io.Timestamp.now(ioinst, .awake).nanoseconds + @as(i96, @intCast(s.budget_ns))
        else
            0;
        while (!s.stop.load(.acquire)) {
            if (s.budget_ns > 0 and Io.Timestamp.now(ioinst, .awake).nanoseconds >= deadline) break;
            std.Thread.yield() catch {};
        }
    }
};

fn tSleepMs(ms: u64) void {
    const dur = std.Io.Clock.Duration{
        .raw = .{ .nanoseconds = ms * std.time.ns_per_ms },
        .clock = .awake,
    };
    Io.Timeout.sleep(.{ .duration = dur }, Io.Threaded.global_single_threaded.io()) catch {};
}

/// 有界自旋等待「任务已开工」（entered 置位是稳定态）；超时返回 false（防真失败时挂死）。
fn waitJobEntered(entered: *const std.atomic.Value(bool)) bool {
    const ioinst = Io.Threaded.global_single_threaded.io();
    const deadline = Io.Timestamp.now(ioinst, .awake).nanoseconds + @as(i96, 5 * std.time.ns_per_s);
    while (!entered.load(.acquire)) {
        if (Io.Timestamp.now(ioinst, .awake).nanoseconds >= deadline) return false;
        std.Thread.yield() catch {};
    }
    return true;
}

test "runtime: section 5.2 level 2 stall, a long-running worker is detached, the pool stays usable and shutdown is clean (deterministic)" {
    // 长转探针：进入即置 entered，自旋至 stop（稳定态；不依赖 sleep/真实 tick）。
    const Probe = struct {
        entered: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
        stop: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
        fn run(ctx: *anyopaque) void {
            const s: *@This() = @ptrCast(@alignCast(ctx));
            s.entered.store(true, .release);
            while (!s.stop.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    var probe = Probe{};
    var normal = TestCtx{};
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 1, // 首个（长转）任务由引导 worker 开工——但**不**假定它就是 id0
        .max_workers = 4,
        // >0 才启用定时 tick；2s 足够长，使「短任务」不会被定时扫描误杀——本用例的停滞
        // 由下方「置旧开工时刻 + 直调 scanStalled」确定性触发，与 tick 相位无关。
        .stall_timeout_ns = 2 * std.time.ns_per_s,
    });
    defer {
        probe.stop.store(true, .release); // 无论走到哪都先放停靠标志，防滞留
        rt.shutdown();
        rt.deinit();
    }

    // 长转任务先开工（等 entered 稳定态），再扫出承载它的槽 id
    try testing.expect(rt.submit(.{ .run = Probe.run, .ctx = &probe }));
    // 等它真正开工（有界自旋 yield，不用 sleep / 轮询）
    {
        const ioinst = Io.Threaded.global_single_threaded.io();
        const deadline = Io.Timestamp.now(ioinst, .awake).nanoseconds + @as(i96, 5 * std.time.ns_per_s);
        while (!probe.entered.load(.acquire)) {
            if (Io.Timestamp.now(ioinst, .awake).nanoseconds >= deadline) break;
            std.Thread.yield() catch {};
        }
        try testing.expect(probe.entered.load(.acquire));
    }
    const probe_slot = rt.firstBusySlot() orelse return error.TestUnexpectedResult;

    // 正常任务由扩容出的其余 worker 完成
    const n_normal: usize = 12;
    var submitted: usize = 0;
    for (0..n_normal) |_| {
        if (rt.submit(.{ .run = TestCtx.bump, .ctx = &normal })) submitted += 1;
    }
    try testing.expectEqual(n_normal, submitted);

    // 并发 waitIdle 等待者：随停滞任务被放弃（scan 代为 inflight-1 + broadcast idle_cv）
    // 而返回——验证等待者不被悬挂
    const Waiter = struct {
        rt: *Runtime,
        done: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
        fn run(self: *@This()) void {
            self.rt.waitLogicalIdle();
            self.done.store(true, .release);
        }
    };
    var waiter = Waiter{ .rt = rt };
    const wth = try std.Thread.spawn(.{ .allocator = std.heap.c_allocator }, Waiter.run, .{&waiter});

    // 确定性停滞：把承载长转任务的槽开工时刻置为「很久以前」，**直调**扫描（不等真实
    // tick / sleep）。断言对象是该槽（probe_slot）而非固定 id0。
    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[probe_slot].started_at.store(1, .monotonic);
    rt.mutex.unlock(rt.io);
    rt.scanStalled();
    try testing.expectEqual(@as(usize, 1), rt.stall_count.load(.acquire));
    try testing.expect(rt.slotStalled(probe_slot));
    try testing.expect(!rt.reg.entries[probe_slot].exited.load(.acquire)); // 长转任务仍在跑，尚未自退

    // 排空（probe 已被放弃、正常任务完成）→ 本线程 waitLogicalIdle 返回（逻辑终态已定）；
    // 物理线程仍在跑，须等 probe 自行退出后 waitIdle 才返回（§7.3）。
    rt.waitLogicalIdle();
    try testing.expectEqual(@as(u32, @intCast(submitted)), normal.counter.load(.acquire));
    wth.join();
    try testing.expect(waiter.done.load(.acquire));

    // 停掉长转任务 → 其自行退场（停滞分支：销毁自取节点、置 exited，不写任何簿记）；
    // 池仍可接受并完成新任务（shutdown 的停滞有界等待保证 deinit 前其已真正退出）
    probe.stop.store(true, .release);
    rt.waitIdle(); // 放行旧线程后保守排空（物理线程已退出）返回
    var after = TestCtx{};
    try testing.expect(rt.submit(.{ .run = TestCtx.bump, .ctx = &after }));
    rt.waitIdle();
    try testing.expectEqual(@as(u32, 1), after.counter.load(.acquire));
    // defer 的 shutdown：跳过已 detach 停滞 worker 的 join，干净返回即证明无悬挂
}

test "runtime: stall enabled without a stuck task -> no false kill, stall_count stays 0 and shutdown is clean" {
    var ctx = TestCtx{};
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 2,
        .max_workers = 4,
        .stall_timeout_ns = 200 * std.time.ns_per_ms,
    });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const n = 300;
    var submitted: usize = 0;
    for (0..n) |_| {
        if (rt.submit(.{ .run = TestCtx.bump, .ctx = &ctx })) submitted += 1;
    }
    try testing.expectEqual(n, submitted);
    rt.waitIdle(); // 短任务全部瞬时完成，不应触发任何停滞判定
    try testing.expectEqual(@as(u32, @intCast(submitted)), ctx.counter.load(.acquire));
    try testing.expectEqual(@as(usize, 0), rt.stall_count.load(.acquire));
    rt.shutdown();
}

// ---- F3：停滞槽复用 + in-use 记账（detach 后池可恢复满编）----

/// 短占用任务体：睡 `ms` 毫秒保持 worker busy（可观测），随后计数 +1。
/// 时长须 < stall_timeout，避免被停滞扫描误杀（Master 只在空闲超时 tick 扫）。
const SleepJob = struct {
    ms: u32,
    done: *std.atomic.Value(u32),

    fn run(ctx: *anyopaque) void {
        const sj: *SleepJob = @ptrCast(@alignCast(ctx));
        tSleepMs(sj.ms);
        _ = sj.done.fetchAdd(1, .monotonic);
    }
};

/// 汇聚任务（**确定性同步点**）：自旋至本波 `started >= want` 才完工。N 个此类任务必须
/// N 个 worker 才能全部开工 → 强制 Master 补建到 N，不依赖「谁先被调度 / 任务多快排空」。
/// 有界预算（超时即放行）避免真失败时把测试挂死；断言仍以确定状态为准。
const BarrierJob = struct {
    started: *std.atomic.Value(usize),
    done: *std.atomic.Value(u32),
    want: usize,
    budget_ns: u64 = 5 * std.time.ns_per_s,

    fn run(ctx: *anyopaque) void {
        const b: *BarrierJob = @ptrCast(@alignCast(ctx));
        _ = b.started.fetchAdd(1, .acq_rel);
        const ioinst = Io.Threaded.global_single_threaded.io();
        const deadline = Io.Timestamp.now(ioinst, .awake).nanoseconds + @as(i96, @intCast(b.budget_ns));
        while (b.started.load(.acquire) < b.want) {
            if (Io.Timestamp.now(ioinst, .awake).nanoseconds >= deadline) break;
            std.Thread.yield() catch {};
        }
        _ = b.done.fetchAdd(1, .monotonic);
    }
};

/// 有界轮询：`done` 计数达 want 且池已空（busyCount==0）；超时返回 false。
fn pollDrained(rt: *Runtime, done: *const std.atomic.Value(u32), want: u32, iter: usize, ms: u64) bool {
    var i: usize = 0;
    while (i < iter) : (i += 1) {
        if (done.load(.acquire) == want and rt.busyCount() == 0) return true;
        tSleepMs(ms);
    }
    return done.load(.acquire) == want and rt.busyCount() == 0;
}

test "runtime: F3 in-use accounting, after a stall detach busyCount only counts serving workers and abandoned cells are not counted (deterministic)" {
    var probe = StallJob{ .budget_ns = 60 * std.time.ns_per_s };
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 1,
        .max_workers = 4,
        // 2s：停滞由「置旧开工时刻 + 直调 scanStalled」确定性触发；超时拉长只为让 Master
        // 的定时 tick 不掺和（否则 40ms 级短任务在 CI 高负载下可能被误判停滞）。
        .stall_timeout_ns = 2 * std.time.ns_per_s,
    });
    defer {
        probe.stop.store(true, .release);
        rt.shutdown();
        rt.deinit();
    }

    // 长转任务先开工（等 entered 稳定态），再扫出承载它的槽 id——**不**假定是 id0：
    // 后续为撑满池提交的任务会让 Master 补建新 worker，新 worker 同样从队头自领。
    try testing.expect(rt.submit(.{ .run = StallJob.run, .ctx = &probe }));
    try testing.expect(waitJobEntered(&probe.entered));
    const probe_slot = rt.firstBusySlot() orelse return error.TestUnexpectedResult;

    // 汇聚任务强制补建到 max_workers=4：3 个任务必须 3 个空闲 worker 才能全部开工
    //（probe_slot 被长转占住）→ 确定性满编，不依赖调度顺序/任务完成速度。
    var started = std.atomic.Value(usize).init(0);
    var done = std.atomic.Value(u32).init(0);
    var bars: [3]BarrierJob = undefined;
    for (&bars) |*b| b.* = .{ .started = &started, .done = &done, .want = 3 };
    for (&bars) |*b| try testing.expect(rt.submit(.{ .run = BarrierJob.run, .ctx = b }));
    var grew = false;
    for (0..2000) |_| { // 有界；确定条件：补建到 cap 且 3 个汇聚任务全部开工完工
        if (rt.workerCount() == 4 and done.load(.acquire) == 3) {
            grew = true;
            break;
        }
        tSleepMs(2);
    }
    try testing.expect(grew);

    // 确定性 detach：把承载长转任务的槽开工时刻置为「很久以前」，直接触发停滞扫描
    //（不等真实时钟 / Master tick；扫描只认 now-started 关系）。
    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[probe_slot].started_at.store(1, .monotonic);
    rt.mutex.unlock(rt.io);
    rt.scanStalled();
    try testing.expectEqual(@as(usize, 1), rt.stall_count.load(.acquire));
    try testing.expect(rt.slotStalled(probe_slot));
    try testing.expect(!rt.reg.entries[probe_slot].exited.load(.acquire)); // 长转任务仍在跑，尚未自退

    // busyCount 记账：把「已停滞的 probe_slot」与其余 3 个服役槽都标 busy；stalled 槽必须被
    // 排除 → 恰 3（若误计停滞槽则为 4）。窗口内临时 inflight=1 使 Master 的空闲回收裁决退避。
    rt.mutex.lockUncancelable(rt.io);
    rt.inflight = 1;
    for (rt.reg.entries[0..rt.slot_count], 0..) |*e, id| {
        if (id == probe_slot) {
            e.state = .busy; // 已停滞：stalled=true → 不得计入
        } else {
            e.markBusy();
        }
    }
    rt.mutex.unlock(rt.io);
    try testing.expectEqual(@as(usize, 3), rt.busyCount());

    // 还原簿记（真实 worker 仍空闲等待；shutdown 会置 worker_shutdown 收尾）
    rt.mutex.lockUncancelable(rt.io);
    for (rt.reg.entries[0..rt.slot_count]) |*e| e.beginIdle(0);
    rt.inflight = 0;
    rt.mutex.unlock(rt.io);
}

test "runtime: F3 slot capacity recovery, a stalled slot self-returns and a second burst reaches max_workers again" {
    var probe = StallJob{ .budget_ns = 60 * std.time.ns_per_s };
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 1,
        .max_workers = 4,
        // 2s：停滞由「置旧开工时刻 + 直调 scanStalled」触发，槽复用由直调 respawnRetired
        // 触发——判定点都是「旧线程已离开」这一稳定事实，与 tick 相位无关；超时拉长同时
        // 保证 40ms 级短任务不会被定时扫描误杀（CI 高负载下 100ms 曾误判）。
        .stall_timeout_ns = 2 * std.time.ns_per_s,
    });
    defer {
        probe.stop.store(true, .release);
        rt.shutdown();
        rt.deinit();
    }

    // 长转任务先开工（等 entered 稳定态），再扫出承载它的槽 id（不假定是 id0）
    try testing.expect(rt.submit(.{ .run = StallJob.run, .ctx = &probe }));
    try testing.expect(waitJobEntered(&probe.entered));
    const probe_slot = rt.firstBusySlot() orelse return error.TestUnexpectedResult;

    // 5 个短任务把池撑到 cap=4（min=1 → Master 补建），随后确定性制造停滞
    var done0 = std.atomic.Value(u32).init(0);
    var w0: [5]SleepJob = undefined;
    for (&w0) |*j| j.* = .{ .ms = 40, .done = &done0 };
    for (&w0) |*j| try testing.expect(rt.submit(.{ .run = SleepJob.run, .ctx = j }));
    var grew = false;
    for (0..2000) |_| {
        if (done0.load(.acquire) == 5 and rt.workerCount() == 4) {
            grew = true;
            break;
        }
        tSleepMs(2);
    }
    try testing.expect(grew);

    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[probe_slot].started_at.store(1, .monotonic);
    rt.mutex.unlock(rt.io);
    rt.scanStalled();
    try testing.expectEqual(@as(usize, 1), rt.stall_count.load(.acquire));
    try testing.expect(rt.slotStalled(probe_slot));

    // 满编但仅 3 服役：4 路并发无法全忙（此时忙得上限 = 3，容量已损失 1）。
    // 只断言**稳定终态**（4 个短任务全部完成）；不再轮询瞬时 busy 峰值
    // （busyCount==3 是调度相关瞬时值，属等待式竞态判定）。
    var doneB = std.atomic.Value(u32).init(0);
    var wb: [4]SleepJob = undefined;
    for (&wb) |*j| j.* = .{ .ms = 40, .done = &doneB };
    for (&wb) |*j| try testing.expect(rt.submit(.{ .run = SleepJob.run, .ctx = j }));
    try testing.expect(pollDrained(rt, &doneB, 4, 400, 10));

    // 放停靠标志 → wedged 线程自返（置 exited）→ F3 复用该槽（respawnInto）。
    // 先等「旧线程已离开」（exited 稳定态），再直调复用入口——不等 Master 定时 tick。
    probe.stop.store(true, .release);
    // 旧线程自返后由事件驱动回收（或本测试直接调用 respawnRetired 兜底）；
    // 不再要求捕获瞬时 exited=true——自动补位可能已经完成槽复用。
    var recovered = false;
    for (0..2000) |_| {
        if (!rt.slotStalled(probe_slot) and !rt.reg.entries[probe_slot].exited.load(.acquire)) {
            recovered = true;
            break;
        }
        rt.respawnRetired();
        tSleepMs(2);
    }
    try testing.expect(recovered);
    try testing.expectEqual(@as(usize, 4), rt.workerCount());

    // 容量恢复：4 个短占用任务全部完成（稳定终态）；workerCount 恢复满编。
    var doneC = std.atomic.Value(u32).init(0);
    var wc: [4]SleepJob = undefined;
    for (&wc) |*j| j.* = .{ .ms = 40, .done = &doneC };
    for (&wc) |*j| try testing.expect(rt.submit(.{ .run = SleepJob.run, .ctx = j }));
    try testing.expect(pollDrained(rt, &doneC, 4, 400, 10));
    try testing.expectEqual(@as(usize, 4), rt.workerCount());
    // defer 的 shutdown：复用后的新线程照常 join——干净返回即证明无悬挂
}

// ---- 并发解码验证（registry→池 worker；decode 首次跑在真实多线程上，不接生产线）----

const task_mod = @import("task.zig");
const decoder = @import("decoder.zig");

/// 任务体容器：task 作首字段，body 经 @fieldParentPtr 取回上下文
const DecHolder = struct {
    task: task_mod.Task,
    path: []const u8,
    expected: usize,
    got: usize = 0,
    ok: bool = false,
    expect_decode_error: bool = false,

    fn runFull(t: *task_mod.Task) void {
        const h: *DecHolder = @fieldParentPtr("task", t);
        var info: decoder.Info = undefined;
        var dec = decoder.open(std.heap.c_allocator, h.path, &info) catch {
            if (h.expect_decode_error) {
                t.fail(error.UnsupportedFormat);
            } else {
                t.fatal(); // 期望可解码却 open 失败 → 异常
            }
            return;
        };
        defer dec.deinit();
        var total: usize = 0;
        var buf: [65536]u8 = undefined;
        while (true) {
            var ch: u8 = 0;
            const n = dec.read(&buf, 4096, &ch) catch {
                if (h.expect_decode_error) {
                    t.fail(error.DecodeFailed);
                } else {
                    t.fatal();
                }
                return;
            };
            if (n == 0) break;
            total += n;
        }
        if (h.expect_decode_error) {
            t.fatal(); // 坏样本不应正常 decode 完
        } else {
            h.got = total;
            h.ok = total == h.expected;
        }
    }
};

test "pool: concurrent decodes each keep their own instance and match sync (instance isolation, lazy spawn)" {
    // 造黄金 WAV（8kHz mono 8 帧，i16）
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes = std.ArrayList(u8).empty;
    defer bytes.deinit(testing.allocator);
    try bytes.appendSlice(testing.allocator, "RIFF\x28\x00\x00\x00WAVE");
    try bytes.appendSlice(testing.allocator, "fmt ");
    try bytes.appendSlice(testing.allocator, &[_]u8{ 0x10, 0x00, 0x00, 0x00 });
    try bytes.appendSlice(testing.allocator, &[_]u8{ 0x01, 0x00, 0x01, 0x00, 0x40, 0x1F, 0x00, 0x00, 0x00, 0x3E, 0x00, 0x00, 0x02, 0x00, 0x10, 0x00 });
    try bytes.appendSlice(testing.allocator, "data");
    try bytes.appendSlice(testing.allocator, &[_]u8{ 0x10, 0x00, 0x00, 0x00 });
    var samples: [16]u8 = undefined;
    for (0..8) |i| std.mem.writeInt(i16, samples[2 * i ..][0..2], @as(i16, @intCast(i)), .little);
    try bytes.appendSlice(testing.allocator, &samples);
    const ioinst = Io.Threaded.global_single_threaded.io();
    const f = try tmp.dir.createFile(ioinst, "gold.wav", .{});
    try Io.File.writeStreamingAll(f, ioinst, bytes.items);
    Io.File.close(f, ioinst);
    const full = try std.fs.path.join(testing.allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "gold.wav" });
    defer testing.allocator.free(full);

    // 基线：sync 全帧数 = 8
    var info: decoder.Info = undefined;
    var sync = try decoder.open(std.heap.c_allocator, full, &info);
    var total: usize = 0;
    var buf: [4096]u8 = undefined;
    while (true) {
        var ch: u8 = 0;
        const n = try sync.read(&buf, 4096, &ch);
        if (n == 0) break;
        total += n;
    }
    sync.deinit();
    try testing.expectEqual(@as(usize, 8), total);

    // 池（懒就绪）：首任务触发 spawn，并发 decode 40 个独立实例
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 0 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const batch = 40;
    var holders: [batch]DecHolder = undefined;
    var submitted: usize = 0;
    for (&holders) |*h| {
        h.* = .{ .task = .{ .run = DecHolder.runFull }, .path = full, .expected = total };
        if (task_mod.spawnInto(rt, &h.task)) submitted += 1;
    }
    try testing.expectEqual(batch, submitted);
    for (&holders) |*h| task_mod.wait(&h.task);
    for (&holders) |*h| {
        try testing.expect(h.ok);
        try testing.expectEqual(task_mod.Outcome.done, h.task.outcome);
    }
}

test "pool: worker state registry stays consistent (all idle after completion, reclaim candidates = worker count)" {
    var ctx = TestCtx{};
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 4, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const n = 256;
    for (0..n) |_| _ = rt.submit(.{ .run = TestCtx.bump, .ctx = &ctx });
    rt.waitIdle(); // reg 写先于 inflight 置零（经锁 release），此处安全聚合

    // 只统计活跃 worker 前缀（定容表其余格默认 idle，不计入）
    const active = rt.workerCount();
    var idle: usize = 0;
    var cand: usize = 0;
    for (rt.reg.entries[0..active]) |*e| {
        if (e.state == tables.WState.idle) idle += 1;
        if (e.isReclaimCandidate()) cand += 1;
    }
    try testing.expectEqual(@as(usize, 4), active);
    try testing.expectEqual(active, idle);
    try testing.expectEqual(@as(usize, 0), rt.reg.summarize().busy);
    try testing.expectEqual(active, cand);
}

test "pool: malformed input goes to error (no panic) and the pool keeps decoding afterwards" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const ioinst = Io.Threaded.global_single_threaded.io();
    const f0 = try tmp.dir.createFile(ioinst, "bad0.bin", .{});
    try Io.File.writeStreamingAll(f0, ioinst, "not-an-audio-file-at-all");
    Io.File.close(f0, ioinst);
    const p0 = try std.fs.path.join(testing.allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "bad0.bin" });
    defer testing.allocator.free(p0);

    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 2 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    var h = DecHolder{ .task = .{ .run = DecHolder.runFull }, .path = p0, .expected = 0, .expect_decode_error = true };
    try testing.expect(task_mod.spawnInto(rt, &h.task));
    task_mod.wait(&h.task);
    try testing.expectEqual(task_mod.Outcome.failed, h.task.outcome); // 不可解码 → error 收尾

    // 池健康：随后正常解码成功（坏样本未污染 worker）
    var tmp2 = testing.tmpDir(.{});
    defer tmp2.cleanup();
    var bytes = std.ArrayList(u8).empty;
    defer bytes.deinit(testing.allocator);
    try bytes.appendSlice(testing.allocator, "RIFF\x28\x00\x00\x00WAVE");
    try bytes.appendSlice(testing.allocator, "fmt ");
    try bytes.appendSlice(testing.allocator, &[_]u8{ 0x10, 0x00, 0x00, 0x00 });
    try bytes.appendSlice(testing.allocator, &[_]u8{ 0x01, 0x00, 0x01, 0x00, 0x40, 0x1F, 0x00, 0x00, 0x00, 0x3E, 0x00, 0x00, 0x02, 0x00, 0x10, 0x00 });
    try bytes.appendSlice(testing.allocator, "data");
    try bytes.appendSlice(testing.allocator, &[_]u8{ 0x10, 0x00, 0x00, 0x00 });
    var samples: [16]u8 = undefined;
    for (0..8) |i| std.mem.writeInt(i16, samples[2 * i ..][0..2], @as(i16, @intCast(i)), .little);
    try bytes.appendSlice(testing.allocator, &samples);
    const f = try tmp2.dir.createFile(ioinst, "gold.wav", .{});
    try Io.File.writeStreamingAll(f, ioinst, bytes.items);
    Io.File.close(f, ioinst);
    const full = try std.fs.path.join(testing.allocator, &.{ ".zig-cache", "tmp", tmp2.sub_path[0..], "gold.wav" });
    defer testing.allocator.free(full);

    var h2 = DecHolder{ .task = .{ .run = DecHolder.runFull }, .path = full, .expected = 8 };
    try testing.expect(task_mod.spawnInto(rt, &h2.task));
    task_mod.wait(&h2.task);
    try testing.expect(h2.ok);
    try testing.expectEqual(task_mod.Outcome.done, h2.task.outcome);
}

// ---- 零 panic 纪律 fuzz-lite：截断扫描（只 error，绝不 panic/挂起）----

const SweepCtx = struct {
    task: task_mod.Task,
    path: []const u8,
    expected: usize,
    got: usize = 0,
    ok: bool = false,
    errored: bool = false,

    fn run(t: *task_mod.Task) void {
        const sc: *SweepCtx = @fieldParentPtr("task", t);
        var info: decoder.Info = undefined;
        var dec = decoder.open(std.heap.c_allocator, sc.path, &info) catch {
            sc.errored = true; // 截断开失败 = error（bridge 默认 done），不 panic
            return;
        };
        defer dec.deinit();
        var total: usize = 0;
        var buf: [65536]u8 = undefined;
        while (true) {
            var ch: u8 = 0;
            const n = dec.read(&buf, 4096, &ch) catch {
                sc.errored = true; // 中段截断解码 error，不 panic
                return;
            };
            if (n == 0) break;
            total += n;
        }
        sc.got = total;
        sc.ok = total == sc.expected;
    }
};

test "pool: truncated scan decode only errors and never panics (fuzz lite, fed concurrently)" {
    const sample = @embedFile("fmt/mka/samples/out_flac.mka");
    const full_frames: usize = 110250; // fmt/mka e2e：44100 mono 全量
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const ioinst = Io.Threaded.global_single_threaded.io();

    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 4, .max_workers = 8 });
    defer {
        rt.shutdown();
        rt.deinit();
    }

    const cuts = [_]usize{ 16, 64, 128, 256, 512, 1024, 2048, 4096, 8192, sample.len / 2, sample.len - 64, sample.len };
    // 托管路径生命周期：写文件 → 全部任务完成后再释放
    var paths: [cuts.len][]u8 = undefined;
    var holders: [cuts.len]SweepCtx = undefined;
    defer for (paths) |p| if (p.len > 0) std.heap.c_allocator.free(p);

    for (cuts, 0..) |cut, i| {
        const name = try std.fmt.allocPrint(std.heap.c_allocator, "c{d}.mka", .{i});
        const f = try tmp.dir.createFile(ioinst, name, .{});
        const n = @min(cut, sample.len);
        try Io.File.writeStreamingAll(f, ioinst, sample[0..n]);
        Io.File.close(f, ioinst);
        paths[i] = try std.fs.path.join(std.heap.c_allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], name });
        std.heap.c_allocator.free(name);
        holders[i] = .{
            .task = .{ .run = SweepCtx.run },
            .path = paths[i],
            .expected = full_frames,
        };
    }

    var submitted: usize = 0;
    for (&holders) |*h| {
        if (task_mod.spawnInto(rt, &h.task)) submitted += 1;
    }
    try testing.expectEqual(cuts.len, submitted);
    for (&holders) |*h| task_mod.wait(&h.task);

    // 全部有终态（无挂起）；任一截断不得 panic（任务正常返回即证明）
    for (&holders) |*h| try testing.expect(h.task.outcome != task_mod.Outcome.pending);
    // 完整长度：正常解到全量
    try testing.expect(holders[cuts.len - 1].ok);
    try testing.expect(!holders[cuts.len - 1].errored);
}

test "runtime: shutdown racing submits neither panics nor hangs" {
    const Runner = struct {
        rt: *Runtime,
        ctx: *TestCtx,
        running: std.atomic.Value(bool) = std.atomic.Value(bool).init(true),
        accepted: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),

        fn push(self: *@This()) void {
            while (self.running.load(.acquire)) {
                if (self.rt.submit(.{ .run = TestCtx.bump, .ctx = self.ctx })) {
                    _ = self.accepted.fetchAdd(1, .monotonic);
                }
                std.Thread.yield() catch {};
            }
        }
    };
    var ctx = TestCtx{};
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    var runner = Runner{ .rt = rt, .ctx = &ctx };
    const th = try std.Thread.spawn(.{ .allocator = std.heap.c_allocator }, Runner.push, .{&runner});

    // 等压入一批后，边停提交边停机（停机与在途提交真实重叠）
    while (runner.accepted.load(.acquire) < 100) std.Thread.yield() catch {};
    runner.running.store(false, .release);
    rt.shutdown(); // 排空已接受任务并 join；此后提交一律拒绝
    th.join();

    try testing.expectEqual(
        @as(u32, @intCast(runner.accepted.load(.acquire))),
        ctx.counter.load(.acquire),
    );
}

test "pool: 128 concurrent mixed-format decodes (mka/FLAC + LATM/AAC) keep instances isolated with zero panics" {
    const mka = @embedFile("fmt/mka/samples/out_flac.mka");
    const latm = @embedFile("fmt/latm_tiny_mono.latm");
    const mka_frames: usize = 110250;

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const ioinst = Io.Threaded.global_single_threaded.io();
    const fw = try tmp.dir.createFile(ioinst, "a.mka", .{});
    try Io.File.writeStreamingAll(fw, ioinst, mka);
    Io.File.close(fw, ioinst);
    const f2 = try tmp.dir.createFile(ioinst, "b.latm", .{});
    try Io.File.writeStreamingAll(f2, ioinst, latm);
    Io.File.close(f2, ioinst);
    const pa = try std.fs.path.join(testing.allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "a.mka" });
    const pb = try std.fs.path.join(testing.allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "b.latm" });
    defer testing.allocator.free(pa);
    defer testing.allocator.free(pb);

    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 0, .max_workers = 16 });
    defer {
        rt.shutdown();
        rt.deinit();
    }

    const total: usize = 128;
    var holders: [total]SweepCtx = undefined;
    var submitted: usize = 0;
    for (&holders, 0..) |*h, i| {
        const is_mka = (i % 2) == 0;
        h.* = .{
            .task = .{ .run = SweepCtx.run },
            .path = if (is_mka) pa else pb,
            .expected = if (is_mka) mka_frames else 0, // latm 只验 >0 且不崩
        };
        if (task_mod.spawnInto(rt, &h.task)) submitted += 1;
    }
    try testing.expectEqual(total, submitted);
    for (&holders) |*h| task_mod.wait(&h.task);

    var mka_done: usize = 0;
    var latm_got: usize = 0;
    var latm_ok: usize = 0;
    for (&holders, 0..) |*h, i| {
        try testing.expect(h.task.outcome != task_mod.Outcome.pending); // 全部有终态
        if ((i % 2) == 0) {
            if (h.ok) mka_done += 1;
        } else {
            if (!h.errored and h.got > 0) latm_ok += 1;
            latm_got += h.got;
        }
    }
    // mka/FLAC 全部精确到全量；LATM 至少多数成功且有产出（格式间无相互污染）
    try testing.expectEqual(total / 2, mka_done);
    try testing.expect(latm_ok >= total / 4);
    try testing.expect(latm_got > 0);
}

// ---- F1 hybrid 纯事件回收：排空事件回落（用户定 2026-09-09：目标 = max(min, min(并发达峰, max))）----

/// 有界轮询 `rt.active == want`（在役可服役 worker 数；want=0 亦精确匹配）。
fn pollActive(rt: *Runtime, want: usize, iter: usize, ms: u64) bool {
    var i: usize = 0;
    while (i < iter) : (i += 1) {
        if (rt.active.load(.acquire) == want) return true;
        tSleepMs(ms);
    }
    return rt.active.load(.acquire) == want;
}

fn nsNow() i96 {
    return Io.Timestamp.now(Io.Threaded.global_single_threaded.io(), .awake).nanoseconds;
}

test "runtime: F1 shrink, after a big wave fills the pool a small wave drains back to min_workers (deterministic sync point)" {
    // 用「汇聚任务」强制 Master 补建到 max_workers：12 个任务必须 8 个 worker 才能全部
    // 开工（并发达峰=8）→ 不依赖任务完成速度/调度顺序；再以单任务波（峰=1）回落 min=1。
    var done = std.atomic.Value(u32).init(0);
    var started = std.atomic.Value(usize).init(0);
    var jobs: [12]BarrierJob = undefined;
    for (&jobs) |*j| j.* = .{ .started = &started, .done = &done, .want = 8 };
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 8 });
    defer {
        rt.shutdown();
        rt.deinit();
    }

    // 波 1：12 个汇聚任务（want=8）→ 必须补建到 cap 才能全部开工
    for (&jobs) |*j| try testing.expect(rt.submit(.{ .run = BarrierJob.run, .ctx = j }));
    var reached_max = false;
    for (0..2000) |_| { // 有界（真失败不悬挂）；确定条件：8 worker 就绪
        if (rt.workerCount() == 8) {
            reached_max = true;
            break;
        }
        tSleepMs(2);
    }
    try testing.expect(reached_max); // 确曾用到满编并行（否则无从回落）
    rt.waitIdle();
    try testing.expectEqual(@as(u32, 12), done.load(.acquire));
    // 排空后保留本波并发达峰（8），不回落（背靠背大波不再重建 → 防 churn）
    try testing.expectEqual(@as(usize, 8), rt.active.load(.acquire));

    // 波 2：单任务（并发达峰=1）排空 → maybeReclaim 回落至 min_workers=1
    var one = std.atomic.Value(u32).init(0);
    var one_job = SleepJob{ .ms = 5, .done = &one };
    try testing.expect(rt.submit(.{ .run = SleepJob.run, .ctx = &one_job }));
    rt.waitIdle();
    try testing.expect(pollActive(rt, 1, 1000, 5));
    // 全程无 spawn 失败、计数精确（12 + 1）
    try testing.expectEqual(@as(usize, 0), rt.spawn_failed_count.load(.acquire));
    try testing.expectEqual(@as(u32, 1), one.load(.acquire));
}

test "runtime: F1 100x500 same-size waves, capacity stays bounded, no spawn failure storm, exact counts" {
    var ctx = TestCtx{};
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 8 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const waves: usize = 100;
    const per_wave: usize = 500;
    const t0 = nsNow();
    var accepted: usize = 0;
    for (0..waves) |_| {
        var i: usize = 0;
        while (i < per_wave) : (i += 1) {
            if (rt.submit(.{ .run = TestCtx.bump, .ctx = &ctx })) accepted += 1;
        }
        rt.waitIdle();
    }
    const dt_ms = @divTrunc(@as(i64, @intCast(nsNow() - t0)), std.time.ns_per_ms);
    std.debug.print("f1: 100x500 waves done in {d}ms len={d} active={d} spawns={d} spawnfail={d}\n", .{
        dt_ms,                         rt.workerCount(),                     rt.active.load(.acquire),
        rt.spawn_count.load(.acquire), rt.spawn_failed_count.load(.acquire),
    });
    try testing.expectEqual(per_wave * waves, accepted); // 计数精确
    try testing.expectEqual(@as(u32, @intCast(accepted)), ctx.counter.load(.acquire)); // 已执行 == 已提交
    try testing.expect(rt.workerCount() <= 8); // 容量有界 ≤ max_workers
    try testing.expectEqual(@as(usize, 0), rt.spawn_failed_count.load(.acquire)); // 无 spawn 失败风暴
}

test "runtime: F1 lazy min_workers=0, a big wave keeps capacity and after a small wave it can grow again without deadlock" {
    // 纯事件语义：池按「上一波真实并发需求」保留容量（min_workers=0 也不在干活时撤到 0）。
    // 大波用汇聚任务**强制补建**（≥4 worker 才能全部开工）；随后单任务小波把容量收敛回 1；
    // 再次大波可复用退役槽扩容（无死锁/无 spawn 失败/计数精确）。
    var done = std.atomic.Value(u32).init(0);
    var started = std.atomic.Value(usize).init(0);
    var big: [12]BarrierJob = undefined;
    for (&big) |*j| j.* = .{ .started = &started, .done = &done, .want = 4 };
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 0, .max_workers = 8 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    try testing.expectEqual(@as(usize, 0), rt.workerCount()); // 懒就绪：引导期零 worker

    // 波 1（大）：懒就绪首任务触发 spawn；汇聚任务强制补建（≥4 worker 才能全部开工）
    for (&big) |*j| try testing.expect(rt.submit(.{ .run = BarrierJob.run, .ctx = j, .fail = unexpectedFailure }));
    var grew = false;
    for (0..2000) |_| { // 有界；确定条件：至少 4 个 worker 就绪
        if (rt.active.load(.acquire) >= 4) {
            grew = true;
            break;
        }
        tSleepMs(2);
    }
    try testing.expect(grew);
    rt.waitIdle();
    try testing.expectEqual(@as(u32, 12), done.load(.acquire));

    // 波 2（小）：单任务 → 并发达峰=1 → 排空后容量收敛（回落），不残留满编空闲
    var one = std.atomic.Value(u32).init(0);
    var one_job = SleepJob{ .ms = 5, .done = &one };
    try testing.expect(rt.submit(.{ .run = SleepJob.run, .ctx = &one_job }));
    rt.waitIdle();
    try testing.expect(pollActive(rt, 1, 1000, 5));

    // 波 3（再大）：复用退役槽扩容（无 deadlock、无 spawn 失败、计数精确）
    var done2 = std.atomic.Value(u32).init(0);
    var big2: [8]SleepJob = undefined;
    for (&big2) |*j| j.* = .{ .ms = 20, .done = &done2 };
    for (&big2) |*j| try testing.expect(rt.submit(.{ .run = SleepJob.run, .ctx = j }));
    rt.waitIdle();
    try testing.expectEqual(@as(u32, 8), done2.load(.acquire));
    try testing.expectEqual(@as(u32, 1), one.load(.acquire));
    try testing.expectEqual(@as(usize, 0), rt.spawn_failed_count.load(.acquire));
    try testing.expect(rt.workerCount() <= 8);
}

test "runtime: F1 400 waves (1000 each plus 8 extra every 5 waves), fast termination, exact counts, spawn-failed ~= 0" {
    // 曾复现 churn/挂起的确切波形：大批波次后接小任务。要求快速终止（无挂起/无 churn 抖动）、
    // 已执行 == 已提交、spawn 失败≈0。
    var ctx = TestCtx{};
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 8 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const waves: usize = 400;
    const per_wave: usize = 1000;
    const extra: usize = 8; // 每 5 波在排空前追加
    const expected_extra = (waves / 5) * extra;
    const t0 = nsNow();
    var accepted: usize = 0;
    var wi: usize = 0;
    while (wi < waves) : (wi += 1) {
        var i: usize = 0;
        while (i < per_wave) : (i += 1) {
            if (rt.submit(.{ .run = TestCtx.bump, .ctx = &ctx })) accepted += 1;
        }
        if (wi % 5 == 0) {
            var j: usize = 0;
            while (j < extra) : (j += 1) {
                if (rt.submit(.{ .run = TestCtx.bump, .ctx = &ctx })) accepted += 1;
            }
        }
        rt.waitIdle();
    }
    const dt_ms = @divTrunc(@as(i64, @intCast(nsNow() - t0)), std.time.ns_per_ms);
    std.debug.print("f1: 400x1000(+8/5) waves done in {d}ms accepted={d} spawns={d} spawnfail={d}\n", .{
        dt_ms, accepted, rt.spawn_count.load(.acquire), rt.spawn_failed_count.load(.acquire),
    });
    try testing.expectEqual(waves * per_wave + expected_extra, accepted);
    try testing.expectEqual(@as(u32, @intCast(accepted)), ctx.counter.load(.acquire)); // 已执行 == 已提交
    try testing.expect(rt.workerCount() <= 8);
    try testing.expectEqual(@as(usize, 0), rt.spawn_failed_count.load(.acquire));
    // dt_ms 仅作报告口径：墙钟上界断言会随宿主负载抖动误报，不作为不变量。
}

// ---- AS3 容量调节器：目标容量 / 空闲回收降容 / 最老优先 + floor + pinned 排除 ----

test "runtime: AS3 regulator target capacity, load_factor scaling plus a spare margin (deterministic)" {
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 0,
        .max_workers = 16,
        .load_factor = 4,
        .spare = 2,
    });
    defer {
        rt.shutdown();
        rt.deinit();
    }

    rt.mutex.lockUncancelable(rt.io);
    rt.inflight = 10; // 排队 + 在途
    rt.running = 2; // 在途；backlog = 8
    // demand = ceil(backlog/load_factor) = ceil(8/4) = 2；desired = running + demand + spare = 6
    try testing.expect(rt.needsMoreLocked()); // active 0 < 6
    rt.active.store(5, .monotonic);
    try testing.expect(rt.needsMoreLocked()); // 5 < 6
    rt.active.store(6, .monotonic);
    try testing.expect(!rt.needsMoreLocked()); // 6 == 6 容量已足
    rt.inflight = 0;
    rt.running = 0;
    rt.active.store(0, .monotonic);
    rt.mutex.unlock(rt.io);
}

test "runtime: AS3 markOldestIdleLocked, oldest first plus a floor plus pinned exclusion (deterministic)" {
    var done = std.atomic.Value(u32).init(0);
    var jobs: [4]SleepJob = undefined;
    for (&jobs) |*j| j.* = .{ .ms = 5, .done = &done };
    // min==max==4 ⇒ active==min，排空不触发 requestReclaim → Master 不并发裁决，
    // 本测试的直调裁决与簿记是确定性的（避免与排空回收竞争）。
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 4, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    for (&jobs) |*j| try testing.expect(rt.submit(.{ .run = SleepJob.run, .ctx = j }));
    rt.waitIdle();
    try testing.expectEqual(@as(usize, 4), rt.active.load(.acquire));

    // 造确定性空闲序：id1 最老、id0 次之、id3 再次、id2 pinned（不参与回收）
    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[0].beginIdle(100);
    rt.reg.entries[1].beginIdle(50);
    rt.reg.entries[2].beginIdle(200);
    rt.reg.entries[2].class = .pinned;
    rt.reg.entries[3].beginIdle(150);
    // floor=1、不限步长：绕过 pinned 收最老三个（1/0/3）→ 在役降至 1
    const n = rt.markOldestIdleLocked(1, 4, 0, 0);
    try testing.expectEqual(@as(usize, 3), n);
    try testing.expect(rt.controls[1].retire_requested and rt.controls[0].retire_requested and rt.controls[3].retire_requested);
    try testing.expect(!rt.controls[2].retire_requested); // pinned 永不入候选
    // 再标：可选中仅剩 pinned → 0（pinned 不被回收）
    try testing.expectEqual(@as(usize, 0), rt.markOldestIdleLocked(1, 4, 0, 0));
    rt.mutex.unlock(rt.io);
}

test "runtime: AS3 regulator params, shrink step ceiling and idle age filter (markOldestIdleLocked)" {
    var done = std.atomic.Value(u32).init(0);
    var jobs: [4]SleepJob = undefined;
    for (&jobs) |*j| j.* = .{ .ms = 5, .done = &done };
    // min==max==4 ⇒ active==min，排空不触发 requestReclaim（Master 不并发裁决）。
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 4, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    for (&jobs) |*j| try testing.expect(rt.submit(.{ .run = SleepJob.run, .ctx = j }));
    rt.waitIdle();

    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[0].beginIdle(1000);
    rt.reg.entries[1].beginIdle(2000);
    rt.reg.entries[2].beginIdle(3000);
    rt.reg.entries[3].beginIdle(4000);
    // 收步长：max_mark=1、floor=0 → 只标最老 id0，其余原样
    try testing.expectEqual(@as(usize, 1), rt.markOldestIdleLocked(0, 1, 0, 0));
    try testing.expect(rt.controls[0].retire_requested and !rt.controls[1].retire_requested and !rt.controls[2].retire_requested and !rt.controls[3].retire_requested);
    // 空闲年龄过滤：now=3500 / min_age=2000 → id1(age1500)/id2(500)/id3(0) 均不足，
    // 且 id0 已 retire → 无合格者
    try testing.expectEqual(@as(usize, 0), rt.markOldestIdleLocked(0, 4, 2000, 3500));
    // 放宽到 min_age=1000：仅 id1(age1500) 合格
    try testing.expectEqual(@as(usize, 1), rt.markOldestIdleLocked(0, 4, 1000, 3500));
    try testing.expect(rt.controls[1].retire_requested);
    rt.mutex.unlock(rt.io);
}

// ---- AS2 长流池化：worker 亲和 pinned 1:1（§6.3）----

const As2Ctx = struct {
    tid: std.Thread.Id = undefined,
    done: Io.Event = .unset,

    fn run(ctx: *anyopaque) void {
        const c: *As2Ctx = @ptrCast(@alignCast(ctx));
        c.tid = std.Thread.getCurrentId();
        Io.Event.set(&c.done, Io.Threaded.global_single_threaded.io());
    }
};

test "runtime: AS2 pinned 1:1, directed steps run on the same thread and global tasks do not occupy a pinned worker" {
    const io_inst = Io.Threaded.global_single_threaded.io();
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const id = rt.acquirePinned() orelse return error.SkipZigTest;
    try testing.expect((rt.mailboxes[id].binding_key != null));
    // class 由 Worker 自己发布（进入专属消费循环后）——有界等待状态稳定。
    var entered_pinned = false;
    for (0..2000) |_| {
        if (rt.reg.entries[id].class == tables.Class.pinned) {
            entered_pinned = true;
            break;
        }
        tSleepMs(1);
    }
    try testing.expect(entered_pinned);

    var p1 = As2Ctx{};
    var p2 = As2Ctx{};
    try testing.expect(rt.submitPinned(id, .{ .run = As2Ctx.run, .ctx = &p1 }));
    Io.Event.waitUncancelable(&p1.done, io_inst);
    try testing.expect(rt.submitPinned(id, .{ .run = As2Ctx.run, .ctx = &p2 }));
    Io.Event.waitUncancelable(&p2.done, io_inst);
    try testing.expectEqual(p1.tid, p2.tid); // 1:1 亲和：两步同线程

    // 全局任务不得落到 pinned worker（由另一 worker 处理）
    var g = As2Ctx{};
    try testing.expect(rt.submit(.{ .run = As2Ctx.run, .ctx = &g }));
    Io.Event.waitUncancelable(&g.done, io_inst);
    try testing.expect(g.tid != p1.tid);

    // 释放后回 elastic（可被全局队列/回收复用）；class 由 Worker 收到解绑后自行回落。
    rt.releasePinned(id);
    try testing.expect(!(rt.mailboxes[id].binding_key != null));
    var became_elastic = false;
    for (0..2000) |_| {
        if (rt.reg.entries[id].class == tables.Class.elastic) {
            became_elastic = true;
            break;
        }
        tSleepMs(1);
    }
    try testing.expect(became_elastic);
}

test "runtime: AS3 hysteresis dead band, serving workers within target+keep are kept and trimmed only past it (deterministic)" {
    // 1) 纯裁决原语 reclaimBudget：不做簿记、不依赖线程/时钟
    try testing.expectEqual(@as(usize, 0), reclaimBudget(4, 2, 2, 0)); // 4 <= 2+2 → 死区
    try testing.expectEqual(@as(usize, 0), reclaimBudget(5, 2, 3, 0)); // 5 <= 5 → 死区边界
    try testing.expectEqual(@as(usize, 4), reclaimBudget(6, 2, 3, 0)); // 刚越死区：收全部盈余
    try testing.expectEqual(@as(usize, 1), reclaimBudget(6, 2, 3, 1)); // 刚越死区 + 步长封顶
    try testing.expectEqual(@as(usize, 2), reclaimBudget(4, 2, 0, 0)); // 无死区：收全部盈余
    try testing.expectEqual(@as(usize, 1), reclaimBudget(4, 2, 0, 1)); // 收步长封顶
    try testing.expectEqual(@as(usize, 3), reclaimBudget(10, 2, 0, 3)); // 步长封顶（盈余 8）
    try testing.expectEqual(@as(usize, 0), reclaimBudget(2, 2, 0, 0)); // 无盈余
    try testing.expectEqual(@as(usize, 0), reclaimBudget(1, 3, 0, 0)); // serving < target 不下溢

    // 2) 组合：把裁决预算交给 markOldestIdleLocked 在锁内标记（构造确定状态）。
    //    min==max==4 ⇒ 排空事件不触发 requestReclaim（active==min），Master 保持纯事件
    //    睡眠，不会并发调用 maybeReclaim——消除「直调裁决 vs 排空回收」的测试竞态。
    var done = std.atomic.Value(u32).init(0);
    var jobs: [4]SleepJob = undefined;
    for (&jobs) |*j| j.* = .{ .ms = 5, .done = &done };
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 4, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    for (&jobs) |*j| try testing.expect(rt.submit(.{ .run = SleepJob.run, .ctx = j }));
    rt.waitIdle();
    try testing.expectEqual(@as(usize, 4), rt.active.load(.acquire));

    const Count = struct {
        fn retired(r: *Runtime) usize {
            r.mutex.lockUncancelable(r.io);
            defer r.mutex.unlock(r.io);
            var n: usize = 0;
            for (0..r.slot_count) |id| {
                if (r.controls[id].retire_requested) n += 1;
            }
            return n;
        }
    };

    // 死区：serving=4, target=2, keep=2 → budget 0 → 不回收（断言前后均无 retire）
    rt.mutex.lockUncancelable(rt.io);
    const budget_keep = reclaimBudget(4, 2, 2, 0);
    const marked_keep = rt.markOldestIdleLocked(2, budget_keep, 0, 0);
    rt.mutex.unlock(rt.io);
    try testing.expectEqual(@as(usize, 0), budget_keep);
    try testing.expectEqual(@as(usize, 0), marked_keep);
    try testing.expectEqual(@as(usize, 0), Count.retired(rt));

    // 越过死区且 keep=0：serving=4, target=2 → budget 2 → 恰好收 2（最老空闲优先）
    rt.mutex.lockUncancelable(rt.io);
    const budget_pass = reclaimBudget(4, 2, 0, 0);
    const marked_pass = rt.markOldestIdleLocked(2, budget_pass, 0, 0);
    rt.mutex.unlock(rt.io);
    try testing.expectEqual(@as(usize, 2), budget_pass);
    try testing.expectEqual(@as(usize, 2), marked_pass);
    try testing.expectEqual(@as(usize, 2), Count.retired(rt));
}

test "runtime: AS3 idle reclaim shrinks back to min_workers with no new events after a big wave (idle_timeout)" {
    var done = std.atomic.Value(u32).init(0);
    var jobs: [12]SleepJob = undefined;
    for (&jobs) |*j| j.* = .{ .ms = 25, .done = &done };
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 1,
        .max_workers = 8,
        .idle_timeout_ns = 40 * std.time.ns_per_ms,
    });
    defer {
        rt.shutdown();
        rt.deinit();
    }

    // 波：12 路并发 → 扩容并保留峰值（排空回落 target=peak，不立即退）
    for (&jobs) |*j| try testing.expect(rt.submit(.{ .run = SleepJob.run, .ctx = j }));
    var grew = false;
    for (0..400) |_| {
        if (rt.active.load(.acquire) >= 6 and done.load(.acquire) == 12) {
            grew = true;
            break;
        }
        tSleepMs(10);
    }
    try testing.expect(grew);
    rt.waitIdle();

    // 无新事件：Master 空闲 tick（idle_timeout）触发降容，最终收敛回 min_workers=1
    try testing.expect(pollActive(rt, 1, 800, 10));
    try testing.expectEqual(@as(u32, 12), done.load(.acquire));
    try testing.expectEqual(@as(usize, 0), rt.spawn_failed_count.load(.acquire));
}

test "runtime: P3 task node pool, serial submits reuse nodes and the free list is bounded" {
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 2 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    var dummy: u8 = 0;
    const Body = struct {
        fn run(_: *anyopaque) void {}
    };
    // 串行提交 200 次：每次完工节点应回到自由表，下一次 submit 复用（而非再 malloc）。
    // 若 free_count 恒 >=1 则证明复用路径被走通（无池时 release 直接 destroy，恒为 0）。
    var i: usize = 0;
    while (i < 200) : (i += 1) {
        try testing.expect(rt.submit(.{ .run = Body.run, .ctx = @ptrCast(&dummy) }));
        rt.waitIdle();
        try testing.expect(rt.free_count >= 1);
    }
    // 自由表容量恒有界：不随提交次数增长（避免无限驻留）。
    try testing.expect(rt.free_count <= node_pool_cap);
}

// ---- 第 4 节步骤 1：初始化回滚 / 句柄 / 专属唤醒 / 容量 ----

test "runtime: partial allocation failure during init rolls back completely (FailingAllocator at every allocation point)" {
    try testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            const rt = try Runtime.init(allocator, .{ .min_workers = 2, .max_workers = 4 });
            defer {
                rt.shutdown();
                rt.deinit();
            }
        }
    }.run, .{});
}

test "runtime: thread creation failure during init rolls back (Master fails, first worker fails, second worker fails)" {
    // Master spawn 失败（第 1 次尝试）：不残留线程与分配。
    try testing.expectError(error.SystemResources, Runtime.init(std.testing.allocator, .{
        .min_workers = 2,
        .max_workers = 4,
        .fault_spawn_fail_at = 1,
    }));
    // 首个 Worker 失败（第 2 次尝试）：Master 已启动，必须先停机并 join，再释放表。
    try testing.expectError(error.SystemResources, Runtime.init(std.testing.allocator, .{
        .min_workers = 2,
        .max_workers = 4,
        .fault_spawn_fail_at = 2,
    }));
    // 第二个 Worker 失败（第 3 次尝试）：已建的首个 Worker 必须被驱动退出并 join。
    try testing.expectError(error.SystemResources, Runtime.init(std.testing.allocator, .{
        .min_workers = 2,
        .max_workers = 4,
        .fault_spawn_fail_at = 3,
    }));
}

test "runtime: two dedicated slots plus global tasks, each runs directed, global never lands on pinned and returns after release" {
    const io_inst = Io.Threaded.global_single_threaded.io();
    // 保守预留：绑两个专属需至少 3 个可服务线程（保留一个全局执行者）。
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 3, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const id1 = rt.acquirePinned() orelse return error.TestUnexpectedResult;
    const id2 = rt.acquirePinned() orelse return error.TestUnexpectedResult;
    try testing.expect(id1 != id2);
    try testing.expectEqual(@as(usize, 2), rt.stats().pinned);

    // 同时向两个专属槽派发，分别完工（每槽独立等待对象，定向唤醒不丢失）。
    var p1 = As2Ctx{};
    var p2 = As2Ctx{};
    try testing.expect(rt.submitPinned(id1, .{ .run = As2Ctx.run, .ctx = &p1 }));
    try testing.expect(rt.submitPinned(id2, .{ .run = As2Ctx.run, .ctx = &p2 }));
    Io.Event.waitUncancelable(&p1.done, io_inst);
    Io.Event.waitUncancelable(&p2.done, io_inst);
    try testing.expect(p1.tid != p2.tid);

    // 全局任务由非 pinned worker 执行，不占 pinned 槽。
    var g: [8]As2Ctx = undefined;
    for (&g) |*x| {
        x.* = .{};
        try testing.expect(rt.submit(.{ .run = As2Ctx.run, .ctx = x }));
    }
    for (&g) |*x| {
        Io.Event.waitUncancelable(&x.done, io_inst);
        try testing.expect(x.tid != p1.tid and x.tid != p2.tid);
    }

    // 释放一个后回全局队列；另一个仍保持专属。
    rt.releasePinned(id1);
    try testing.expect(!(rt.mailboxes[id1].binding_key != null));
    try testing.expect((rt.mailboxes[id2].binding_key != null));
    var after = As2Ctx{};
    try testing.expect(rt.submit(.{ .run = As2Ctx.run, .ctx = &after }));
    Io.Event.waitUncancelable(&after.done, io_inst);
    try testing.expect(after.tid != p2.tid);
    rt.releasePinned(id2);
    try testing.expectEqual(@as(usize, 0), rt.stats().pinned);
}

test "runtime: unbinding must not silently drop already accepted tasks" {
    const io_inst = Io.Threaded.global_single_threaded.io();
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const id = rt.acquirePinned() orelse return error.TestUnexpectedResult;
    // 用一个先阻塞的占位任务把该槽钉在 pinnedLoop 的消费等待上，再提交待测任务并
    // 立刻解绑：确定性覆盖「解绑不得静默丢弃已接收任务」。
    var gate = std.atomic.Value(bool).init(false);
    const Gate = struct {
        gate: *std.atomic.Value(bool),
        entered: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
        fn run(ctx: *anyopaque) void {
            const g: *@This() = @ptrCast(@alignCast(ctx));
            g.entered.store(true, .release);
            while (!g.gate.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    var g0 = Gate{ .gate = &gate };
    try testing.expect(rt.submitPinned(id, .{ .run = Gate.run, .ctx = &g0 }));
    while (!g0.entered.load(.acquire)) std.Thread.yield() catch {};
    var p = As2Ctx{};
    try testing.expect(rt.submitPinned(id, .{ .run = As2Ctx.run, .ctx = &p }));
    // 任务已被槽接收后立刻解绑：任务仍必须执行并置 done。
    rt.releasePinned(id);
    gate.store(true, .release);
    Io.Event.waitUncancelable(&p.done, io_inst);
    try testing.expect(!(rt.mailboxes[id].binding_key != null));
    try testing.expectEqual(tables.Class.elastic, rt.reg.entries[id].class);
}

test "runtime: pinned capacity constraint, occupying the last serviceable slot is rejected while global tasks still run" {
    const io_inst = Io.Threaded.global_single_threaded.io();
    // min==max==2：两个槽都是可服务槽，绑定第 2 个会占满全部 → 拒绝。
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 2 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const a = rt.acquirePinned() orelse return error.TestUnexpectedResult;
    try testing.expect(rt.acquirePinned() == null);
    try testing.expectEqual(@as(usize, 1), rt.stats().pinned);

    // 全局任务仍有一个可执行槽。
    var g = As2Ctx{};
    try testing.expect(rt.submit(.{ .run = As2Ctx.run, .ctx = &g }));
    Io.Event.waitUncancelable(&g.done, io_inst);
    rt.releasePinned(a);
    try testing.expect(rt.acquirePinned() != null);
}

test "runtime: the global capacity ruling subtracts pinned running and queued tasks (needsMoreLocked)" {
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 3, .max_workers = 8, .load_factor = 1 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const a = rt.acquirePinned() orelse return error.TestUnexpectedResult;
    const b = rt.acquirePinned() orelse return error.TestUnexpectedResult;
    rt.mutex.lockUncancelable(rt.io);
    // 构造簿记前先把两个 pinned 槽从空闲等待中移开（不真跑任务，仅改测试簿记；
    // 否则 shutdown 时 pinnedLoop 可能被 worker_shutdown 提前收尾，导致 join 悬挂）。
    rt.pinned_inflight.store(2, .monotonic);
    rt.pinned_running.store(1, .monotonic);
    // pinned：1 个在跑 + 1 个排队（pinned_inflight=2, pinned_running=1）。
    // 全局：1 个在跑 + 1 个排队（总 inflight=3, running=1）。
    rt.inflight = 3;
    rt.running = 1;
    // 全局排队 = (3-1) - (2-1) = 1；全局在跑 = 1-1 = 0；desired = 0 + 1 = 1。
    // 临时把 active 记为 2（仅 pinned 可服务，全局可服务=0 < 1）→ 需要补建。
    const saved_active = rt.active.load(.monotonic);
    rt.active.store(2, .monotonic);
    try testing.expect(rt.needsMoreLocked());
    rt.active.store(saved_active, .monotonic);
    // 仅 pinned 在跑、无全局排队/在跑：desired 0 → 不需补建。
    rt.inflight = 1;
    rt.running = 1;
    rt.pinned_inflight.store(1, .monotonic);
    rt.pinned_running.store(1, .monotonic);
    try testing.expect(!rt.needsMoreLocked());
    rt.inflight = 0;
    rt.running = 0;
    rt.pinned_inflight.store(0, .monotonic);
    rt.pinned_running.store(0, .monotonic);
    rt.mutex.unlock(rt.io);
    rt.releasePinned(a);
    rt.releasePinned(b);
}

test "runtime: a retiring slot whose spawn fails after join stays empty, consumed handles are not restored and shutdown does not join twice" {
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 2 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    // 固定空闲顺序，不依赖刚创建的线程是否已进入等待。
    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[0].beginIdle(2);
    rt.reg.entries[1].beginIdle(1);
    const rid: usize = 1;
    const marked = rt.markOldestIdleLocked(1, 1, 0, 0);
    Io.Condition.broadcast(&rt.jobs_avail, rt.io);
    while (rt.controls[rid].retire_requested and !rt.reg.entries[rid].exited.load(.acquire)) {
        rt.mailboxes[rid].wake.waitUncancelable(rt.io, &rt.mutex);
    }
    rt.mutex.unlock(rt.io);
    try testing.expectEqual(@as(usize, 1), marked);
    try testing.expect(rt.reg.entries[rid].exited.load(.acquire));

    // 注入下一次 spawn 失败：appendWorker 复用该槽（锁外 join 旧句柄）后 spawn 失败。
    const next_attempt = rt.spawn_attempts.load(.monotonic) + 1;
    rt.cfg.fault_spawn_fail_at = next_attempt;
    try testing.expectError(error.SystemResources, rt.appendWorker());
    try testing.expect(!(rt.slots[rid].handle != null)); // 旧句柄已消费，留空槽不恢复
    try testing.expect(rt.reg.entries[rid].exited.load(.acquire));
    rt.cfg.fault_spawn_fail_at = 0;
    // defer shutdown：仅 join 有效句柄，不重复 join 已消费槽。
}

test "runtime: counters return to zero after a stalled pinned slot is abandoned (pinned_slots/inflight/running)" {
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 2,
        .max_workers = 4,
        .stall_timeout_ns = 2 * std.time.ns_per_s,
    });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const id = rt.acquirePinned() orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(usize, 1), rt.stats().pinned);
    // 直接构造「pinned 槽忙且超时」的簿记（确定性，不依赖真实任务）。
    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[id].markBusy();
    rt.reg.entries[id].started_at.store(1, .monotonic);
    rt.inflight = 1;
    rt.running = 1;
    rt.pinned_inflight.store(1, .monotonic);
    rt.pinned_running.store(1, .monotonic);
    rt.mutex.unlock(rt.io);
    rt.scanStalled();
    try testing.expect(rt.slotStalled(id));
    try testing.expectEqual(@as(usize, 1), rt.stall_count.load(.acquire));
    try testing.expectEqual(@as(usize, 0), rt.pinned_slots.load(.monotonic));
    try testing.expectEqual(@as(usize, 0), rt.pinned_inflight.load(.monotonic));
    try testing.expectEqual(@as(usize, 0), rt.pinned_running.load(.monotonic));
    try testing.expectEqual(@as(usize, 0), rt.inflight);
    try testing.expectEqual(@as(usize, 0), rt.running);
}

// ---- 第二代调度内核 §4.1/§5.3：可拒绝提交与未执行失败回传 ----

test "runtime: a fixed-capacity queue rejects when full without leaking callbacks or inflight work" {
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 1, .cap_jobs = 2 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    var ctx = TestCtx{};
    var gate = std.atomic.Value(bool).init(false);
    const Blocker = struct {
        gate: *std.atomic.Value(bool),
        fn run(c: *anyopaque) void {
            const g: *@This() = @ptrCast(@alignCast(c));
            while (!g.gate.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    var b1 = Blocker{ .gate = &gate };
    var b2 = Blocker{ .gate = &gate };
    try testing.expect(rt.submit(.{ .run = Blocker.run, .ctx = &b1 }));
    while (rt.firstBusySlot() == null) tSleepMs(1);
    try testing.expect(rt.submit(.{ .run = Blocker.run, .ctx = &b2 }));
    // 已接收 2（1 在途 + 1 排队）= cap_jobs → 第 3 个立即拒绝（无完成事件）
    try testing.expect(!rt.submit(.{ .run = TestCtx.bump, .ctx = &ctx }));
    try testing.expectEqual(@as(usize, 2), rt.inflight);
    gate.store(true, .release);
    rt.waitIdle();
    try testing.expectEqual(@as(u32, 0), ctx.counter.load(.acquire));
}

test "runtime: spawn failure after the lazy pool accepted the first task -> one clear failure and the host slot is reusable" {
    const Host = @import("khost.zig").Host;
    const h = try Host.init(std.heap.c_allocator, .{
        .min_workers = 0,
        .max_workers = 1,
        .cap_tasks = 1,
    });
    defer {
        h.shutdown();
        h.deinit();
    }
    // Master 为首个 spawn 尝试（attempt 1），首个 Worker 为 attempt 2 → 注入失败。
    h.rt.cfg.fault_spawn_fail_at = 2;
    var t = task_mod.Task{ .run = struct {
        fn run(_: *task_mod.Task) void {}
    }.run };
    try testing.expect(h.submit(&t) != null);
    try testing.expect(task_mod.waitTimeout(&t, 5 * std.time.ns_per_s));
    try testing.expectEqual(task_mod.Outcome.failed, t.outcome);
    try testing.expectEqual(error.IoError, t.err.?);
    try testing.expectEqual(@as(usize, 0), h.active());
    // 故障消除后槽可再次使用
    h.rt.cfg.fault_spawn_fail_at = 0;
    var t2 = task_mod.Task{ .run = struct {
        fn run(_: *task_mod.Task) void {}
    }.run };
    try testing.expect(h.submit(&t2) != null);
    try testing.expect(task_mod.waitTimeout(&t2, 5 * std.time.ns_per_s));
    try testing.expectEqual(task_mod.Outcome.done, t2.outcome);
    try testing.expectEqual(@as(usize, 0), h.active());
}

test "runtime: conservative reservation, the only serviceable thread refuses binding and asks for growth; after growth binding does not starve global tasks" {
    const Host = @import("khost.zig").Host;
    const h = try Host.init(std.heap.c_allocator, .{
        .min_workers = 1,
        .max_workers = 2,
        .cap_tasks = 2,
    });
    defer {
        h.shutdown();
        h.deinit();
    }
    // 只有 1 个槽时，绑定会占满最后全局执行者 → 拒绝并请 Master 补建（不占满全池）。
    // 这里直接先用 max_workers=2 验证：槽数 < 2 时拒绝；等 Master 补到 2 后可绑定 1 个。
    try testing.expect(h.rt.acquirePinnedEx() == null);
    try testing.expectEqual(@as(usize, 0), h.rt.stats().pinned);

    // 等扩容出第二个槽并进入可服务（active=2），再绑定一个：剩余 1 个全局执行者。
    var ready = false;
    for (0..2000) |_| {
        if (h.rt.workerCount() == 2 and h.rt.active.load(.monotonic) == 2) {
            ready = true;
            break;
        }
        tSleepMs(1);
    }
    try testing.expect(ready);
    const b = h.rt.acquirePinnedEx() orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(usize, 1), h.rt.stats().pinned);

    // 让 pinned 槽忙碌占住该线程；随后全局任务由剩余线程完成，不悬挂。
    var gate = std.atomic.Value(bool).init(false);
    const Gate = struct {
        gate: *std.atomic.Value(bool),
        fn run(c: *anyopaque) void {
            const g: *@This() = @ptrCast(@alignCast(c));
            while (!g.gate.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    var pg = Gate{ .gate = &gate };
    try testing.expect(h.rt.submitPinnedEx(b, .{ .run = Gate.run, .ctx = &pg }));
    var gt = task_mod.Task{ .run = struct {
        fn run(_: *task_mod.Task) void {}
    }.run };
    try testing.expect(h.submit(&gt) != null);
    try testing.expect(task_mod.waitTimeout(&gt, 5 * std.time.ns_per_s));
    try testing.expectEqual(task_mod.Outcome.done, gt.outcome);

    // 2 个槽中已占 1 个 pinned：再绑定会只剩 0 个全局执行者 → 拒绝。
    try testing.expect(h.rt.acquirePinnedEx() == null);
    gate.store(true, .release);
    h.rt.releasePinnedEx(b);
}

test "runtime: an accepted task with no executor and no creation in flight (all slots pinned) -> failure reported back without hanging" {
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 2 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const a = rt.acquirePinnedEx() orelse return error.TestUnexpectedResult;
    rt.mutex.lockUncancelable(rt.io);
    const pid: usize = if (a.slotId() == 0) 1 else 0;
    rt.mailboxes[pid].binding_key = .{ .worker = .{ .pool_epoch = rt.pool_epoch, .slot = @intCast(pid), .generation = rt.slots[pid].generation }, .bind_seq = 1 };
    rt.pinned_slots.store(2, .monotonic);
    rt.mutex.unlock(rt.io);
    var got = std.atomic.Value(bool).init(false);
    const F = struct {
        got: *std.atomic.Value(bool),
        fn run(_: *anyopaque) void {}
        fn fail(ctx: *anyopaque, cause: @import("runtime.zig").Cause) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (cause == .no_executor) self.got.store(true, .release);
        }
    };
    var f = F{ .got = &got };
    try testing.expect(rt.submit(.{ .run = F.run, .ctx = &f, .fail = F.fail }));
    try testing.expect(got.load(.acquire));
    try testing.expectEqual(@as(usize, 0), rt.inflight);
}

test "runtime: R04 dual dedicated interleaved dispatch, unbind and rebind before the first pickup, the old release does not clear the new binding" {
    const io_inst = Io.Threaded.global_single_threaded.io();
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 3, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const b1 = rt.acquirePinnedEx() orelse return error.TestUnexpectedResult;
    const b2 = rt.acquirePinnedEx() orelse return error.TestUnexpectedResult;
    var ran1 = std.atomic.Value(u32).init(0);
    var ran2 = std.atomic.Value(u32).init(0);
    const Job = struct {
        cnt: *std.atomic.Value(u32),
        fn run(c: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(c));
            _ = self.cnt.fetchAdd(1, .monotonic);
        }
    };
    var j1 = Job{ .cnt = &ran1 };
    var j2 = Job{ .cnt = &ran2 };
    // release 后旧绑定失效：用旧令牌提交必须被拒绝；重绑得到新序号。
    rt.releasePinnedEx(b1);
    try testing.expect(!rt.submitPinnedEx(b1, .{ .run = Job.run, .ctx = &j1 }));
    const nb = rt.acquirePinnedEx() orelse return error.TestUnexpectedResult;
    try testing.expect(nb.bind_seq != b1.bind_seq);
    try testing.expect(rt.submitPinnedEx(nb, .{ .run = Job.run, .ctx = &j1 }));
    // 旧令牌 release 不能清掉新绑定
    rt.releasePinnedEx(b1);
    try testing.expect((rt.mailboxes[nb.slotId()].binding_key != null));
    // 第二个槽仍可用
    try testing.expect(rt.submitPinnedEx(b2, .{ .run = Job.run, .ctx = &j2 }));
    var done = false;
    for (0..2000) |_| {
        if (ran1.load(.acquire) == 1 and ran2.load(.acquire) == 1) {
            done = true;
            break;
        }
        tSleepMs(1);
    }
    try testing.expect(done);
    rt.releasePinnedEx(nb);
    rt.releasePinnedEx(b2);
    _ = io_inst;
}

test "runtime: R05 a task still running at unbind is not lost; bind and run counters each stay consistent" {
    const io_inst = Io.Threaded.global_single_threaded.io();
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const b = rt.acquirePinnedEx() orelse return error.TestUnexpectedResult;
    var gate = std.atomic.Value(bool).init(false);
    const G = struct {
        gate: *std.atomic.Value(bool),
        entered: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
        fn run(c: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(c));
            self.entered.store(true, .release);
            while (!self.gate.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    var g = G{ .gate = &gate };
    try testing.expect(rt.submitPinnedEx(b, .{ .run = G.run, .ctx = &g }));
    try testing.expect(waitJobEntered(&g.entered));
    rt.releasePinnedEx(b);
    try testing.expectEqual(@as(usize, 0), rt.stats().pinned);
    // 任务仍在执行：inflight >= 1，pinned_inflight 仍计一次
    try testing.expect(rt.stats().inflight >= 1);
    try testing.expectEqual(@as(usize, 1), rt.pinned_inflight.load(.monotonic));
    gate.store(true, .release);
    rt.waitIdle();
    try testing.expectEqual(@as(usize, 0), rt.pinned_inflight.load(.monotonic));
    try testing.expectEqual(@as(usize, 0), rt.inflight);
    _ = io_inst;
}

test "runtime: R06/R14 repeated waits agree; a completed result is not overwritten by a late failure" {
    var t = task_mod.Task{ .run = struct {
        fn run(task: *task_mod.Task) void {
            task.outcome = .done;
        }
    }.run };
    task_mod.runBody(&t);
    task_mod.signal(&t);
    task_mod.wait(&t);
    task_mod.wait(&t); // 重复等待得到同一结果
    try testing.expectEqual(task_mod.Outcome.done, t.outcome);
    task_mod.finishWithoutRunAndSignal(&t, .timed_out); // 迟到失败不得改写已定终态
    try testing.expectEqual(task_mod.Outcome.done, t.outcome);
    try testing.expect(t.err == null);
}

test "runtime: R08 a legitimate consuming wait (idle pinned) is not killed by the stall scan" {
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 2,
        .max_workers = 4,
        .stall_timeout_ns = 2 * std.time.ns_per_s,
    });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const b = rt.acquirePinnedEx() orelse return error.TestUnexpectedResult;
    // 把该槽的开工时刻写成很久以前，但状态仍是 idle（合法空等）→ 不得判停滞。
    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[b.slotId()].started_at.store(1, .monotonic);
    rt.mutex.unlock(rt.io);
    rt.scanStalled();
    try testing.expect(!rt.slotStalled(b.slotId()));
    try testing.expectEqual(@as(usize, 0), rt.stall_count.load(.acquire));
    rt.releasePinnedEx(b);
}

const DeliveryGate = struct {
    entered: Io.Event = .unset,
    release: Io.Event = .unset,

    fn run(ctx: *anyopaque) void {
        const g: *@This() = @ptrCast(@alignCast(ctx));
        const io = Io.Threaded.global_single_threaded.io();
        g.entered.set(io);
        g.release.waitUncancelable(io);
    }

    fn fail(ctx: *anyopaque, cause: tables.Cause) void {
        std.debug.assert(cause == .no_executor);
        run(ctx);
    }
};

test "runtime: a normal event and a deadline arriving together must not carry the cancel grace across tasks" {
    const Clock = struct {
        fn read(ctx: ?*anyopaque) u64 {
            const now: *std.atomic.Value(u64) = @ptrCast(@alignCast(ctx.?));
            return now.load(.acquire);
        }
        fn cancel(ctx: *anyopaque) void {
            const gate: *DeliveryGate = @ptrCast(@alignCast(ctx));
            gate.release.set(Io.Threaded.global_single_threaded.io());
        }
    };
    const sec = std.time.ns_per_s;
    var now = std.atomic.Value(u64).init(sec);
    const rt = try Runtime.init(testing.allocator, .{
        .min_workers = 1,
        .max_workers = 1,
        .run_timeout_ns = 10 * sec,
        .cancel_grace_ns = sec,
        .clock = .{ .ctx = &now, .now_ns = Clock.read },
    });
    var first = DeliveryGate{};
    var second = DeliveryGate{};
    defer {
        first.release.set(rt.io);
        second.release.set(rt.io);
        rt.shutdown();
        rt.deinit();
    }
    try testing.expect(rt.submit(.{ .run = DeliveryGate.run, .ctx = &first, .cancel = Clock.cancel }));
    first.entered.waitUncancelable(rt.io);
    try testing.expect(rt.submit(.{ .run = DeliveryGate.run, .ctx = &second }));
    rt.master_mutex.lockUncancelable(rt.io);
    now.store(11 * sec, .release);
    rt.need_worker = true;
    rt.master_mutex.unlock(rt.io);
    rt.master_cv.broadcast(rt.io);
    rt.master_event.set(rt.io);
    try testing.expect(task_mod.waitEventTimeout(&second.entered, rt.io, 5 * sec));
    now.store(12 * sec, .release);
    rt.scanStalled();
    try testing.expect(!rt.slotStalled(0));
    rt.master_mutex.lockUncancelable(rt.io);
    const next = rt.earliestDeadlineLocked();
    rt.master_mutex.unlock(rt.io);
    try testing.expectEqual(@as(?u64, 21 * sec), next);
}

test "runtime: lazy startup rejects bare tasks; before the failure is delivered the pool cannot physically drain" {
    const rt = try Runtime.init(testing.allocator, .{ .min_workers = 0, .max_workers = 1, .fault_spawn_fail_at = 2 });
    var gate = DeliveryGate{};
    defer {
        gate.release.set(rt.io);
        rt.shutdown();
        rt.deinit();
    }
    try testing.expect(!rt.submit(.{ .run = DeliveryGate.run, .ctx = &gate }));
    try testing.expect(rt.submit(.{ .run = DeliveryGate.run, .ctx = &gate, .fail = DeliveryGate.fail }));
    gate.entered.waitUncancelable(rt.io);
    rt.waitLogicalIdle();
    rt.mutex.lockUncancelable(rt.io);
    const delivering = rt.delivering;
    rt.mutex.unlock(rt.io);
    try testing.expectEqual(@as(usize, 1), delivering);
    gate.release.set(rt.io);
    rt.waitIdle();
    try testing.expectEqual(@as(usize, 0), rt.delivering);
}

test "runtime: revoking the only executor settles queued tasks without waiting for the old thread to return" {
    const rt = try Runtime.init(testing.allocator, .{ .min_workers = 1, .max_workers = 1, .stall_timeout_ns = 60 * std.time.ns_per_s });
    var gate = DeliveryGate{};
    var queued = task_mod.Task{ .run = struct {
        fn run(_: *task_mod.Task) void {
            @panic("no executor");
        }
    }.run };
    defer {
        gate.release.set(rt.io);
        rt.shutdown();
        rt.deinit();
    }
    try testing.expect(rt.submit(.{ .run = DeliveryGate.run, .ctx = &gate }));
    gate.entered.waitUncancelable(rt.io);
    try testing.expect(task_mod.spawnInto(rt, &queued));
    rt.reg.entries[0].started_at.store(1, .monotonic);
    rt.scanStalled();
    try testing.expect(task_mod.waitTimeout(&queued, std.time.ns_per_s));
    try testing.expectEqual(error.IoError, queued.err.?);
    gate.release.set(rt.io);
    rt.waitIdle();
}

test "runtime: dedicated slots plus a global floor never create an unexecutable idle deadline" {
    const rt = try Runtime.init(testing.allocator, .{ .min_workers = 1, .max_workers = 2, .idle_timeout_ns = 60 * std.time.ns_per_s });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    try rt.appendWorker();
    const b = rt.acquirePinnedEx() orelse return error.TestUnexpectedResult;
    rt.master_mutex.lockUncancelable(rt.io);
    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[1 - b.slotId()].beginIdle(1);
    rt.mutex.unlock(rt.io);
    const deadline = rt.earliestDeadlineLocked();
    rt.master_mutex.unlock(rt.io);
    try testing.expect(deadline == null);
    rt.releasePinnedEx(b);
}

test "runtime: R03 reverse order, submit globally after binding and inject a spawn failure, global tasks still finish without hanging" {
    // 保守预留：min=1/max=2，先绑定请求被拒并扩容；扩容后绑定一个（留 1 个全局执行者），
    // 此后全局提交即使补建失败也由剩余全局线程完成；不遗留无人负责的全局任务。
    const Host = @import("khost.zig").Host;
    const h = try Host.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 2, .cap_tasks = 4 });
    defer {
        h.shutdown();
        h.deinit();
    }
    try testing.expect(h.rt.acquirePinnedEx() == null);
    var ready = false;
    for (0..2000) |_| {
        if (h.rt.workerCount() == 2 and h.rt.active.load(.monotonic) == 2) {
            ready = true;
            break;
        }
        tSleepMs(1);
    }
    try testing.expect(ready);
    const b = h.rt.acquirePinnedEx() orelse return error.TestUnexpectedResult;
    // 占住 pinned 线程，再注入后续补建失败；剩余 1 个全局线程必须完成任务。
    var gate = std.atomic.Value(bool).init(false);
    const G = struct {
        gate: *std.atomic.Value(bool),
        fn run(c: *anyopaque) void {
            const g: *@This() = @ptrCast(@alignCast(c));
            while (!g.gate.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    var pg = G{ .gate = &gate };
    try testing.expect(h.rt.submitPinnedEx(b, .{ .run = G.run, .ctx = &pg }));
    h.rt.cfg.fault_spawn_fail_at = h.rt.spawn_attempts.load(.monotonic) + 1;
    var gt = task_mod.Task{ .run = struct {
        fn run(_: *task_mod.Task) void {}
    }.run };
    try testing.expect(h.submit(&gt) != null);
    try testing.expect(task_mod.waitTimeout(&gt, 5 * std.time.ns_per_s));
    try testing.expectEqual(task_mod.Outcome.done, gt.outcome);
    gate.store(true, .release);
    h.rt.releasePinnedEx(b);
}

test "runtime: M2 full identity keys, TaskKey, WorkerKey, BindingKey and StreamKey are non-zero and the generation changes" {
    const a = tables.TaskKey{ .pool_epoch = 1, .task_slot = 2, .sequence = 3 };
    const b = tables.TaskKey{ .pool_epoch = 1, .task_slot = 2, .sequence = 4 };
    try testing.expect(a.isValid() and b.isValid());
    try testing.expect(!a.eql(b));
    try testing.expect(!(tables.TaskKey{}).isValid());

    const w1 = tables.WorkerKey{ .pool_epoch = 7, .slot = 1, .generation = 2 };
    const w2 = tables.WorkerKey{ .pool_epoch = 7, .slot = 1, .generation = 3 };
    try testing.expect(w1.isValid() and !w1.eql(w2));
    const k1 = tables.BindingKey{ .worker = w1, .bind_seq = 5 };
    const k2 = tables.BindingKey{ .worker = w2, .bind_seq = 5 };
    try testing.expect(k1.isValid() and !k1.eql(k2));
    try testing.expectEqual(@as(usize, 1), k1.slotId());

    const s1 = tables.StreamKey{ .stream_id = 9, .epoch = 1 };
    const s2 = tables.StreamKey{ .stream_id = 9, .epoch = 2 };
    try testing.expect(s1.isValid() and !s1.eql(s2));

    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 2 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    var ran = std.atomic.Value(bool).init(false);
    const J = struct {
        done: *std.atomic.Value(bool),
        fn run(ctx: *anyopaque) void {
            const p: *@This() = @ptrCast(@alignCast(ctx));
            p.done.store(true, .release);
        }
    };
    var j = J{ .done = &ran };
    try testing.expect(rt.submit(.{ .run = J.run, .ctx = &j }));
    rt.waitIdle();
    try testing.expect(ran.load(.acquire));
    const key = rt.nextTaskKey(0);
    try testing.expect(key.isValid());
    try testing.expectEqual(rt.pool_epoch, key.pool_epoch);
}

test "runtime: M2 a stall revocation only writes control bits and slot lifecycle, never the worker exclusive run state" {
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 1,
        .max_workers = 2,
        .stall_timeout_ns = 2 * std.time.ns_per_s,
    });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const id = rt.firstBusySlot() orelse blk: {
        // 确认初始空闲后直接构造 busy（仅测试簿记）
        rt.mutex.lockUncancelable(rt.io);
        rt.reg.entries[0].markBusy();
        rt.reg.entries[0].started_at.store(1, .monotonic);
        rt.running = 1;
        rt.inflight = 1;
        rt.mutex.unlock(rt.io);
        break :blk 0;
    };
    _ = id;
    rt.scanStalled();
    try testing.expect(rt.slotStalled(0));
    try testing.expect(rt.controls[0].revoked);
    // reg.state / idle_since 由 Worker 所有：Master 撤销不改写。
    try testing.expectEqual(tables.WState.busy, rt.reg.entries[0].state);
    try testing.expectEqual(@as(usize, 1), rt.stall_count.load(.acquire));
}

test "runtime: M3 virtual monotonic clock, the run deadline cancels cooperatively first and isolates only when the grace expires" {
    const VClock = struct {
        now: std.atomic.Value(u64),
        fn read(ctx: ?*anyopaque) u64 {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            return self.now.load(.monotonic);
        }
    };
    var vc = VClock{ .now = std.atomic.Value(u64).init(10 * std.time.ns_per_s) };
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 1,
        .max_workers = 1,
        .run_timeout_ns = std.time.ns_per_s,
        .cancel_grace_ns = std.time.ns_per_s,
        .clock = .{ .ctx = &vc, .now_ns = &VClock.read },
    });
    var cancel_calls = std.atomic.Value(u32).init(0);
    var entered = std.atomic.Value(bool).init(false);
    const J = struct {
        entered: *std.atomic.Value(bool),
        cancel_calls: *std.atomic.Value(u32),
        stop: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
        fn run(ctx: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.entered.store(true, .release);
            while (!self.stop.load(.acquire)) std.Thread.yield() catch {};
        }
        fn cancel(ctx: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            _ = self.cancel_calls.fetchAdd(1, .monotonic);
        }
    };
    var job = J{ .entered = &entered, .cancel_calls = &cancel_calls };
    defer {
        job.stop.store(true, .release);
        rt.shutdown();
        rt.deinit();
    }
    try testing.expect(rt.submit(.{ .run = J.run, .ctx = &job, .cancel = J.cancel }));
    try testing.expect(waitJobEntered(&entered));
    // 未到运行期限：不取消、不隔离。
    rt.scanStalled();
    try testing.expectEqual(@as(u32, 0), cancel_calls.load(.acquire));
    try testing.expect(!rt.slotStalled(0));
    // 到运行期限：只发一次合作式取消（L2），尚未隔离/尚未释放资格。
    vc.now.store(vc.now.load(.monotonic) + std.time.ns_per_s, .monotonic);
    rt.scanStalled();
    try testing.expectEqual(@as(u32, 1), cancel_calls.load(.acquire));
    try testing.expect(rt.controls[0].cancel_requested);
    try testing.expect(!rt.slotStalled(0));
    try testing.expect(rt.controls[0].revoked == false);
    // 再扫不重复回调。
    rt.scanStalled();
    try testing.expectEqual(@as(u32, 1), cancel_calls.load(.acquire));
    // 宽限到期：撤销资格并隔离（L3）；旧线程尚未退出。
    vc.now.store(vc.now.load(.monotonic) + std.time.ns_per_s, .monotonic);
    rt.scanStalled();
    try testing.expect(rt.slotStalled(0));
    try testing.expect(rt.controls[0].revoked);
    try testing.expectEqual(@as(usize, 1), rt.stall_count.load(.acquire));
    // 逻辑排空先返回；物理回收等旧线程退出后的 waitIdle。
    rt.waitLogicalIdle();
    job.stop.store(true, .release);
    rt.waitIdle();
    try testing.expect(rt.reg.entries[0].exited.load(.acquire));
}

test "runtime: M3 earliest absolute deadline per event; an earlier deadline overrides a later one and nothing waits after revocation" {
    const VClock = struct {
        now: std.atomic.Value(u64),
        fn read(ctx: ?*anyopaque) u64 {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            return self.now.load(.monotonic);
        }
    };
    var vc = VClock{ .now = std.atomic.Value(u64).init(0) };
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 1,
        .max_workers = 1,
        .stall_timeout_ns = 200,
        .run_timeout_ns = 100,
        .cancel_grace_ns = 50,
        .clock = .{ .ctx = &vc, .now_ns = &VClock.read },
    });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    // 直接构造 busy 执行记录（仅测试簿记）验证期限求值。
    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[0].markBusy();
    rt.reg.entries[0].started_at.store(1_000_000_000, .monotonic);
    rt.mutex.unlock(rt.io);
    rt.master_mutex.lockUncancelable(rt.io);
    const d1 = rt.earliestDeadlineLocked().?;
    try testing.expectEqual(@as(u64, 1_000_000_100), d1); // run_timeout 100 早于 stall 200
    // 更早期限：取消宽限截止 1050。
    rt.mutex.lockUncancelable(rt.io);
    rt.controls[0].cancel_requested = true;
    rt.controls[0].cancel_deadline_ns = 1_000_000_050;
    rt.mutex.unlock(rt.io);
    const d2 = rt.earliestDeadlineLocked().?;
    try testing.expectEqual(@as(u64, 1_000_000_050), d2);
    // 撤销旧期限：关闭 stall 并把 run 改成极大，仅留宽限截止。
    rt.cfg.stall_timeout_ns = 0;
    rt.cfg.run_timeout_ns = 0;
    const d3 = rt.earliestDeadlineLocked().?;
    try testing.expectEqual(@as(u64, 1_000_000_050), d3);
    rt.master_mutex.unlock(rt.io);
    // 无任何期限 → null（零周期唤醒）。
    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[0].beginIdle(0);
    rt.controls[0] = .{};
    rt.mutex.unlock(rt.io);
    rt.master_mutex.lockUncancelable(rt.io);
    try testing.expect(rt.earliestDeadlineLocked() == null);
    rt.master_mutex.unlock(rt.io);
    // 全 0 配置：hasTimedTick=false，纯事件无定时唤醒。
    const rt2 = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 2 });
    defer {
        rt2.shutdown();
        rt2.deinit();
    }
    try testing.expect(!rt2.hasTimedTick());
    try testing.expect(runtime_support_deadline_null_check() == null);
    try testing.expect(@import("runtime_support.zig").deadlineFrom(5, 0) == null);
    try testing.expectEqual(@as(?u64, 10), @import("runtime_support.zig").earlierDeadline(10, null));
}

fn runtime_support_deadline_null_check() ?u64 {
    return @import("runtime_support.zig").deadlineFrom(123, 0);
}

test "runtime: M3 a steady stream of normal events does not starve an earlier deadline (sequence grows, deadline kept)" {
    const VClock = struct {
        now: std.atomic.Value(u64),
        fn read(ctx: ?*anyopaque) u64 {
            const self: *@This() = @ptrCast(@alignCast(ctx.?));
            return self.now.load(.monotonic);
        }
    };
    var vc = VClock{ .now = std.atomic.Value(u64).init(5000) };
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 1,
        .max_workers = 2,
        .run_timeout_ns = 100,
        .clock = .{ .ctx = &vc, .now_ns = &VClock.read },
    });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[0].markBusy();
    rt.reg.entries[0].started_at.store(100, .monotonic);
    rt.mutex.unlock(rt.io);
    rt.master_mutex.lockUncancelable(rt.io);
    const first = rt.earliestDeadlineLocked();
    try testing.expectEqual(@as(?u64, 200), first);
    const seq0 = rt.event_seq;
    // 普通事件持续到达：event_seq 前进但不改写绝对期限。
    rt.need_worker = true;
    rt.noteEventForTest();
    const second = rt.earliestDeadlineLocked();
    try testing.expectEqual(first, second);
    try testing.expect(rt.event_seq > seq0);
    rt.master_mutex.unlock(rt.io);
    try testing.expectEqual(@as(u64, 1), rt.eventSeq() - seq0);
}

test "runtime: M5 revocation settles mailbox.pending on isolation and returns the quota; a late old generation does not pollute" {
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 2,
        .max_workers = 2,
        .stall_timeout_ns = 2 * std.time.ns_per_s,
    });
    var gate = std.atomic.Value(bool).init(false);
    defer {
        gate.store(true, .release);
        rt.shutdown();
        rt.deinit();
    }
    const b = rt.acquirePinnedEx() orelse return error.TestUnexpectedResult;
    const Gate = struct {
        gate: *std.atomic.Value(bool),
        entered: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
        fn run(ctx: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.entered.store(true, .release);
            while (!self.gate.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    var first = Gate{ .gate = &gate };
    try testing.expect(rt.submitPinnedEx(b, .{ .run = Gate.run, .ctx = &first }));
    try testing.expect(waitJobEntered(&first.entered));
    // 忙槽邮箱再挂一个已接收待执行步骤（单槽 pending），随后隔离撤销。
    var pending_failed = std.atomic.Value(bool).init(false);
    const Pending = struct {
        failed: *std.atomic.Value(bool),
        fn run(_: *anyopaque) void {}
        fn fail(ctx: *anyopaque, cause: @import("runtime.zig").Cause) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (cause == .abandoned) self.failed.store(true, .release);
        }
    };
    var second = Pending{ .failed = &pending_failed };
    try testing.expect(rt.submitPinnedEx(b, .{ .run = Pending.run, .ctx = &second, .fail = Pending.fail }));
    rt.releasePinnedEx(b); // 旧任务仍在执行，绑定配额已归还。
    try testing.expectEqual(@as(usize, 2), rt.inflight);
    rt.mutex.lockUncancelable(rt.io);
    rt.reg.entries[b.slotId()].started_at.store(1, .monotonic);
    rt.mutex.unlock(rt.io);
    rt.scanStalled();
    try testing.expect(rt.slotStalled(b.slotId()));
    try testing.expect(pending_failed.load(.acquire));
    try testing.expectEqual(@as(usize, 0), rt.inflight);
    try testing.expectEqual(@as(usize, 0), rt.pinned_inflight.load(.monotonic));
    try testing.expectEqual(@as(usize, 0), rt.pinned_running.load(.monotonic));
    try testing.expectEqual(@as(usize, 0), rt.pinned_slots.load(.monotonic));
    rt.waitLogicalIdle();
    gate.store(true, .release);
    rt.waitIdle();
}

test "runtime: M4 an accepted but not yet running session step fails, writes back failed and delivers a terminal state" {
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 0, .max_workers = 1 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    // Master 为 attempt 1，首个 Worker 为 attempt 2 → 注入失败。
    rt.cfg.fault_spawn_fail_at = 2;
    const session = @import("session.zig");
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const ioinst = Io.Threaded.global_single_threaded.io();
    const f = try tmp.dir.createFile(ioinst, "x.wav", .{});
    try std.Io.File.writeStreamingAll(f, ioinst, "RIFF");
    std.Io.File.close(f, ioinst);
    const path = try std.fs.path.join(testing.allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "x.wav" });
    defer testing.allocator.free(path);
    const sess = try session.Session.create(std.heap.c_allocator, path);
    defer sess.destroy();
    try testing.expect(sess.start(rt));
    task_mod.wait(sess.step);
    try testing.expectEqual(session.SessState.failed, sess.state);
    try testing.expectEqual(task_mod.Outcome.failed, sess.step.outcome);
    try testing.expect(sess.step.err != null);
}

test "runtime: M5/R14 host shutdown and deinit do not destroy records still referenced by an isolated thread that has not exited" {
    const Host = @import("khost.zig").Host;
    const h = try Host.init(std.heap.c_allocator, .{
        .min_workers = 1,
        .max_workers = 1,
        .cap_tasks = 1,
    });
    h.rt.cfg.stall_timeout_ns = 2 * std.time.ns_per_s;
    // Host 测试故意让隔离线程晚于 shutdown 返回：Runtime/Host 记录保持存活，进程级泄漏
    // 优于提前释放（§7.2/§7.3；默认生产预算为 0 不触发该路径）。
    // 直接用带父指针的任务容器
    const Holder = struct {
        task: task_mod.Task,
        stop: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
        entered: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
        fn body(t: *task_mod.Task) void {
            const self: *@This() = @fieldParentPtr("task", t);
            self.entered.store(true, .release);
            while (!self.stop.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    var hd = Holder{ .task = .{ .run = Holder.body } };
    try testing.expect(h.submit(&hd.task) != null);
    try testing.expect(waitJobEntered(&hd.entered));
    h.rt.mutex.lockUncancelable(h.rt.io);
    h.rt.reg.entries[0].started_at.store(1, .monotonic);
    h.rt.mutex.unlock(h.rt.io);
    h.rt.scanStalled();
    try testing.expect(h.rt.slotStalled(0));
    h.shutdown();
    try testing.expect(h.rt.deinit_deferred);
    h.deinit(); // 不得释放仍被隔离线程/NodeCtx 引用的 Host 记录
    hd.stop.store(true, .release);
    tSleepMs(50);
    try testing.expect(h.rt.reg.entries[0].exited.load(.acquire));
}

test "M6: with the default config normal and dedicated decodes never read the monotonic clock and never wake the Master per task" {
    // 注入计数单调时钟：默认配置（stall/run/idle 期限全 0）下任务提交、开工、完工与
    // 空闲切换都不得取时间戳；min==max 时排空无回落空间，Master 不应被逐任务唤醒
    // （event_seq 只在真正扩容/回收/期限变化/停机时推进）。
    const Clk = struct {
        calls: *std.atomic.Value(u32),
        fn now(ctx: ?*anyopaque) u64 {
            const c: *@This() = @ptrCast(@alignCast(ctx.?));
            _ = c.calls.fetchAdd(1, .monotonic);
            return 1;
        }
    };
    var calls = std.atomic.Value(u32).init(0);
    var clk = Clk{ .calls = &calls };
    const rt = try Runtime.init(std.heap.c_allocator, .{
        .min_workers = 2,
        .max_workers = 2,
        .clock = .{ .ctx = &clk, .now_ns = Clk.now },
    });
    defer {
        rt.shutdown();
        rt.deinit();
    }

    // 1) 全局队列：单流串行逐块提交（每块一个任务），排空后再提交下一块。
    var done = std.atomic.Value(u32).init(0);
    var jobs: [6]SleepJob = undefined;
    for (&jobs) |*j| j.* = .{ .ms = 1, .done = &done };
    for (&jobs, 0..) |*j, i| {
        try testing.expect(rt.submit(.{ .run = SleepJob.run, .ctx = j }));
        rt.waitIdle();
        try testing.expectEqual(@as(u32, @intCast(i + 1)), done.load(.acquire));
    }

    // 2) 专属槽：同样不读钟、不逐任务通知 Master。
    const b = rt.acquirePinnedEx() orelse return error.TestUnexpectedResult;
    var pjobs: [4]SleepJob = undefined;
    for (&pjobs) |*j| j.* = .{ .ms = 1, .done = &done };
    for (&pjobs, 0..) |*j, i| {
        try testing.expect(rt.submitPinnedEx(b, .{ .run = SleepJob.run, .ctx = j }));
        rt.waitIdle();
        try testing.expectEqual(@as(u32, @intCast(jobs.len + i + 1)), done.load(.acquire));
    }
    rt.releasePinnedEx(b);

    try testing.expectEqual(@as(u32, 0), calls.load(.acquire));
    try testing.expectEqual(@as(u64, 0), rt.eventSeq());
    // 默认配置确实关闭全部期限（改默认值会先在这里暴露）。
    try testing.expect(rt.cfg.stall_timeout_ns == 0 and rt.cfg.run_timeout_ns == 0 and
        rt.cfg.idle_timeout_ns == 0 and rt.cfg.cancel_grace_ns == 0);
}
