// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核
//! C ABI：离线 EBU R128 集成响度测量（zk_loudness_measure）。

const std = @import("std");
const err = @import("../error.zig");
const decoder = @import("../decoder.zig");
const dsp = @import("../dsp/lib.zig");
const convert = @import("../pcm/convert.zig");
const common = @import("common.zig");
const endianOfCodec = common.endianOfCodec;

// ---------------------------------------------------------------------------
// 离线 EBU R128 集成响度测量（scanner 直桥；include/kernel_bridge.h 契约）
//
// 同步解码 path → 有界块喂入 kernel/dsp/loudness_measure.zig 的测量器 →
// 集成响度（含门限）+ 线性采样峰值。仅保留每块能量，不保留整文件 PCM。
// ---------------------------------------------------------------------------

/// 与 include/kernel_bridge.h `ZkLoudnessResult` 逐字段对齐（extern struct 保证 C ABI）。
pub const CLoudnessResult = extern struct {
    integrated_lufs: f64,
    peak: f64,
    valid: c_int,
};

/// 解码 `path` 测量 EBU R128 集成响度 + 线性采样峰值。
/// 返回 0 成功（含 valid=0 的静音/过短情形）；<0 = -（enum ZkStatus）。
pub export fn zk_loudness_measure(path: [*:0]const u8, out: ?*CLoudnessResult) c_int {
    const o = out orelse return -@as(c_int, @intFromEnum(err.Status.io_error));
    o.* = .{ .integrated_lufs = 0.0, .peak = 0.0, .valid = 0 };
    return measureLoudness(std.mem.span(path), o);
}

/// [zk_loudness_measure] 的实现体：解码 → K 加权测量 → 回填结果。
fn measureLoudness(path: []const u8, o: *CLoudnessResult) c_int {
    const gpa = std.heap.c_allocator;
    var info: decoder.Info = undefined;
    var dec = decoder.open(gpa, path, &info) catch |e|
        return -@as(c_int, @intFromEnum(err.statusOf(e)));
    defer dec.deinit();

    // 位深护栏（同 engine.zkRead：convert 只接受 8/16/24/32/64）。
    switch (info.bits_per_sample) {
        8, 16, 24, 32, 64 => {},
        else => return -@as(c_int, @intFromEnum(err.Status.corrupt)),
    }
    const ch = info.channels;
    const bytes_per = @as(usize, info.bits_per_sample) / 8;
    if (ch == 0 or bytes_per == 0 or ch > dsp.loudness_measure.era_r128_max_channels)
        return -@as(c_int, @intFromEnum(err.Status.corrupt));
    const frame_bytes = @as(usize, ch) * bytes_per;

    const meter = dsp.loudness_measure.era_loudness_meter_init(gpa, info.sample_rate, @as(usize, ch)) catch
        return -@as(c_int, @intFromEnum(err.Status.out_of_memory));
    defer meter.deinit();

    // 有界缓冲：raw ≤ 64 KiB，float 输出 ≤ 4096 帧 × ch。
    var raw: [65536]u8 = undefined;
    const max_chunk = @min(raw.len / frame_bytes, @as(usize, 4096));
    const fbuf = gpa.alloc(f32, max_chunk * @as(usize, ch)) catch
        return -@as(c_int, @intFromEnum(err.Status.out_of_memory));
    defer gpa.free(fbuf);

    while (true) {
        var c: u8 = 0;
        const n = dec.read(raw[0 .. max_chunk * frame_bytes], max_chunk, &c) catch |e|
            return -@as(c_int, @intFromEnum(err.statusOf(e)));
        if (n == 0) break;
        const samples = n * @as(usize, c);
        _ = convert.toFloat(
            fbuf[0..samples],
            raw[0 .. n * frame_bytes],
            info.bits_per_sample,
            info.is_float,
            endianOfCodec(info.codec_name),
        );
        dsp.loudness_measure.era_loudness_meter_push(meter, fbuf[0..samples], n);
        if (n < max_chunk) break; // EOF
    }

    const r = dsp.loudness_measure.era_loudness_meter_finish(meter);
    o.integrated_lufs = r.integrated_lufs;
    o.peak = r.peak;
    o.valid = if (r.valid) 1 else 0;
    return 0;
}
