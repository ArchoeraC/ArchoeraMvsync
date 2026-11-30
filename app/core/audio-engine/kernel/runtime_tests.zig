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

const TestCtx = struct {
    counter: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),

    fn bump(ctx: *anyopaque) void {
        const t: *TestCtx = @ptrCast(@alignCast(ctx));
        _ = t.counter.fetchAdd(1, .monotonic);
    }
};

test "runtime: init → submit N jobs → shutdown 排空且全 join（run-to-completion）" {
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

test "runtime: cfg 校验 min_workers > max_workers → InvalidCfg（不半初始化）" {
    try testing.expectError(error.InvalidCfg, Runtime.init(std.heap.c_allocator, .{ .min_workers = 8, .max_workers = 4 }));
}

test "runtime: shutdown with 0 jobs 立即干净退出" {
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 1 });
    defer rt.deinit();
    rt.shutdown();
}

test "runtime: 停机后 submit 被拒绝（不悬挂入队）" {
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

test "runtime: 大 batch（5000）× 懒就绪排空 + 停机（队列深度压力）" {
    var ctx = TestCtx{};
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 0 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const n = 5000;
    var submitted: usize = 0;
    for (0..n) |_| {
        if (rt.submit(.{ .run = TestCtx.bump, .ctx = &ctx })) submitted += 1;
    }
    try testing.expectEqual(n, submitted);
    rt.waitIdle();
    try testing.expectEqual(@as(u32, @intCast(submitted)), ctx.counter.load(.acquire));
    rt.shutdown();
}

test "runtime: 懒就绪 min_workers=0 → 首任务由 Master spawn，排空后 shutdown" {
    var ctx = TestCtx{};
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 0 });
    defer rt.deinit();
    try testing.expectEqual(@as(usize, 0), rt.workerCount()); // 引导期零 worker

    const n = 200;
    var submitted: usize = 0;
    for (0..n) |_| {
        if (rt.submit(.{ .run = TestCtx.bump, .ctx = &ctx })) submitted += 1;
    }
    try testing.expectEqual(n, submitted);

    rt.waitIdle(); // 首任务触发 Master spawn → worker 跑完
    try testing.expect(rt.workerCount() >= 1);
    try testing.expectEqual(@as(u32, @intCast(submitted)), ctx.counter.load(.acquire));

    rt.shutdown();
}

test "runtime: 弹性扩容——积压驱动补建至 cap，max 界住线程数（确定性）" {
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

test "runtime: §5.2 层2 停滞——长转 worker 被 detach，池继续可用、停机干净（确定性）" {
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
            self.rt.waitIdle();
            self.done.store(true, .release);
        }
    };
    var waiter = Waiter{ .rt = rt };
    const wth = try std.Thread.spawn(.{ .allocator = std.heap.c_allocator }, Waiter.run, .{&waiter});

    // 确定性停滞：把承载长转任务的槽开工时刻置为「很久以前」，**直调**扫描（不等真实
    // tick / sleep）。断言对象是该槽（probe_slot）而非固定 id0。
    rt.mutex.lockUncancelable(rt.io);
    rt.started_ns[probe_slot].store(1, .monotonic);
    rt.mutex.unlock(rt.io);
    rt.scanStalled();
    try testing.expectEqual(@as(usize, 1), rt.stall_count.load(.acquire));
    try testing.expect(rt.slotStalled(probe_slot));
    try testing.expect(!rt.exited[probe_slot].load(.acquire)); // 长转任务仍在跑，尚未自退

    // 排空（probe 已被放弃、正常任务完成）→ 本线程 waitIdle 返回；join 等待者（确定性，无轮询）
    rt.waitIdle();
    try testing.expectEqual(@as(u32, @intCast(submitted)), normal.counter.load(.acquire));
    wth.join();
    try testing.expect(waiter.done.load(.acquire));

    // 停掉长转任务 → 其自行退场（停滞分支：销毁自取节点、置 exited，不写任何簿记）；
    // 池仍可接受并完成新任务（shutdown 的停滞有界等待保证 deinit 前其已真正退出）
    probe.stop.store(true, .release);
    var after = TestCtx{};
    try testing.expect(rt.submit(.{ .run = TestCtx.bump, .ctx = &after }));
    rt.waitIdle();
    try testing.expectEqual(@as(u32, 1), after.counter.load(.acquire));
    // defer 的 shutdown：跳过已 detach 停滞 worker 的 join，干净返回即证明无悬挂
}

test "runtime: stall 启用但无卡死任务 → 不误杀、stall_count 保持 0、停机干净" {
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

test "runtime: F3 in-use 记账——停滞 detach 后 busyCount 只算服役 worker，不误计已放弃格（确定性）" {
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
    rt.started_ns[probe_slot].store(1, .monotonic);
    rt.mutex.unlock(rt.io);
    rt.scanStalled();
    try testing.expectEqual(@as(usize, 1), rt.stall_count.load(.acquire));
    try testing.expect(rt.slotStalled(probe_slot));
    try testing.expect(!rt.exited[probe_slot].load(.acquire)); // 长转任务仍在跑，尚未自退

    // busyCount 记账：把「已停滞的 probe_slot」与其余 3 个服役槽都标 busy；stalled 槽必须被
    // 排除 → 恰 3（若误计停滞槽则为 4）。窗口内临时 inflight=1 使 Master 的空闲回收裁决退避。
    rt.mutex.lockUncancelable(rt.io);
    rt.inflight = 1;
    for (rt.reg.entries[0..rt.workers.items.len], 0..) |*e, id| {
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
    for (rt.reg.entries[0..rt.workers.items.len]) |*e| e.beginIdle(0);
    rt.inflight = 0;
    rt.mutex.unlock(rt.io);
}

test "runtime: F3 槽位容量恢复——停滞自返后槽复用，二次突发可再达 max_workers 满编" {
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
    rt.started_ns[probe_slot].store(1, .monotonic);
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
    var left = false;
    for (0..2000) |_| {
        if (rt.exited[probe_slot].load(.acquire)) {
            left = true;
            break;
        }
        tSleepMs(2);
    }
    try testing.expect(left);
    rt.respawnRetired();
    // 复用是清 stalled/exited 的唯一路径：两者同时归零即证明槽已复活为服役 worker。
    try testing.expect(!rt.slotStalled(probe_slot));
    try testing.expect(!rt.exited[probe_slot].load(.acquire));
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

test "pool: 并发 decode 各自实例与 sync 一致（实例隔离；懒就绪 spawn）" {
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

test "pool: worker 状态注册表维护（完工全 idle、可回收候选 = worker 数）" {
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

test "pool: 畸形输入走 error（不 panic），池随后仍健康解码" {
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

test "pool: 截断扫描解码只 error 不 panic（fuzz-lite，并发喂池）" {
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

test "runtime: 停机与提交并发竞争不 panic、不悬挂" {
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

test "pool: 128 路混合格式并发解码（mka/FLAC + LATM/AAC）实例隔离、零 panic" {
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

test "runtime: F1 shrink——大并发波撑满后，小并发波排空回落至 min_workers（确定性同步点）" {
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

test "runtime: F1 100×500 同尺寸波——容量有界、无 spawn 失败风暴、计数精确" {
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
        dt_ms,                         rt.workerCount(),                 rt.active.load(.acquire),
        rt.spawn_count.load(.acquire), rt.spawn_failed_count.load(.acquire),
    });
    try testing.expectEqual(per_wave * waves, accepted); // 计数精确
    try testing.expectEqual(@as(u32, @intCast(accepted)), ctx.counter.load(.acquire)); // 已执行 == 已提交
    try testing.expect(rt.workerCount() <= 8); // 容量有界 ≤ max_workers
    try testing.expectEqual(@as(usize, 0), rt.spawn_failed_count.load(.acquire)); // 无 spawn 失败风暴
}

test "runtime: F1 lazy min_workers=0——大并发波保留容量、小波回落后可再扩容无死锁（确定性同步点）" {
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
    for (&big) |*j| try testing.expect(rt.submit(.{ .run = BarrierJob.run, .ctx = j }));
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

test "runtime: F1 400 波(每波 1000 + 每 5 波追加 8 小)——快速终止、计数精确、spawn-failed≈0" {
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

test "runtime: AS3 调节器目标容量——load_factor 折算 + spare 安全垫（确定性）" {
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

test "runtime: AS3 markOldestIdleLocked——最老优先 + floor 下限 + pinned 排除（确定性）" {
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
    try testing.expect(rt.retire[1] and rt.retire[0] and rt.retire[3]);
    try testing.expect(!rt.retire[2]); // pinned 永不入候选
    // 再标：可选中仅剩 pinned → 0（pinned 不被回收）
    try testing.expectEqual(@as(usize, 0), rt.markOldestIdleLocked(1, 4, 0, 0));
    rt.mutex.unlock(rt.io);
}

test "runtime: AS3 调节器参数——收步长上限 + 空闲年龄过滤（markOldestIdleLocked）" {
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
    try testing.expect(rt.retire[0] and !rt.retire[1] and !rt.retire[2] and !rt.retire[3]);
    // 空闲年龄过滤：now=3500 / min_age=2000 → id1(age1500)/id2(500)/id3(0) 均不足，
    // 且 id0 已 retire → 无合格者
    try testing.expectEqual(@as(usize, 0), rt.markOldestIdleLocked(0, 4, 2000, 3500));
    // 放宽到 min_age=1000：仅 id1(age1500) 合格
    try testing.expectEqual(@as(usize, 1), rt.markOldestIdleLocked(0, 4, 1000, 3500));
    try testing.expect(rt.retire[1]);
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

test "runtime: AS2 pinned 1:1——定向步骤同线程执行；全局任务不占 pinned worker" {
    const io_inst = Io.Threaded.global_single_threaded.io();
    const rt = try Runtime.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const id = rt.acquirePinned() orelse return error.SkipZigTest;
    try testing.expect(rt.pinned[id]);
    try testing.expectEqual(tables.Class.pinned, rt.reg.entries[id].class);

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

    // 释放后回 elastic（可被全局队列/回收复用）
    rt.releasePinned(id);
    try testing.expect(!rt.pinned[id]);
    try testing.expectEqual(tables.Class.elastic, rt.reg.entries[id].class);
}

test "runtime: AS3 滞后死区——serving 在 target+keep 内不回收，越过才收（确定性）" {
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
            for (0..r.workers.items.len) |id| {
                if (r.retire[id]) n += 1;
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

test "runtime: AS3 空闲回收降容——大波撑满后无新事件也回落 min_workers（idle_timeout）" {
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

test "runtime: P3 任务节点池——串行 submit 复用节点，自由表有界" {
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
