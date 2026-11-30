// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核
//! C ABI 内部解码底座：同步解码体（decodeIntoSource/decodeInto）与一次性任务载体。

const std = @import("std");
const err = @import("../error.zig");
const io = @import("../io.zig");
const probe = @import("../probe.zig");
const session = @import("../session.zig");
const decoder = @import("../decoder.zig");
const convert = @import("../pcm/convert.zig");
const task = @import("../task.zig");
const engine = @import("../engine.zig");
const common = @import("common.zig");
const fillZkInfoMinimal = common.fillZkInfoMinimal;
const endianOfCodec = common.endianOfCodec;

// ---------------------------------------------------------------------------
// 常驻内核接入 seam（§7 async 主干；加法式：不改 zk_decoder_* / C 壳现有会话）
//
// 表面同步、内里异步：C 壳阻塞调用 → 内核 Host 池并行解码 → 完工事件回程。
// 与现有引擎路径（mediaengine_lib/pipeline/player/纯内存源）完全隔离。
// ---------------------------------------------------------------------------

/// 一次性解码（池内执行）的载体
pub const DecOnce = struct {
    task: task.Task = .{ .run = run },
    path: []const u8,
    out: [*]f32,
    cap_frames: usize,
    info_out: ?*engine.ZkInfo = null,
    frames: isize = 0,
    ch: u8 = 0,

    fn run(t: *task.Task) void {
        const d: *DecOnce = @fieldParentPtr("task", t);
        d.frames = decodeInto(d.path, d.out, d.cap_frames, d.info_out, &d.ch);
    }
};

/// 一次「open path → 解至多 cap_frames 帧 float32 交错到 out（含 info 最小字段）」的
/// 公共体：`zk_engine_decode_once`（表面同步）与 `zk_submit_decode`（异步句柄）共用，
/// 保证两路**返回语义/失败状态码单一来源**（§6.1 任务提交面与句柄）。
/// 返回 >=0 实际帧数（0 = EOF）/ <0 = -（enum ZkStatus）；`ch_out` 输出实际声道数。
fn decodeInto(
    path: []const u8,
    out: [*]f32,
    cap_frames: usize,
    info_out: ?*engine.ZkInfo,
    ch_out: *u8,
) isize {
    // path 源 + 空 cb 缓冲 → 与结构化面的 decodeIntoSource 单一实现（避免双份漂移）
    return decodeIntoSource(.{ .path = path }, &.{}, out, cap_frames, info_out, ch_out, 0, null);
}

/// 从任意源形态（path/mem/cb）打开解码器并解至多 cap_frames 帧到 out。
/// 与 `decodeInto` 共用同一解码/转换语义（返回 >=0 帧数 / <0 = -ZkStatus）。
/// `format_hint`（AS4）：非 0 时按提示免 probe 直分派（失败回退 probe）。
/// `cancel`（AS5）：非 null 时在解码开始与每个 chunk 边界检查，置位则返回
/// `-ZkStatus.aborted`（协作式取消，不抢占运行中的块）。
pub fn decodeIntoSource(
    src: session.Source,
    cb_buf: []u8,
    out: [*]f32,
    cap_frames: usize,
    info_out: ?*engine.ZkInfo,
    ch_out: *u8,
    format_hint: u32,
    cancel: ?*const std.atomic.Value(bool),
) isize {
    if (cancel) |c| {
        if (c.load(.acquire)) return -@as(isize, @intFromEnum(err.Status.aborted));
    }
    var zinfo: decoder.Info = undefined;
    const hint: ?probe.Format = if (format_hint != 0) probe.hintToFormat(format_hint) else null;
    var dec: decoder.Decoder = switch (src) {
        .path => |p| blk: {
            if (hint) |f| break :blk decoder.openHinted(std.heap.c_allocator, p, f, &zinfo) catch |e|
                return -@as(isize, @intFromEnum(err.statusOf(e)));
            break :blk decoder.open(std.heap.c_allocator, p, &zinfo) catch |e|
                return -@as(isize, @intFromEnum(err.statusOf(e)));
        },
        .mem => |d| blk: {
            if (hint) |f| break :blk decoder.openHintedMem(std.heap.c_allocator, d, f, &zinfo) catch |e|
                return -@as(isize, @intFromEnum(err.statusOf(e)));
            break :blk decoder.openMem(std.heap.c_allocator, d, &zinfo) catch |e|
                return -@as(isize, @intFromEnum(err.statusOf(e)));
        },
        .cb => |cb| blk: {
            var reader = io.Reader.openCallback(cb, cb_buf);
            if (hint) |f| break :blk decoder.openHintedReader(std.heap.c_allocator, &reader, f, &zinfo) catch |e|
                return -@as(isize, @intFromEnum(err.statusOf(e)));
            break :blk decoder.openReader(std.heap.c_allocator, &reader, &zinfo) catch |e|
                return -@as(isize, @intFromEnum(err.statusOf(e)));
        },
    };
    defer dec.deinit();

    if (info_out) |zi| fillZkInfoMinimal(zi, zinfo);

    const ch = zinfo.channels;
    const bytes_per = @as(usize, zinfo.bits_per_sample) / 8;
    ch_out.* = ch;
    if (ch == 0 or bytes_per == 0) return -@as(isize, @intFromEnum(err.Status.corrupt));
    const frame_bytes: usize = @as(usize, ch) * bytes_per;
    var raw: [65536]u8 = undefined;
    var produced: usize = 0;
    while (produced < cap_frames) {
        // AS5：chunk 边界协作取消（每个块 ≤4096 帧，最长延迟有界）。
        if (cancel) |c| {
            if (c.load(.acquire)) return -@as(isize, @intFromEnum(err.Status.aborted));
        }
        const room_frames = raw.len / frame_bytes;
        const chunk = @min(@min(room_frames, cap_frames - produced), @as(usize, 4096));
        if (chunk == 0) break;
        var c: u8 = 0;
        const n = dec.read(raw[0 .. chunk * frame_bytes], chunk, &c) catch |e|
            return -@as(isize, @intFromEnum(err.statusOf(e)));
        if (n == 0) break;
        const samples = n * @as(usize, c);
        _ = convert.toFloat(
            out[produced * @as(usize, ch) ..][0..samples],
            raw[0 .. n * frame_bytes],
            zinfo.bits_per_sample,
            zinfo.is_float,
            endianOfCodec(zinfo.codec_name),
        );
        produced += n;
        if (n < chunk) break; // EOF
    }
    return @intCast(produced);
}
