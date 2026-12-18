// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

//! 自研实数 FFT（docs/audio-convolution-reverb.md §3.1 / §8）。
//!
//! 仅实现 2 的幂长度实数变换（RFFT）：
//!   - 内部把 N 点实数拆成 N/2 点复数（偶/奇样本打包）做基 2 Cooley-Tukey；
//!   - 旋转因子、位反转表、SoA 工作缓冲在 create 时一次性分配/预计算；
//!   - `forward` / `inverse` 热路径零分配、零加锁；
//!   - 前向输出打包为 N/2+1 个复频点（DC 与 Nyquist 为实数，位于 bin 0 /
//!     bin N/2 的 re 分量，im 恒为 0）；
//!   - 立体声打包：`forward_pair` / `inverse_pair` 把 L/R 两路实信号装进一次
//!     N 点复 FFT（一次变换完成两路，正/逆 FFT 调用次数减半）；
//!   - 频域乘加 `era_complex_mac_soa` 使用 @Vector 显式向量化，布局为 SoA
//!     （实部/虚部平面分离），便于编译器与 SIMD 寄存器对齐。

const std = @import("std");

pub const ComplexF32 = struct {
    re: f32,
    im: f32,
};

const vec_len: usize = std.simd.suggestVectorLength(f32) orelse 4;
const Vec = @Vector(vec_len, f32);

inline fn loadVec(p: [*]const f32) Vec {
    return @as(*align(1) const Vec, @ptrCast(p)).*;
}

inline fn storeVec(p: [*]f32, v: Vec) void {
    @as(*align(1) Vec, @ptrCast(p)).* = v;
}

/// 实数 FFT 实例（N 点实数 ↔ N/2+1 复频点）。
pub const EraRfft = struct {
    allocator: std.mem.Allocator,
    n: usize,
    m: usize, // n / 2
    /// 全长度旋转因子 e^{-2πi k/n}（k=0..m）；m 点及 n 点复 FFT 共用
    /// （长度 L 的复 FFT 第 len 级取索引 k * (n / len)）。
    twiddle_n: []ComplexF32,
    /// m 点位反转置换表（RFFT 内部复 FFT 长度 m）
    bitrev_m: []u32,
    /// n 点位反转置换表（打包双实信号 / 整长复 FFT）
    bitrev_n: []u32,
    /// SoA 工作缓冲（长度 n）；热路径复用
    work_re: []f32,
    work_im: []f32,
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
        .twiddle_n = &.{},
        .bitrev_m = &.{},
        .bitrev_n = &.{},
        .work_re = &.{},
        .work_im = &.{},
    };

    self.twiddle_n = try allocator.alloc(ComplexF32, m + 1);
    errdefer allocator.free(self.twiddle_n);
    self.bitrev_m = try allocator.alloc(u32, m);
    errdefer allocator.free(self.bitrev_m);
    self.bitrev_n = try allocator.alloc(u32, n);
    errdefer allocator.free(self.bitrev_n);
    self.work_re = try allocator.alloc(f32, n);
    errdefer allocator.free(self.work_re);
    self.work_im = try allocator.alloc(f32, n);
    errdefer allocator.free(self.work_im);

    const pi: f64 = std.math.pi;
    const n_f: f64 = @floatFromInt(n);
    for (self.twiddle_n, 0..) |*t, k| {
        const ang = -2.0 * pi * @as(f64, @floatFromInt(k)) / n_f;
        t.* = .{ .re = @floatCast(@cos(ang)), .im = @floatCast(@sin(ang)) };
    }

    fillBitrev(self.bitrev_m);
    fillBitrev(self.bitrev_n);

    @memset(self.work_re, 0.0);
    @memset(self.work_im, 0.0);
    return self;
}

fn fillBitrev(table: []u32) void {
    const size = table.len;
    var bits: usize = 0;
    while ((@as(usize, 1) << @intCast(bits)) < size) : (bits += 1) {}
    for (table, 0..) |*r, i| {
        var x = i;
        var v: usize = 0;
        var b: usize = 0;
        while (b < bits) : (b += 1) {
            v = (v << 1) | (x & 1);
            x >>= 1;
        }
        r.* = @intCast(v);
    }
}

pub fn era_rfft_destroy(f: *EraRfft) void {
    const a = f.allocator;
    a.free(f.twiddle_n);
    a.free(f.bitrev_m);
    a.free(f.bitrev_n);
    a.free(f.work_re);
    a.free(f.work_im);
    a.destroy(f);
}

/// 就地 SoA 复数 FFT（长度可为 m 或 n）；inverse=false 正变换，true 逆变换
/// （e^{+2πi}，不归一化）。旋转因子统一取自长度 n 的 twiddle_n。
fn fftComplexInPlace(
    self: *const EraRfft,
    re: []f32,
    im: []f32,
    comptime inverse: bool,
    bitrev: []const u32,
    size: usize,
) void {
    // 位反转重排（原地交换）
    for (0..size) |i| {
        const j: usize = bitrev[i];
        if (i < j) {
            const tr = re[i];
            const ti = im[i];
            re[i] = re[j];
            im[i] = im[j];
            re[j] = tr;
            im[j] = ti;
        }
    }

    var len: usize = 2;
    while (len <= size) : (len <<= 1) {
        const half = len >> 1;
        const step = self.n / len;
        var base: usize = 0;
        while (base < size) : (base += len) {
            for (0..half) |k| {
                const tw = self.twiddle_n[k * step];
                const wr: f32 = tw.re;
                const wi: f32 = if (inverse) -tw.im else tw.im;
                const ai = base + k;
                const bi = ai + half;
                const ar = re[ai];
                const aim = im[ai];
                const br0 = re[bi];
                const bim0 = im[bi];
                const br = br0 * wr - bim0 * wi;
                const bim = br0 * wi + bim0 * wr;
                re[ai] = ar + br;
                im[ai] = aim + bim;
                re[bi] = ar - br;
                im[bi] = aim - bim;
            }
        }
    }
}

/// SoA 实数正变换：N 点实数 → N/2+1 复频点（re/im 分平面）。
pub fn era_rfft_forward_soa(
    f: *EraRfft,
    input: []const f32,
    out_re: []f32,
    out_im: []f32,
) void {
    const n = f.n;
    const m = f.m;
    if (input.len < n or out_re.len < m + 1 or out_im.len < m + 1) return;
    const re = f.work_re[0..m];
    const im = f.work_im[0..m];

    // 偶/奇样本打包成 m 点复数
    for (0..m) |k| {
        re[k] = input[2 * k];
        im[k] = input[2 * k + 1];
    }
    fftComplexInPlace(f, re, im, false, f.bitrev_m, m);

    // DC / Nyquist（实部；虚部置 0）
    out_re[0] = re[0] + im[0];
    out_im[0] = 0.0;
    out_re[m] = re[0] - im[0];
    out_im[m] = 0.0;

    // 其余频点：X[k] = E[k] + W_N^k · O[k]
    const half: f32 = 0.5;
    for (1..m) |k| {
        const zr = re[k];
        const zi = im[k];
        const mr = re[m - k];
        const mi = im[m - k];
        const er = half * (zr + mr);
        const ei = half * (zi - mi);
        const orr = half * (zi + mi);
        const oi = -half * (zr - mr);
        const tw = f.twiddle_n[k];
        const pr = tw.re * orr - tw.im * oi;
        const pi = tw.re * oi + tw.im * orr;
        out_re[k] = er + pr;
        out_im[k] = ei + pi;
    }
}

/// SoA 实数逆变换：N/2+1 复频点（Hermitian 对称）→ N 点实数。
pub fn era_rfft_inverse_soa(
    f: *EraRfft,
    in_re: []const f32,
    in_im: []const f32,
    out: []f32,
) void {
    const n = f.n;
    const m = f.m;
    if (in_re.len < m + 1 or in_im.len < m + 1 or out.len < n) return;
    const re = f.work_re[0..m];
    const im = f.work_im[0..m];

    // k = 0：Z0 = E0 + i O0（E0/O0 为实数）
    const e0 = 0.5 * (in_re[0] + in_re[m]);
    const o0 = 0.5 * (in_re[0] - in_re[m]);
    re[0] = e0;
    im[0] = o0;

    const half: f32 = 0.5;
    for (1..m) |k| {
        const xar = in_re[k];
        const xai = in_im[k];
        const xbr = in_re[m - k];
        const xbi = -in_im[m - k];
        const er = half * (xar + xbr);
        const ei = half * (xai + xbi);
        const dr = half * (xar - xbr);
        const di = half * (xai - xbi);
        const tw = f.twiddle_n[k];
        const wr = tw.re;
        const wi = -tw.im;
        const orr = wr * dr - wi * di;
        const oi = wr * di + wi * dr;
        re[k] = er - oi;
        im[k] = ei + orr;
    }

    fftComplexInPlace(f, re, im, true, f.bitrev_m, m);

    const inv_m: f32 = 1.0 / @as(f32, @floatFromInt(m));
    for (0..m) |k| {
        out[2 * k] = re[k] * inv_m;
        out[2 * k + 1] = im[k] * inv_m;
    }
}

/// 立体声打包正变换：a/b 两路 N 点实信号装进一次 N 点复 FFT
/// z[n] = a[n] + i b[n]，再由 Z[k] 与 conj(Z[N-k]) 分离出两路频谱。
pub fn era_rfft_forward_pair_soa(
    f: *EraRfft,
    a: []const f32,
    b: []const f32,
    out_a_re: []f32,
    out_a_im: []f32,
    out_b_re: []f32,
    out_b_im: []f32,
) void {
    const n = f.n;
    const m = f.m;
    if (a.len < n or b.len < n) return;
    if (out_a_re.len < m + 1 or out_a_im.len < m + 1 or
        out_b_re.len < m + 1 or out_b_im.len < m + 1) return;
    const re = f.work_re[0..n];
    const im = f.work_im[0..n];
    @memcpy(re, a[0..n]);
    @memcpy(im, b[0..n]);
    fftComplexInPlace(f, re, im, false, f.bitrev_n, n);

    const half: f32 = 0.5;
    for (0..m + 1) |k| {
        const mirror = if (k == 0) 0 else n - k;
        const zr = re[k];
        const zi = im[k];
        const mr = re[mirror];
        const mi = im[mirror];
        // X_a[k] = (Z[k] + conj(Z[N-k])) / 2
        out_a_re[k] = half * (zr + mr);
        out_a_im[k] = half * (zi - mi);
        // X_b[k] = (Z[k] - conj(Z[N-k])) / (2i)
        out_b_re[k] = half * (zi + mi);
        out_b_im[k] = half * (mr - zr);
    }
}

/// 立体声打包逆变换：两路 Hermitian 频谱合成一次 N 点复逆 FFT，
/// 实部为 a 的时域、虚部为 b 的时域。
pub fn era_rfft_inverse_pair_soa(
    f: *EraRfft,
    a_re: []const f32,
    a_im: []const f32,
    b_re: []const f32,
    b_im: []const f32,
    out_a: []f32,
    out_b: []f32,
) void {
    const n = f.n;
    const m = f.m;
    if (a_re.len < m + 1 or a_im.len < m + 1 or
        b_re.len < m + 1 or b_im.len < m + 1) return;
    if (out_a.len < n or out_b.len < n) return;
    const re = f.work_re[0..n];
    const im = f.work_im[0..n];

    for (0..m + 1) |k| {
        // Z[k] = A[k] + i B[k]
        re[k] = a_re[k] - b_im[k];
        im[k] = a_im[k] + b_re[k];
    }
    var k: usize = m + 1;
    while (k < n) : (k += 1) {
        const j = n - k;
        // Z[k] = conj(A[n-k]) + i conj(B[n-k])
        const ar = a_re[j];
        const ai = -a_im[j];
        const br = b_re[j];
        const bi = -b_im[j];
        re[k] = ar - bi;
        im[k] = ai + br;
    }

    fftComplexInPlace(f, re, im, true, f.bitrev_n, n);
    const inv_n: f32 = 1.0 / @as(f32, @floatFromInt(n));
    for (0..n) |i| {
        out_a[i] = re[i] * inv_n;
        out_b[i] = im[i] * inv_n;
    }
}

/// 复数频域乘加累加（SoA + @Vector）：`acc[k] += x[k] * h[k]`。
/// 供 reverb 热路径使用；长度以 acc 为准，调用方保证三组等长。
pub fn era_complex_mac_soa(
    acc_re: []f32,
    acc_im: []f32,
    xr: []const f32,
    xi: []const f32,
    hr: []const f32,
    hi: []const f32,
) void {
    const n = acc_re.len;
    var i: usize = 0;
    while (i + vec_len <= n) : (i += vec_len) {
        const ar = loadVec(acc_re.ptr + i);
        const ai = loadVec(acc_im.ptr + i);
        const xrv = loadVec(xr.ptr + i);
        const xiv = loadVec(xi.ptr + i);
        const hrv = loadVec(hr.ptr + i);
        const hiv = loadVec(hi.ptr + i);
        const pr = xrv * hrv - xiv * hiv;
        const pi = xrv * hiv + xiv * hrv;
        storeVec(acc_re.ptr + i, ar + pr);
        storeVec(acc_im.ptr + i, ai + pi);
    }
    while (i < n) : (i += 1) {
        const pr = xr[i] * hr[i] - xi[i] * hi[i];
        const pi = xr[i] * hi[i] + xi[i] * hr[i];
        acc_re[i] += pr;
        acc_im[i] += pi;
    }
}

/// 交错 AoS 正变换（N 点实数 → N/2+1 复频点）。
pub fn era_rfft_forward(f: *EraRfft, input: []const f32, out: []ComplexF32) void {
    const n = f.n;
    const m = f.m;
    if (input.len < n or out.len < m + 1) return;
    const re = f.work_re[0..m];
    const im = f.work_im[0..m];
    for (0..m) |k| {
        re[k] = input[2 * k];
        im[k] = input[2 * k + 1];
    }
    fftComplexInPlace(f, re, im, false, f.bitrev_m, m);

    out[0] = .{ .re = re[0] + im[0], .im = 0.0 };
    out[m] = .{ .re = re[0] - im[0], .im = 0.0 };
    const half: f32 = 0.5;
    for (1..m) |k| {
        const zr = re[k];
        const zi = im[k];
        const mr = re[m - k];
        const mi = im[m - k];
        const er = half * (zr + mr);
        const ei = half * (zi - mi);
        const orr = half * (zi + mi);
        const oi = -half * (zr - mr);
        const tw = f.twiddle_n[k];
        out[k] = .{
            .re = er + (tw.re * orr - tw.im * oi),
            .im = ei + (tw.re * oi + tw.im * orr),
        };
    }
}

/// 交错 AoS 逆变换（N/2+1 复频点 → N 点实数）。
pub fn era_rfft_inverse(f: *EraRfft, input: []const ComplexF32, out: []f32) void {
    const n = f.n;
    const m = f.m;
    if (input.len < m + 1 or out.len < n) return;
    const re = f.work_re[0..m];
    const im = f.work_im[0..m];

    const e0 = 0.5 * (input[0].re + input[m].re);
    const o0 = 0.5 * (input[0].re - input[m].re);
    re[0] = e0;
    im[0] = o0;

    const half: f32 = 0.5;
    for (1..m) |k| {
        const xa = input[k];
        const xbm = input[m - k];
        const xbr = xbm.re;
        const xbi = -xbm.im;
        const er = half * (xa.re + xbr);
        const ei = half * (xa.im + xbi);
        const dr = half * (xa.re - xbr);
        const di = half * (xa.im - xbi);
        const tw = f.twiddle_n[k];
        const wr = tw.re;
        const wi = -tw.im;
        const orr = wr * dr - wi * di;
        const oi = wr * di + wi * dr;
        re[k] = er - oi;
        im[k] = ei + orr;
    }

    fftComplexInPlace(f, re, im, true, f.bitrev_m, m);

    const inv_m: f32 = 1.0 / @as(f32, @floatFromInt(m));
    for (0..m) |k| {
        out[2 * k] = re[k] * inv_m;
        out[2 * k + 1] = im[k] * inv_m;
    }
}

/// 交错 AoS 复数频域乘加累加（兼容旧调用点）。
pub fn era_complex_mac(acc: []ComplexF32, x: []const ComplexF32, h: []const ComplexF32) void {
    for (acc, x, h) |*a, xv, hv| {
        a.re += xv.re * hv.re - xv.im * hv.im;
        a.im += xv.re * hv.im + xv.im * hv.re;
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

test "fft: SoA matches AoS and SIMD mac matches scalar" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const n = 512;
    const f = try era_rfft_create(allocator, n);
    defer era_rfft_destroy(f);
    const in = try allocator.alloc(f32, n);
    defer allocator.free(in);
    var seed: u32 = 0x13572468;
    for (in) |*v| {
        seed = seed *% 1664525 +% 1013904223;
        v.* = @as(f32, @floatFromInt(seed >> 8)) / 8388608.0 - 1.0;
    }
    const bins = n / 2 + 1;
    const aos = try allocator.alloc(ComplexF32, bins);
    defer allocator.free(aos);
    const sr = try allocator.alloc(f32, bins);
    defer allocator.free(sr);
    const si = try allocator.alloc(f32, bins);
    defer allocator.free(si);
    era_rfft_forward(f, in, aos);
    era_rfft_forward_soa(f, in, sr, si);
    for (aos, sr, si) |a, r, i| {
        try testing.expect(@abs(a.re - r) < 2e-5);
        try testing.expect(@abs(a.im - i) < 2e-5);
    }

    const out_aos = try allocator.alloc(f32, n);
    const out_soa = try allocator.alloc(f32, n);
    defer allocator.free(out_aos);
    defer allocator.free(out_soa);
    era_rfft_inverse(f, aos, out_aos);
    era_rfft_inverse_soa(f, sr, si, out_soa);
    for (in, out_aos, out_soa) |x, a, b| {
        try testing.expect(@abs(a - x) < 2e-5);
        try testing.expect(@abs(b - x) < 2e-5);
    }

    // SoA 乘加：与标量逐项对照
    const acc_r = try allocator.alloc(f32, bins);
    const acc_i = try allocator.alloc(f32, bins);
    defer allocator.free(acc_r);
    defer allocator.free(acc_i);
    for (acc_r) |*a| a.* = 0.0;
    for (acc_i, si) |*a, x| a.* = x; // 非零初值
    era_complex_mac_soa(acc_r, acc_i, sr, si, sr, si);
    for (0..bins) |k| {
        const pr = sr[k] * sr[k] - si[k] * si[k];
        const pi = sr[k] * si[k] + si[k] * sr[k];
        try testing.expect(@abs(acc_r[k] - pr) < 2e-4);
        try testing.expect(@abs(acc_i[k] - (si[k] + pi)) < 2e-4);
    }
}

test "fft: packed stereo pair equals separate transforms" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const n = 256;
    const f = try era_rfft_create(allocator, n);
    defer era_rfft_destroy(f);
    const bins = n / 2 + 1;
    const a = try allocator.alloc(f32, n);
    const b = try allocator.alloc(f32, n);
    defer allocator.free(a);
    defer allocator.free(b);
    for (a, b, 0..) |*va, *vb, i| {
        va.* = @sin(@as(f32, @floatFromInt(i)) * 0.1);
        vb.* = @cos(@as(f32, @floatFromInt(i)) * 0.07);
    }
    const sa = try allocator.alloc(ComplexF32, bins);
    const sb = try allocator.alloc(ComplexF32, bins);
    defer allocator.free(sa);
    defer allocator.free(sb);
    era_rfft_forward(f, a, sa);
    era_rfft_forward(f, b, sb);

    const ar = try allocator.alloc(f32, bins);
    const ai = try allocator.alloc(f32, bins);
    const br = try allocator.alloc(f32, bins);
    const bi = try allocator.alloc(f32, bins);
    defer allocator.free(ar);
    defer allocator.free(ai);
    defer allocator.free(br);
    defer allocator.free(bi);
    era_rfft_forward_pair_soa(f, a, b, ar, ai, br, bi);
    for (sa, sb, ar, ai, br, bi) |xa, xb, xar, xai, xbr, xbi| {
        try testing.expect(@abs(xa.re - xar) < 2e-4);
        try testing.expect(@abs(xa.im - xai) < 2e-4);
        try testing.expect(@abs(xb.re - xbr) < 2e-4);
        try testing.expect(@abs(xb.im - xbi) < 2e-4);
    }

    // 打包逆变换与逐路逆变换一致（往返）
    const ra = try allocator.alloc(f32, n);
    const rb = try allocator.alloc(f32, n);
    defer allocator.free(ra);
    defer allocator.free(rb);
    era_rfft_inverse_pair_soa(f, ar, ai, br, bi, ra, rb);
    for (a, b, ra, rb) |xa, xb, ya, yb| {
        try testing.expect(@abs(xa - ya) < 2e-5);
        try testing.expect(@abs(xb - yb) < 2e-5);
    }
}
