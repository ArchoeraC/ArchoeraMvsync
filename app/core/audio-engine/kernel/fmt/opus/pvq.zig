// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: LGPL-2.1-or-later
// EraSync — ArchoeraMvsync 音频内核
//
// ⚠ 衍生作品：移植 / 转录自 FFmpeg（LGPL-2.1-or-later）对应源文件。
// 上游版权归 FFmpeg 作者所有；本文件中移植部分及本项目改动均按
// LGPL-2.1-or-later 分发，逐文件溯源见 audio-engine/THIRD-PARTY-LICENSES.md。

const std = @import("std");
const rcmod = @import("rc.zig");
const tables = @import("celt_tables.zig");
const celt_types = @import("celt_types.zig");
const opus_vec = @import("vec.zig");

const CeltFrame = celt_types.CeltFrame;

const Rc = rcmod.Rc;
const CELT_MAX_BANDS = 21;
const CELT_MAX_FRAME_SIZE = 960;
const CELT_NORM_SCALE = 16384;
const CELT_QTHETA_OFFSET = 4;
const CELT_QTHETA_OFFSET_TWOPHASE = 16;
const M_SQRT1_2: f64 = 0.707106781186547524401;
const CELT_PVQ_U_MAX = 22;

/// U(N,K)（表访问；N,K ≤ 14 内有效，行按 K 直接索引，K ≥ N）
inline fn u(n: usize, k: usize) u32 {
    const min_nk = @min(n, k);
    const max_nk = @max(n, k);
    return tables.celt_pvq_u[tables.era_celt_pvq_u_row_offsets[min_nk] + max_nk];
}

/// V(N,K) = U(N,K) + U(N,K+1)
inline fn v(n: usize, k: usize) u32 {
    return u(n, k) + u(n, k + 1);
}

/// U(N,K) 转置镜像表：`u_by_n[max(N,K)][min(N,K)]`，行跨度 16（min ≤ 15）。
///
/// 动机：cwrsi 的两类查表都沿 min 维递减，原表以 min 为主序（`offsets[min]+max`），
/// 每步都要重新查 offsets 并做列寻址；转置后：
///   - K < N（lots of dimensions）：固定 N 时 U(N,K)、U(N,K+1) 同行相邻，
///     N 递减则行指针以固定步长 16 回退；
///   - K ≥ N（lots of pulses）：固定 N、K 递减时跨行，步长恒为 16。
/// 取值与原 `u(n,k)` 完全相同（同一份 celt_pvq_u 重新布局）；原表越界的组合
/// （cwrsi 不会访问）填 0。
const PVQ_U_N_MAX = 176;
const PVQ_U_K_MAX = 14;
const PVQ_U_ROW = 16;
const u_by_n: [PVQ_U_N_MAX + 1][PVQ_U_ROW]u32 = blk: {
    @setEvalBranchQuota(4_000_000);
    const offs = tables.era_celt_pvq_u_row_offsets;
    const src = tables.celt_pvq_u;
    var t: [PVQ_U_N_MAX + 1][PVQ_U_ROW]u32 = @splat(@splat(0));
    for (0..PVQ_U_K_MAX + 1) |mn| {
        // 原表行 mn（min = mn）的合法列：max ∈ [mn, max_mx]；行 m 的尾部与
        // 下一行 m+1 的前导未用槽不重叠（行 m 最后一项落在 offs[m+1] + m）
        const last_idx = if (mn + 1 < offs.len) offs[mn + 1] + mn else src.len - 1;
        const max_mx = @min(last_idx - offs[mn], PVQ_U_N_MAX);
        for (mn..max_mx + 1) |mx| {
            t[mx][mn] = src[offs[mn] + mx];
        }
    }
    break :blk t;
};



/// celt_cos：Q15 定点余弦（输入 0..16384）
fn celtCos(x: i32) i32 {
    // x ∈ 0..16384 ⇒ x²+4096 ≥ 0，算术右移与 @divTrunc(..., 8192) 逐值等价，
    // 且省去除法/符号修正序列
    var xx = (x * x + 4096) >> 13; // (x²+4096)>>13
    xx = (32767 - xx) + roundMul16(xx, -7651 + roundMul16(xx, 8277 + roundMul16(-626, xx)));
    return xx + 1;
}

inline fn roundMul16(a: i32, b: i32) i32 {
    // C 语义：(a*b + 16384) >> 15 为算术右移（负数向 -inf，即 floor）
    return @as(i32, a * b + 16384) >> 15;
}

/// celt_log2tan：Q11 log2(isin/icos)
fn celtLog2tan(isin: i32, icos: i32) i32 {
    const lc = opusIlog(@as(u32, @intCast(icos)));
    const ls = opusIlog(@as(u32, @intCast(isin)));
    const ic = icos << @intCast(15 - lc);
    const is = isin << @intCast(15 - ls);
    return (ls << 11) - (lc << 11) +
        roundMul16(is, roundMul16(is, -2597) + 7932) -
        roundMul16(ic, roundMul16(ic, -2597) + 7932);
}

inline fn opusIlog(i: u32) i32 {
    if (i == 0) return 0;
    return @intCast(32 - @clz(i));
}

/// celt_compute_qn：PVQ 量化级数
fn computeQn(n: i32, b: i32, offset: i32, pulse_cap: i32, stereo: bool) i32 {
    const n2 = 2 * n - 1 - @intFromBool(stereo and n == 2);
    const qb: i32 = @min(@min(b - pulse_cap - (4 << 3), @divTrunc(b + n2 * offset, n2)), 8 << 3);
    if (qb < (1 << 3 >> 1)) return 1;
    const exp2 = tables.era_celt_qn_exp2[@intCast(qb & 0x7)];
    const qn = @divTrunc(exp2, @as(u16, 1) << @intCast(14 - (qb >> 3)));
    // qn 非负（u16 表值除以 2 的幂），(qn+1)>>1 与 @divTrunc(qn+1, 2) 等价
    return ((qn + 1) >> 1) * 2;
}

/// celt_bits2pulses：缓存二分查脉冲数
inline fn bits2pulsesIters(comptime n: usize, cache: []const u8, bits: i32) i32 {
    var low: i32 = 0;
    var high: i32 = @intCast(cache[0]);
    inline for (0..n) |_| {
        // low/high 恒非负（初始 [0, cache[0]]，只收敛不回退），>>1 与 @divTrunc(...,2) 等价
        const center = (low + high + 1) >> 1;
        if (cache[@intCast(center)] >= bits) {
            high = center;
        } else {
            low = center;
        }
    }
    const c0: i32 = if (low == 0) -1 else cache[@intCast(low)];
    const c1: i32 = cache[@intCast(high)];
    return if (bits - c0 <= c1 - bits) low else high;
}

/// bits2pulses 参考实现（二分查表），供 comptime 生成 LUT 与兜底使用
fn bits2pulsesSearch(cache: []const u8, bits_in: i32) i32 {
    const bits = bits_in - 1;
    const hi = cache[0];
    // 二分每轮把区间折半；hi+1 ≤ 2^n 时 n 轮后 low==high，之后固定不变，
    // 因此按上界取最少轮数与原固定 6 轮结果逐一等价（表内 hi ≤ 40，<=63 同 6 轮）
    if (hi <= 7) return bits2pulsesIters(3, cache, bits);
    if (hi <= 15) return bits2pulsesIters(4, cache, bits);
    if (hi <= 31) return bits2pulsesIters(5, cache, bits);
    return bits2pulsesIters(6, cache, bits);
}

/// cache 子表来源表长度（`era_celt_cache_bits`），用于由切片长度还原子表起点
const B2P_SRC_LEN = 392;

/// bits2pulses 查表版。
///
/// 结果只依赖 (cache 子表, bits_in)：对 `era_celt_cache_bits` 的 23 个子表起点
/// 离线枚举 bits_in 生成 LUT，语义与二分参考实现逐值一致。子表起点可由切片
/// 长度唯一还原（调用方恒传入 `era_celt_cache_bits[idx..]`，长度 = 392 - idx），
/// 故不必改调用签名；非子表切片回退参考实现。
const b2p = blk: {
    @setEvalBranchQuota(8_000_000);
    const src_tbl = tables.era_celt_cache_bits;
    const idx_tbl = tables.era_celt_cache_index;
    // 收集所有出现过的非负起点（去重）
    var starts_buf: [idx_tbl.len]u16 = undefined;
    var n_start: usize = 0;
    for (idx_tbl) |ci| {
        if (ci < 0) continue;
        const s: u16 = @intCast(ci);
        var dup = false;
        for (starts_buf[0..n_start]) |e| {
            if (e == s) {
                dup = true;
                break;
            }
        }
        if (!dup) {
            starts_buf[n_start] = s;
            n_start += 1;
        }
    }
    const starts = starts_buf[0..n_start];
    // 每子表 LUT 覆盖 bits ∈ [0, cap]，cap = cache[cache[0]] + 1
    var total: usize = 0;
    for (starts) |s| {
        total += @as(usize, src_tbl[s + src_tbl[s]]) + 2;
    }
    var lut: [total]u8 = undefined;
    var off: [B2P_SRC_LEN]u16 = @splat(0xFFFF);
    var cap_tbl: [B2P_SRC_LEN]u16 = @splat(0);
    var cur: usize = 0;
    for (starts) |s| {
        const sub = src_tbl[s..];
        const hi = sub[0];
        const cap: u16 = @as(u16, sub[hi]) + 1;
        off[s] = @intCast(cur);
        cap_tbl[s] = cap;
        for (0..@as(usize, cap) + 1) |b| {
            lut[cur + b] = @intCast(bits2pulsesSearch(sub, @intCast(b + 1)));
        }
        cur += @as(usize, cap) + 1;
    }
    break :blk .{ .off = off, .cap = cap_tbl, .lut = lut };
};

fn bits2pulses(cache: []const u8, bits_in: i32) i32 {
    if (cache.len <= B2P_SRC_LEN and cache.len > 0) {
        const start = B2P_SRC_LEN - cache.len;
        const off = b2p.off[start];
        if (off != 0xFFFF) {
            const bits = bits_in - 1;
            const cap: i32 = @intCast(b2p.cap[start]);
            const idx: usize = if (bits <= 0) 0 else @intCast(@min(bits, cap));
            return @as(i32, b2p.lut[@as(usize, off) + idx]);
        }
    }
    return bits2pulsesSearch(cache, bits_in);
}

/// celt_pulses2bits
inline fn pulses2bits(cache: []const u8, pulses: i32) i32 {
    if (pulses == 0) return 0;
    return @as(i32, cache[@intCast(pulses)]) + 1;
}

/// K ≥ N（lots of pulses）分支的冷路径实现：N 以**运行期**值参与表下标，
/// 因而逐位复现通用实现的读法（含 n ≥ 15 时 U(N,N) 落在表外、与通用路径
/// 完全相同的相邻行读法）。合法码流下 N ≥ 15 时该分支不可达（V(n,k) ≥ 2^32），
/// 单独特化只为 n ≤ 14 生成内联版本，其余走此不内联副本以省代码体积。
const BigPulsesOut = struct { K: u32, i: u32, norm: f32, yp: [*]i32 };

fn cwrsiBigPulses(N: u32, k_in: u32, i_in: u32, norm_in: f32, yp_in: [*]i32) BigPulsesOut {
    var K = k_in;
    var i = i_in;
    var norm = norm_in;
    var yp = yp_in;
    const p: u32 = u_by_n[K + 1][N]; // U(N, K+1)
    const s: u32 = if (i >= p) 0xFFFFFFFF else 0;
    i -%= p & s;
    const k0 = K;
    const q: u32 = u_by_n[N][N]; // U(N, N)
    var p2: u32 = undefined;
    if (q > i) {
        K = N;
        K -%= 1;
        p2 = u_by_n[N][K];
        while (p2 > i) {
            K -%= 1;
            p2 = u_by_n[N][K];
        }
    } else {
        while (K > N and u_by_n[K][N] > i) K -%= 1;
        p2 = u_by_n[K][N];
    }
    i -%= p2;
    const val: i32 = @bitCast((k0 -% K +% s) ^ s);
    const vf: f32 = @floatFromInt(val);
    norm += vf * vf;
    yp[0] = val;
    yp += 1;
    return .{ .K = K, .i = i, .norm = norm, .yp = yp };
}

/// celt_cwrsi 单步（N -> N-1）：拆成可内联函数以便外层成对展开循环，
/// 减少每轮 N 判界/跳转开销；逐轮语义与原 while (N > 2) 完全一致。
/// 表访问统一走转置布局 u_by_n[max][min]（省去原表的 offsets 间接查表）。
/// libopus float：yy=MAC16_16(yy,val,val)=yy+val·val（f32 顺序累加，非精确整数和）
///
/// `Nc` 非 null 时 N 为调用点 comptime 常量（行基址、N 递减都在编译期定死，
/// 见 `cwrsiKnown`）；为 null 时由 `Np` 承载（通用循环路径）。两条路径生成的
/// 每轮算术完全相同，仅寻址/记账方式不同。
inline fn cwrsiStep(comptime Nc: ?u32, Np: *u32, Kp: *u32, ip: *u32, normp: *f32, ypp: *[*]i32) void {
    const N: u32 = if (Nc) |c| c else Np.*;
    var K = Kp.*;
    var i = ip.*;
    var yp = ypp.*;
    if (K >= N) {
        if (Nc != null and N > PVQ_U_K_MAX) {
            // comptime N > 14：U(N,N) 不在表内，交给运行期下标副本
            const r = @call(.never_inline, cwrsiBigPulses, .{ N, K, i, normp.*, yp });
            K = r.K;
            i = r.i;
            normp.* = r.norm;
            yp = r.yp;
        } else {
            // Lots of pulses 情形：K ≥ N（min = N ≤ 14）
            const p: u32 = u_by_n[K + 1][N]; // U(N, K+1)
            const s: u32 = if (i >= p) 0xFFFFFFFF else 0;
            i -%= p & s;
            const k0 = K;
            const q: u32 = u_by_n[N][N]; // U(N, N)
            var p2: u32 = undefined;
            if (q > i) {
                // do { p = u_row[--K][N]; } while (p > i)：先减后判；
                // 固定行 N、K 递减，转置表中列连续
                K = N;
                K -%= 1;
                p2 = u_by_n[N][K];
                while (p2 > i) {
                    K -%= 1;
                    p2 = u_by_n[N][K];
                }
            } else {
                // q = U(N,N) ≤ i：K 递减到首次 U(N,K) ≤ i 即停，且不会降到 N 以下
                while (K > N and u_by_n[K][N] > i) K -%= 1;
                p2 = u_by_n[K][N];
            }
            i -%= p2;
            const val: i32 = @bitCast((k0 -% K +% s) ^ s);
            const vf: f32 = @floatFromInt(val);
            normp.* += vf * vf;
            yp[0] = val;
            yp += 1;
        }
    } else {
        // Lots of dimensions 情形：K < N（K ≤ 14），U(N,K)/U(N,K+1) 同行相邻
        const p: u32 = u_by_n[N][K];
        const q: u32 = u_by_n[N][K + 1];
        if (p <= i and i < q) {
            i -= p;
            yp[0] = 0;
            yp += 1;
        } else {
            const s: u32 = if (i >= q) 0xFFFFFFFF else 0;
            i -%= q & s;
            const k0 = K;
            K -%= 1;
            // K 递减查找：固定行 N，转置表中列连续
            var p2 = u_by_n[N][K];
            while (p2 > i) {
                K -%= 1;
                p2 = u_by_n[N][K];
            }
            i -%= p2;
            const val: i32 = @bitCast((k0 -% K +% s) ^ s);
            const vf: f32 = @floatFromInt(val);
            normp.* += vf * vf;
            yp[0] = val;
            yp += 1;
        }
    }
    if (Nc == null) Np.* = N - 1;
    Kp.* = K;
    ip.* = i;
    ypp.* = yp;
}

/// cwrsi 尾部两步（N == 2 与 N == 1），语义与原实现逐位一致。
inline fn cwrsiTail(Kp: *u32, ip: *u32, normp: *f32, ypp: *[*]i32) void {
    var K = Kp.*;
    var i = ip.*;
    var yp = ypp.*;
    {
        const p: u32 = 2 * K + 1;
        const s2: u32 = if (i >= p) 0xFFFFFFFF else 0;
        i -%= p & s2;
        const k0 = K;
        K = @divTrunc(i + 1, 2);
        if (K != 0) i -%= 2 * K - 1;
        const val: i32 = @bitCast((k0 -% K +% s2) ^ s2);
        const vf: f32 = @floatFromInt(val);
        normp.* += vf * vf;
        yp[0] = val;
        yp += 1;
    }
    {
        const s = 0 -% i;
        const val: i32 = @bitCast((K +% s) ^ s);
        const vf: f32 = @floatFromInt(val);
        normp.* += vf * vf;
        yp[0] = val;
    }
    ypp.* = yp;
}

/// cwrsi：N 为编译期常量的特化版本。
///
/// 实测 CELT 带长 N 只落在少数几个值上（8/12/16/18/24 合计覆盖约 97.8% 的
/// PVQ 解码调用，其余为 4/6/9/11/22/32/36/44/88 等长尾），把 N 变成 comptime
/// 后：每步的行基址是编译期常量、N 递减与循环计数消失，`N > 4` 循环整段展开
/// 为直线代码。每步的整数/浮点运算序列与通用路径逐条相同（仅寻址与记账方式
/// 不同），故输出逐位一致。
fn cwrsiKnown(comptime n: u32, k_in: u32, i_in: u32, y: []i32) f32 {
    var np: u32 = 0; // 特化路径不使用（N 为 comptime）
    var K = k_in;
    var i = i_in;
    var norm: f32 = 0.0;
    var yp: [*]i32 = y.ptr;
    inline for (0..n - 2) |s| {
        cwrsiStep(n - @as(u32, @intCast(s)), &np, &K, &i, &norm, &yp);
    }
    cwrsiTail(&K, &i, &norm, &yp);
    return norm;
}

/// celt_cwrsi：PVQ 索引 → 脉冲向量 y[N]，返回 f32 norm
fn cwrsi(n_in: u32, k_in: u32, i_in: u32, y: []i32) f32 {
    switch (n_in) {
        8 => return cwrsiKnown(8, k_in, i_in, y),
        12 => return cwrsiKnown(12, k_in, i_in, y),
        16 => return cwrsiKnown(16, k_in, i_in, y),
        18 => return cwrsiKnown(18, k_in, i_in, y),
        24 => return cwrsiKnown(24, k_in, i_in, y),
        else => {},
    }
    var N = n_in;
    var K = k_in;
    var i = i_in;
    var norm: f32 = 0.0;
    var yp: [*]i32 = y.ptr;

    // 成对展开 N 循环，摊薄每轮比较/跳转开销；语义逐轮同原 while (N > 2)
    while (N > 4) {
        cwrsiStep(null, &N, &K, &i, &norm, &yp);
        cwrsiStep(null, &N, &K, &i, &norm, &yp);
    }
    while (N > 2) {
        cwrsiStep(null, &N, &K, &i, &norm, &yp);
    }
    cwrsiTail(&K, &i, &norm, &yp);
    return norm;
}

/// celt_haar1
fn haar1(x: []f32, n0: usize, stride: usize) void {
    const n0h = n0 >> 1;
    // libopus：tmp1 = QCONST32(.70710678f,31)*X[a]; tmp2 = 同*X[b];
    // X[a]=tmp1+tmp2; X[b]=tmp1-tmp2（f32 乘后加减，非先和后乘）
    const s: f32 = 0.70710678;
    // 常见情形 stride==1（时域分块）：去掉内层循环与逐元素乘法寻址，按对推进指针
    if (stride == 1) {
        var p: [*]f32 = x.ptr;
        for (0..n0h) |_| {
            const tmp1 = s * p[0];
            const tmp2 = s * p[1];
            p[0] = tmp1 + tmp2;
            p[1] = tmp1 - tmp2;
            p += 2;
        }
        return;
    }
    // 一般情形：两行基准指针随 i 推进，内层用递增下标（运算顺序不变）
    var row: usize = 0;
    for (0..n0h) |_| {
        const pa: [*]f32 = x.ptr + row;
        const pb: [*]f32 = x.ptr + row + stride;
        for (0..stride) |j| {
            const tmp1 = s * pa[j];
            const tmp2 = s * pb[j];
            pa[j] = tmp1 + tmp2;
            pb[j] = tmp1 - tmp2;
        }
        row += 2 * stride;
    }
}

/// celt_exp_rotation_impl
fn expRotationImpl(x: []f32, len: usize, stride: usize, c: f32, s: f32) void {
    // 正向旋转（i ∈ [0, len-stride)）：指针递增代替逐次下标/边界检查，
    // 边界表达式保持原样（含回绕语义）
    const lim = len - stride + 1;
    var p: [*]f32 = x.ptr;
    var i: usize = 0;
    while (i + 1 < lim) : (i += 1) {
        const x1 = p[0];
        const x2 = p[stride];
        p[stride] = c * x2 + s * x1;
        p[0] = c * x1 - s * x2;
        p += 1;
    }
    // 参考语义：Xptr = &X[len-2*stride-1]；len < 2*stride+1 时该循环为空
    // （C 仅计算指针，循环不执行），此处用 i64 避免 usize 下溢
    const back0: i64 = @as(i64, @intCast(len)) - 2 * @as(i64, @intCast(stride)) - 1;
    if (back0 < 0) return;
    // 反向旋转（b = back0..0）：指针递减，逐对运算顺序与正向一致
    var q: [*]f32 = x.ptr + @as(usize, @intCast(back0));
    var b: usize = @as(usize, @intCast(back0));
    while (true) {
        const x1 = q[0];
        const x2 = q[stride];
        q[stride] = c * x2 + s * x1;
        q[0] = c * x1 - s * x2;
        if (b == 0) break;
        b -= 1;
        q -= 1;
    }
}

/// celt_exp_rotation（解码路径）
fn expRotation(x: []f32, len: usize, stride: usize, k: u32, spread: u8) void {
    if (2 * k >= len or spread == 0) return;
    const denom: i32 = @as(i32, @intCast(len)) + (20 - 5 * @as(i32, @intCast(spread))) * @as(i32, @intCast(k));
    // libopus float：
    //   gain = (opus_val32)(Q15_ONE*len) / (opus_val32)(len+factor*K)  → f32 除法
    //   theta = HALF16(MULT16_16_Q15(gain,gain)) = 0.5f*(gain*gain)    → f32
    //   c = celt_cos_norm(theta) = (float)cos((0.5f*PI)*theta)         → double cos
    //   s = celt_cos_norm(Q15ONE-theta) = (float)cos((0.5f*PI)*(1.0f-theta))
    const gain: f32 = @as(f32, @floatFromInt(len)) / @as(f32, @floatFromInt(denom));
    const theta: f32 = 0.5 * gain * gain;
    const pi_half: f64 = 1.57079632679489661923;
    const c: f32 = @floatCast(@cos(pi_half * @as(f64, theta)));
    const s: f32 = @floatCast(@cos(pi_half * @as(f64, 1.0 - theta)));
    var stride2: usize = 0;
    if (len >= stride << 3) {
        while ((stride2 * stride2 + stride2) * stride + (stride >> 2) < len) stride2 += 1;
    }
    const l = len / stride;
    var i: usize = 0;
    while (i < stride) : (i += 1) {
        if (stride2 != 0) expRotationImpl(x[i * l ..][0..l], l, stride2, s, c);
        expRotationImpl(x[i * l ..][0..l], l, 1, c, s);
    }
}

/// celt_interleave_hadamard
fn interleaveHadamard(tmp: []f32, x: []f32, n0: usize, stride: usize, hadamard: bool) void {
    const order = if (hadamard) tables.era_celt_hadamard_order[stride - 2 ..] else tables.era_celt_hadamard_order[30 .. 30 + stride];
    for (0..stride) |i| {
        // 行首指针外提：目标按 j 连续写，源按 stride 步进
        const dp: [*]f32 = tmp.ptr + order[i] * n0;
        var sp: [*]const f32 = x.ptr + i;
        for (0..n0) |j| {
            dp[j] = sp[0];
            sp += stride;
        }
    }
    @memcpy(x[0 .. n0 * stride], tmp[0 .. n0 * stride]);
}

/// celt_deinterleave_hadamard
fn deinterleaveHadamard(tmp: []f32, x: []f32, n0: usize, stride: usize, hadamard: bool) void {
    const order = if (hadamard) tables.era_celt_hadamard_order[stride - 2 ..] else tables.era_celt_hadamard_order[30 .. 30 + stride];
    for (0..stride) |i| {
        // 行首指针外提：源按 j 连续读，目标按 stride 步进
        var sp: [*]const f32 = x.ptr + order[i] * n0;
        var dp: [*]f32 = tmp.ptr + i;
        for (0..n0) |_| {
            dp[0] = sp[0];
            sp += 1;
            dp += stride;
        }
    }
    @memcpy(x[0 .. n0 * stride], tmp[0 .. n0 * stride]);
}

/// celt_stereo_merge
fn stereoMerge(x: []f32, y: []f32, mid_in: f32, n: usize) void {
    var xp: f32 = 0;
    var side: f32 = 0;
    // 累加顺序不变（逐元素 f32 顺序累加），仅用指针避免重复下标边界检查
    const xp_ptr: [*]const f32 = x.ptr;
    const yp_ptr: [*]const f32 = y.ptr;
    for (0..n) |i| {
        xp += xp_ptr[i] * yp_ptr[i];
        side += yp_ptr[i] * yp_ptr[i];
    }
    const mid = mid_in;
    xp *= mid;
    const e0 = mid * mid + side - 2 * xp;
    const e1 = mid * mid + side + 2 * xp;
    if (e0 < 6e-4 or e1 < 6e-4) {
        @memcpy(y[0..n], x[0..n]);
        return;
    }
    const g0: f32 = 1.0 / @sqrt(e0);
    const g1: f32 = 1.0 / @sqrt(e1);
    const vmid: opus_vec.V8 = @splat(mid);
    const vg0: opus_vec.V8 = @splat(g0);
    const vg1: opus_vec.V8 = @splat(g1);
    var i: usize = 0;
    while (i + 8 <= n) : (i += 8) {
        const xv = opus_vec.load8(x.ptr + i);
        const yv = opus_vec.load8(y.ptr + i);
        const v0 = vmid * xv;
        opus_vec.store8(x.ptr + i, vg0 * (v0 - yv));
        opus_vec.store8(y.ptr + i, vg1 * (v0 + yv));
    }
    while (i < n) : (i += 1) {
        const v0 = mid * xp_ptr[i];
        const v1 = yp_ptr[i];
        x[i] = g0 * (v0 - v1);
        y[i] = g1 * (v0 + v1);
    }
}

/// celt_extract_collapse_mask
fn extractCollapseMask(y: []const i32, n: usize, b: usize) u32 {
    var collapse_mask: u32 = 0;
    if (b <= 1) return 1;
    const n0 = n / b;
    // 每一块只置同一 bit：块内先做位或归约（全 0 才为 0），每块仅判一次
    var yp: [*]const i32 = y.ptr;
    var bit: u32 = 1;
    for (0..b) |_| {
        var acc: i32 = 0;
        for (0..n0) |_| {
            acc |= yp[0];
            yp += 1;
        }
        if (acc != 0) collapse_mask |= bit;
        bit <<= 1;
    }
    return collapse_mask;
}

/// celt_decode_pulses：均匀区间解码 PVQ 索引 → 脉冲向量（norm 为 f32 顺序累加）
fn decodePulses(rc: *Rc, y: []i32, n: u32, k: u32) f32 {
    const idx = rc.decUint(v(n, k));
    return cwrsi(n, k, idx, y);
}

/// celt_alg_unquant
fn algUnquant(rc: *Rc, x: []f32, n: usize, k: u32, spread: u8, blocks: u32, gain: f32, pvq_scratch: *[256]i32) u32 {
    const norm = decodePulses(rc, pvq_scratch[0..n], @intCast(n), k);
    // libopus：g = MULT32_32_Q31(celt_rsqrt_norm32(Ryy), gain) = (1/sqrt(Ryy))*gain
    const g = (1.0 / @sqrt(norm)) * gain;
    opus_vec.intToFloatScale(pvq_scratch[0..n], x[0..n], g);
    expRotation(x, n, blocks, k, spread);
    return extractCollapseMask(pvq_scratch[0..n], n, @intCast(blocks));
}

/// 归一化（celt_renormalize_vector）
fn renormalizeVector(x: []f32, gain: f32) void {
    var s: f32 = 0;
    for (x) |vv| s += vv * vv;
    const e = 1e-15 + s;
    const g = (1.0 / @sqrt(e)) * gain;
    opus_vec.scaleInPlace(x, g);
}

pub const Pvq = struct {
    qcoeff: [256]i32 = undefined,
    hadamard_tmp: [256]f32 = undefined,
    lowband_scratch: [8 * 22]f32 = undefined,
    norm: [2 * 8 * 100]f32 = undefined,
};

/// 主 quant_band（解码路径，quant=0）。返回 collapse mask。
pub fn quantBand(
    pvq: *Pvq,
    f: *CeltFrame,
    rc: *Rc,
    band: usize,
    x_in: []f32,
    y_in: ?[]f32,
    n_in: usize,
    b_in: i32,
    blocks_in: u32,
    lowband_in: ?[]const f32,
    duration_in: i32,
    lowband_out: ?[]f32,
    level_in: i32,
    gain_in: f32,
    fill_in: u32,
) u32 {
    var n = n_in;
    var b = b_in;
    var x = x_in;
    var y = y_in orelse x_in[n..][0..0]; // mono：无 Y
    const stereo = y_in != null;
    var blocks = blocks_in;
    var duration = duration_in;
    const level = level_in;
    const gain = gain_in;
    var fill = fill_in;
    var lowband = lowband_in;

    var imid: i32 = 0;
    var iside: i32 = 0;
    var mid: f32 = 0;
    var side: f32 = 0;
    const n0 = n;
    // blocks 恒为 2 的幂且常见为 1：单块时省去整除（div 延迟高）
    var n_b = if (blocks == 1) n else n / blocks;
    var n_b0 = n_b;
    var b0 = blocks;
    var time_divide: usize = 0;
    var recombine: usize = 0;
    var inv: bool = false;
    const longblocks = b0 == 1;
    var cm: u32 = 0;

    if (n == 1) {
        var xp = x;
        for (0..@as(usize, 1) + @intFromBool(stereo)) |_| {
            var sign: i32 = 0;
            if (f.remaining2 >= 1 << 3) {
                sign = @intCast(rc.getRaw(1));
                f.remaining2 -= 1 << 3;
            }
            xp[0] = 1.0 - 2.0 * @as(f32, @floatFromInt(sign));
            if (stereo) xp = y;
        }
        if (lowband_out) |lo| lo[0] = x[0];
        return 1;
    }

    // 时/频域变换（mono 且 level==0）
    if (!stereo and level == 0) {
        const tf_change = f.tf_change[band];
        // tf_change==0 且单块时下面整段变换为恒等（recombine/time_divide 均为 0），直接跳过
        if (tf_change != 0 or blocks != 1) {
            if (tf_change > 0) recombine = @intCast(tf_change);
            if (lowband != null and (recombine != 0 or ((n_b & 1) == 0 and tf_change < 0) or b0 > 1)) {
                // 整段复制低带谱（块拷贝语义与原逐元素循环一致）
                const lb = lowband.?;
                @memcpy(pvq.lowband_scratch[0..n], lb[0..n]);
                lowband = pvq.lowband_scratch[0..n];
            }
            var k: usize = 0;
            while (k < recombine) : (k += 1) {
                const ksh: u6 = @intCast(k);
                if (lowband) |lb| haar1(@constCast(lb), n >> ksh, @as(usize, 1) << ksh);
                fill = @as(u32, tables.era_celt_bit_interleave[fill & 0xF]) |
                    (@as(u32, tables.era_celt_bit_interleave[fill >> 4]) << 2);
            }
            blocks >>= @intCast(recombine);
            n_b <<= @intCast(recombine);

            var tf = tf_change;
            while ((n_b & 1) == 0 and tf < 0) {
                if (lowband) |lb| haar1(@constCast(lb), n_b, blocks);
                fill |= fill << @as(u5, @intCast(blocks));
                blocks <<= 1;
                n_b >>= 1;
                time_divide += 1;
                tf += 1;
            }
            b0 = blocks;
            n_b0 = n_b;
            if (b0 > 1) {
                interleaveHadamard(pvq.hadamard_tmp[0..256], x, n_b >> @intCast(recombine), b0 << @intCast(recombine), longblocks);
                if (lowband) |lb| interleaveHadamard(pvq.hadamard_tmp[0..256], @constCast(lb), n_b >> @intCast(recombine), b0 << @intCast(recombine), longblocks);
            }
        }
    }

    // 拆分决策（mono）
    // 参考语义：cache 无条件指向表（duration ≥ 0 时 index 恒有效；
    // duration=-1 且 band<8 时 index=-1，参考实现读取表前字节，此处空切片兜底
    // 且拆分条件不满足，与参考行为一致）
    // 参考语义：cache 无条件指向表（duration ∈ -1..3 时 (duration+1)*21+band ≤ 104
    // 恒在表内；值为 -1 时参考实现读取表前字节，此处空切片兜底且拆分条件不满足）
    var cache: []const u8 = &.{};
    const cache_idx = tables.era_celt_cache_index[@as(usize, @intCast(duration + 1)) * CELT_MAX_BANDS + band];
    if (cache_idx >= 0) cache = tables.era_celt_cache_bits[@intCast(cache_idx)..];
    var split = stereo;
    if (!stereo and duration >= 0 and n > 2 and cache.len > 0 and b > @as(i32, @intCast(cache[cache[0]])) + 12) {
        n >>= 1;
        y = x[n..];
        split = true;
        duration -= 1;
        if (blocks == 1) fill = (fill & 1) | (fill << 1);
        blocks = (blocks + 1) >> 1;
    }

    if (split) {
        // θ 解码
        const pulse_cap = @as(i32, tables.era_celt_log_freq_range[band]) + duration * 8;
        const offset = (pulse_cap >> 1) - (if (stereo and n == 2) @as(i32, CELT_QTHETA_OFFSET_TWOPHASE) else CELT_QTHETA_OFFSET);
        const qn: i32 = if (stereo and band >= f.intensity_stereo) 1 else computeQn(@intCast(n), b, offset, pulse_cap, stereo);
        const tell = rc.tellFrac();
        var itheta: i32 = 0;
        if (qn != 1) {
            if (stereo and n > 2) {
                itheta = @intCast(rc.decUintStep(@intCast(@divTrunc(qn, 2))));
            } else if (stereo or b0 > 1) {
                itheta = @intCast(rc.decUint(@intCast(qn + 1)));
            } else {
                itheta = @intCast(rc.decUintTri(qn));
            }
            itheta = @divTrunc(itheta * 16384, qn);
        } else if (stereo) {
            inv = (b > 2 << 3 and f.remaining2 > 2 << 3);
            if (inv) {
                inv = rc.decLog(2) != 0;
            }
            inv = inv and f.apply_phase_inv != 0;
            itheta = 0;
        }
        const qalloc = rc.tellFrac() - tell;
        b -= @intCast(qalloc);

        // imid / iside / delta
        var delta: i32 = 0;
        if (itheta == 0) {
            imid = 32767;
            iside = 0;
            fill &= (@as(u32, 1) << @intCast(blocks)) - 1;
            delta = -16384;
        } else if (itheta == 16384) {
            imid = 0;
            iside = 32767;
            fill &= ((@as(u32, 1) << @intCast(blocks)) - 1) << @intCast(blocks);
            delta = 16384;
        } else {
            imid = celtCos(itheta);
            iside = celtCos(16384 - itheta);
            delta = roundMul16((@as(i32, @intCast(n)) - 1) << 7, celtLog2tan(iside, imid));
        }
        mid = @as(f32, @floatFromInt(imid)) / 32768.0;
        side = @as(f32, @floatFromInt(iside)) / 32768.0;

        if (n == 2 and stereo) {
            // N==2 正交 mid/side 特例
            var mbits = b;
            const sbits: i32 = if (itheta != 0 and itheta != 16384) 1 << 3 else 0;
            mbits -= sbits;
            const c = itheta > 8192;
            f.remaining2 -= @intCast(qalloc + @as(u32, @intCast(sbits)));
            var x2: []f32 = undefined;
            var y2: []f32 = undefined;
            if (c) {
                x2 = y;
                y2 = x;
            } else {
                x2 = x;
                y2 = y;
            }
            var sign: i32 = 0;
            if (sbits != 0) sign = @intCast(rc.getRaw(1));
            sign = 1 - 2 * sign;
            cm = quantBand(pvq, f, rc, band, x2, null, n, mbits, blocks, lowband, duration, lowband_out, level, gain, fill_in);
            y2[0] = -@as(f32, @floatFromInt(sign)) * x2[1];
            y2[1] = @as(f32, @floatFromInt(sign)) * x2[0];
            x[0] *= mid;
            x[1] *= mid;
            y[0] *= side;
            y[1] *= side;
            const tmp0 = x[0];
            x[0] = tmp0 - y[0];
            y[0] = tmp0 + y[0];
            const tmp1 = x[1];
            x[1] = tmp1 - y[1];
            y[1] = tmp1 + y[1];
        } else {
            // 常规拆分
            var next_lowband2: ?[]f32 = null;
            var next_lowband_out1: ?[]f32 = null;
            var next_level = level;
            var rebalance: i32 = 0;

            if (b0 > 1 and !stereo and (itheta & 0x3fff) != 0) {
                if (itheta > 8192) {
                    delta -= delta >> @intCast(4 - duration);
                } else {
                    delta = @min(0, delta + @as(i32, @intCast(n << 3 >> @intCast(5 - duration))));
                }
            }
            var mbits: i32 = @max(@min(@divTrunc(b - delta, 2), b), 0);
            var sbits: i32 = b - mbits;
            f.remaining2 -= @intCast(qalloc);

            if (lowband != null and !stereo) next_lowband2 = @constCast(lowband.?[n..]);
            if (stereo) next_lowband_out1 = lowband_out else next_level = level + 1;

            rebalance = f.remaining2;
            const sh0: u32 = @bitCast(@as(i32, @intCast(b0 >> 1)) & (@as(i32, @intFromBool(stereo)) - 1));
            if (mbits >= sbits) {
                cm = quantBand(pvq, f, rc, band, x, null, n, mbits, blocks, lowband, duration, next_lowband_out1, next_level, if (stereo) 1.0 else gain * mid, fill);
                rebalance = mbits - (rebalance - f.remaining2);
                if (rebalance > 3 << 3 and itheta != 0) sbits += rebalance - (3 << 3);
                const cmt = quantBand(pvq, f, rc, band, y, null, n, sbits, blocks, next_lowband2, duration, null, next_level, gain * side, fill >> @as(u5, @intCast(blocks)));
                cm |= cmt << @as(u5, @intCast(sh0));
            } else {
                cm = quantBand(pvq, f, rc, band, y, null, n, sbits, blocks, next_lowband2, duration, null, next_level, gain * side, fill >> @as(u5, @intCast(blocks)));
                cm <<= @as(u5, @intCast(sh0));
                rebalance = sbits - (rebalance - f.remaining2);
                if (rebalance > 3 << 3 and itheta != 16384) mbits += rebalance - (3 << 3);
                cm |= quantBand(pvq, f, rc, band, x, null, n, mbits, blocks, lowband, duration, next_lowband_out1, next_level, if (stereo) 1.0 else gain * mid, fill);
            }
        }
    } else {
        // 无拆分 mono：剩余位预算在局部变量上迭代，末尾一次写回
        var q = bits2pulses(cache, b);
        var curr_bits = pulses2bits(cache, q);
        var r2 = f.remaining2 - curr_bits;
        while (r2 < 0 and q > 0) {
            q -= 1;
            curr_bits = pulses2bits(cache, q);
            r2 = f.remaining2 - curr_bits;
        }
        f.remaining2 = r2;
        if (q != 0) {
            const k_eff: u32 = if (q < 8)
                @intCast(q)
            else
                @as(u32, @intCast((8 + (q & 7)))) << @intCast((q >> 3) - 1);
            cm = algUnquant(rc, x, n, k_eff, f.spread, blocks, gain, &pvq.qcoeff);
        } else {
            const cm_mask = (@as(u32, 1) << @intCast(blocks)) - 1;
            fill &= cm_mask;
            if (fill != 0) {
                // RNG 状态提到局部（与 celtRng 同为 LCG 递推，序列逐值一致），
                // 避免每样本经 f.seed 做内存读改写（x[i] 写入无法证明不与 f.seed 别名）
                if (lowband == null) {
                    // Noise
                    var seed = f.seed;
                    for (0..n) |i| {
                        seed = 1664525 *% seed +% 1013904223;
                        x[i] = @floatFromInt(@as(i32, @bitCast(seed)) >> 20);
                    }
                    f.seed = seed;
                    cm = cm_mask;
                } else {
                    // Folded spectrum：±1/256 的符号直接拼入 f32 位型（低位符号位为反选），
                    // 消除逐样本不可预测分支；结果与原 if/else 位级一致
                    const lb = lowband.?;
                    const pos_step: u32 = @bitCast(@as(f32, 1.0 / 256.0));
                    var seed = f.seed;
                    for (0..n) |i| {
                        seed = 1664525 *% seed +% 1013904223;
                        const sgn: u32 = ((seed & 0x8000) ^ 0x8000) << 16;
                        x[i] = lb[i] + @as(f32, @bitCast(sgn | pos_step));
                    }
                    f.seed = seed;
                    cm = fill;
                }
                renormalizeVector(x[0..n], gain);
            } else {
                @memset(x[0..n], 0);
            }
        }
    }

    // 尾部
    if (stereo) {
        if (n > 2) stereoMerge(x, y, mid, n);
        if (inv) {
            // 逐元素乘 -1（位级翻转符号），指针遍历免重复边界检查
            const yp: [*]f32 = y.ptr;
            for (0..n) |i| yp[i] *= -1.0;
        }
    } else if (level == 0) {
        if (b0 > 1) deinterleaveHadamard(pvq.hadamard_tmp[0..256], x, n_b >> @intCast(recombine), b0 << @intCast(recombine), longblocks);
        n_b = n_b0;
        blocks = b0;
        var k: usize = 0;
        while (k < time_divide) : (k += 1) {
            blocks >>= 1;
            n_b <<= 1;
            cm |= cm >> @as(u5, @intCast(blocks));
            haar1(x, n_b, blocks);
        }
        k = 0;
        while (k < recombine) : (k += 1) {
            cm = @as(u32, tables.era_celt_bit_deinterleave[@intCast(cm & 0xF)]) |
                (@as(u32, tables.era_celt_bit_deinterleave[cm >> 4 & 0xF]) << 2) |
                (@as(u32, tables.era_celt_bit_deinterleave[cm >> 8 & 0xF]) << 4) |
                (@as(u32, tables.era_celt_bit_deinterleave[cm >> 12 & 0xF]) << 6);
            const ksh: u6 = @intCast(k);
            haar1(x, n0 >> ksh, @as(usize, 1) << ksh);
        }
        blocks <<= @intCast(recombine);
        if (lowband_out) |lo| {
            const s: f32 = @floatCast(@sqrt(@as(f64, @floatFromInt(n0))));
            opus_vec.scaleCopy(lo[0..n0], x[0..n0], s);
        }
        cm &= (@as(u32, 1) << @intCast(blocks)) - 1;
    }
    return cm;
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

test "pvq: U(N,K) recurrence check (table consistency)" {
    // U(n,k) = U(n,k-1) + U(n-1,k-1) + U(n-1,k)
    for (1..14) |n| {
        for (@as(usize, n)..13) |k| {
            const lhs = u(n, k);
            const rhs = u(n, k - 1) + u(n - 1, k - 1) + u(n - 1, k);
            try testing.expectEqual(rhs, lhs);
        }
    }
}

test "pvq: celt_cos fixed-point values" {
    try testing.expectEqual(@as(i32, 32768), celtCos(0)); // cos 0
    try testing.expectEqual(@as(i32, 23171), celtCos(8192)); // cos(pi/4)·32768
    try testing.expectEqual(@as(i32, 0), celtCos(16384)); // cos(pi/2)
    try testing.expectEqual(@as(i32, 32768), celtCos(16384 - 16384)); // cos 0
}

test "pvq: cwrsi index decode round trip (small scale)" {
    // 对 N=3, K=2：V(3,2)=U(3,2)+U(3,3)=25+13=38 个向量
    const N: u32 = 3;
    const K: u32 = 2;
    const total = v(N, K);
    var seen: [38][3]i32 = undefined;
    for (0..total) |i| {
        var y: [4]i32 = undefined;
        _ = cwrsi(N, K, @intCast(i), &y);
        // 校验 L1 范数 = K
        var sum: u32 = 0;
        for (0..N) |j| sum += @intCast(@abs(y[j]));
        try testing.expectEqual(K, sum);
        // 唯一性：与所有已解码向量比较
        for (0..i) |p| {
            var same = true;
            for (0..N) |j| {
                if (seen[p][j] != y[j]) {
                    same = false;
                    break;
                }
            }
            try testing.expect(!same);
        }
        for (0..N) |j| seen[i][j] = y[j];
    }
}

test "pvq: transposed table u_by_n matches u(n,k) entry by entry" {
    const offs = tables.era_celt_pvq_u_row_offsets;
    const src_len = tables.celt_pvq_u.len;
    for (0..PVQ_U_K_MAX + 1) |mn| {
        const last_idx = if (mn + 1 < offs.len) offs[mn + 1] + mn else src_len - 1;
        const max_mx = @min(last_idx - offs[mn], PVQ_U_N_MAX);
        for (mn..max_mx + 1) |mx| {
            // u_by_n[max][min]
            try testing.expectEqual(u(mn, mx), u_by_n[mx][mn]);
        }
    }
}

test "pvq: bits2pulses table matches the bisection reference (every subtable x bit range)" {
    const src = tables.era_celt_cache_bits;
    const idx = tables.era_celt_cache_index;
    for (idx) |ci| {
        if (ci < 0) continue;
        const sub = src[@intCast(ci)..];
        // 覆盖负数/0、LUT 全域、以及超出上限的大 bits
        for (0..400) |b| {
            const bits_in: i32 = @as(i32, @intCast(b)) - 2;
            try testing.expectEqual(bits2pulsesSearch(sub, bits_in), bits2pulses(sub, bits_in));
        }
    }
}
