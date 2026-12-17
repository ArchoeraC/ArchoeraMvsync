// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

//! 自研实数 FFT（docs/audio-convolution-reverb.md §3.1）。
//!
//! 仅实现 2 的幂长度实数变换（RFFT）：
//!   - 内部把 N 点实数拆成 N/2 点复数（偶/奇样本打包）做基 2 Cooley-Tukey；
//!   - 旋转因子、位反转表、工作缓冲在 create 时一次性分配/预计算；
//!   - `forward` / `inverse` 热路径零分配、零加锁；
//!   - 前向输出打包为 N/2+1 个复频点（DC 与 Nyquist 为实数，位于 bin 0 /
//!     bin N/2 的 re 分量，im 恒为 0）。

const std = @import("std");

pub const ComplexF32 = struct {
    re: f32,
    im: f32,
};

fn complexMul(a: ComplexF32, b: ComplexF32) ComplexF32 {
    // 3 乘 3 加（复乘标准节省乘法写法）
    const p1 = a.re * b.re;
    const p2 = a.im * b.im;
    const p3 = (a.re + a.im) * (b.re + b.im);
    return .{ .re = p1 - p2, .im = p3 - p1 - p2 };
}

fn complexAdd(a: ComplexF32, b: ComplexF32) ComplexF32 {
    return .{ .re = a.re + b.re, .im = a.im + b.im };
}

fn complexSub(a: ComplexF32, b: ComplexF32) ComplexF32 {
    return .{ .re = a.re - b.re, .im = a.im - b.im };
}

/// 实数 FFT 实例（N 点实数 ↔ N/2+1 复频点）。
pub const EraRfft = struct {
    allocator: std.mem.Allocator,
    n: usize,
    m: usize, // n / 2
    /// 复数基 2 FFT（长度 m）的旋转因子 e^{-2πi k/m}（k=0..m/2-1）
    twiddle_m: []ComplexF32,
    /// 实数拆包/合包旋转因子 e^{-πi k/m}（k=0..m）
    twiddle_n: []ComplexF32,
    /// 位反转置换表（长度 m）
    bitrev: []u32,
    /// 工作缓冲（长度 m）；热路径复用
    work: []ComplexF32,
};

/// 创建 N 点实数 FFT。要求 N 为 2 的幂且 32..8192。
pub fn era_rfft_create(allocator: std.mem.Allocator, n: usize) !*EraRfft {
    if (n < 32 or n > 8192 or (n & (n - 1)) != 0) return error.InvalidArgument;
    const m = n / 2;

    const self = try allocator.create(EraRfft);
    errdefer allocator.destroy(self);

    self.* = .{
        .allocator = allocator,
        .n = n,
        .m = m,
        .twiddle_m = &.{},
        .twiddle_n = &.{},
        .bitrev = &.{},
        .work = &.{},
    };

    self.twiddle_m = try allocator.alloc(ComplexF32, m / 2);
    errdefer allocator.free(self.twiddle_m);
    self.twiddle_n = try allocator.alloc(ComplexF32, m + 1);
    errdefer allocator.free(self.twiddle_n);
    self.bitrev = try allocator.alloc(u32, m);
    errdefer allocator.free(self.bitrev);
    self.work = try allocator.alloc(ComplexF32, m);
    errdefer allocator.free(self.work);

    const pi: f64 = std.math.pi;
    for (self.twiddle_m, 0..) |*t, k| {
        const ang = -2.0 * pi * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(m));
        t.* = .{ .re = @floatCast(@cos(ang)), .im = @floatCast(@sin(ang)) };
    }
    const n_f: f64 = @floatFromInt(n);
    for (self.twiddle_n, 0..) |*t, k| {
        const ang = -2.0 * pi * @as(f64, @floatFromInt(k)) / n_f;
        t.* = .{ .re = @floatCast(@cos(ang)), .im = @floatCast(@sin(ang)) };
    }

    var bits: usize = 0;
    while ((@as(usize, 1) << @intCast(bits)) < m) : (bits += 1) {}
    for (self.bitrev, 0..) |*r, i| {
        var x = i;
        var v: usize = 0;
        var b: usize = 0;
        while (b < bits) : (b += 1) {
            v = (v << 1) | (x & 1);
            x >>= 1;
        }
        r.* = @intCast(v);
    }

    @memset(self.work, .{ .re = 0, .im = 0 });
    return self;
}

pub fn era_rfft_destroy(f: *EraRfft) void {
    const a = f.allocator;
    a.free(f.twiddle_m);
    a.free(f.twiddle_n);
    a.free(f.bitrev);
    a.free(f.work);
    a.destroy(f);
}

/// 就地复数 FFT（长度 m）；inverse=false 为正变换（e^{-2πi}），true 为逆变换
/// （e^{+2πi}，不归一化）。
fn fftComplex(self: *EraRfft, comptime inverse: bool) void {
    const m = self.m;
    const work = self.work;

    // 位反转重排（原地交换）
    for (0..m) |i| {
        const j: usize = self.bitrev[i];
        if (i < j) {
            const tmp = work[i];
            work[i] = work[j];
            work[j] = tmp;
        }
    }

    var len: usize = 2;
    while (len <= m) : (len <<= 1) {
        const half = len >> 1;
        const step = m / len;
        var base: usize = 0;
        while (base < m) : (base += len) {
            for (0..half) |k| {
                const tw = self.twiddle_m[k * step];
                const w = if (inverse) ComplexF32{ .re = tw.re, .im = -tw.im } else tw;
                const a = work[base + k];
                const b = complexMul(work[base + k + half], w);
                work[base + k] = complexAdd(a, b);
                work[base + k + half] = complexSub(a, b);
            }
        }
    }
}

/// 原地正变换：`in` 为 n 个实数，`out` 写入 n/2+1 个复频点。
/// 调用方保证二者均满足长度；`out` 不得与 `in` 别名。
pub fn era_rfft_forward(f: *EraRfft, input: []const f32, out: []ComplexF32) void {
    const m = f.m;
    const work = f.work;

    // 偶/奇样本打包成 m 点复数
    for (0..m) |k| {
        work[k] = .{ .re = input[2 * k], .im = input[2 * k + 1] };
    }
    fftComplex(f, false);

    // DC / Nyquist（re 分量；im 置 0）
    const z0 = work[0];
    out[0] = .{ .re = z0.re + z0.im, .im = 0.0 };
    out[m] = .{ .re = z0.re - z0.im, .im = 0.0 };

    // 其余频点：X[k] = E[k] + W_N^k · O[k]
    const half: f32 = 0.5;
    for (1..m) |k| {
        const zk = work[k];
        const zm = work[m - k];
        const er = half * (zk.re + zm.re);
        const ei = half * (zk.im - zm.im);
        const orr = half * (zk.im + zm.im);
        const oi = -half * (zk.re - zm.re);
        const prod = complexMul(f.twiddle_n[k], .{ .re = orr, .im = oi });
        out[k] = .{ .re = er + prod.re, .im = ei + prod.im };
    }
}

/// 原地逆变换：`in` 为 n/2+1 个复频点（Hermitian 对称），`out` 写入 n 个实数。
/// `out` 不得与 `in` 别名。
pub fn era_rfft_inverse(f: *EraRfft, input: []const ComplexF32, out: []f32) void {
    const m = f.m;
    const work = f.work;

    // k = 0：Z0 = E0 + i O0（E0/O0 为实数）
    const e0 = 0.5 * (input[0].re + input[m].re);
    const o0 = 0.5 * (input[0].re - input[m].re);
    work[0] = .{ .re = e0, .im = o0 };

    const half: f32 = 0.5;
    for (1..m) |k| {
        const xa = input[k];
        const xbm = input[m - k];
        const xb = ComplexF32{ .re = xbm.re, .im = -xbm.im }; // conj(X[m-k]) = X[N-(m-k)]
        const e = ComplexF32{ .re = half * (xa.re + xb.re), .im = half * (xa.im + xb.im) };
        const d = ComplexF32{ .re = half * (xa.re - xb.re), .im = half * (xa.im - xb.im) };
        const tw = f.twiddle_n[k];
        const w_inv = ComplexF32{ .re = tw.re, .im = -tw.im };
        const o = complexMul(w_inv, d);
        work[k] = .{ .re = e.re - o.im, .im = e.im + o.re };
    }

    fftComplex(f, true);

    const inv_m: f32 = 1.0 / @as(f32, @floatFromInt(m));
    for (0..m) |k| {
        out[2 * k] = work[k].re * inv_m;
        out[2 * k + 1] = work[k].im * inv_m;
    }
}

/// 复数频域乘加累加：`acc[k] += x[k] * h[k]`（供 reverb 热路径使用）。
pub fn era_complex_mac(acc: []ComplexF32, x: []const ComplexF32, h: []const ComplexF32) void {
    for (acc, x, h) |*a, xv, hv| {
        const p = complexMul(xv, hv);
        a.re += p.re;
        a.im += p.im;
    }
}

pub fn era_rfft_forward_bins(f: *const EraRfft) usize {
    return f.m + 1;
}

// ── 单元测试 ─────────────────────────────────────────────────────────────

fn naiveDft(input: []const f32, out: []ComplexF32) void {
    const n = input.len;
    const pi = std.math.pi;
    for (0..out.len) |k| {
        var sr: f64 = 0;
        var si: f64 = 0;
        for (0..n) |t| {
            const ang = -2.0 * pi * @as(f64, @floatFromInt(k * t)) / @as(f64, @floatFromInt(n));
            sr += @as(f64, input[t]) * @cos(ang);
            si += @as(f64, input[t]) * @sin(ang);
        }
        out[k] = .{ .re = @floatCast(sr), .im = @floatCast(si) };
    }
}

test "fft: forward matches naive DFT" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const sizes = [_]usize{ 64, 128, 256, 512 };
    for (sizes) |n| {
        const f = try era_rfft_create(allocator, n);
        defer era_rfft_destroy(f);
        const in = try allocator.alloc(f32, n);
        defer allocator.free(in);
        var seed: u32 = 0x1234567;
        for (in) |*v| {
            seed = seed *% 1664525 +% 1013904223;
            v.* = @as(f32, @floatFromInt(seed >> 8)) / 8388608.0 - 1.0;
        }
        const out = try allocator.alloc(ComplexF32, n / 2 + 1);
        defer allocator.free(out);
        era_rfft_forward(f, in, out);

        const ref = try allocator.alloc(ComplexF32, n / 2 + 1);
        defer allocator.free(ref);
        naiveDft(in, ref);
        var max_abs: f32 = 0;
        for (out, ref) |a, b| {
            max_abs = @max(max_abs, @abs(a.re - b.re));
            max_abs = @max(max_abs, @abs(a.im - b.im));
        }
        try testing.expect(max_abs < 5e-3);
    }
}

test "fft: roundtrip and impulse/zero/full-scale" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const n = 1024;
    const f = try era_rfft_create(allocator, n);
    defer era_rfft_destroy(f);
    const in = try allocator.alloc(f32, n);
    defer allocator.free(in);
    const spec = try allocator.alloc(ComplexF32, n / 2 + 1);
    defer allocator.free(spec);
    const out = try allocator.alloc(f32, n);
    defer allocator.free(out);

    var seed: u32 = 0xCAFEBABE;
    for (in) |*v| {
        seed = seed *% 1664525 +% 1013904223;
        v.* = @as(f32, @floatFromInt(seed >> 8)) / 8388608.0 - 1.0;
    }
    era_rfft_forward(f, in, spec);
    era_rfft_inverse(f, spec, out);
    var max_err: f32 = 0;
    for (in, out) |a, b| max_err = @max(max_err, @abs(a - b));
    try testing.expect(max_err < 2e-5);

    // δ 脉冲：频谱全 1
    @memset(in, 0.0);
    in[0] = 1.0;
    era_rfft_forward(f, in, spec);
    for (spec) |c| {
        try testing.expect(@abs(c.re - 1.0) < 2e-5);
        try testing.expect(@abs(c.im) < 2e-5);
    }

    // 零输入
    @memset(in, 0.0);
    era_rfft_forward(f, in, spec);
    for (spec) |c| try testing.expect(c.re == 0.0 and c.im == 0.0);
    era_rfft_inverse(f, spec, out);
    for (out) |v| try testing.expect(v == 0.0);

    // 满幅常值：DC = n，其余 0
    @memset(in, 1.0);
    era_rfft_forward(f, in, spec);
    try testing.expect(@abs(spec[0].re - @as(f32, @floatFromInt(n))) < 1e-3);
    for (spec[1..]) |c| try testing.expect(@abs(c.re) < 1e-3 and @abs(c.im) < 1e-3);
}

test "fft: packed stereo separation" {
    // 两个实信号打包进一次复 FFT 的基础验证：分别 RFFT 与线性性。
    const testing = std.testing;
    const allocator = testing.allocator;
    const n = 256;
    const f = try era_rfft_create(allocator, n);
    defer era_rfft_destroy(f);
    const a = try allocator.alloc(f32, n);
    defer allocator.free(a);
    const b = try allocator.alloc(f32, n);
    defer allocator.free(b);
    for (a, b, 0..) |*va, *vb, i| {
        va.* = @sin(@as(f32, @floatFromInt(i)) * 0.1);
        vb.* = @cos(@as(f32, @floatFromInt(i)) * 0.07);
    }
    const sa = try allocator.alloc(ComplexF32, n / 2 + 1);
    defer allocator.free(sa);
    const sb = try allocator.alloc(ComplexF32, n / 2 + 1);
    defer allocator.free(sb);
    era_rfft_forward(f, a, sa);
    era_rfft_forward(f, b, sb);
    const ra = try allocator.alloc(f32, n);
    defer allocator.free(ra);
    const rb = try allocator.alloc(f32, n);
    defer allocator.free(rb);
    era_rfft_inverse(f, sa, ra);
    era_rfft_inverse(f, sb, rb);
    for (a, ra) |x, y| try testing.expect(@abs(x - y) < 2e-5);
    for (b, rb) |x, y| try testing.expect(@abs(x - y) < 2e-5);
}
