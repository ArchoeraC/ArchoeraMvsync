// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

//! 流式会话能力（docs/archive/engine-master-pool-design.md §6.3 的池内内部形态，不接 C 壳）
//!
//! 长流（播放/长 decode）＝跨多次"拉块步骤"共享**同一解码器实例**的会话：
//!   - `open(path)`：先分配会话壳；`start(rt)` 在池 worker 上做 probe+open（一次），
//!     `Decoder` 实例持有于会话；
//!   - `read(rt, buf, max_frames)`：一次"拉块步骤"——worker 逐块解到调用方缓冲，
//!     完工事件后调用方读 buf；`seekMs` 同理。步骤**串行 await**（一次一块），
//!     因此解码器实例绝不并发触碰（实例私有，§2.1）；
//!   - `close`：归还实例（释放 ctx）。
//!
//! 与 §6.3 差异（如实注明）：本形态为**分块串行**长流——正确性/实例隔离已成立；
//! worker 亲和（1 流 pinned 1 worker）与 ring 直推属 C 壳接线面，接入时叠加即可。
//!
//! 容错：任一步 open/read/seek error → 会话 `failed`（§5.2：error 收尾，不 panic）；
//! FATAL 逃生舱：会话体不可预知情形走 `fatal()`。状态/结果经 task 完工事件发布。

const std = @import("std");
const runtime = @import("runtime.zig");
const task = @import("task.zig");
const decoder = @import("decoder.zig");
const kio = @import("io.zig");
const kerr = @import("error.zig");
const streambuf = @import("streambuf.zig");
const probe = @import("probe.zig");
const convert = @import("pcm/convert.zig");
const common = @import("capi/common.zig");
const tables = @import("tables.zig");

var stream_id_seq = std.atomic.Value(u64).init(1);

pub const StepJob = struct {
    cell: task.Task = .{ .run = Session.noopBody },
    sess: *Session = undefined,
    token: u64 = 0,
    prev: ?*StepJob = null,
};

pub const SessState = enum(u8) {
    new, // 已 open 壳，未 start
    playing, // 实例已建，可 read/seek
    failed, // 某步 error（§5.2：会话级故障）
    fatal, // FATAL 逃生舱（不可预知输入）
    closed, // 实例已释放
};

/// 会话解码源形态（与 `decoder.open/openMem/openReader` 对应）。
pub const Source = union(enum) {
    path: []const u8,
    mem: []const u8,
    cb: kio.Reader.Callback,
};

/// 回调源上下文的析构（会话销毁时调用；通常释放 C 回调适配器）。
pub const CallbackOwner = struct {
    ctx: *anyopaque,
    destroy: *const fn (ctx: *anyopaque, allocator: std.mem.Allocator) void,
};

/// 首块预读容量上限（字节；有界 Prime，仅命中会话分配）。与设计稿 64 KiB 一致。
pub const prime_capacity_bytes: usize = 64 * 1024;
/// 默认首读请求帧数（现行 native_process_chunk 请求；方案 C 再单独比较）。
pub const prime_default_frames: usize = 2048;

/// 有界首块预读（方案 A：open 与首次 read 合并到同一 Worker 任务体）。
/// 保存原始（原生位深）样本与消费游标/终态；只在命中的起播会话分配。
/// 消费方经 `consumePrime` 按 `zk_engine_read` 的转换规则输出 float32。
pub const PrimeState = struct {
    buf: []u8 = &.{},
    frames: usize = 0,
    cursor: usize = 0,
    eof: bool = false,
    err: ?kerr.Error = null,
    valid: bool = false,
    gen: u64 = 0,
    stream_id: u64 = 0,
};

pub const PrimeStep = struct {
    produced: usize = 0,
    eof: bool = false,
    err: ?kerr.Error = null,
    /// Prime 已耗尽且无终态（调用方按原契约派发普通 read 补读）。
    exhausted: bool = false,
};

pub const Session = struct {
    state: SessState = .new,
    allocator: std.mem.Allocator,
    /// 解码源形态（path / 内存切片 / 宿主回调流）；start 前须有效。
    source: Source,
    /// 回调源 peek 缓冲（本会话持有；非回调源为空）
    cb_buffer: []u8 = &.{},
    /// 回调源上下文析构（可空）
    cb_owner: ?CallbackOwner = null,
    dec: ?decoder.Decoder = null,
    info: decoder.Info = undefined,

    /// AS2：专属 worker 槽（pinned 1:1；null = 全局队列模式）。释放见 releasePin/close。
    pinned_id: ?usize = null,
    /// 专属绑定令牌（BindingKey）：旧会话的 release 对新绑定无效。
    bind: ?runtime.PinnedBinding = null,
    /// 流身份 StreamKey = (stream_id, epoch)。
    stream_id: u64 = 0,
    stream_epoch: u64 = 1,
    /// 会话运行所在的 runtime（pinned close 步骤内释放专属 worker 用；start 时记录）。
    rt: ?*runtime.Runtime = null,
    /// AS4：格式提示（C ABI ZkFormatHint 数值；0=auto → 常规 probe）。
    /// start 前设置；prepareStart 据此免 probe 直分派（失败回退 probe）。
    format_hint: u32 = 0,
    /// AS5：会话级取消请求（原子；read 步首观察到 → failed(error.Aborted)，不抢占运行中的块）。
    cancel_flag: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    /// 方案 A：起播预读（open+prime 合并派发）；默认不启用（valid=false）。
    prime: PrimeState = .{},
    /// 起播任务请求的首读帧数（0 = 不预读，走普通 open 后 read）。
    prime_request_frames: usize = 0,
    /// 会话代际：seek/close/start 递增，用于阻绝不匹配的 prime 发布/消费。
    gen: u64 = 0,
    /// 已成功提交到池的步骤任务数（含 open/prime 合并后的单任务；基准/测试观测）。
    task_count: usize = 0,

    /// 当前步的完成单元（指向独立 StepJob.cell；旧步骤单元不会被新步骤覆盖）。
    step: *task.Task = undefined,
    step_jobs: ?*StepJob = null,
    current_job: ?*StepJob = null,
    next_step_token: u64 = 1,
    active_step: std.atomic.Value(u64) = std.atomic.Value(u64).init(0),

    /// 步骤参数（由调用方在触发前写入；worker 读；一次一步，串行）
    req_frames: usize = 0,
    req_ms: i64 = 0,
    out: []u8 = &.{}, // read 目标缓冲（调用方所有，须存活到 wait 返回）
    got_frames: usize = 0,

    fn noopBody(_: *task.Task) void {}

    /// 已接收但未运行的步骤失败（无执行者/停机/取消）：回写会话状态并发出完成事件。
    fn stepFail(ctx: *anyopaque, cause: runtime.Cause) void {
        const t: *task.Task = @ptrCast(@alignCast(ctx));
        const job: *StepJob = @fieldParentPtr("cell", t);
        const sess = job.sess;
        if (sess.isStepCurrent(job)) {
            sess.state = .failed;
        }
        task.finishWithoutRunAndSignal(t, cause);
    }

    /// 分配会话壳（path 必须调用方持有到 start 完成）
    pub fn create(allocator: std.mem.Allocator, path: []const u8) !*Session {
        const s = try allocator.create(Session);
        errdefer allocator.destroy(s);
        s.* = .{ .allocator = allocator, .source = .{ .path = path } };
        s.initIdentity();
        try s.initStep();
        return s;
    }

    /// 内存源会话（data 所有权归调用方，须覆盖会话生命周期）。
    pub fn createMem(allocator: std.mem.Allocator, data: []const u8) !*Session {
        const s = try allocator.create(Session);
        errdefer allocator.destroy(s);
        s.* = .{ .allocator = allocator, .source = .{ .mem = data } };
        s.initIdentity();
        try s.initStep();
        return s;
    }

    /// 宿主回调流会话（peek 缓冲本会话分配并释放；`owner` 回调上下文析构可空）。
    /// N4：缓冲大小取 `streambuf.peek()`（默认 16 KiB），并向进程预算记账；
    /// 超预算 → `error.OutOfMemory`（调用方拒绝打开，不静默超配）。
    pub fn createCallback(allocator: std.mem.Allocator, cb: kio.Reader.Callback, owner: ?CallbackOwner) !*Session {
        const s = try allocator.create(Session);
        errdefer allocator.destroy(s);
        const peek = streambuf.peek();
        try streambuf.acquire(peek);
        const buf = allocator.alloc(u8, peek) catch |e| {
            streambuf.release(peek);
            return e;
        };
        s.* = .{ .allocator = allocator, .source = .{ .cb = cb }, .cb_buffer = buf, .cb_owner = owner };
        s.initIdentity();
        s.initStep() catch |e| {
            streambuf.release(peek);
            allocator.free(buf);
            allocator.destroy(s);
            return e;
        };
        return s;
    }

    pub fn deinit(self: *Session) void {
        std.debug.assert(self.state == .closed);
        self.destroy();
    }

    /// 释放会话壳与自有缓冲（不要求 `state==closed`；用于 start 失败清理）。
    pub fn destroy(self: *Session) void {
        self.dropPrime();
        var j = self.step_jobs;
        while (j) |job| {
            const next = job.prev;
            self.allocator.destroy(job);
            j = next;
        }
        self.step_jobs = null;
        if (self.cb_owner) |o| o.destroy(o.ctx, self.allocator);
        if (self.cb_buffer.len > 0) {
            streambuf.release(self.cb_buffer.len); // N4：归还预算记账（与 createCallback 成对）
            self.allocator.free(self.cb_buffer);
        }
        self.allocator.destroy(self);
    }

    fn initIdentity(self: *Session) void {
        const sid = stream_id_seq.fetchAdd(1, .monotonic);
        self.stream_id = if (sid == 0) stream_id_seq.fetchAdd(1, .monotonic) else sid;
        self.stream_epoch = 1;
        self.gen = 1;
    }

    fn initStep(self: *Session) !void {
        const job = try self.allocator.create(StepJob);
        job.* = .{ .sess = self, .token = 0 };
        job.cell.run = noopBody;
        self.step_jobs = job;
        self.step = &job.cell;
    }

    pub fn streamKey(self: *const Session) tables.StreamKey {
        return .{ .stream_id = self.stream_id, .epoch = self.stream_epoch };
    }

    fn advanceStreamEpoch(self: *Session) void {
        self.stream_epoch +%= 1;
        if (self.stream_epoch == 0) self.stream_epoch = 1;
        self.gen = self.stream_epoch;
    }

    fn isStepCurrent(self: *const Session, job: *const StepJob) bool {
        return job.sess == self and self.active_step.load(.acquire) == job.token;
    }

    fn resetStep(self: *Session) bool {
        var pick: ?*StepJob = null;
        var j = self.step_jobs;
        while (j) |job| {
            if (job.cell.outcome != .pending) {
                pick = job;
                break;
            }
            j = job.prev;
        }
        if (pick == null) {
            const job = self.allocator.create(StepJob) catch return false;
            job.* = .{ .sess = self, .token = 0, .prev = self.step_jobs };
            job.cell.run = noopBody;
            self.step_jobs = job;
            pick = job;
        }
        const job = pick.?;
        self.next_step_token +%= 1;
        if (self.next_step_token == 0) self.next_step_token = 1;
        job.sess = self;
        job.token = self.next_step_token;
        job.cell.run = noopBody;
        job.cell.outcome = .pending;
        job.cell.err = null;
        job.cell.event = .unset;
        job.cell.cancel_requested.store(false, .release);
        self.current_job = job;
        self.step = &job.cell;
        self.active_step.store(job.token, .release);
        return true;
    }

    /// 在池 worker 上建实例（probe+open，一次）
    pub fn start(self: *Session, rt: *runtime.Runtime) bool {
        return self.startPrime(rt, 0);
    }

    /// 方案 A：起播启动——open 与首次 read 合并到同一 Worker 任务体。
    /// `prime_frames` 为请求的首读帧数（0 = 与 `start` 完全一致）。
    pub fn startPrime(self: *Session, rt: *runtime.Runtime, prime_frames: usize) bool {
        std.debug.assert(self.state == .new);
        self.rt = rt;
        self.state = .playing;
        self.prime_request_frames = prime_frames;
        if (!self.resetStep()) {
            self.state = .new;
            return false;
        }
        self.prepareStart();
        if (!self.dispatch(rt)) {
            self.state = .new;
            return false;
        }
        return true;
    }

    /// AS2：pinned 启动——先预留一个专属 worker（1 流 : 1 pinned worker，§6.3），
    /// 该会话的所有步骤只在此 worker 上串行执行（不进全局队列、不被回收）。无空闲
    /// worker 时返回 false（调用方回退 `start`/全局队列；默认路径不受影响）。
    pub fn startPinned(self: *Session, rt: *runtime.Runtime) bool {
        return self.startPinnedPrime(rt, 0);
    }

    /// AS2 + 方案 A：pinned 起播（open+prime 单任务）。
    pub fn startPinnedPrime(self: *Session, rt: *runtime.Runtime, prime_frames: usize) bool {
        std.debug.assert(self.state == .new);
        const b = rt.acquirePinnedEx() orelse return false;
        const id = b.slotId();
        self.pinned_id = id;
        self.bind = b;
        self.rt = rt;
        self.state = .playing;
        self.prime_request_frames = prime_frames;
        if (!self.resetStep()) {
            rt.releasePinnedEx(b);
            self.bind = null;
            self.pinned_id = null;
            self.state = .new;
            return false;
        }
        self.prepareStart();
        if (!self.dispatch(rt)) {
            rt.releasePinnedEx(b);
            self.bind = null;
            self.pinned_id = null;
            self.state = .new;
            return false;
        }
        return true;
    }

    /// 会话是否绑定专属 worker（AS2）。
    pub fn isPinned(self: *const Session) bool {
        return self.pinned_id != null;
    }

    /// AS5：请求取消本会话后续步骤（任意线程可调用）。`read` 在步首观察到后把
    /// 会话置 failed 并以 `error.Aborted` 收尾；不抢占正在执行的块（run-to-completion）。
    pub fn cancel(self: *Session) void {
        self.cancel_flag.store(true, .release);
        self.step.cancel();
    }

    /// AS5：是否已请求取消。
    pub fn isCancelled(self: *const Session) bool {
        return self.cancel_flag.load(.acquire);
    }

    /// 显式释放专属 worker（幂等；供停机等非 close-step 路径调用）。
    pub fn releasePin(self: *Session, rt: *runtime.Runtime) void {
        if (self.bind) |b| {
            rt.releasePinnedEx(b);
            self.bind = null;
            self.pinned_id = null;
            return;
        }
        if (self.pinned_id) |id| {
            rt.releasePinned(id);
            self.pinned_id = null;
        }
    }

    fn prepareStart(self: *Session) void {
        self.step.run = struct {
            fn f(t: *task.Task) void {
                const job: *StepJob = @fieldParentPtr("cell", t);
                const sess: *Session = job.sess;
                if (!sess.isStepCurrent(job)) {
                    t.fail(error.Aborted);
                    return;
                }
                var info: decoder.Info = undefined;
                // AS4：仅 hint != 0 时走免 probe 直分派（失败内部回退 probe）。
                const hint: ?probe.Format = if (sess.format_hint != 0)
                    probe.hintToFormat(sess.format_hint)
                else
                    null;
                const opened: kerr.Error!decoder.Decoder = switch (sess.source) {
                    .path => |p| if (hint) |hf|
                        decoder.openHinted(sess.allocator, p, hf, &info)
                    else
                        decoder.open(sess.allocator, p, &info),
                    .mem => |d| if (hint) |hf|
                        decoder.openHintedMem(sess.allocator, d, hf, &info)
                    else
                        decoder.openMem(sess.allocator, d, &info),
                    .cb => |cb| blk: {
                        var reader = kio.Reader.openCallback(cb, sess.cb_buffer);
                        if (hint) |hf| break :blk decoder.openHintedReader(sess.allocator, &reader, hf, &info);
                        break :blk decoder.openReader(sess.allocator, &reader, &info);
                    },
                };
                sess.dec = opened catch |e| {
                    sess.state = .failed;
                    t.fail(e);
                    return;
                };
                sess.info = info;
                sess.state = .playing;

                // 方案 A：在**同一个任务体**里完成首读（不向同池再次提交）。
                // 只对显式请求 prime 的会话生效；open 失败按原逻辑（不预读）。
                if (sess.prime_request_frames > 0 and !sess.isCancelled() and !t.isCancelled()) {
                    sess.runPrimeRead(t);
                }
            }
        }.f;
    }

    /// 起播任务体内首读：分配有界 Prime 缓冲（失败则在读之前退回普通路径），
    /// 读一次并保存原始样本与终态；EOF/错误留给第一次 read 消费，不误报 open 失败。
    fn runPrimeRead(self: *Session, t: *task.Task) void {
        const ch = self.info.channels;
        const bytes_per = @as(usize, self.info.bits_per_sample) / 8;
        if (ch == 0 or ch > 16 or bytes_per == 0 or bytes_per > 8) return;
        const frame_bytes = std.math.mul(usize, ch, bytes_per) catch return;
        if (frame_bytes == 0) return;
        const cap_frames_by_bytes = prime_capacity_bytes / frame_bytes;
        const want_frames = @min(self.prime_request_frames, cap_frames_by_bytes);
        if (want_frames == 0) return;
        const total_bytes = std.math.mul(usize, want_frames, frame_bytes) catch return;
        const buf = self.allocator.alloc(u8, total_bytes) catch return;

        const gen_before = self.gen;
        const sid_before = self.stream_id;
        var ch_out: u8 = 0;
        const read_result = (&self.dec.?).read(buf, want_frames, &ch_out) catch |e| {
            if (self.gen != gen_before or self.stream_id != sid_before) {
                self.allocator.free(buf);
                return;
            }
            self.prime = .{ .buf = buf, .frames = 0, .eof = false, .err = e, .valid = true, .gen = gen_before, .stream_id = sid_before };
            return;
        };
        var got = read_result;
        if (got > want_frames) got = want_frames;
        if (self.gen != gen_before or self.stream_id != sid_before) {
            self.allocator.free(buf);
            return;
        }
        // 短读/EOF：Prime 保存已读样本；不足部分由后续普通 read 补读（除非 EOF）。
        self.prime = .{
            .buf = buf,
            .frames = got,
            .cursor = 0,
            .eof = (got == 0),
            .err = null,
            .valid = true,
            .gen = gen_before,
            .stream_id = sid_before,
        };
        _ = t;
    }

    /// 方案 A：消费 Prime 到 float32 输出缓冲；返回本步产出与终态。
    /// 仅在 Prime 有效/代际匹配时消费；耗尽且无终态返回 exhausted=true。
    pub fn consumePrime(self: *Session, out: []f32, max_frames: usize) PrimeStep {
        if (!self.prime.valid) return .{};
        if (self.prime.gen != self.gen or self.prime.stream_id != self.stream_id) {
            self.dropPrime();
            return .{};
        }
        const ch = self.info.channels;
        const bytes_per = @as(usize, self.info.bits_per_sample) / 8;
        if (ch == 0 or bytes_per == 0) {
            self.dropPrime();
            return .{};
        }
        const frame_bytes = @as(usize, ch) * bytes_per;
        const avail = self.prime.frames -| self.prime.cursor;
        const take = @min(avail, max_frames);
        if (take > 0) {
            const off = self.prime.cursor * frame_bytes;
            const samples = take * @as(usize, ch);
            const src = self.prime.buf[off .. off + take * frame_bytes];
            // M6：不再逐块无条件 `@memset(out[0..samples], 0)`——合法位深下 toFloat 写满全部
            // samples，清零只是白付一次整块写；仅当 toFloat 未写满（位深不受支持等异常路径）
            // 才补齐尾部，保持与原「先清零」逐字节等价。
            const n = convert.toFloat(
                out[0..samples],
                src,
                self.info.bits_per_sample,
                self.info.is_float,
                common.endianOfCodec(self.info.codec_name),
            );
            if (n < samples) @memset(out[n..samples], 0);
            self.prime.cursor += take;
        }
        if (take > 0) {
            // 先交付已产出的帧；终态/耗尽由下一次调用判定。
            return .{ .produced = take };
        }
        // produced == 0 且缓冲耗尽：传播终态
        const err = self.prime.err;
        const eof = self.prime.eof;
        self.dropPrime();
        if (err) |e| return .{ .err = e };
        if (eof) return .{ .eof = true };
        return .{ .exhausted = true };
    }

    /// 释放并作废 Prime（seek/close/销毁/取消）。
    pub fn dropPrime(self: *Session) void {
        if (self.prime.buf.len > 0) self.allocator.free(self.prime.buf);
        self.prime = .{};
    }

    /// 当前是否有可用 Prime 状态（含终态待消费）。
    pub fn hasPrime(self: *const Session) bool {
        return self.prime.valid;
    }

    /// 步骤派发：pinned 会话定向到专属 worker；否则（或 pinned 槽失效）走全局队列。
    fn dispatch(self: *Session, rt: *runtime.Runtime) bool {
        if (self.bind) |b| {
            if (rt.submitPinnedEx(b, task.jobForWithFail(self.step, Session.stepFail))) {
                self.task_count += 1;
                return true;
            }
            rt.releasePinnedEx(b); // 令牌仍有效则归还；旧令牌 release 无副作用
            self.bind = null;
            self.pinned_id = null; // 槽失效/旧绑定 → 退化全局（会话仍可继续，仅失去亲和）
        }
        const ok = rt.submit(task.jobForWithFail(self.step, Session.stepFail));
        if (ok) self.task_count += 1;
        return ok;
    }

    /// 本会话已提交的步骤任务数（基准/测试观测；open+prime 合并 = 1）。
    pub fn taskCount(self: *const Session) usize {
        return self.task_count;
    }

    /// 一次拉块：解到 out（字节缓冲）至多 req_frames 帧；wait 后读 got_frames
    pub fn read(self: *Session, rt: *runtime.Runtime, out: []u8, max_frames: usize) bool {
        if (self.state != .playing or self.dec == null) return false;
        self.out = out;
        self.req_frames = max_frames;
        if (!self.resetStep()) return false;
        self.step.run = struct {
            fn f(t: *task.Task) void {
                const job: *StepJob = @fieldParentPtr("cell", t);
                const sess: *Session = job.sess;
                if (!sess.isStepCurrent(job)) {
                    t.fail(error.Aborted);
                    return;
                }
                if (sess.isCancelled() or t.isCancelled()) {
                    sess.state = .failed;
                    t.fail(error.Aborted);
                    return;
                }
                var ch: u8 = 0;
                const n = (&sess.dec.?).read(sess.out, sess.req_frames, &ch) catch |e| {
                    if (sess.isStepCurrent(job)) sess.state = .failed;
                    t.fail(e);
                    return;
                };
                if (!sess.isStepCurrent(job)) {
                    t.fail(error.Aborted);
                    return;
                }
                sess.got_frames = n;
                sess.req_frames = 0;
            }
        }.f;
        return self.dispatch(rt);
    }

    /// 跳到毫秒位置
    pub fn seekMs(self: *Session, rt: *runtime.Runtime, ms: i64) bool {
        if (self.state != .playing or self.dec == null) return false;
        self.dropPrime();
        self.advanceStreamEpoch();
        self.req_ms = ms;
        if (!self.resetStep()) return false;
        self.step.run = struct {
            fn f(t: *task.Task) void {
                const job: *StepJob = @fieldParentPtr("cell", t);
                const sess: *Session = job.sess;
                if (!sess.isStepCurrent(job)) {
                    t.fail(error.Aborted);
                    return;
                }
                (&sess.dec.?).seekMs(sess.req_ms) catch |e| {
                    if (sess.isStepCurrent(job)) sess.state = .failed;
                    t.fail(e);
                    return;
                };
            }
        }.f;
        return self.dispatch(rt);
    }

    /// 关闭实例（释放 ctx/文件句柄）
    pub fn close(self: *Session, rt: *runtime.Runtime) bool {
        if (self.state != .playing and self.state != .new) return false;
        self.dropPrime();
        self.advanceStreamEpoch();
        if (!self.resetStep()) return false;
        self.step.run = struct {
            fn f(t: *task.Task) void {
                const job: *StepJob = @fieldParentPtr("cell", t);
                const sess: *Session = job.sess;
                if (!sess.isStepCurrent(job)) {
                    t.fail(error.Aborted);
                    return;
                }
                if (sess.dec) |*d| d.deinit();
                sess.dec = null;
                sess.state = .closed;
                if (sess.rt) |r| sess.releasePin(r);
            }
        }.f;
        return self.dispatch(rt);
    }
};

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

/// 造黄金 WAV（8kHz mono，16 帧 i16 0..15）
fn writeGold(tmp: *testing.TmpDir, io: std.Io, name: []const u8) ![]u8 {
    var bytes = std.ArrayList(u8).empty;
    defer bytes.deinit(testing.allocator);
    try bytes.appendSlice(testing.allocator, "RIFF\x44\x00\x00\x00WAVE");
    try bytes.appendSlice(testing.allocator, "fmt ");
    try bytes.appendSlice(testing.allocator, &[_]u8{ 0x10, 0x00, 0x00, 0x00 });
    try bytes.appendSlice(testing.allocator, &[_]u8{ 0x01, 0x00, 0x01, 0x00, 0x40, 0x1F, 0x00, 0x00, 0x00, 0x3E, 0x00, 0x00, 0x02, 0x00, 0x10, 0x00 });
    try bytes.appendSlice(testing.allocator, "data");
    try bytes.appendSlice(testing.allocator, &[_]u8{ 0x20, 0x00, 0x00, 0x00 });
    var samples: [32]u8 = undefined;
    for (0..16) |i| std.mem.writeInt(i16, samples[2 * i ..][0..2], @as(i16, @intCast(i)), .little);
    try bytes.appendSlice(testing.allocator, &samples);
    const f = try tmp.dir.createFile(io, name, .{});
    try std.Io.File.writeStreamingAll(f, io, bytes.items);
    std.Io.File.close(f, io);
    return std.fs.path.join(testing.allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], name });
}

test "session: chunked long-stream decode == one-shot decode (same frame count and order, awaiting each chunk)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.Io.Threaded.global_single_threaded.io();
    const path = try writeGold(&tmp, io, "g.wav");
    defer testing.allocator.free(path);

    // 一次性基线：16 帧
    var info: decoder.Info = undefined;
    var one = try decoder.open(std.heap.c_allocator, path, &info);
    var ref: [16]f32 = undefined;
    var ref_frames: usize = 0;
    {
        var raw: [64]u8 = undefined;
        var ch: u8 = 0;
        ref_frames = try one.read(&raw, 16, &ch);
        var i: usize = 0;
        while (i < 16) : (i += 1) {
            ref[i] = @as(f32, @floatFromInt(std.mem.readInt(i16, raw[i * 2 ..][0..2], .little)));
        }
    }
    one.deinit();
    try testing.expectEqual(@as(usize, 16), ref_frames);

    const rt = try runtime.Runtime.init(std.heap.c_allocator, .{ .min_workers = 2 });
    defer {
        rt.shutdown();
        rt.deinit();
    }

    const sess = try Session.create(std.heap.c_allocator, path);
    defer {
        std.debug.assert(sess.state == .closed);
        sess.deinit();
    }
    try testing.expect(sess.start(rt));
    task.wait(sess.step);
    try testing.expectEqual(SessState.playing, sess.state);
    try testing.expectEqual(@as(u32, 8000), sess.info.sample_rate);

    // 分块拉取：3 块（6/6/4 帧）顺序拼接 == 0..15
    var buf: [64]u8 = undefined;
    const chunk_sizes = [_]usize{ 6, 6, 4 };
    var out_frames: usize = 0;
    for (chunk_sizes) |sz| {
        try testing.expect(sess.read(rt, buf[0 .. sz * 2], sz));
        task.wait(sess.step);
        try testing.expectEqual(SessState.playing, sess.state);
        const n = sess.got_frames;
        for (0..n) |k| {
            const v = @as(f32, @floatFromInt(std.mem.readInt(i16, buf[k * 2 ..][0..2], .little)));
            try testing.expectApproxEqAbs(ref[out_frames + k], v, 0.0);
        }
        out_frames += n;
    }
    try testing.expectEqual(@as(usize, 16), out_frames);

    try testing.expect(sess.seekMs(rt, 0));
    task.wait(sess.step);
    try testing.expect(sess.read(rt, buf[0..16], 8));
    task.wait(sess.step);
    try testing.expectEqual(@as(usize, 8), sess.got_frames);

    try testing.expect(sess.close(rt));
    task.wait(sess.step);
    try testing.expectEqual(SessState.closed, sess.state);
}

test "session: AS2 pinned start, a dedicated worker decodes chunked in series == one-shot; close returns the slot" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.Io.Threaded.global_single_threaded.io();
    const path = try writeGold(&tmp, io, "gp.wav");
    defer testing.allocator.free(path);

    const rt = try runtime.Runtime.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }

    const sess = try Session.create(std.heap.c_allocator, path);
    defer {
        std.debug.assert(sess.state == .closed);
        sess.deinit();
    }
    try testing.expect(sess.startPinned(rt));
    try testing.expect(sess.isPinned());
    task.wait(sess.step);
    try testing.expectEqual(SessState.playing, sess.state);

    // 分块串行（全程同一 pinned worker）：6+6+4 == 16 帧
    var buf: [64]u8 = undefined;
    var total: usize = 0;
    for ([_]usize{ 6, 6, 4 }) |sz| {
        try testing.expect(sess.read(rt, buf[0 .. sz * 2], sz));
        task.wait(sess.step);
        try testing.expectEqual(SessState.playing, sess.state);
        total += sess.got_frames;
    }
    try testing.expectEqual(@as(usize, 16), total);

    try testing.expect(sess.seekMs(rt, 0));
    task.wait(sess.step);
    try testing.expect(sess.read(rt, buf[0..16], 8));
    task.wait(sess.step);
    try testing.expectEqual(@as(usize, 8), sess.got_frames);

    // close 在 pinned worker 上收尾并归还专属 worker
    try testing.expect(sess.close(rt));
    task.wait(sess.step);
    try testing.expectEqual(SessState.closed, sess.state);
    try testing.expect(!sess.isPinned());
}

test "session: start on an undecodable file -> failed (ends with an error, no panic)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.Io.Threaded.global_single_threaded.io();
    const f = try tmp.dir.createFile(io, "bad.bin", .{});
    try std.Io.File.writeStreamingAll(f, io, "not-an-audio-file");
    std.Io.File.close(f, io);
    const path = try std.fs.path.join(testing.allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "bad.bin" });
    defer testing.allocator.free(path);

    const rt = try runtime.Runtime.init(std.heap.c_allocator, .{ .min_workers = 1 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const sess = try Session.create(std.heap.c_allocator, path);
    defer {
        // failed 态未建实例：直接 deinit（close 无需跑）
        sess.allocator.destroy(sess);
    }
    try testing.expect(sess.start(rt));
    task.wait(sess.step);
    try testing.expectEqual(SessState.failed, sess.state);
    try testing.expectEqual(task.Outcome.failed, sess.step.outcome);
}

test "AS5 session: the cancel flag is observed at the first read step -> failed(error.Aborted; a running chunk is not preempted)" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.Io.Threaded.global_single_threaded.io();
    const path = try writeGold(&tmp, io, "gc.wav");
    defer testing.allocator.free(path);

    const rt = try runtime.Runtime.init(std.heap.c_allocator, .{ .min_workers = 1 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const sess = try Session.create(std.heap.c_allocator, path);
    defer {
        // failed 态：手动释放实例与会话壳
        if (sess.dec) |*d| d.deinit();
        sess.destroy();
    }
    try testing.expect(sess.start(rt));
    task.wait(sess.step);
    try testing.expectEqual(SessState.playing, sess.state);

    sess.cancel();
    try testing.expect(sess.isCancelled());
    var buf: [64]u8 = undefined;
    try testing.expect(sess.read(rt, buf[0..16], 8));
    task.wait(sess.step);
    try testing.expectEqual(SessState.failed, sess.state);
    try testing.expectEqual(task.Outcome.failed, sess.step.outcome);
    try testing.expectEqual(error.Aborted, sess.step.err.?);
}

test "AS4 session: format_hint routing, a correct hint skips probe, a wrong hint falls back to probe, both start fine" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.Io.Threaded.global_single_threaded.io();
    const path = try writeGold(&tmp, io, "gh.wav");
    defer testing.allocator.free(path);

    const rt = try runtime.Runtime.init(std.heap.c_allocator, .{ .min_workers = 2 });
    defer {
        rt.shutdown();
        rt.deinit();
    }

    // 正确提示（wav=1）
    {
        const sess = try Session.create(std.heap.c_allocator, path);
        defer {
            std.debug.assert(sess.state == .closed);
            sess.deinit();
        }
        sess.format_hint = 1;
        try testing.expect(sess.start(rt));
        task.wait(sess.step);
        try testing.expectEqual(SessState.playing, sess.state);
        var buf: [64]u8 = undefined;
        try testing.expect(sess.read(rt, buf[0..16], 8));
        task.wait(sess.step);
        try testing.expectEqual(@as(usize, 8), sess.got_frames);
        try testing.expect(sess.close(rt));
        task.wait(sess.step);
    }

    // 错误提示（flac=2）：分派失败 → 回退 probe → 仍能 start/read
    {
        const sess = try Session.create(std.heap.c_allocator, path);
        defer {
            std.debug.assert(sess.state == .closed);
            sess.deinit();
        }
        sess.format_hint = 2;
        try testing.expect(sess.start(rt));
        task.wait(sess.step);
        try testing.expectEqual(SessState.playing, sess.state);
        var buf: [64]u8 = undefined;
        try testing.expect(sess.read(rt, buf[0..16], 8));
        task.wait(sess.step);
        try testing.expectEqual(@as(usize, 8), sess.got_frames);
        try testing.expect(sess.close(rt));
        task.wait(sess.step);
    }
}

test "plan A: open+prime is sample equivalent to plain open+read; partial consumption across chunks keeps the cursor" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const ioinst = std.Io.Threaded.global_single_threaded.io();
    const path = try writeGold(&tmp, ioinst, "pr.wav");
    defer testing.allocator.free(path);

    // 参考：一次 read 不要 prime，读全部 16 帧
    const rt = try runtime.Runtime.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }

    var ref: [16]f32 = undefined;
    {
        const s = try Session.create(std.heap.c_allocator, path);
        defer {
            std.debug.assert(s.state == .closed);
            s.deinit();
        }
        try testing.expect(s.start(rt));
        task.wait(s.step);
        try testing.expectEqual(SessState.playing, s.state);
        var got: usize = 0;
        while (got < 16) {
            var raw: [16]u8 = undefined;
            try testing.expect(s.read(rt, &raw, 4));
            task.wait(s.step);
            const n = s.got_frames;
            if (n == 0) break;
            for (0..n) |k| {
                ref[got + k] = @as(f32, @floatFromInt(std.mem.readInt(i16, raw[k * 2 ..][0..2], .little))) / 32768.0;
            }
            got += n;
        }
        try testing.expectEqual(@as(usize, 16), got);
        try testing.expect(s.close(rt));
        task.wait(s.step);
    }

    // 候选：open+prime 请求 6 帧（小于整曲），随后分块消费 Prime 并补读
    const s2 = try Session.create(std.heap.c_allocator, path);
    defer {
        std.debug.assert(s2.state == .closed);
        s2.deinit();
    }
    try testing.expect(s2.startPrime(rt, 6));
    task.wait(s2.step);
    try testing.expectEqual(SessState.playing, s2.state);
    try testing.expect(s2.hasPrime());
    // Prime 已由起播任务在 Worker 内读好 6 帧；对外位置应仍是 0
    try testing.expectEqual(@as(usize, 6), s2.prime.frames);
    var out: [4]f32 = undefined;
    var total: usize = 0;
    while (total < 16) {
        const step = s2.consumePrime(&out, 4);
        if (step.produced == 0) break;
        for (0..step.produced) |k| {
            try testing.expectEqual(ref[total + k], out[k]);
        }
        total += step.produced;
    }
    try testing.expectEqual(@as(usize, 6), total);
    // Prime 耗尽后：补读剩余 10 帧（用普通 read 验证原契约）
    var raw2: [16]u8 = undefined;
    var got2: usize = total;
    while (got2 < 16) {
        try testing.expect(s2.read(rt, &raw2, 16 - got2));
        task.wait(s2.step);
        const n = s2.got_frames;
        if (n == 0) break;
        for (0..n) |k| {
            const v = @as(f32, @floatFromInt(std.mem.readInt(i16, raw2[k * 2 ..][0..2], .little))) / 32768.0;
            try testing.expectEqual(ref[got2 + k], v);
        }
        got2 += n;
    }
    try testing.expectEqual(@as(usize, 16), got2);
    try testing.expect(s2.close(rt));
    task.wait(s2.step);
}

test "plan A: seek or close right after prime invalidates the old generation; the EOF terminal state propagates from the consumer side" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const ioinst = std.Io.Threaded.global_single_threaded.io();
    const path = try writeGold(&tmp, ioinst, "pr2.wav");
    defer testing.allocator.free(path);

    const rt = try runtime.Runtime.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 2 });
    defer {
        rt.shutdown();
        rt.deinit();
    }

    // 1) seek 作废 prime：seek 回 0 后必须从帧 0 重新解码（不能混入旧 Prime 游标）
    const s = try Session.create(std.heap.c_allocator, path);
    defer {
        std.debug.assert(s.state == .closed);
        s.deinit();
    }
    try testing.expect(s.startPrime(rt, 8));
    task.wait(s.step);
    try testing.expectEqual(@as(usize, 8), s.prime.frames);
    try testing.expect(s.seekMs(rt, 0));
    task.wait(s.step);
    try testing.expect(!s.hasPrime());
    var raw: [16]u8 = undefined;
    try testing.expect(s.read(rt, &raw, 4));
    task.wait(s.step);
    try testing.expectEqual(@as(usize, 4), s.got_frames);
    // 首帧应为 0
    try testing.expectEqual(@as(i16, 0), std.mem.readInt(i16, raw[0..2], .little));

    // 2) prime 后直接 close：不泄漏、不崩溃
    try testing.expect(s.close(rt));
    task.wait(s.step);
    try testing.expectEqual(SessState.closed, s.state);

    // 3) 短文件（8 帧）请求 2048 帧：prime 保存实际 8 帧并带 EOF 语义；补读返回 0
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
    const f = try tmp2.dir.createFile(ioinst, "short.wav", .{});
    try std.Io.File.writeStreamingAll(f, ioinst, bytes.items);
    std.Io.File.close(f, ioinst);
    const p2 = try std.fs.path.join(testing.allocator, &.{ ".zig-cache", "tmp", tmp2.sub_path[0..], "short.wav" });
    defer testing.allocator.free(p2);

    const s3 = try Session.create(std.heap.c_allocator, p2);
    defer {
        if (s3.state == .closed) s3.deinit() else s3.destroy();
    }
    try testing.expect(s3.startPrime(rt, 2048));
    task.wait(s3.step);
    try testing.expectEqual(@as(usize, 8), s3.prime.frames);
    var out: [16]f32 = undefined;
    const step = s3.consumePrime(&out, 16);
    try testing.expectEqual(@as(usize, 8), step.produced);
    const tail = s3.consumePrime(&out, 16);
    try testing.expectEqual(@as(usize, 0), tail.produced);
    try testing.expect(tail.eof or tail.exhausted);
    try testing.expect(s3.close(rt));
    task.wait(s3.step);
}

test "session: M2 StreamKey increments on seek and close; a late completion unit does not overwrite the new step event" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const ioinst = std.Io.Threaded.global_single_threaded.io();
    const path = try writeGold(&tmp, ioinst, "sk.wav");
    defer testing.allocator.free(path);
    const rt = try runtime.Runtime.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 4 });
    defer {
        rt.shutdown();
        rt.deinit();
    }
    const sess = try Session.create(std.heap.c_allocator, path);
    defer {
        if (sess.state == .closed) sess.deinit() else sess.destroy();
    }
    const k0 = sess.streamKey();
    try testing.expect(k0.isValid());
    try testing.expect(sess.start(rt));
    task.wait(sess.step);
    try testing.expectEqual(task.Outcome.done, sess.step.outcome);
    const first_cell = sess.step;
    try testing.expect(sess.seekMs(rt, 0));
    const k1 = sess.streamKey();
    try testing.expect(!k1.eql(k0));
    try testing.expectEqual(@as(u64, k1.epoch), k0.epoch + 1);
    task.wait(sess.step);
    // 新步骤可复用旧 cell（已完成），但旧 cell 内容已重置为新步骤；旧代际令牌不再当前。
    try testing.expectEqual(task.Outcome.done, sess.step.outcome);
    _ = first_cell;
    // 构造未完成旧单元：新步骤必须另租完成单元，且旧单元事件不被重置/覆盖。
    const pending_cell = sess.step;
    pending_cell.outcome = .pending;
    var dummy: [8]u8 = undefined;
    try testing.expect(sess.read(rt, &dummy, 0));
    task.wait(sess.step);
    try testing.expect(sess.step != pending_cell);
    try testing.expectEqual(task.Outcome.pending, pending_cell.outcome);
    try testing.expect(sess.close(rt));
    const k2 = sess.streamKey();
    try testing.expect(!k2.eql(k1));
    task.wait(sess.step);
    try testing.expectEqual(SessState.closed, sess.state);
}
