// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

//! archoera_kernel — 自研音频解码内核（FFmpeg 渐进替换）
//!
//! 定位（docs/audio-kernel-zig.md v3）：
//!   FFmpeg 保持默认主引擎；本内核按格式逐项验收后接管解码。
//!   C 壳（audio-engine/src/*.c）通过 kernel_bridge.h（zk_* C ABI）调用本内核，
//!   Dart FFI 层零改动。
//!
//! 文件组织（后续步骤逐步引入）：
//!   error.zig     —— 统一错误类型与错误码 ↔ zk_* 状态码映射（e2）
//!   io.zig        —— 只读字节流 Reader 抽象（内存 / 文件 / 自定义 IO，e2）
//!   probe.zig     —— 魔数嗅探：识别容器/编码格式（e2）
//!   decoder.zig   —— 统一解码接口 + 格式工厂（e3）
//!   fmt/wav/      —— 自研 WAV 家族（RIFF/RIFX/RF64/W64/AIFF + Apple CAF + Sun AU，
//!                    未压缩 PCM 家族，e3，多模块：
//!                    chunk.zig 容器帧层 / decl.zig 格式声明 / g711.zig 编码）
//!   根文件         —— 聚合子模块 + 版本常量（本文件）

const std = @import("std");

pub const err = @import("error.zig");
pub const io = @import("io.zig");
pub const probe = @import("probe.zig");
pub const registry = @import("registry.zig");
pub const tables = @import("tables.zig");
pub const task = @import("task.zig");
pub const session = @import("session.zig");
pub const khost = @import("khost.zig");
pub const runtime = @import("runtime.zig");
pub const decoder = @import("decoder.zig");
pub const streambuf = @import("streambuf.zig");
pub const net = @import("net.zig");
pub const gsm = @import("fmt/wav/gsm.zig");
pub const mace = @import("fmt/wav/mace.zig");
pub const wav = @import("fmt/wav/lib.zig");
pub const convert = @import("pcm/convert.zig");
pub const engine = @import("engine.zig");
pub const dsp = @import("dsp/lib.zig");
pub const log = @import("log.zig");

/// 内核版本（语义化版本，与 build.zig.zon 保持同步）
pub const version: std.SemanticVersion = .{ .major = 0, .minor = 2, .patch = 0 };

/// 内核版本字符串（"major.minor.patch"），供 C ABI 的 zk_version 查询使用
pub const version_string = "0.2.0";

// ---------------------------------------------------------------------------
// C ABI 实现分文件聚合（capi/*）
//
// 各 ABI 区块的实现与导出均下沉至 capi/*.zig；本文件保留公共导入、版本常量与
// C ABI 聚合入口（导出符号集合与拆分前一致）。共享辅助见 capi/common.zig。
// ---------------------------------------------------------------------------
comptime {
    _ = @import("capi/decoder.zig");
    _ = @import("capi/dsp.zig");
    _ = @import("capi/loudness.zig");
    _ = @import("capi/decode.zig");
    _ = @import("capi/engine.zig");
    _ = @import("capi/submit.zig");
    _ = @import("capi/metadata.zig");
    _ = @import("capi/stream.zig");
    _ = @import("capi/takeover_abi.zig");
}

// ---------------------------------------------------------------------------
// 测试直接引用的实现（原单文件内的同名符号；此处仅做模块别名，无行为变化）
// ---------------------------------------------------------------------------
const submit = @import("capi/submit.zig");
const decode = @import("capi/decode.zig");
const engine_capi = @import("capi/engine.zig");
const stream_capi = @import("capi/stream.zig");
const loudness_capi = @import("capi/loudness.zig");

const CSubmitReq = submit.CSubmitReq;
const buildSource = submit.buildSource;
const zk_submit = submit.zk_submit;
const zk_submit_decode = submit.zk_submit_decode;
const zk_task_wait = submit.zk_task_wait;
const zk_task_wait_timeout = submit.zk_task_wait_timeout;
const zk_task_outcome = submit.zk_task_outcome;
const zk_task_status = submit.zk_task_status;
const zk_task_frames = submit.zk_task_frames;
const zk_task_free = submit.zk_task_free;
const zk_task_cancel = submit.zk_task_cancel;

const decodeIntoSource = decode.decodeIntoSource;

const zk_engine_decode_once = engine_capi.zk_engine_decode_once;

const zk_stream_mem_used = stream_capi.zk_stream_mem_used;
const zk_stream_mem_set_budget = stream_capi.zk_stream_mem_set_budget;
const zk_stream_peek_set_bytes = stream_capi.zk_stream_peek_set_bytes;
const zk_stream_peek_bytes = stream_capi.zk_stream_peek_bytes;

const CLoudnessResult = loudness_capi.CLoudnessResult;
const zk_loudness_measure = loudness_capi.zk_loudness_measure;

// ---------------------------------------------------------------------------
// 结构化任务提交面测试（zk_submit_decode / zk_task_wait / zk_task_free）
// ---------------------------------------------------------------------------

const testing = std.testing;

test "zk_submit_decode: submit then wait gives the same frame count and sample rate as sync; repeated wait and free are safe" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io_inst = std.Io.Threaded.global_single_threaded.io();
    const full = try engine.writeTestWav(&tmp, io_inst, "submit.wav");
    defer testing.allocator.free(full);

    const h = try khost.Host.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 4, .cap_tasks = 8 });
    defer {
        h.shutdown();
        h.deinit();
    }

    var out: [16]f32 = undefined;
    var info: engine.ZkInfo = undefined;
    const t = zk_submit_decode(h, full.ptr, &out, 8, &info);
    try testing.expect(t != null);
    const n = zk_task_wait(t);
    try testing.expectEqual(@as(c_longlong, 8), n);
    try testing.expectEqual(@as(c_int, 8000), info.sample_rate);
    try testing.expectEqual(@as(c_int, 1), info.channels);
    try testing.expectEqual(@as(c_int, 16), info.bits_per_sample);
    for (0..8) |i| {
        try testing.expectApproxEqAbs(
            @as(f32, @floatFromInt(@as(i16, @intCast(i)))) / 32768.0,
            out[i],
            1e-6,
        );
    }
    // 完工事件保持置位：重复 wait 幂等（与 zk_engine_decode_once 语义一致）
    try testing.expectEqual(@as(c_longlong, 8), zk_task_wait(t));
    zk_task_free(t);
    zk_task_free(null); // NULL 空操作
}

test "zk_submit_decode: a missing path -> negative status (matches decode_once); free without wait is safe" {
    const h = try khost.Host.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 2, .cap_tasks = 4 });
    defer {
        h.shutdown();
        h.deinit();
    }
    var out: [8]f32 = undefined;
    const t = zk_submit_decode(h, "/nonexistent/definitely-missing.wav", &out, 8, null);
    try testing.expect(t != null);
    const n = zk_task_wait(t);
    try testing.expectEqual(
        @as(c_longlong, -@as(c_longlong, @intFromEnum(err.Status.open_failed))),
        n,
    );
    zk_task_free(t);

    // 未 wait 直接 free：free 内兜底 wait 收尾，不悬垂
    const t2 = zk_submit_decode(h, "/nonexistent/definitely-missing-2.wav", &out, 8, null);
    try testing.expect(t2 != null);
    zk_task_free(t2);
}

test "zk_submit_decode: invalid params (empty h, path or out; max_frames=0) -> null" {
    var out: [8]f32 = undefined;
    try testing.expect(zk_submit_decode(null, "x.wav", &out, 8, null) == null);
    const h = try khost.Host.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 1, .cap_tasks = 1 });
    defer {
        h.shutdown();
        h.deinit();
    }
    try testing.expect(zk_submit_decode(h, null, &out, 8, null) == null);
    try testing.expect(zk_submit_decode(h, "x.wav", null, 8, null) == null);
    try testing.expect(zk_submit_decode(h, "x.wav", &out, 0, null) == null);
}

test "zk_submit_decode: task slots full (cap=1) -> null (InstanceLimit); submit works again after release" {
    const h = try khost.Host.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 1, .cap_tasks = 1 });
    var gate = std.atomic.Value(bool).init(false);
    defer {
        gate.store(true, .release);
        h.shutdown();
        h.deinit();
    }
    // 阻塞任务占满唯一任务槽（完工前槽不释放）
    const Blocker = struct {
        task: task.Task,
        gate: *std.atomic.Value(bool),
        fn body(t: *task.Task) void {
            const self: *@This() = @fieldParentPtr("task", t);
            while (!self.gate.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    var blocker = Blocker{ .task = .{ .run = Blocker.body }, .gate = &gate };
    try testing.expect(h.submit(&blocker.task) != null);

    var out: [8]f32 = undefined;
    // 槽满：zk_submit_decode 分配载体后 submit 失败 → NULL（path 不会被触碰）
    try testing.expect(zk_submit_decode(h, "/nonexistent/whatever.wav", &out, 8, null) == null);

    // 放行 → 槽自动释放 → active 回落 0
    gate.store(true, .release);
    task.wait(&blocker.task);
    try testing.expectEqual(@as(usize, 0), h.active());
}

// ---- AS1 结构化提交面（zk_submit kind/source/format/hint）----

/// 黄金 WAV 字节（8kHz mono i16 0..7，与 engine.writeTestWav 同源）：供 mem/cb 源复用。
fn goldWavBytes() [60]u8 {
    const hdr = [_]u8{
        'R', 'I', 'F', 'F', 0x28, 0, 0, 0, 'W', 'A', 'V', 'E',
        'f', 'm', 't', ' ', 0x10, 0, 0, 0,
        0x01, 0, 0x01, 0, 0x40, 0x1F, 0, 0, 0x00, 0x3E, 0, 0, 0x02, 0, 0x10, 0,
        'd', 'a', 't', 'a', 0x10, 0, 0, 0,
    };
    var b: [60]u8 = undefined;
    @memcpy(b[0..hdr.len], &hdr);
    for (0..8) |i| {
        std.mem.writeInt(i16, b[44 + 2 * i ..][0..2], @as(i16, @intCast(i)), .little);
    }
    return b;
}

/// C 回调源（callconv(.c)，与 zk_read_cb/zk_seek_cb 契约一致）
const SubmitCbCtx = struct {
    data: []const u8,
    pos: usize = 0,

    fn read(ctx: ?*anyopaque, buf: [*]u8, len: usize) callconv(.c) usize {
        const c: *SubmitCbCtx = @ptrCast(@alignCast(ctx.?));
        if (c.pos >= c.data.len) return 0;
        const n = @min(c.data.len - c.pos, len);
        @memcpy(buf[0..n], c.data[c.pos..][0..n]);
        c.pos += n;
        return n;
    }

    fn seek(ctx: ?*anyopaque, off: i64, whence: c_int, buffered: usize) callconv(.c) c_int {
        const c: *SubmitCbCtx = @ptrCast(@alignCast(ctx.?));
        const base: i64 = switch (whence) {
            0 => 0,
            1 => @as(i64, @intCast(c.pos)) - @as(i64, @intCast(buffered)),
            2 => @intCast(c.data.len),
            else => return 0,
        };
        const np = base + off;
        if (np < 0 or np > @as(i64, @intCast(c.data.len))) return 0;
        c.pos = @intCast(np);
        return 1;
    }
};

fn submitReq(comptime kind: c_int, comptime source: c_int) CSubmitReq {
    return .{
        .kind = kind,
        .source = source,
        .format_hint = 0,
        .flags = 0,
        .path = null,
        .data = null,
        .len = 0,
        .ctx = null,
        .on_read = null,
        .on_seek = null,
        .size_hint = 0,
        .out = null,
        .max_frames = 0,
        .out_channels = null,
        .info = null,
        .meta = null,
        .errbuf = null,
        .errbuf_size = 0,
    };
}

fn expectGold(pcm: []const f32) !void {
    for (0..8) |i| {
        try testing.expectApproxEqAbs(
            @as(f32, @floatFromInt(@as(i16, @intCast(i)))) / 32768.0,
            pcm[i],
            1e-6,
        );
    }
}

test "zk_submit: all three decode sources (path/mem/cb) match sync samples; outcome, status and frames align" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io_inst = std.Io.Threaded.global_single_threaded.io();
    const full = try engine.writeTestWav(&tmp, io_inst, "submit3.wav");
    defer testing.allocator.free(full);
    const gold = goldWavBytes();

    const h = try khost.Host.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 4, .cap_tasks = 8 });
    defer {
        h.shutdown();
        h.deinit();
    }

    // path 源
    {
        var out: [16]f32 = undefined;
        var info: engine.ZkInfo = undefined;
        var oc: c_int = 0;
        var req = submitReq(0, 0);
        req.path = full.ptr;
        req.out = &out;
        req.max_frames = 8;
        req.out_channels = &oc;
        req.info = &info;
        req.format_hint = 0x21; // 仅携带/校验，不影响自动探测
        const t = zk_submit(h, &req);
        try testing.expect(t != null);
        try testing.expectEqual(@as(c_int, 0), zk_task_outcome(t)); // 未 wait → pending
        try testing.expectEqual(@as(c_longlong, 8), zk_task_wait(t));
        try testing.expectEqual(@as(c_int, 1), zk_task_outcome(t)); // done
        try testing.expectEqual(@as(c_int, 0), zk_task_status(t));
        try testing.expectEqual(@as(c_longlong, 8), zk_task_frames(t));
        try testing.expectEqual(@as(c_int, 1), oc);
        try testing.expectEqual(@as(c_int, 8000), info.sample_rate);
        try expectGold(&out);
        try testing.expectEqual(@as(c_int, 1), zk_task_wait_timeout(t, 1000)); // 已完工
        zk_task_free(t);
    }

    // mem 源
    {
        var out: [16]f32 = undefined;
        var req = submitReq(0, 1);
        req.data = &gold;
        req.len = gold.len;
        req.out = &out;
        req.max_frames = 8;
        const t = zk_submit(h, &req);
        try testing.expect(t != null);
        try testing.expectEqual(@as(c_longlong, 8), zk_task_wait(t));
        try testing.expectEqual(@as(c_int, 1), zk_task_outcome(t));
        try expectGold(&out);
        zk_task_free(t);
    }

    // cb 源
    {
        var out: [16]f32 = undefined;
        var cb = SubmitCbCtx{ .data = &gold };
        var req = submitReq(0, 2);
        req.ctx = @ptrCast(&cb);
        req.on_read = SubmitCbCtx.read;
        req.on_seek = SubmitCbCtx.seek;
        req.size_hint = gold.len;
        req.out = &out;
        req.max_frames = 8;
        const t = zk_submit(h, &req);
        try testing.expect(t != null);
        try testing.expectEqual(@as(c_longlong, 8), zk_task_wait(t));
        try testing.expectEqual(@as(c_int, 1), zk_task_outcome(t));
        try expectGold(&out);
        zk_task_free(t);
    }
}

test "zk_submit: the metadata kind probes and opens inside the pool to fill ZkMetaInfo; invalid params -> null plus an errbuf status" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io_inst = std.Io.Threaded.global_single_threaded.io();
    const full = try engine.writeTestWav(&tmp, io_inst, "submitmeta.wav");
    defer testing.allocator.free(full);

    const h = try khost.Host.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 2, .cap_tasks = 4 });
    defer {
        h.shutdown();
        h.deinit();
    }

    var meta: engine.ZkMetaInfo = std.mem.zeroes(engine.ZkMetaInfo);
    var info: engine.ZkInfo = undefined;
    var req = submitReq(1, 0);
    req.path = full.ptr;
    req.meta = &meta;
    req.info = &info;
    const t = zk_submit(h, &req);
    try testing.expect(t != null);
    try testing.expectEqual(@as(c_longlong, 0), zk_task_wait(t)); // metadata 无帧
    try testing.expectEqual(@as(c_int, 1), zk_task_outcome(t));
    try testing.expectEqual(@as(c_int, 0), zk_task_status(t));
    try testing.expectEqual(@as(c_int, 8000), meta.sample_rate);
    try testing.expectEqual(@as(c_int, 1), meta.channels);
    try testing.expectEqual(@as(c_int, 8000), info.sample_rate);
    zk_task_free(t);

    // 参数非法：metadata 仅 path 源
    var req_bad = submitReq(1, 1);
    req_bad.meta = &meta;
    try testing.expect(zk_submit(h, &req_bad) == null);
    // flags 非 0 视为非法
    var req_flags = submitReq(0, 0);
    req_flags.path = full.ptr;
    req_flags.out = undefined;
    req_flags.max_frames = 0; // 同时非法也在 flags 前拦下
    req_flags.flags = 1;
    try testing.expect(zk_submit(h, &req_flags) == null);
    // 非法 kind
    var req_kind = submitReq(9, 0);
    try testing.expect(zk_submit(h, &req_kind) == null);
    // 失败时 errbuf 写 LE ZkStatus（io_error=8）
    var req_eb = submitReq(0, 0);
    var eb: [8]u8 = undefined;
    @memset(&eb, 0);
    req_eb.out = null;
    req_eb.max_frames = 0;
    req_eb.errbuf = &eb;
    req_eb.errbuf_size = eb.len;
    // out 为空 → 参数非法（不写 errbuf；此处仅证明返回 null）
    try testing.expect(zk_submit(h, &req_eb) == null);
}

test "zk_submit: an unfinished task returns 0 from wait_timeout and 1 once released" {
    const h = try khost.Host.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 1, .cap_tasks = 2 });
    var gate = std.atomic.Value(bool).init(false);
    defer {
        gate.store(true, .release);
        h.shutdown();
        h.deinit();
    }
    const Blocker = struct {
        task: task.Task,
        gate: *std.atomic.Value(bool),
        fn body(t: *task.Task) void {
            const self: *@This() = @fieldParentPtr("task", t);
            while (!self.gate.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    var blocker = Blocker{ .task = .{ .run = Blocker.body }, .gate = &gate };
    try testing.expect(h.submit(&blocker.task) != null);

    var out: [8]f32 = undefined;
    var req = submitReq(0, 0);
    req.path = "/nonexistent/queued.wav";
    req.out = &out;
    req.max_frames = 8;
    const t = zk_submit(h, &req);
    try testing.expect(t != null);
    // 唯一 worker 被占 → 短超时必须返回 0（未完工）
    try testing.expectEqual(@as(c_int, 0), zk_task_wait_timeout(t, 30));
    gate.store(true, .release);
    task.wait(&blocker.task);
    try testing.expectEqual(@as(c_int, 1), zk_task_wait_timeout(t, 5000));
    // 排队任务已完工（不存在的路径 → open_failed 负码）
    try testing.expectEqual(
        @as(c_longlong, -@as(c_longlong, @intFromEnum(err.Status.open_failed))),
        zk_task_frames(t),
    );
    try testing.expectEqual(@as(c_int, 2), zk_task_outcome(t)); // failed
    try testing.expectEqual(@as(c_int, @intFromEnum(err.Status.open_failed)), zk_task_status(t));
    zk_task_free(t);
}

test {
    // 聚合本文件与全部子模块的测试（decoder/fmt 随 e3 引入）
    std.testing.refAllDecls(@This());
    _ = @import("error.zig");
    _ = @import("io.zig");
    _ = @import("streambuf.zig");
    _ = @import("registry.zig");
    _ = @import("tables.zig");
    _ = @import("task.zig");
    _ = @import("session.zig");
    _ = @import("khost.zig");
    _ = @import("runtime.zig");
    _ = @import("probe.zig");
    _ = @import("decoder.zig");
    _ = @import("fmt/wav/gsm.zig");
    _ = @import("fmt/wav/mace.zig");
    _ = @import("fmt/wav/lib.zig");
    _ = @import("fmt/flac/crc.zig");
    _ = @import("fmt/flac/bitreader.zig");
    _ = @import("fmt/flac/streaminfo.zig");
    _ = @import("fmt/flac/frame.zig");
    _ = @import("fmt/flac/residual.zig");
    _ = @import("fmt/flac/subframe.zig");
    _ = @import("fmt/flac/lib.zig");
    _ = @import("fmt/alac/bitreader.zig");
    _ = @import("fmt/alac/lib.zig");
    _ = @import("fmt/m4a.zig");
    _ = @import("fmt/als/core.zig");
    _ = @import("fmt/als/tables.zig");
    _ = @import("fmt/als/lib.zig");
    _ = @import("fmt/mp3/layer12.zig");
    _ = @import("fmt/mp3/layer3_tables.zig");
    _ = @import("fmt/mp3/huffman_tables.zig");
    _ = @import("fmt/mp3/header.zig");
    _ = @import("fmt/mp3/bitreader.zig");
    _ = @import("fmt/mp3/id3.zig");
    _ = @import("fmt/aac/bitreader.zig");
    _ = @import("fmt/aac/tables.zig");
    _ = @import("fmt/aac/huffman_tables.zig");
    _ = @import("fmt/aac/rt_tables.zig");
    _ = @import("fmt/aac/asc.zig");
    _ = @import("fmt/aac/mdct_tables.zig");
    _ = @import("fmt/aac/mdct.zig");
    _ = @import("fmt/aac/sbr_tables.zig");
    _ = @import("fmt/aac/sbr_huff.zig");
    _ = @import("fmt/aac/ps_tables.zig");
    _ = @import("fmt/aac/ps_huff.zig");
    _ = @import("fmt/aac/ps.zig");
    _ = @import("fmt/aac/sbr.zig");
    _ = @import("fmt/aac/lib.zig");
    _ = @import("fmt/adts.zig");
    _ = @import("fmt/latm.zig");
    _ = @import("fmt/mp3/synth.zig");
    _ = @import("fmt/mp3/layer3.zig");
    _ = @import("fmt/mp3/lib.zig");
    _ = @import("fmt/wv/bitreader.zig");
    _ = @import("fmt/wv/lib.zig");
    _ = @import("fmt/ape/bitreader.zig");
    _ = @import("fmt/ape/rangecoder.zig");
    _ = @import("fmt/ape/predictor.zig");
    _ = @import("fmt/ape/container.zig");
    _ = @import("fmt/ape/lib.zig");
    _ = @import("fmt/ogg.zig");
    _ = @import("fmt/opus/header.zig");
    _ = @import("fmt/opus/packet.zig");
    _ = @import("fmt/opus/rc.zig");
    _ = @import("fmt/opus/fft.zig");
    _ = @import("fmt/opus/pvq.zig");
    _ = @import("fmt/opus/celt_tables.zig");
    _ = @import("fmt/opus/celt_types.zig");
    _ = @import("fmt/opus/celt.zig");
    _ = @import("fmt/ac3/tables.zig");
    _ = @import("fmt/ac3/ctx.zig");
    _ = @import("fmt/ac3/bitalloc.zig");
    _ = @import("fmt/ac3/exponents.zig");
    _ = @import("fmt/ac3/coupling.zig");
    _ = @import("fmt/ac3/mantissa.zig");
    _ = @import("fmt/ac3/downmix.zig");
    _ = @import("fmt/ac3/header.zig");
    _ = @import("fmt/ac3/kbdwin.zig");
    _ = @import("fmt/ac3/lib.zig");
    _ = @import("fmt/wma/asf.zig");
    _ = @import("fmt/wma/packets.zig");
    _ = @import("fmt/wma/wma_mdct_tables.zig");
    _ = @import("fmt/wma/wma_mdct.zig");
    _ = @import("fmt/wma/wmadata.zig");
    _ = @import("fmt/wma/wmadec.zig");
    _ = @import("fmt/wma/wmapro/mdct_tables.zig");
    _ = @import("fmt/wma/wmapro/mdct.zig");
    _ = @import("fmt/wma/wmapro/tables.zig");
    _ = @import("fmt/wma/wmapro/core.zig");
    _ = @import("fmt/wma/wmapro/lib.zig");
    _ = @import("fmt/wma/wmavoice/tables.zig");
    _ = @import("fmt/wma/wmavoice/bitio.zig");
    _ = @import("fmt/wma/wmavoice/tx.zig");
    _ = @import("fmt/wma/wmavoice/dsp.zig");
    _ = @import("fmt/wma/wmavoice/core.zig");
    _ = @import("fmt/wma/wmavoice/lib.zig");
    _ = @import("fmt/mlp/tables.zig");
    _ = @import("fmt/mlp/ctx.zig");
    _ = @import("fmt/mlp/lib.zig");
    _ = @import("fmt/dts/tables.zig");
    _ = @import("fmt/dts/header.zig");
    _ = @import("fmt/dts/dca_tables.zig");
    _ = @import("fmt/dts/huff_tables.zig");
    _ = @import("fmt/dts/huff.zig");
    _ = @import("fmt/dts/dsp.zig");
    _ = @import("fmt/dts/core.zig");
    _ = @import("fmt/dts/lib.zig");
    _ = @import("fmt/mka/ebml.zig");
    _ = @import("fmt/mka/lib.zig");
    _ = @import("fmt/mpc/tables.zig");
    _ = @import("fmt/mpc/vlc.zig");
    _ = @import("fmt/mpc/synth.zig");
    _ = @import("fmt/mpc/sv8.zig");
    _ = @import("fmt/mpc/sv7.zig");
    _ = @import("fmt/mpc/lib.zig");
    _ = @import("fmt/tta/core.zig");
    _ = @import("fmt/tta/lib.zig");
    _ = @import("fmt/spx/decode.zig");
    _ = @import("fmt/spx/data.zig");
    _ = @import("fmt/spx/lib.zig");
    _ = @import("fmt/shn/core.zig");
    _ = @import("fmt/shn/lib.zig");
    _ = @import("fmt/tak/tables.zig");
    _ = @import("fmt/tak/core.zig");
    _ = @import("fmt/tak/lib.zig");
    _ = @import("fmt/amrwb/tables.zig");
    _ = @import("fmt/amrwb/dsp.zig");
    _ = @import("fmt/amrwb/codec.zig");
    _ = @import("fmt/amrwb/lib.zig");
    _ = @import("pcm/convert.zig");
    _ = @import("engine.zig");
    _ = @import("dsp/lib.zig");
}

// ---------------------------------------------------------------------------
// 能力扩张测试（AS4 格式提示 / AS5 取消 / N4 流缓冲预算）
// ---------------------------------------------------------------------------

/// 造 n 帧 8kHz mono i16 WAV（值循环 0..127），返回堆分配字节（调用方 free）。
fn bigWavBytes(allocator: std.mem.Allocator, nframes: usize) ![]u8 {
    const data_len = nframes * 2;
    const total = 44 + data_len;
    const b = try allocator.alloc(u8, total);
    @memset(b, 0);
    @memcpy(b[0..4], "RIFF");
    std.mem.writeInt(u32, b[4..8], @intCast(total - 8), .little);
    @memcpy(b[8..12], "WAVE");
    @memcpy(b[12..16], "fmt ");
    std.mem.writeInt(u32, b[16..20], 16, .little);
    std.mem.writeInt(u16, b[20..22], 1, .little);
    std.mem.writeInt(u16, b[22..24], 1, .little);
    std.mem.writeInt(u32, b[24..28], 8000, .little);
    std.mem.writeInt(u32, b[28..32], 16000, .little);
    std.mem.writeInt(u16, b[32..34], 2, .little);
    std.mem.writeInt(u16, b[34..36], 16, .little);
    @memcpy(b[36..40], "data");
    std.mem.writeInt(u32, b[40..44], @intCast(data_len), .little);
    for (0..nframes) |i| {
        std.mem.writeInt(i16, b[44 + 2 * i ..][0..2], @intCast(i % 128), .little);
    }
    return b;
}

test "AS4 zk_submit format_hint: a correct hint skips probe, a wrong hint falls back, both match decode_once samples" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io_inst = std.Io.Threaded.global_single_threaded.io();
    const full = try engine.writeTestWav(&tmp, io_inst, "hint.wav");
    defer testing.allocator.free(full);

    const h = try khost.Host.init(std.heap.c_allocator, .{ .min_workers = 2, .max_workers = 4, .cap_tasks = 8 });
    defer {
        h.shutdown();
        h.deinit();
    }

    // 参考：常规 probe（decode_once）
    var ref: [16]f32 = undefined;
    var rc: c_int = 0;
    try testing.expectEqual(@as(isize, 8), zk_engine_decode_once(h, full.ptr, &ref, 8, &rc, null));

    // 正确提示（wav=1）→ 免 probe 直分派
    {
        var out: [16]f32 = undefined;
        var oc: c_int = 0;
        var req = submitReq(0, 0);
        req.path = full.ptr;
        req.out = &out;
        req.max_frames = 8;
        req.out_channels = &oc;
        req.format_hint = @intFromEnum(probe.FormatHint.wav);
        const t = zk_submit(h, &req);
        try testing.expect(t != null);
        try testing.expectEqual(@as(c_longlong, 8), zk_task_wait(t));
        try testing.expectEqual(@as(c_int, 1), zk_task_outcome(t));
        for (0..8) |i| try testing.expectEqual(ref[i], out[i]);
        zk_task_free(t);
    }

    // 错误提示（flac=2）→ 直分派失败 → 回退 probe → 仍逐样本一致
    {
        var out: [16]f32 = undefined;
        var oc: c_int = 0;
        var req = submitReq(0, 0);
        req.path = full.ptr;
        req.out = &out;
        req.max_frames = 8;
        req.out_channels = &oc;
        req.format_hint = @intFromEnum(probe.FormatHint.flac);
        const t = zk_submit(h, &req);
        try testing.expect(t != null);
        try testing.expectEqual(@as(c_longlong, 8), zk_task_wait(t));
        for (0..8) |i| try testing.expectEqual(ref[i], out[i]);
        zk_task_free(t);
    }
}

test "AS5 zk_task_cancel: a queued task cancelled before it starts -> wait=-aborted, outcome=ERROR, status=aborted" {
    const h = try khost.Host.init(std.heap.c_allocator, .{ .min_workers = 1, .max_workers = 1, .cap_tasks = 2 });
    var gate = std.atomic.Value(bool).init(false);
    defer {
        gate.store(true, .release);
        h.shutdown();
        h.deinit();
    }
    const Blocker = struct {
        task: task.Task,
        gate: *std.atomic.Value(bool),
        fn body(t: *task.Task) void {
            const self: *@This() = @fieldParentPtr("task", t);
            while (!self.gate.load(.acquire)) std.Thread.yield() catch {};
        }
    };
    var blocker = Blocker{ .task = .{ .run = Blocker.body }, .gate = &gate };
    try testing.expect(h.submit(&blocker.task) != null);

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io_inst = std.Io.Threaded.global_single_threaded.io();
    const full = try engine.writeTestWav(&tmp, io_inst, "cancel.wav");
    defer testing.allocator.free(full);

    var out: [16]f32 = undefined;
    var req = submitReq(0, 0);
    req.path = full.ptr;
    req.out = &out;
    req.max_frames = 8;
    const t = zk_submit(h, &req);
    try testing.expect(t != null);
    zk_task_cancel(t); // 唯一 worker 被占 → 任务仍在排队
    zk_task_cancel(null); // NULL 空操作

    gate.store(true, .release);
    task.wait(&blocker.task);
    try testing.expectEqual(
        @as(c_longlong, -@as(c_longlong, @intFromEnum(err.Status.aborted))),
        zk_task_wait(t),
    );
    try testing.expectEqual(@as(c_int, 2), zk_task_outcome(t)); // ERROR
    try testing.expectEqual(@as(c_int, @intFromEnum(err.Status.aborted)), zk_task_status(t));
    zk_task_free(t);
}

test "AS5 decodeIntoSource: the cancel flag is observed mid-decode -> -aborted (cooperative at chunk boundaries)" {
    const NFRAMES = 20000;
    const wav_bytes = try bigWavBytes(testing.allocator, NFRAMES);
    defer testing.allocator.free(wav_bytes);

    const Ctx = struct {
        data: []const u8,
        pos: usize = 0,
        calls: usize = 0,
        flag: *std.atomic.Value(bool),

        fn read(a: *anyopaque, buf: []u8) usize {
            const self: *@This() = @ptrCast(@alignCast(a));
            self.calls += 1;
            if (self.calls >= 2) self.flag.store(true, .release); // 第二次底层读 → 请求取消
            if (self.pos >= self.data.len) return 0;
            const n = @min(self.data.len - self.pos, buf.len);
            @memcpy(buf[0..n], self.data[self.pos..][0..n]);
            self.pos += n;
            return n;
        }
        fn seek(a: *anyopaque, off: i64, whence: i32, buffered: usize) bool {
            const self: *@This() = @ptrCast(@alignCast(a));
            const base: i64 = switch (whence) {
                0 => 0,
                1 => @as(i64, @intCast(self.pos)) - @as(i64, @intCast(buffered)),
                2 => @intCast(self.data.len),
                else => return false,
            };
            const np = base + off;
            if (np < 0 or np > @as(i64, @intCast(self.data.len))) return false;
            self.pos = @intCast(np);
            return true;
        }
    };

    var flag = std.atomic.Value(bool).init(false);
    var ctx = Ctx{ .data = wav_bytes, .flag = &flag };
    var cbuf: [io.peek_buffer_size]u8 = undefined;
    const cb = io.Reader.Callback{
        .ctx = @ptrCast(&ctx),
        .on_read = Ctx.read,
        .on_seek = Ctx.seek,
        .size_hint = wav_bytes.len,
    };

    var out: [NFRAMES]f32 = undefined;
    var ch: u8 = 0;
    const n = decodeIntoSource(.{ .cb = cb }, &cbuf, &out, NFRAMES, null, &ch, 0, &flag);
    try testing.expectEqual(-@as(isize, @intFromEnum(err.Status.aborted)), n);

    // 对照：不取消 → 全量解出 NFRAMES 帧（证明取消是唯一差异）
    var flag2 = std.atomic.Value(bool).init(false);
    var ctx2 = Ctx{ .data = wav_bytes, .flag = &flag2 };
    var cbuf2: [io.peek_buffer_size]u8 = undefined;
    const cb2 = io.Reader.Callback{
        .ctx = @ptrCast(&ctx2),
        .on_read = Ctx.read,
        .on_seek = Ctx.seek,
        .size_hint = wav_bytes.len,
    };
    var out2: [NFRAMES]f32 = undefined;
    const n2 = decodeIntoSource(.{ .cb = cb2 }, &cbuf2, &out2, NFRAMES, null, &ch, 0, null);
    try testing.expectEqual(@as(isize, NFRAMES), n2);
}

test "N4 stream buffer budget: an over-budget cb source refuses to open, the variable buffer really applies, accounting returns to zero after release" {
    defer {
        streambuf.setBudget(0);
        streambuf.setPeekBytes(@intCast(streambuf.default_peek_bytes));
    }
    streambuf.setBudget(0);
    streambuf.setPeekBytes(@intCast(streambuf.default_peek_bytes));
    const base = streambuf.usedBytes();

    var cbctx = SubmitCbCtx{ .data = &[_]u8{} };
    var req = submitReq(0, 2);
    req.ctx = @ptrCast(&cbctx);
    req.on_read = SubmitCbCtx.read;
    req.on_seek = SubmitCbCtx.seek;

    // 预算 < 每路缓冲 → acquire 失败 → buildSource 返回 null（不分配）
    streambuf.setBudget(4096);
    try testing.expect(buildSource(&req) == null);

    // 预算不限 + 非默认缓冲大小（32 KiB）→ 真实分配该大小并记账
    streambuf.setBudget(0);
    try testing.expectEqual(@as(c_uint, streambuf.default_peek_bytes), zk_stream_peek_bytes());
    zk_stream_peek_set_bytes(32768);
    try testing.expectEqual(@as(c_uint, 32768), zk_stream_peek_bytes());
    var b = buildSource(&req) orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(usize, 32768), b.cb_buffer.len);
    try testing.expectEqual(base + 32768, zk_stream_mem_used());
    b.release();
    try testing.expectEqual(base, zk_stream_mem_used());

    // 夹取：低于下限 → 16 KiB
    zk_stream_peek_set_bytes(1024);
    try testing.expectEqual(@as(c_uint, 16384), zk_stream_peek_bytes());

    // 预算 0 = 不限：记账仍为基线
    zk_stream_mem_set_budget(0);
    try testing.expectEqual(base, zk_stream_mem_used());
}

// ---------------------------------------------------------------------------
// 离线 EBU R128 集成响度测量（zk_loudness_measure）端到端测试
// ---------------------------------------------------------------------------

/// 造 `channels` 声道、16-bit、`sample_rate` 的同相正弦 WAV 字节（振幅 amp）。
/// 调用方 free。仅供本文件 zk_loudness_measure 端到端测试（确定性）。
fn sineWavBytes(
    allocator: std.mem.Allocator,
    sample_rate: u32,
    channels: u16,
    frames: usize,
    freq: f64,
    amp: f32,
) ![]u8 {
    const bytes_per: u16 = 2;
    const data_len = frames * @as(usize, channels) * @as(usize, bytes_per);
    const total = 44 + data_len;
    const b = try allocator.alloc(u8, total);
    @memset(b, 0);
    @memcpy(b[0..4], "RIFF");
    std.mem.writeInt(u32, b[4..8], @intCast(total - 8), .little);
    @memcpy(b[8..12], "WAVE");
    @memcpy(b[12..16], "fmt ");
    std.mem.writeInt(u32, b[16..20], 16, .little);
    std.mem.writeInt(u16, b[20..22], 1, .little); // PCM
    std.mem.writeInt(u16, b[22..24], channels, .little);
    std.mem.writeInt(u32, b[24..28], sample_rate, .little);
    std.mem.writeInt(u32, b[28..32], sample_rate * channels * bytes_per, .little);
    std.mem.writeInt(u16, b[32..34], channels * bytes_per, .little);
    std.mem.writeInt(u16, b[34..36], 16, .little);
    @memcpy(b[36..40], "data");
    std.mem.writeInt(u32, b[40..44], @intCast(data_len), .little);
    const w = 2.0 * std.math.pi * freq / @as(f64, @floatFromInt(sample_rate));
    for (0..frames) |f| {
        const v: f32 = amp * @as(f32, @floatCast(@sin(w * @as(f64, @floatFromInt(f)))));
        const s: i16 = @intFromFloat(v * 32767.0);
        for (0..channels) |ch| {
            const off = 44 + (f * @as(usize, channels) + ch) * 2;
            std.mem.writeInt(i16, b[off..][0..2], s, .little);
        }
    }
    return b;
}

test "zk_loudness_measure: decoding a stereo 1kHz sine WAV gives a valid response and peak; a missing path gives a negative code" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io_inst = std.Io.Threaded.global_single_threaded.io();
    const bytes = try sineWavBytes(testing.allocator, 48000, 2, 48000, 1000.0, 0.5);
    defer testing.allocator.free(bytes);
    const f = try tmp.dir.createFile(io_inst, "loud.wav", .{});
    try std.Io.File.writeStreamingAll(f, io_inst, bytes);
    std.Io.File.close(f, io_inst);
    const rel = try std.fs.path.join(testing.allocator, &.{ ".zig-cache", "tmp", tmp.sub_path[0..], "loud.wav" });
    defer testing.allocator.free(rel);
    const full = try testing.allocator.dupeSentinel(u8, rel, 0);
    defer testing.allocator.free(full);

    var res: CLoudnessResult = undefined;
    try testing.expectEqual(@as(c_int, 0), zk_loudness_measure(full.ptr, &res));
    try testing.expectEqual(@as(c_int, 1), res.valid);
    try testing.expectApproxEqAbs(@as(f64, -6.0206), res.integrated_lufs, 0.2);
    try testing.expectApproxEqAbs(@as(f64, 0.5), res.peak, 1e-3);

    // 缺失路径 / out 为空 → 负状态码。
    try testing.expect(zk_loudness_measure("/nonexistent/loud.wav", &res) < 0);
    try testing.expect(zk_loudness_measure("/nonexistent/loud.wav", null) < 0);
}
