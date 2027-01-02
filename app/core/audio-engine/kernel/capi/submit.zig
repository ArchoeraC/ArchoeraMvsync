// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核
//! C ABI：结构化任务提交面（zk_submit / zk_task_*）与任务取消。

const std = @import("std");
const err = @import("../error.zig");
const task = @import("../task.zig");
const session = @import("../session.zig");
const decoder = @import("../decoder.zig");
const streambuf = @import("../streambuf.zig");
const khost = @import("../khost.zig");
const engine = @import("../engine.zig");
const decode = @import("decode.zig");
const common = @import("common.zig");
const fillErrStatus = common.fillErrStatus;
const fillZkInfoMinimal = common.fillZkInfoMinimal;
const fillMetaInfo = common.fillMetaInfo;
const decodeIntoSource = decode.decodeIntoSource;

// ---------------------------------------------------------------------------
// 结构化任务提交面（§6.1 任务提交面与句柄；AS1 kind/source/format/hint）
//
// zk_submit（结构化，非阻塞）→ zk_task_wait 完工事件取结果 → zk_task_free。
//   - kind=decode：源 path/mem/cb，解至多 max_frames 帧 float32 交错到 out；
//   - kind=metadata：源 path，probe+open 填 *meta（tags 生命周期同句柄）。
// 复用 khost.Host.submit（定容任务槽，满即拒 = InstanceLimit）与 task.Task 完工
// 事件（**push，无轮询**：Io.Event 阻塞等待，而非轮询 outcome）。句柄 = C `ZkTask`。
// zk_submit_decode 为 kind=decode + source=path 的便捷包装（既有面语义不变）。
// 解码体与 zk_engine_decode_once 共用 decodeInto*（语义/失败状态码单一来源）。
// ---------------------------------------------------------------------------

const SubmitKind = enum(u8) { decode = 0, metadata = 1 };
const SubmitSourceKind = enum(u8) { path = 0, mem = 1, cb = 2 };

/// 与 include/kernel_bridge.h `ZkSubmitReq` 逐字段对齐（extern struct 保证 C ABI）
pub const CSubmitReq = extern struct {
    kind: c_int,
    source: c_int,
    format_hint: c_uint,
    flags: c_uint,
    path: ?[*:0]const u8,
    data: ?[*]const u8,
    len: usize,
    ctx: ?*anyopaque,
    on_read: ?engine.CReadFn,
    on_seek: ?engine.CSeekFn,
    size_hint: c_ulonglong,
    out: ?[*]f32,
    max_frames: usize,
    out_channels: ?*c_int,
    info: ?*engine.ZkInfo,
    meta: ?*engine.ZkMetaInfo,
    errbuf: ?[*]u8,
    errbuf_size: c_int,
};

/// 源构建结果：cb 源持有 peek 缓冲与适配器析构（任务 free 时 release）。
pub const SourceBuild = struct {
    source: session.Source = .{ .path = &.{} },
    cb_buffer: []u8 = &.{},
    cb_owner: ?session.CallbackOwner = null,

    pub fn release(self: *SourceBuild) void {
        if (self.cb_owner) |o| o.destroy(o.ctx, std.heap.c_allocator);
        if (self.cb_buffer.len > 0) {
            streambuf.release(self.cb_buffer.len); // N4：归还预算记账（与 buildSource 成对）
            std.heap.c_allocator.free(self.cb_buffer);
        }
        self.cb_owner = null;
        self.cb_buffer = &.{};
    }
};

/// 按 source 构建解码源（path/mem/cb）；非法/分配失败返回 null。
pub fn buildSource(req: *const CSubmitReq) ?SourceBuild {
    switch (req.source) {
        0 => {
            const p = req.path orelse return null;
            return .{ .source = .{ .path = std.mem.span(p) } };
        },
        1 => {
            const d = req.data orelse return null;
            if (req.len == 0) return null;
            return .{ .source = .{ .mem = d[0..req.len] } };
        },
        2 => {
            const c = req.ctx orelse return null;
            const rd = req.on_read orelse return null;
            const sk = req.on_seek orelse return null;
            const adapter = std.heap.c_allocator.create(engine.CbAdapter) catch return null;
            adapter.* = .{ .ctx = c, .c_read = rd, .c_seek = sk };
            // N4：cb peek 缓冲大小取 `streambuf.peek()`（默认 16 KiB）并向预算记账。
            const peek = streambuf.peek();
            streambuf.acquire(peek) catch {
                std.heap.c_allocator.destroy(adapter);
                return null;
            };
            const buf = std.heap.c_allocator.alloc(u8, peek) catch {
                streambuf.release(peek);
                std.heap.c_allocator.destroy(adapter);
                return null;
            };
            return .{
                .source = .{ .cb = engine.cReaderCallback(adapter, @intCast(req.size_hint)) },
                .cb_buffer = buf,
                .cb_owner = .{ .ctx = @ptrCast(adapter), .destroy = engine.cAdapterDestroy },
            };
        },
        else => return null,
    }
}

/// 结构化任务句柄载体（C 侧 `ZkTask`）。生命周期：
/// `zk_submit` 分配（c_allocator）→ `zk_task_wait`（可重复，幂等）→ `zk_task_free`。
/// 源（path/mem/cb）与 out 只存引用（不复制），调用方须保证存活到任务**已完工**：
/// `zk_task_wait` 返回或 `zk_task_wait_timeout` 返回 1。`cancel` 与超时返回 0
/// 不构成借用归还（Worker 可能仍在读）；`zk_task_free` 内部先阻塞 wait 到完工。
pub const SubmitTask = struct {
    task: task.Task = .{ .run = run },
    kind: SubmitKind = .decode,
    build: SourceBuild = .{},
    // kind=decode
    out: [*]f32 = undefined,
    cap_frames: usize = 0,
    /// AS4：格式提示（CSubmitReq.format_hint 原样带入；0=auto）。
    format_hint: u32 = 0,
    out_channels: ?*c_int = null,
    info_out: ?*engine.ZkInfo = null,
    ch: u8 = 0,
    frames: isize = 0,
    // kind=metadata
    meta_out: ?*engine.ZkMetaInfo = null,
    tags: []engine.ZkTag = &.{},
    opened: ?decoder.OpenedMeta = null,
    // 公共：负 ZkStatus（失败）/ 0（成功/进行中）
    status: c_int = 0,

    fn run(t: *task.Task) void {
        const d: *SubmitTask = @fieldParentPtr("task", t);
        // AS5：开工前已请求取消 → fail-fast，直接以 Aborted 收尾（不打开/解码）。
        if (t.isCancelled()) {
            d.frames = -@as(isize, @backingInt(err.Status.aborted));
            d.status = @backingInt(err.Status.aborted);
            t.fail(error.Aborted);
            return;
        }
        switch (d.kind) {
            .decode => {
                d.frames = decodeIntoSource(
                    d.build.source,
                    d.build.cb_buffer,
                    d.out,
                    d.cap_frames,
                    d.info_out,
                    &d.ch,
                    d.format_hint,
                    &d.task.cancel_requested,
                );
                if (d.out_channels) |oc| oc.* = @intCast(d.ch);
                if (d.frames < 0) {
                    d.status = @intCast(-d.frames); // 具体码保留，outcome 记 error
                    t.outcome = .failed;
                }
            },
            .metadata => d.runMetadata(t),
        }
    }

    fn runMetadata(self: *SubmitTask, t: *task.Task) void {
        const path = switch (self.build.source) {
            .path => |p| p,
            else => {
                self.status = @backingInt(err.Status.unsupported_format);
                t.outcome = .failed;
                return;
            },
        };
        var info: decoder.Info = undefined;
        var opened = engine.openMetadata(path, &info) catch |e| {
            self.status = @backingInt(err.statusOf(e));
            t.outcome = .failed;
            return;
        };
        const src = info.metadata.tags;
        const tags = std.heap.c_allocator.alloc(engine.ZkTag, src.len) catch {
            opened.deinit();
            self.status = @backingInt(err.Status.out_of_memory);
            t.outcome = .failed;
            return;
        };
        for (tags, src) |*zt, tag| {
            zt.* = .{
                .key = if (tag.key.len > 0) tag.key.ptr else null,
                .key_len = @intCast(tag.key.len),
                .value = if (tag.value.len > 0) tag.value.ptr else null,
                .value_len = @intCast(tag.value.len),
            };
        }
        self.tags = tags;
        self.opened = opened;
        if (self.info_out) |zi| fillZkInfoMinimal(zi, info);
        if (self.meta_out) |m| m.* = fillMetaInfo(info, tags);
    }
};

/// 结构化提交实现（decode/metadata 共用；失败返回 null 并尽力写 errbuf 状态码）。
fn zkSubmitImpl(h: ?*khost.Host, req: ?*const CSubmitReq) ?*SubmitTask {
    const host = h orelse return null;
    const r = req orelse return null;
    if (r.flags != 0) return null; // 保留位：非 0 视为非法
    const kind: SubmitKind = switch (r.kind) {
        0 => .decode,
        1 => .metadata,
        else => return null,
    };
    if (kind == .metadata and r.source != 0) return null; // 元数据仅支持 path 源
    if (kind == .decode) {
        if (r.out == null or r.max_frames == 0) return null;
    } else {
        if (r.meta == null) return null;
    }
    const build = buildSource(r) orelse {
        submitErrOut(r, @backingInt(err.Status.io_error));
        return null;
    };
    const d = std.heap.c_allocator.create(SubmitTask) catch {
        var b = build;
        b.release();
        submitErrOut(r, @backingInt(err.Status.out_of_memory));
        return null;
    };
    d.* = .{
        .task = .{ .run = SubmitTask.run },
        .kind = kind,
        .build = build,
        .out = r.out orelse undefined,
        .cap_frames = r.max_frames,
        .format_hint = r.format_hint,
        .out_channels = r.out_channels,
        .info_out = r.info,
        .meta_out = r.meta,
    };
    if (host.submit(&d.task) == null) {
        // 池停机 / 任务槽满（满即拒，docs/archive/engine-master-pool-design.md §5.4）
        d.build.release();
        std.heap.c_allocator.destroy(d);
        submitErrOut(r, @backingInt(err.Status.io_error));
        return null;
    }
    return d;
}

/// 失败时为提交请求写 errbuf[0..4] = LE ZkStatus（无 errbuf 则仅返回 null）。
fn submitErrOut(req: *const CSubmitReq, status: c_int) void {
    const eb = req.errbuf orelse return;
    if (req.errbuf_size <= 0) return;
    fillErrStatus(eb, @intCast(req.errbuf_size), status);
}

/// 结构化提交（见 include/kernel_bridge.h 契约）。非阻塞；失败返回 null。
pub export fn zk_submit(h: ?*khost.Host, req: ?*const CSubmitReq) ?*SubmitTask {
    return zkSubmitImpl(h, req);
}

/// 提交一次池内异步解码任务（kind=decode / source=path 的便捷包装，非阻塞；
/// 契约见 include/kernel_bridge.h）。立即返回句柄；失败（h/path/out 为空 /
/// max_frames==0 / 池停机 / 任务槽满 / OOM）返回 null。
pub export fn zk_submit_decode(
    h: ?*khost.Host,
    path: ?[*:0]const u8,
    out: ?[*]f32,
    max_frames: usize,
    info: ?*engine.ZkInfo,
) ?*SubmitTask {
    const r = CSubmitReq{
        .kind = 0,
        .source = 0,
        .format_hint = 0,
        .flags = 0,
        .path = path,
        .data = null,
        .len = 0,
        .ctx = null,
        .on_read = null,
        .on_seek = null,
        .size_hint = 0,
        .out = out,
        .max_frames = max_frames,
        .out_channels = null,
        .info = info,
        .meta = null,
        .errbuf = null,
        .errbuf_size = 0,
    };
    return zkSubmitImpl(h, &r);
}

/// 内部状态是正枚举；只有返回帧数的 wait 接口将失败编码成负值。
fn effectiveStatus(d: *SubmitTask) c_int {
    if (d.status != 0) return d.status;
    if (d.task.outcome == .failed or d.task.outcome == .fatal) {
        const e = d.task.err orelse error.DecodeFailed;
        return @backingInt(err.statusOf(e));
    }
    return 0;
}

pub export fn zk_task_wait(t: ?*SubmitTask) c_longlong {
    const d = t orelse return -@as(c_longlong, @backingInt(err.Status.io_error));
    task.wait(&d.task);
    const st = effectiveStatus(d);
    if (st != 0) return -@as(c_longlong, st);
    return @intCast(d.frames);
}

/// 完工结果（enum ZkSubmitOutcome）；t 为 NULL → PENDING(0)。
pub export fn zk_task_outcome(t: ?*SubmitTask) c_int {
    const d = t orelse return 0;
    return switch (d.task.outcome) {
        .pending => 0,
        .done => 1,
        .failed => 2,
        .fatal => 3,
    };
}

/// 正 ZkStatus（失败）/ 0（成功或进行中）；t 为 NULL → -（ZK_IO_ERROR）。
pub export fn zk_task_status(t: ?*SubmitTask) c_int {
    const d = t orelse return -@as(c_int, @backingInt(err.Status.io_error));
    return effectiveStatus(d);
}

/// decode 帧数（0=EOF）；非 decode 任务返回 0。
pub export fn zk_task_frames(t: ?*SubmitTask) c_longlong {
    const d = t orelse return 0;
    return @intCast(d.frames);
}

/// 带超时 wait（毫秒）：1=已完工，0=超时；t 为 NULL → 0。
pub export fn zk_task_wait_timeout(t: ?*SubmitTask, timeout_ms: c_longlong) c_int {
    const d = t orelse return 0;
    const ms: u64 = if (timeout_ms < 0) 0 else @intCast(timeout_ms);
    const ns = ms * std.time.ns_per_ms;
    return if (task.waitEventTimeout(
        &d.task.event,
        std.Io.Threaded.global_single_threaded.io(),
        ns,
    )) 1 else 0;
}

/// 释放任务句柄（t 为 NULL 时空操作）。内部先 wait 收尾（幂等），未显式 wait 直接
/// free 也不悬垂。**同一句柄只可 free 一次**（重复 free 属未定义行为，契约明确）。
pub export fn zk_task_free(t: ?*SubmitTask) void {
    const d = t orelse return;
    task.wait(&d.task);
    if (d.opened) |*o| o.deinit();
    if (d.tags.len > 0) std.heap.c_allocator.free(d.tags);
    d.build.release();
    std.heap.c_allocator.destroy(d);
}

/// AS5：请求取消池内结构化任务（t 为空时空操作）。任务体在 chunk 边界协作响应：
/// `zk_task_wait` 返回 -ZkStatus.aborted、outcome=ERROR、status=aborted。
pub export fn zk_task_cancel(t: ?*SubmitTask) void {
    const d = t orelse return;
    d.task.cancel();
}
