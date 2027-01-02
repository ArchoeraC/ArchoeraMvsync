// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

//! 常驻内核 Host（进程入口面；docs/archive/engine-master-pool-design.md §3 宿主 → kernel_init/submit）
//!
//! 把 runtime（池）+ task（完工）收口为单一常驻内核对象：
//!   - `init(cfg)`：bootstrap（线程按 cfg.eager/懒就绪，§3 启动预算）；
//!   - `submit(&Task) → Handle`：定容任务槽（cap = cfg.cap_tasks，§5.4 满即拒 =
//!     `InstanceLimit`，返回 null）；worker 完成即领并自动释放槽（完工事件先发、槽后清）；
//!   - `wait(task)`：wait_event 推的进程内形态（完工事件，无轮询）；
//!   - `shutdown()` / `deinit()`：排空 + join + 释放。
//!
//! 关键路径无堆分配：槽与 NodeCtx 均 `kernel_init` 时定容预分配（§5.4 no-alloc）。
//! 仍不接 C 壳生产线。

const std = @import("std");
const runtime = @import("runtime.zig");
const task = @import("task.zig");
const tables = @import("tables.zig");

var host_key_seq = std.atomic.Value(u64).init(1);

pub const Cfg = struct {
    min_workers: u16 = 1,
    max_workers: u16 = 64,
    /// 任务槽上限（并发实例上限 S；满即拒 InstanceLimit，§5.4）
    cap_tasks: u16 = 128,
    /// 流式会话并发上限（§6.3 max_streams 硬计数）。**与 cap_tasks 分开记账**：流各持一个
    /// session，不经任务槽复用（worker 亲和/ring 直推属 C 壳接线期，未在本层实现）。
    max_streams: u16 = 8,
    stack_size: usize = 16 * 1024 * 1024,

    pub fn rtCfg(self: Cfg) runtime.Cfg {
        return .{
            .min_workers = self.min_workers,
            .max_workers = self.max_workers,
            .stack_size = self.stack_size,
            // 定容队列：为已接收会话的收尾步骤保留入队能力（cap_tasks + max_streams + 余量），
            // 避免任务槽占满后连 close/read 都无队可入。
            .cap_jobs = @as(usize, self.cap_tasks) + @as(usize, self.max_streams) + 64,
        };
    }
};

pub const Handle = u32;

const NodeCtx = struct {
    host: *Host,
    idx: usize,
    key: tables.TaskKey = .{},

    fn run(ctx: *anyopaque) void {
        const nc: *NodeCtx = @ptrCast(@alignCast(ctx));
        const host = nc.host;
        const io = std.Io.Threaded.global_single_threaded.io();
        host.mutex.lockUncancelable(io);
        const t = host.entries[nc.idx] orelse {
            host.mutex.unlock(io);
            return;
        };
        const match = host.slot_keys[nc.idx].eql(nc.key);
        host.mutex.unlock(io);
        if (!match) return;
        task.runBody(t); // 体函数 + 默认收尾
        // 先清槽、后发事件：wait 返回时槽必已空（active 确定性）。
        // 校验 TaskKey：旧槽复用后的迟到回调不得清掉新任务。
        host.mutex.lockUncancelable(io);
        _ = host.releaseSlotLocked(nc.idx, nc.key);
        host.mutex.unlock(io);
        task.signal(t);
    }

    /// 已接收但未运行（无执行者/取消/停机）：归还任务槽并交付明确失败（§4.1/§4.2）。
    fn fail(ctx: *anyopaque, cause: runtime.Cause) void {
        const nc: *NodeCtx = @ptrCast(@alignCast(ctx));
        const host = nc.host;
        const io = std.Io.Threaded.global_single_threaded.io();
        host.mutex.lockUncancelable(io);
        const t = host.releaseSlotLocked(nc.idx, nc.key) orelse {
            host.mutex.unlock(io);
            return;
        };
        host.mutex.unlock(io);
        task.finishWithoutRunAndSignal(t, cause);
    }
};

pub const Host = struct {
    allocator: std.mem.Allocator,
    cfg: Cfg,
    rt: *runtime.Runtime,
    cap: usize,
    host_id: u64 = 0,
    entries: []?*task.Task = &.{},
    slot_keys: []tables.TaskKey = &.{},
    /// 任务槽空闲栈（M6：取代 submit 每次 O(cap_tasks) 线性扫描；Host.mutex 保护）。
    /// 槽只在清空 `entries`/`slot_keys` 后入栈，弹栈即占用 → 栈内槽必为空。
    free_slots: []usize = &.{},
    free_top: usize = 0,
    /// 已占用槽数（M6：active() 由线性扫描改为 O(1) 计数；Host.mutex 保护）。
    active_count: usize = 0,
    /// TaskKey 序号（Host.mutex 保护；零保留无效）。
    slot_seq: u64 = 1,
    nodes: []NodeCtx = &.{},
    mutex: std.Io.Mutex = .init,
    /// 当前已开的流式会话数（§6.3 max_streams 硬计数；Host.mutex 保护，独立于任务槽）
    stream_count: usize = 0,
    /// 是否已请求停机（read/seek 据此优雅拒绝，避免访问已停机的 rt）
    stopping: std.atomic.Value(bool),
    /// 停机时仍有未关闭的流 → 延迟释放，待最后一个 streamClose 收尾
    destroy_pending: bool = false,

    pub fn init(allocator: std.mem.Allocator, cfg: Cfg) !*Host {
        const h = try allocator.create(Host);
        errdefer allocator.destroy(h);
        h.* = .{
            .allocator = allocator,
            .cfg = cfg,
            .rt = undefined,
            .cap = cfg.cap_tasks,
            .host_id = host_key_seq.fetchAdd(1, .monotonic),
            .stopping = std.atomic.Value(bool).init(false),
        };
        h.rt = try runtime.Runtime.init(allocator, cfg.rtCfg());
        errdefer {
            h.rt.shutdown();
            h.rt.deinit();
        }
        h.entries = try allocator.alloc(?*task.Task, cfg.cap_tasks);
        errdefer allocator.free(h.entries);
        @memset(h.entries, null);
        h.slot_keys = try allocator.alloc(tables.TaskKey, cfg.cap_tasks);
        errdefer allocator.free(h.slot_keys);
        @memset(h.slot_keys, .{});
        h.free_slots = try allocator.alloc(usize, cfg.cap_tasks);
        errdefer allocator.free(h.free_slots);
        // 逆序入栈：弹出顺序 0..cap-1，与既有「最低空闲槽优先」的分配顺序一致。
        for (h.free_slots, 0..) |*fs, i| fs.* = h.free_slots.len - 1 - i;
        h.free_top = h.free_slots.len;
        h.nodes = try allocator.alloc(NodeCtx, cfg.cap_tasks);
        errdefer allocator.free(h.nodes);
        for (h.nodes, 0..) |*nc, i| {
            nc.* = .{ .host = h, .idx = i };
        }
        return h;
    }

    /// 释放一个已占用槽（调用方持 `Host.mutex`）：仅当槽仍属于 `key` 才清空并归还空闲栈，
    /// 键不匹配（旧槽复用后的迟到回调）返回 null 且不触碰新任务。
    /// 清槽先于入栈：槽一旦回到空闲栈，其 entries/slot_keys 必已为空。
    fn releaseSlotLocked(self: *Host, idx: usize, key: tables.TaskKey) ?*task.Task {
        if (!self.slot_keys[idx].eql(key)) return null;
        const t = self.entries[idx] orelse return null;
        self.entries[idx] = null;
        self.slot_keys[idx] = .{};
        self.active_count -= 1;
        std.debug.assert(self.free_top < self.free_slots.len);
        self.free_slots[self.free_top] = idx;
        self.free_top += 1;
        return t;
    }

    /// 提交任务；满 → null（InstanceLimit，§5.4 满即拒，不扩容）
    /// M6：单次临界区完成「弹空闲槽 + 写 TaskKey + 占槽」——不再线性扫描，也不再为
    /// 同一任务分两次加锁（entries 与 slot_keys 同锁发布，无中间不一致态）。
    pub fn submit(self: *Host, t: *task.Task) ?Handle {
        const io = std.Io.Threaded.global_single_threaded.io();
        self.mutex.lockUncancelable(io);
        if (self.free_top == 0) {
            self.mutex.unlock(io);
            return null;
        }
        self.free_top -= 1;
        const i = self.free_slots[self.free_top];
        self.slot_seq +%= 1;
        if (self.slot_seq == 0) self.slot_seq = 1;
        const key = tables.TaskKey{
            .pool_epoch = self.rt.pool_epoch,
            .task_slot = @intCast(i),
            .sequence = self.slot_seq,
        };
        self.entries[i] = t;
        self.slot_keys[i] = key;
        self.nodes[i].key = key;
        self.active_count += 1;
        self.mutex.unlock(io);
        if (!self.rt.submit(.{ .run = NodeCtx.run, .ctx = &self.nodes[i], .fail = NodeCtx.fail })) {
            // 停机竞态入队失败：归还槽（任务从未被接收，不会再有完成回调）
            self.mutex.lockUncancelable(io);
            _ = self.releaseSlotLocked(i, key);
            self.mutex.unlock(io);
            return null;
        }
        return @intCast(i);
    }

    /// 已占用槽数（active 任务；M6 O(1) 计数）
    pub fn active(self: *Host) usize {
        const io = std.Io.Threaded.global_single_threaded.io();
        self.mutex.lockUncancelable(io);
        const n = self.active_count;
        self.mutex.unlock(io);
        return n;
    }

    /// AS6：Host 层可观测聚合 = runtime 池统计 + 当前流式会话数（§6.3）。
    /// 顺序取锁（先 rt 后 host mutex）——rt.stats 内部先释放自身锁再返回，无嵌套。
    pub const Stats = struct {
        rt: runtime.Stats = .{},
        stream_count: usize = 0,
    };

    pub fn stats(self: *Host) Stats {
        const rs = self.rt.stats();
        const io = std.Io.Threaded.global_single_threaded.io();
        self.mutex.lockUncancelable(io);
        const sc = self.stream_count;
        self.mutex.unlock(io);
        return .{ .rt = rs, .stream_count = sc };
    }

    /// §6.3 max_streams 硬计数（F9）：尝试登记一个流式会话。达到上限 → false（拒绝，
    /// 语义 = InstanceLimit）；成功 → stream_count+1 并返回 true。与 cap_tasks 槽
    /// **分开记账**——流各持一个 session，不占/不复用任务槽。Host.mutex 保护。
    pub fn streamOpen(self: *Host) bool {
        const io = std.Io.Threaded.global_single_threaded.io();
        self.mutex.lockUncancelable(io);
        const ok = !self.stopping.load(.acquire) and !self.destroy_pending and
            self.stream_count < self.cfg.max_streams;
        if (ok) self.stream_count += 1;
        self.mutex.unlock(io);
        return ok;
    }

    /// §6.3 流式会话关闭记账：stream_count-1。必须在对应 `streamOpen` 成功后调用一次。
    pub fn streamClose(self: *Host) void {
        const io = std.Io.Threaded.global_single_threaded.io();
        self.mutex.lockUncancelable(io);
        std.debug.assert(self.stream_count > 0);
        self.stream_count -= 1;
        const reap = self.destroy_pending and self.stream_count == 0;
        self.mutex.unlock(io);
        if (reap) self.destroyNow();
    }

    pub fn isStopping(self: *Host) bool {
        return self.stopping.load(.acquire);
    }

    /// M7 试验 A：Host 整体是否可安全温存（空闲保留）。
    /// 口径：未停机、非延迟销毁、无未关流式会话（stream_count==0）、无占用任务槽，
    /// 且底层 Runtime.idleRetainable（无 inflight/delivering/隔离/创建中）。
    /// 先释放 Host.mutex 再读 Runtime，不嵌套两把锁。
    pub fn idleRetainable(self: *Host) bool {
        if (self.stopping.load(.acquire)) return false;
        const io = std.Io.Threaded.global_single_threaded.io();
        self.mutex.lockUncancelable(io);
        const ok = !self.destroy_pending and self.stream_count == 0 and self.active_count == 0;
        self.mutex.unlock(io);
        if (!ok) return false;
        return self.rt.idleRetainable();
    }

    /// M7 试验 A：在已有条件变量上等待 worker 尾部簿记收敛后再判定可温存。
    /// 仅在 Host 已无流会话、无占用任务槽、未停机/延迟销毁时等待；有无关流或
    /// 在途 Host 任务时立即返回 false（不阻塞其它播放）。调用方须保证等待期间
    /// 不会提交新任务（C 侧在持池锁下调用）。先释放 Host.mutex 再进入 Runtime 等待。
    pub fn waitIdleRetainable(self: *Host) bool {
        if (self.stopping.load(.acquire)) return false;
        const io = std.Io.Threaded.global_single_threaded.io();
        self.mutex.lockUncancelable(io);
        const eligible = !self.destroy_pending and self.stream_count == 0 and self.active_count == 0;
        self.mutex.unlock(io);
        if (!eligible) return false;
        if (!self.rt.waitIdleRetainable()) return false;
        // 等待期间若出现新流/新槽/停机意图，复核并放弃武装（安全降级立即停池）
        if (self.stopping.load(.acquire)) return false;
        self.mutex.lockUncancelable(io);
        const still = !self.destroy_pending and self.stream_count == 0 and self.active_count == 0;
        self.mutex.unlock(io);
        return still;
    }

    pub fn shutdown(self: *Host) void {
        // 先置停机位：并发 read/seek 观察到后返回 io_error，不再触碰 rt。
        self.stopping.store(true, .release);
        self.rt.shutdown();
        // 停机后仍被隔离/迟到任务占用的槽保持到其归还者清槽；不得提前释放调用方指针。
    }

    pub fn deinit(self: *Host) void {
        if (self.rt.deinit_deferred) return; // 仍有隔离线程引用 Runtime/Host 记录，安全泄漏
        const io = std.Io.Threaded.global_single_threaded.io();
        self.mutex.lockUncancelable(io);
        if (self.stream_count > 0) {
            // 仍有流未关：延迟到最后一个 streamClose 释放（否则 host/rt 悬垂 → 崩溃）
            self.destroy_pending = true;
            self.mutex.unlock(io);
            return;
        }
        self.mutex.unlock(io);
        self.destroyNow();
    }

    fn destroyNow(self: *Host) void {
        if (self.rt.deinit_deferred) return; // 旧 Worker 仍可能回调 NodeCtx，不得释放
        self.allocator.free(self.entries);
        self.allocator.free(self.slot_keys);
        self.allocator.free(self.free_slots);
        self.allocator.free(self.nodes);
        self.rt.deinit();
        self.allocator.destroy(self);
    }
};

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

const Holder = struct {
    task: task.Task,
    counter: *std.atomic.Value(u32),

    fn bump(t: *task.Task) void {
        const hd: *Holder = @fieldParentPtr("task", t);
        _ = hd.counter.fetchAdd(1, .monotonic);
    }
};

/// 阻塞到 `stop` 才完工的任务体：完工前槽必不释放 → cap/释放的时序断言与机器速度解耦。
const BlockingHolder = struct {
    task: task.Task,
    stop: *std.atomic.Value(bool),
    counter: *std.atomic.Value(u32),

    fn blocked(t: *task.Task) void {
        const bh: *BlockingHolder = @fieldParentPtr("task", t);
        while (!bh.stop.load(.acquire)) std.Thread.yield() catch {};
        _ = bh.counter.fetchAdd(1, .monotonic);
    }
};

test "khost: a full cap rejects (InstanceLimit); the slot frees on completion and submit works again" {
    const h = try Host.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 4, .cap_tasks = 4 });
    var gate = std.atomic.Value(bool).init(false);
    var counter = std.atomic.Value(u32).init(0);
    var holders: [4]BlockingHolder = undefined;
    for (&holders) |*x| x.* = .{ .task = .{ .run = BlockingHolder.blocked }, .stop = &gate, .counter = &counter };
    defer {
        gate.store(true, .release); // 无论走到哪先放行（防阻塞任务把 wait/shutdown 卡死）
        h.shutdown();
        h.deinit();
    }

    var ok: usize = 0;
    for (&holders) |*x| {
        if (h.submit(&x.task) != null) ok += 1;
    }
    try testing.expectEqual(@as(usize, 4), ok);
    try testing.expect(h.active() <= 4);

    // 第 5 个 → InstanceLimit（null）。4 个任务全阻塞、绝无槽提前释放 → 断言与时序无关。
    var extra = BlockingHolder{ .task = .{ .run = BlockingHolder.blocked }, .stop = &gate, .counter = &counter };
    try testing.expect(h.submit(&extra.task) == null);

    // 放行 → 4 槽自动释放 → 可再提交（cap 满即拒面与完工释放面都验证到）
    gate.store(true, .release);
    for (&holders) |*x| task.wait(&x.task);
    try testing.expectEqual(@as(usize, 0), h.active());
    try testing.expect(h.submit(&extra.task) != null); // 槽已自动释放
    task.wait(&extra.task);
    try testing.expectEqual(@as(u32, @intCast(ok + 1)), counter.load(.acquire));
}

test "khost: 128 tasks (cap 128) all drain; active falls back to 0" {
    const h = try Host.init(std.heap.c_allocator, .{ .min_workers = 0, .max_workers = 8, .cap_tasks = 128 });
    defer {
        h.shutdown();
        h.deinit();
    }
    var counter = std.atomic.Value(u32).init(0);
    var holders: [128]Holder = undefined;
    for (&holders) |*x| x.* = .{ .task = .{ .run = Holder.bump }, .counter = &counter };

    var ok: usize = 0;
    for (&holders) |*x| {
        if (h.submit(&x.task) != null) ok += 1;
    }
    try testing.expectEqual(@as(usize, 128), ok);
    for (&holders) |*x| task.wait(&x.task);
    try testing.expectEqual(@as(usize, 0), h.active());
    try testing.expectEqual(@as(u32, 128), counter.load(.acquire));
}

test "khost: M6 idle slot stack concurrent submit and return, handles stay within capacity and completions match receipts" {
    const h = try Host.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 4, .cap_tasks = 4 });
    defer {
        h.shutdown();
        h.deinit();
    }
    const Worker = struct {
        task: task.Task,
        host: *Host,
        rounds: usize,
        accepted: *std.atomic.Value(u32),
        finished: *std.atomic.Value(u32),

        fn run(t: *task.Task) void {
            const w: *@This() = @fieldParentPtr("task", t);
            _ = w.finished.fetchAdd(1, .monotonic);
        }

        fn loop(w: *@This()) void {
            var i: usize = 0;
            while (i < w.rounds) : (i += 1) {
                // 复用同一 Task：先清上一轮残留（事件必须先复位，wait 才等本轮完成）
                w.task.outcome = .pending;
                w.task.err = null;
                w.task.event = .unset;
                if (w.host.submit(&w.task)) |hid| {
                    std.debug.assert(hid < 4);
                    _ = w.accepted.fetchAdd(1, .monotonic);
                    task.wait(&w.task);
                }
            }
        }
    };
    var accepted = std.atomic.Value(u32).init(0);
    var finished = std.atomic.Value(u32).init(0);
    var workers: [4]Worker = undefined;
    var threads: [4]std.Thread = undefined;
    for (&workers, 0..) |*w, i| {
        w.* = .{
            .task = .{ .run = Worker.run },
            .host = h,
            .rounds = 40,
            .accepted = &accepted,
            .finished = &finished,
        };
        threads[i] = try std.Thread.spawn(.{}, Worker.loop, .{w});
    }
    for (threads) |t| t.join();
    try testing.expectEqual(@as(usize, 0), h.active()); // 全部归还
    try testing.expectEqual(accepted.load(.acquire), finished.load(.acquire));
    try testing.expect(finished.load(.acquire) > 0);
}

test "khost: AS6 stats are exact after known waves at fixed capacity; stream counts fold into the aggregate" {
    const h = try Host.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 2, .cap_tasks = 8 });
    defer {
        h.shutdown();
        h.deinit();
    }
    var counter = std.atomic.Value(u32).init(0);
    var holders: [4]Holder = undefined;
    for (&holders) |*x| x.* = .{ .task = .{ .run = Holder.bump }, .counter = &counter };
    for (&holders) |*x| try testing.expect(h.submit(&x.task) != null);
    for (&holders) |*x| task.wait(&x.task);
    try testing.expectEqual(@as(u32, 4), counter.load(.acquire));

    // 只断言**稳定**计数：spawn/active/pinned/stall 由原子/注册表在明确边界
    // 写入，wave 完成后不再变化。idle/running/inflight 是 worker 收尾的瞬时
    // 状态（task.wait 在任务体 signal 时即返回，早于 beginIdle/running--
    // /inflight--），属竞态观测值——**不得用等待去凑**，也不在此断言；其计数
    // 聚合逻辑由 tables.WorkerTable.summarize 的确定性单测覆盖。
    const st = h.stats();
    try testing.expectEqual(@as(usize, 2), st.rt.spawn_count);
    try testing.expectEqual(@as(usize, 0), st.rt.spawn_failed_count);
    try testing.expectEqual(@as(usize, 0), st.rt.stall_count);
    try testing.expectEqual(@as(usize, 2), st.rt.active);
    try testing.expectEqual(@as(usize, 0), st.rt.pinned);
    try testing.expectEqual(@as(usize, 0), st.stream_count);
    // 非竞态不变量（任意时刻成立，读在锁内）：在役 = 闲 + 忙（pinned 亦计忙）。
    try testing.expect(st.rt.idle + st.rt.running <= st.rt.active);

    // 流计数并入聚合：开一个流观察 stream_count，关后回落
    try testing.expect(h.streamOpen());
    try testing.expectEqual(@as(usize, 1), h.stats().stream_count);
    h.streamClose();
    try testing.expectEqual(@as(usize, 0), h.stats().stream_count);
}

test "khost: F9 max_streams hard count, over the limit rejects open (streamOpen false) and recovers after close" {
    const h = try Host.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 2, .cap_tasks = 8, .max_streams = 2 });
    defer {
        h.shutdown();
        h.deinit();
    }

    try testing.expectEqual(@as(usize, 0), h.stream_count);
    // 上限 2：两个流成功，第三个被拒
    try testing.expect(h.streamOpen());
    try testing.expect(h.streamOpen());
    try testing.expect(!h.streamOpen());
    try testing.expectEqual(@as(usize, 2), h.stream_count);

    // 关一个 → 可再开一个（容量恢复）；流计数与任务槽互不干扰
    h.streamClose();
    try testing.expect(h.streamOpen());
    try testing.expectEqual(@as(usize, 2), h.stream_count);
    h.streamClose();
    h.streamClose();
    try testing.expectEqual(@as(usize, 0), h.stream_count);
    // 流记账不占任务槽：cap_tasks=8 的任务仍可正常提交（active 由 entries 独立计数）
    var counter = std.atomic.Value(u32).init(0);
    var holder = Holder{ .task = .{ .run = Holder.bump }, .counter = &counter };
    try testing.expect(h.submit(&holder.task) != null);
    task.wait(&holder.task);
    try testing.expectEqual(@as(u32, 1), counter.load(.acquire));
}

test "khost: M7 idleRetainable is true when idle and healthy, false with streams or in-flight work, recovers after drain" {
    const h = try Host.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 2, .cap_tasks = 8, .max_streams = 2 });
    defer {
        h.shutdown();
        h.deinit();
    }
    // 初始空闲且无流：可温存
    try testing.expect(h.idleRetainable());
    // 有未关流式会话 → 不可
    try testing.expect(h.streamOpen());
    try testing.expect(!h.idleRetainable());
    h.streamClose();
    try testing.expect(h.idleRetainable());
    // 有阻塞在途任务 → 不可
    var gate = std.atomic.Value(bool).init(false);
    var counter = std.atomic.Value(u32).init(0);
    var blocker = BlockingHolder{ .task = .{ .run = BlockingHolder.blocked }, .stop = &gate, .counter = &counter };
    try testing.expect(h.submit(&blocker.task) != null);
    try testing.expect(!h.idleRetainable());
    gate.store(true, .release);
    task.wait(&blocker.task);
    // task.wait 在体 signal 时返回，早于 worker 归还 inflight；waitIdle 是确定性排空边界
    h.rt.waitIdle();
    try testing.expectEqual(@as(usize, 0), h.active());
    try testing.expect(h.idleRetainable());
}

test "khost: M7 waitIdleRetainable waits for worker tail bookkeeping after a task signal; false at once with streams" {
    const h = try Host.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 2, .cap_tasks = 8, .max_streams = 2 });
    defer {
        h.shutdown();
        h.deinit();
    }
    // 有未关流：不等待无关流，立即返回 false
    try testing.expect(h.streamOpen());
    try testing.expect(!h.waitIdleRetainable());
    h.streamClose();

    // 任务体 signal（task.wait 返回）时 worker 尾部 inflight/delivering 可能尚未归零；
    // waitIdleRetainable 必须在既有 idle_cv 上等待其收敛并稳定返回 true（不靠 sleep）。
    var gate = std.atomic.Value(bool).init(false);
    var counter = std.atomic.Value(u32).init(0);
    var blocker = BlockingHolder{ .task = .{ .run = BlockingHolder.blocked }, .stop = &gate, .counter = &counter };
    try testing.expect(h.submit(&blocker.task) != null);
    gate.store(true, .release);
    task.wait(&blocker.task);
    try testing.expectEqual(@as(usize, 0), h.active());
    try testing.expect(h.waitIdleRetainable());
    try testing.expect(h.idleRetainable());
    // 反复调用稳定为 true（无遗留 inflight/delivering）
    try testing.expect(h.waitIdleRetainable());
}
