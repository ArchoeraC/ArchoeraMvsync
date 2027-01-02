// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

//! 采样格式转换（docs/audio-kernel-zig.md §10.1）
//!
//! 原生交错 PCM（s8/s16/s24/s32/f32/f64 + f16）→ float32 交错。
//! 位深提升 + 归一化（s16 → /32768，s24 → /8388608，s32 → /2³¹），
//! 逐样本、无滤波器、无状态——成本接近 memcpy。
//!
//! 约定：
//!   - 8-bit PCM 为**无符号**（0..255，中心 128）；
//!   - 16/24/32/64-bit 整数为二进制补码有符号；float 为 IEEE-754
//!     （16-bit float 为 IEEE half，2 字节/样本）；
//!   - `endian` 显式传入（WAV/RIFX 等大端变体依赖此，见 fmt/wav/）；
//!   - `bits` 仅接受 8/16/24/32/64（`fmt/wav/` 的 decl 解析已保证，
//!     桥接层不得对其它值调用本函数）。
//!
//! 尺寸语义：`src.len` 不必是 `frames*channels*bytes_per` 的精确整数倍，
//! 返回实际转换的样本数（不足一整个样本的尾部忽略）。

const std = @import("std");
const builtin = @import("builtin");

/// 将原生交错 PCM 转换为 float32 交错，返回写入 `out` 的样本数。
/// 调用方保证 `out.len >= src.len / (bits/8)`。
///
/// 字节序作为**编译期常量**下沉到 `toFloatEndian`：原先 `endian` 是运行期参数，
/// 每个样本都要经 `std.mem.readInt` 做 `endian == native` 分支/`@byteSwap`；大端
/// 变体（RIFX/AIFF/CAU 大端）与常规小端因此各自编译出无分支的加载序列。位深/浮点
/// 语义与舍入完全不变（纯分支消除，A 档精度中性）。
pub fn toFloat(
    out: []f32,
    src: []const u8,
    bits: u8,
    is_float: bool,
    endian: std.builtin.Endian,
) usize {
    return switch (endian) {
        .little => toFloatEndian(.little, out, src, bits, is_float),
        .big => toFloatEndian(.big, out, src, bits, is_float),
    };
}

/// 向量快路径的展开倍数（每轮 `unroll * 8` 个样本）。
///
/// 主循环体本身只有 3~4 条向量指令，环控制（`lea`/`add`/`cmp`/`mov`/`jbe`）占了一半以上；
/// 展开后把每样本的环开销从 0.625 条摊薄到 0.08 条（实测 16-bit 快路径 5.4 → 0.60 条/样本）。
const unroll = 8;

fn toFloatEndian(
    comptime endian: std.builtin.Endian,
    out: []f32,
    src: []const u8,
    bits: u8,
    is_float: bool,
) usize {
    const bytes_per = @as(usize, bits) / 8;
    const n = @min(out.len, src.len / bytes_per);
    switch (bits) {
        8 => {
            // 无符号 PCM：0..255 → [-1, +1)
            const inv = 1.0 / 128.0;
            const V8 = @Vector(8, f32);
            const Ux8 = @Vector(8, u8);
            const Ix8 = @Vector(8, i32);
            const vinv: V8 = @splat(inv);
            const vbias: Ix8 = @splat(128);
            var i: usize = 0;
            while (i + unroll * 8 <= n) : (i += unroll * 8) {
                inline for (0..unroll) |u| {
                    const o = i + u * 8;
                    const bv: Ux8 = src[o..][0..8].*;
                    out[o..][0..8].* = @as(V8, @floatFromInt(@as(Ix8, @intCast(bv)) - vbias)) * vinv;
                }
            }
            while (i + 8 <= n) : (i += 8) {
                const bv: Ux8 = src[i..][0..8].*;
                out[i..][0..8].* = @as(V8, @floatFromInt(@as(Ix8, @intCast(bv)) - vbias)) * vinv;
            }
            while (i < n) : (i += 1) {
                out[i] = @as(f32, @floatFromInt(@as(i32, src[i]) - 128)) * inv;
            }
        },
        16 => {
            if (is_float) {
                // IEEE half（f16）→ float32（半精度转单精度）
                for (0..n) |i| {
                    const v = std.mem.readInt(u16, src[i * 2 ..][0..2], endian);
                    out[i] = @floatCast(@as(f16, @bitCast(v)));
                }
            } else {
                const inv = 1.0 / 32768.0;
                const V8 = @Vector(8, f32);
                const vinv: V8 = @splat(inv);
                var i: usize = 0;
                while (i + unroll * 8 <= n) : (i += unroll * 8) {
                    inline for (0..unroll) |u| {
                        const o = i + u * 8;
                        out[o..][0..8].* = @as(V8, @floatFromInt(loadI16x8(endian, src[o * 2 ..]))) * vinv;
                    }
                }
                while (i + 8 <= n) : (i += 8) {
                    out[i..][0..8].* = @as(V8, @floatFromInt(loadI16x8(endian, src[i * 2 ..]))) * vinv;
                }
                while (i < n) : (i += 1) {
                    const v = std.mem.readInt(i16, src[i * 2 ..][0..2], endian);
                    out[i] = @as(f32, @floatFromInt(v)) * inv;
                }
            }
        },
        24 => {
            const inv = 1.0 / 8388608.0;
            const V8 = @Vector(8, f32);
            const vinv: V8 = @splat(inv);
            var i: usize = 0;
            while (i + unroll * 8 <= n) : (i += unroll * 8) {
                inline for (0..unroll) |u| {
                    const o = i + u * 8;
                    out[o..][0..8].* = @as(V8, @floatFromInt(loadI24x8(endian, src[o * 3 ..]))) * vinv;
                }
            }
            while (i + 8 <= n) : (i += 8) {
                out[i..][0..8].* = @as(V8, @floatFromInt(loadI24x8(endian, src[i * 3 ..]))) * vinv;
            }
            while (i < n) : (i += 1) {
                out[i] = @as(f32, @floatFromInt(readI24(endian, src[i * 3 ..][0..3]))) * inv;
            }
        },
        32 => {
            if (is_float) {
                // IEEE float32：逐位直通（0 拷贝）
                for (0..n) |i| {
                    out[i] = @bitCast(std.mem.readInt(u32, src[i * 4 ..][0..4], endian));
                }
            } else {
                const inv = 1.0 / 2147483648.0; // 2^31
                const V8 = @Vector(8, f32);
                const vinv: V8 = @splat(inv);
                var i: usize = 0;
                while (i + unroll * 8 <= n) : (i += unroll * 8) {
                    inline for (0..unroll) |u| {
                        const o = i + u * 8;
                        out[o..][0..8].* = @as(V8, @floatFromInt(loadI32x8(endian, src[o * 4 ..]))) * vinv;
                    }
                }
                while (i + 8 <= n) : (i += 8) {
                    out[i..][0..8].* = @as(V8, @floatFromInt(loadI32x8(endian, src[i * 4 ..]))) * vinv;
                }
                while (i < n) : (i += 1) {
                    const v = std.mem.readInt(i32, src[i * 4 ..][0..4], endian);
                    out[i] = @as(f32, @floatFromInt(v)) * inv;
                }
            }
        },
        64 => {
            if (is_float) {
                // IEEE float64 → float32
                for (0..n) |i| {
                    const v = std.mem.readInt(u64, src[i * 8 ..][0..8], endian);
                    out[i] = @floatCast(@as(f64, @bitCast(v)));
                }
            } else {
                const inv = 1.0 / 9223372036854775808.0; // 2^63
                for (0..n) |i| {
                    const v = std.mem.readInt(i64, src[i * 8 ..][0..8], endian);
                    out[i] = @as(f32, @floatFromInt(v)) * inv;
                }
            }
        },
        else => {
            // 契约外位深：测试/安全检查档抓到违约（unreachable），ReleaseFast 绝不 panic
            // （生产由 zkRead 位深护栏/调用方拦截先行；此处兜底为不转换）。
            if (comptime builtin.mode == .debug or builtin.mode == .safe) unreachable;
            return 0;
        },
    }
    return n;
}

// ---------------------------------------------------------------------------
// 向量批量载入
//
// ⚠ 必须**经 `@Vector(N*bytes, u8)` 中转**再 `@bitCast` 到 `@Vector(8, i*)`。
// 直接 `@bitCast(src[i..][0..N].*)`（`[N]u8` → 整数向量）会被 LLVM 降级成
// 「逐字节 `movzbl` + 约 30 条移位/或 + `vmovq`/`vpunpcklqdq` 拼字」：每 8 样本
// 45 条指令（5.63 条/样本，实测 5.40），比理论值高一个数量级。中转后是单条
// `vpmovsxwd (mem)` / `vcvtdq2ps (mem)`（每 8 样本 4 条）。
//
// 调用方保证 `p.len` 足够（各自的向量环上界已推得 `剩余样本 ≥ 8`）。
// ---------------------------------------------------------------------------

/// 读 8 个 16-bit 有符号样本。
inline fn loadI16x8(comptime endian: std.builtin.Endian, p: []const u8) @Vector(8, i16) {
    const bv: @Vector(16, u8) = p[0..16].*;
    const iv: @Vector(8, i16) = @bitCast(bv);
    return if (comptime endian == .big) @byteSwap(iv) else iv;
}

/// 读 8 个 32-bit 有符号样本。
inline fn loadI32x8(comptime endian: std.builtin.Endian, p: []const u8) @Vector(8, i32) {
    const bv: @Vector(32, u8) = p[0..32].*;
    const iv: @Vector(8, i32) = @bitCast(bv);
    return if (comptime endian == .big) @byteSwap(iv) else iv;
}

/// 读 8 个 24-bit 有符号样本：24 字节按 `endian` 拆成 8 个 i32 车道
/// （每车道 3 个样本字节 + 1 个填充字节，LSB 在低位），再 `<< 8 >> 8`
/// 算术右移完成符号扩展——取代 `readI24` 的逐样本置位分支。
inline fn loadI24x8(comptime endian: std.builtin.Endian, p: []const u8) @Vector(8, i32) {
    const zero: @Vector(1, u8) = @splat(0);
    const mask = comptime blk: {
        var m: [32]i32 = undefined;
        for (&m) |*x| x.* = -1; // 填充字节：取零向量的第 0 字节
        for (0..8) |k| {
            for (0..3) |j| {
                m[4 * k + j] = @intCast(3 * k + (if (endian == .big) 2 - j else j));
            }
        }
        break :blk @as(@Vector(32, i32), m);
    };
    const bv: @Vector(24, u8) = p[0..24].*;
    const pk = @shuffle(u8, bv, zero, mask);
    const sh = @as(@Vector(8, u5), @splat(8));
    return (@as(@Vector(8, i32), @bitCast(pk)) << sh) >> sh;
}

/// 读 24 位有符号整数（符号扩展到 i32，字节序为编译期常量）
fn readI24(comptime endian: std.builtin.Endian, b: []const u8) i32 {
    var v: u32 = switch (endian) {
        .little => @as(u32, b[0]) | (@as(u32, b[1]) << 8) | (@as(u32, b[2]) << 16),
        .big => (@as(u32, b[0]) << 16) | (@as(u32, b[1]) << 8) | @as(u32, b[2]),
    };
    // 符号扩展：bit 23 置位则高位填 1
    if (v & 0x80_0000 != 0) v |= 0xFF00_0000;
    return @bitCast(v);
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

/// 标量参考实现：逐样本按原始语义换算，用于与向量快路径逐位比对。
fn toFloatScalar(
    out: []f32,
    src: []const u8,
    comptime bits: u8,
    comptime is_float: bool,
    comptime endian: std.builtin.Endian,
) usize {
    const bytes_per = @as(usize, bits) / 8;
    const n = @min(out.len, src.len / bytes_per);
    for (0..n) |i| {
        out[i] = switch (bits) {
            8 => @as(f32, @floatFromInt(@as(i32, src[i]) - 128)) * (1.0 / 128.0),
            16 => if (is_float)
                @as(f32, @floatCast(@as(f16, @bitCast(std.mem.readInt(u16, src[i * 2 ..][0..2], endian)))))
            else
                @as(f32, @floatFromInt(std.mem.readInt(i16, src[i * 2 ..][0..2], endian))) * (1.0 / 32768.0),
            24 => @as(f32, @floatFromInt(readI24(endian, src[i * 3 ..][0..3]))) * (1.0 / 8388608.0),
            32 => if (is_float)
                @bitCast(std.mem.readInt(u32, src[i * 4 ..][0..4], endian))
            else
                @as(f32, @floatFromInt(std.mem.readInt(i32, src[i * 4 ..][0..4], endian))) * (1.0 / 2147483648.0),
            64 => if (is_float)
                @as(f32, @floatCast(@as(f64, @bitCast(std.mem.readInt(u64, src[i * 8 ..][0..8], endian)))))
            else
                @as(f32, @floatFromInt(std.mem.readInt(i64, src[i * 8 ..][0..8], endian))) * (1.0 / 9223372036854775808.0),
            else => unreachable,
        };
    }
    return n;
}

/// 逐位比较（NaN/±0 也要求位型一致）。
fn expectSameBits(a: []const f32, b: []const f32) !void {
    try testing.expectEqual(a.len, b.len);
    for (a, b) |x, y| try testing.expectEqual(@as(u32, @bitCast(x)), @as(u32, @bitCast(y)));
}

/// 往 `dst` 的第 `idx` 个样本写入指定位深/字节序的整数值。
fn writeSample(dst: []u8, idx: usize, bits: u8, endian: std.builtin.Endian, v: i32) void {
    switch (bits) {
        8 => dst[idx] = @truncate(@as(u32, @bitCast(v))),
        16 => std.mem.writeInt(i16, dst[idx * 2 ..][0..2], @truncate(v), endian),
        24 => {
            const u: u32 = @bitCast(v);
            switch (endian) {
                .little => {
                    dst[idx * 3 + 0] = @truncate(u);
                    dst[idx * 3 + 1] = @truncate(u >> 8);
                    dst[idx * 3 + 2] = @truncate(u >> 16);
                },
                .big => {
                    dst[idx * 3 + 0] = @truncate(u >> 16);
                    dst[idx * 3 + 1] = @truncate(u >> 8);
                    dst[idx * 3 + 2] = @truncate(u);
                },
            }
        },
        32 => std.mem.writeInt(i32, dst[idx * 4 ..][0..4], v, endian),
        else => unreachable,
    }
}

test "convert: vector fast path matches scalar bit for bit (8/16/24/32-bit x two byte orders x all lengths)" {
    var prng = std.Random.DefaultPrng.init(0x5EED_1234);
    const rnd = prng.random();
    // 各长度覆盖：0、不足一整个向量（1..7）、正好一个向量（8）、
    // 跨越展开边界（`unroll*8` 前后）、以及非 8 整除的尾部。
    const lens = [_]usize{ 0, 1, 2, 3, 5, 7, 8, 9, 15, 16, 17, 23, 31, 32, 33, 63, 64, 65, 71, 100, 129 };
    const extremes = [_]i32{ -8388608, 8388607, -32768, 32767, -2147483648, 2147483647, -1, 0, 1, 127, 128, 255 };

    inline for ([_]u8{ 8, 16, 24, 32 }) |bits| {
        inline for ([_]std.builtin.Endian{ .little, .big }) |endian| {
            const bytes_per = @as(usize, bits) / 8;
            var src: [129 * 8]u8 = undefined;
            var vec: [129]f32 = undefined;
            var ref: [129]f32 = undefined;
            for (lens) |n| {
                const bytes = src[0 .. n * bytes_per];
                rnd.bytes(bytes);
                // 极值注入（裁剪到该位深可表示范围）
                const shift: u6 = if (bits == 32) 31 else bits - 1;
                const lo: i64 = -(@as(i64, 1) << shift);
                const hi: i64 = (@as(i64, 1) << shift) - 1;
                for (extremes, 0..) |e, k| {
                    if (k >= n) break;
                    writeSample(bytes, k, bits, endian, @intCast(std.math.clamp(@as(i64, e), lo, hi)));
                }
                const a = toFloat(vec[0..n], bytes, bits, false, endian);
                const b = toFloatScalar(ref[0..n], bytes, bits, false, endian);
                try testing.expectEqual(b, a);
                try expectSameBits(ref[0..b], vec[0..a]);
            }
        }
    }
}

test "convert: 24-bit vector path sign extension boundaries (LE/BE)" {
    // -8388608 / -1 / 0 / 1 / 8388607，跨 8 样本向量环与尾部
    const vals = [_]i32{ -8388608, 8388607, -1, 1, 0, -8388608, 8388607, -1, 1, 0 };
    inline for ([_]std.builtin.Endian{ .little, .big }) |endian| {
        var src: [10 * 3]u8 = undefined;
        for (vals, 0..) |v, k| writeSample(&src, k, 24, endian, v);
        var got: [10]f32 = undefined;
        var ref: [10]f32 = undefined;
        try testing.expectEqual(@as(usize, 10), toFloat(&got, &src, 24, false, endian));
        _ = toFloatScalar(&ref, &src, 24, false, endian);
        try expectSameBits(&ref, &got);
        try testing.expectEqual(@as(f32, -1.0), got[0]);
        try testing.expectApproxEqAbs(@as(f32, 8388607.0 / 8388608.0), got[1], 1e-9);
        try testing.expectEqual(@as(f32, 0.0), got[4]);
    }
}

test "convert: 8/24/32-bit truncation when the tail is shorter than one sample" {
    // 16-bit：3 字节 = 1.5 样本 → 1
    {
        const src = [_]u8{ 0, 1, 2 };
        var out: [3]f32 = undefined;
        try testing.expectEqual(@as(usize, 1), toFloat(&out, &src, 16, false, .little));
    }
    // 24-bit：7 字节 = 2.33 样本 → 2
    {
        const src = [_]u8{ 0, 0, 0, 0, 0, 0, 9 };
        var out: [3]f32 = undefined;
        try testing.expectEqual(@as(usize, 2), toFloat(&out, &src, 24, false, .little));
    }
    // 32-bit：9 字节 = 2.25 样本 → 2
    {
        const src = [_]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 9 };
        var out: [3]f32 = undefined;
        try testing.expectEqual(@as(usize, 2), toFloat(&out, &src, 32, false, .little));
    }
    // 8-bit：out 比 src 短时以 out 为准
    {
        const src = [_]u8{ 128, 129, 130, 131 };
        var out: [2]f32 = undefined;
        try testing.expectEqual(@as(usize, 2), toFloat(&out, &src, 8, false, .little));
    }
}

test "convert: 16-bit LE normalize" {
    var src: [4]u8 = undefined;
    std.mem.writeInt(i16, src[0..2], 32767, .little); // → ≈ 0.99997
    std.mem.writeInt(i16, src[2..4], -32768, .little); // → -1.0
    var out: [2]f32 = undefined;
    const n = toFloat(&out, &src, 16, false, .little);
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expectApproxEqAbs(@as(f32, 32767.0 / 32768.0), out[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f32, -1.0), out[1], 1e-6);
}

test "convert: 16-bit BE compared with LE" {
    var src: [4]u8 = undefined;
    std.mem.writeInt(i16, src[0..2], 1000, .little);
    std.mem.writeInt(i16, src[2..4], 1000, .big);
    var out: [2]f32 = undefined;
    _ = toFloat(&out, &src, 16, false, .little);
    _ = toFloat(out[1..], src[2..4], 16, false, .big);
    try testing.expectApproxEqAbs(out[0], out[1], 1e-9);
}

test "convert: 24-bit sign extension" {
    // -1（0xFF 0xFF 0xFF）与 -8388608（0x80 0x00 0x00）
    const src = [_]u8{ 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x80 };
    var out: [2]f32 = undefined;
    const n = toFloat(&out, &src, 24, false, .little);
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expectApproxEqAbs(@as(f32, -1.0 / 8388608.0), out[0], 1e-9);
    try testing.expectApproxEqAbs(@as(f32, -1.0), out[1], 1e-6);
}

test "convert: 32-bit integer" {
    var src: [8]u8 = undefined;
    std.mem.writeInt(i32, src[0..4], 2147483647, .little);
    std.mem.writeInt(i32, src[4..8], -2147483648, .little);
    var out: [2]f32 = undefined;
    _ = toFloat(&out, &src, 32, false, .little);
    try testing.expectApproxEqAbs(@as(f32, 2147483647.0 / 2147483648.0), out[0], 1e-7);
    try testing.expectApproxEqAbs(@as(f32, -1.0), out[1], 1e-7);
}

test "convert: 32-bit float passthrough" {
    const vals = [_]f32{ 0.5, -1.25, 3.0 };
    var src: [12]u8 = undefined;
    for (vals, 0..) |v, i| {
        std.mem.writeInt(u32, src[i * 4 ..][0..4], @bitCast(v), .little);
    }
    var out: [3]f32 = undefined;
    const n = toFloat(&out, &src, 32, true, .little);
    try testing.expectEqual(@as(usize, 3), n);
    for (vals, 0..) |v, i| {
        try testing.expectApproxEqAbs(v, out[i], 0.0);
    }
}

test "convert: 64-bit float down to f32" {
    var src: [16]u8 = undefined;
    const vals = [_]f64{ 0.25, -1.0 };
    for (vals, 0..) |v, i| {
        std.mem.writeInt(u64, src[i * 8 ..][0..8], @bitCast(v), .big);
    }
    var out: [2]f32 = undefined;
    const n = toFloat(&out, &src, 64, true, .big);
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expectApproxEqAbs(@as(f32, 0.25), out[0], 1e-7);
    try testing.expectApproxEqAbs(@as(f32, -1.0), out[1], 1e-7);
}

test "convert: 8-bit unsigned (centre 128)" {
    const src = [_]u8{ 128, 255, 0 };
    var out: [3]f32 = undefined;
    const n = toFloat(&out, &src, 8, false, .little);
    try testing.expectEqual(@as(usize, 3), n);
    try testing.expectApproxEqAbs(@as(f32, 0.0), out[0], 1e-7);
    try testing.expectApproxEqAbs(@as(f32, 127.0 / 128.0), out[1], 1e-7);
    try testing.expectApproxEqAbs(@as(f32, -1.0), out[2], 1e-7);
}

test "convert: 16-bit IEEE half → f32（LE）" {
    // 1.0 = 0x3C00；-2.0 = 0xC000
    var src: [4]u8 = undefined;
    std.mem.writeInt(u16, src[0..2], 0x3C00, .little);
    std.mem.writeInt(u16, src[2..4], 0xC000, .little);
    var out: [2]f32 = undefined;
    const n = toFloat(&out, &src, 16, true, .little);
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expectApproxEqAbs(@as(f32, 1.0), out[0], 1e-7);
    try testing.expectApproxEqAbs(@as(f32, -2.0), out[1], 1e-7);
}

test "convert: 16-bit IEEE half BE compared with LE" {
    const vals = [_]f16{ 0.5, -1.25, 1.5 };
    var le: [6]u8 = undefined;
    var be: [6]u8 = undefined;
    for (vals, 0..) |v, i| {
        std.mem.writeInt(u16, le[2 * i ..][0..2], @bitCast(v), .little);
        std.mem.writeInt(u16, be[2 * i ..][0..2], @bitCast(v), .big);
    }
    var out_le: [3]f32 = undefined;
    var out_be: [3]f32 = undefined;
    _ = toFloat(&out_le, &le, 16, true, .little);
    _ = toFloat(&out_be, &be, 16, true, .big);
    for (vals, 0..) |v, i| {
        try testing.expectApproxEqAbs(@as(f32, v), out_le[i], 1e-6);
        try testing.expectApproxEqAbs(@as(f32, v), out_be[i], 1e-6);
    }
}
