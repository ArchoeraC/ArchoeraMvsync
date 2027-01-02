// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

const t = @import("tables.zig");

pub const BitAllocParams = struct {
    sr_code: i32 = 0,
    sr_shift: i32 = 0,
    slow_decay: i32 = 0,
    fast_decay: i32 = 0,
    slow_gain: i32 = 0,
    db_per_bit: i32 = 0,
    floor: i32 = 0,
    cpl_fast_leak: i32 = 0,
    cpl_slow_leak: i32 = 0,
};

fn max(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return if (a > b) a else b;
}
fn min(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return if (a < b) a else b;
}

inline fn calcLowcomp1(a: i32, b0: i32, b1: i32, c: i32) i32 {
    var na = a;
    if ((b0 + 256) == b1) {
        na = c;
    } else if (b0 > b1) {
        na = max(na - 64, 0);
    }
    return na;
}

inline fn calcLowcomp(a: i32, b0: i32, b1: i32, bin: i32) i32 {
    if (bin < 7) {
        return calcLowcomp1(a, b0, b1, 384);
    } else if (bin < 20) {
        return calcLowcomp1(a, b0, b1, 320);
    } else {
        return max(a - 128, 0);
    }
}

/// 指数（i8 位模式）→ PSD 值 3072 - exp*128：i8 全域都落在 i16 内
/// （-13184..19456），查表取代每 bin 的「符号扩展 + 左移 7 + 减法」。
const psd_val_tab: [256]i16 = blk: {
    var tab: [256]i16 = undefined;
    for (0..256) |i| {
        const e: i32 = @as(i8, @bitCast(@as(u8, @intCast(i))));
        tab[i] = @intCast(3072 - (e << 7));
    }
    break :blk tab;
};

/// log 加法索引的上界：把 log_add_tab 从 256 项扩到「实际可达的最大索引 + 1」，
/// 使带内积分不再需要每 bin 一次 `min(adr, 255)`（省 2 条指令/bin）。
/// 可达范围的推导（comptime 求解，见下）：
///   · psd 只由 psd_val_tab 写入 3072 - exp<<7（exp 为 i8）→ [-13184, 19456]；
///   · 带内积分 v_{n+1} = max(v_n, p) + log_add[|v_n - p| >> 1]，只会抬高 v，
///     最坏情况取 p = 19456 迭代到不动点得 v_max；
///   · 索引 = (max(v,p) - min(v,p)) >> 1 <= (v_max - (-13184)) >> 1。
const log_add_ext_len: usize = blk: {
    const psd_max: i32 = 3072 + 128 * 128; // exp = -128 → 19456
    const psd_min: i32 = 3072 - 127 * 128; // exp = 127  → -13184
    var v: i32 = psd_max;
    var steps: usize = 0;
    var converged = false;
    while (steps <= t.AC3_MAX_COEFS) : (steps += 1) {
        const d: i32 = v - psd_max; // 0 及以上的最坏「两值差」
        const adr: usize = @intCast(@min(d >> 1, 255));
        const nv: i32 = v + @as(i32, t.log_add_tab[adr]);
        if (nv <= v) {
            converged = true;
            break;
        }
        v = nv;
    }
    // 不动点必须在一个块的最大 bin 数内收敛，否则下标上界不成立
    if (!converged) @compileError("log_add_ext_len: integral fixed point did not converge within AC3_MAX_COEFS steps");
    break :blk @intCast(((v - psd_min) >> 1) + 1);
};

/// log_add_tab 的扩表：索引 >= 255 的部分全部取 log_add_tab[255]，
/// 与原 `min(adr, 255)` 的钳位语义逐值一致，使带内积分每 bin 省掉一次钳位。
const log_add_ext: [log_add_ext_len]u8 = blk: {
    @setEvalBranchQuota(log_add_ext_len * 4);
    var a: [log_add_ext_len]u8 = undefined;
    for (0..log_add_ext_len) |i| a[i] = t.log_add_tab[@min(i, 255)];
    break :blk a;
};

/// 指数 → PSD + PSD 积分
pub fn bitAllocCalcPsd(exp: *const [t.AC3_MAX_COEFS]i8, start: usize, end: usize, psd: *[t.AC3_MAX_COEFS]i16, band_psd: *[t.AC3_CRITICAL_BANDS]i16) void {
    // 空区间无有效 bin；原实现只会回写一个陈旧值，且无消费方
    if (start >= end) return;

    const log_add: [*]const u8 = &log_add_ext;

    // 指数映射与带内积分合并成一趟：psd 照常落盘（后续 bap / 尾数解包要用），
    // 但积分直接消费刚算出的值，省掉原先整趟回读 psd 的循环。
    var bin: usize = start;
    var band: usize = t.bin_to_band_tab[start];
    // 前 28 个临界带（band_start_tab[0..29) = 0..28，逐 1 递增）各只有 1 个 bin、
    // 无带内积分，且 band_psd 与 psd 同值：逐 bin 直写，省掉这些带上的
    // 「带循环 + 带首 bin 特判」固定开销（它们占了近六成带数）。
    // 该区段内 bin_to_band_tab[bin] == bin，故用一个上界 min(end, 28) 取代
    // 「bin<end 且 band<28」两套条件，循环尾从 7 条指令降到 3 条。
    if (start < 28) {
        band = start;
        const lim: usize = @min(end, 28);
        while (bin < lim) : (bin += 1) {
            const p: i32 = psd_val_tab[@as(u8, @bitCast(exp[bin]))];
            psd[bin] = @intCast(p);
            band_psd[bin] = @intCast(p);
        }
        if (bin >= end) return;
        band = bin;
    }
    var v: i32 = psd_val_tab[@as(u8, @bitCast(exp[bin]))];
    psd[bin] = @intCast(v);
    bin += 1;
    while (true) {
        const band_end: usize = min(@as(usize, t.band_start_tab[band + 1]), end);
        if (bin < band_end) {
            for (exp[bin..band_end], psd[bin..band_end]) |e, *out| {
                const p: i32 = psd_val_tab[@as(u8, @bitCast(e))];
                out.* = @intCast(p);
                const mx: i32 = max(v, p);
                // 原式 mx - ((v + p + 1) >> 1) 在整数上等价于 (mx - min(v, p)) >> 1；
                // 索引上界已由 log_add_ext_len 的推导覆盖，无需再钳位。
                const adr: usize = @intCast((mx - min(v, p)) >> 1);
                v = mx + @as(i32, log_add[adr]);
            }
            bin = band_end;
        }
        band_psd[band] = @intCast(v);
        band += 1;
        if (!(end > @as(usize, t.band_start_tab[band]))) break;
        // 下一个带的首个 bin 作为积分起点
        v = psd_val_tab[@as(u8, @bitCast(exp[bin]))];
        psd[bin] = @intCast(v);
        bin += 1;
    }
}

/// 单带掩蔽值：带内激励先按 db_per_bit 抬升，再与听觉阈值取大
inline fn maskValue(exc: i32, bp: i32, db_per_bit: i32, ht: i32) i16 {
    var e = exc;
    const tmp = db_per_bit - bp;
    if (tmp > 0) e += tmp >> 2;
    return @intCast(max(ht, e));
}

/// 计算掩蔽曲线 + delta 位分配
pub fn bitAllocCalcMask(s: *const BitAllocParams, band_psd: *const [t.AC3_CRITICAL_BANDS]i16, start: usize, end: usize, fast_gain: i32, is_lfe: bool, dba_mode: u8, dba_nsegs: usize, dba_offsets: *const [8]u8, dba_lengths: *const [8]u8, dba_values: *const [8]u8, mask: *[t.AC3_CRITICAL_BANDS]i16) bool {
    if (end <= 0) return true;

    const band_start: usize = t.bin_to_band_tab[start];
    const band_end: usize = t.bin_to_band_tab[end - 1] + 1;

    // 参数与表索引只取一次，避免在各带循环里反复经 s 解引用/重算移位
    const slow_gain: i32 = s.slow_gain;
    const fast_decay: i32 = s.fast_decay;
    const slow_decay: i32 = s.slow_decay;
    const db_per_bit: i32 = s.db_per_bit;
    const sr_shift: u6 = @intCast(s.sr_shift);
    const sr_code: usize = @intCast(s.sr_code);

    var band: usize = 0;
    var band_begin: usize = 0;
    var lowcomp: i32 = 0;
    var fastleak: i32 = 0;
    var slowleak: i32 = 0;

    if (band_start == 0) {
        // 激励与掩蔽合并成一趟：excite[] 仅在 [0, min(22, band_end)) 段被消费，
        // 直接把掩蔽值写在激励算出的同一点，省掉整趟 excite store/load 与一次独立遍历。
        const prefix_end: usize = min(band_end, 22);
        lowcomp = calcLowcomp1(lowcomp, band_psd[0], band_psd[1], 384);
        if (prefix_end > 0) {
            mask[0] = maskValue(band_psd[0] - fast_gain - lowcomp, band_psd[0], db_per_bit, @as(i32, t.hearing_threshold_tab[0][sr_code]));
        }
        lowcomp = calcLowcomp1(lowcomp, band_psd[1], band_psd[2], 384);
        if (prefix_end > 1) {
            mask[1] = maskValue(band_psd[1] - fast_gain - lowcomp, band_psd[1], db_per_bit, @as(i32, t.hearing_threshold_tab[0][sr_code]));
        }
        var begin: usize = 7;
        band = 2;
        while (band < 7) : (band += 1) {
            const bp: i32 = band_psd[band];
            const bpn: i32 = band_psd[band + 1];
            const skip_lowcomp = is_lfe and band == 6;
            if (!skip_lowcomp) {
                lowcomp = calcLowcomp1(lowcomp, bp, bpn, 384);
            }
            fastleak = bp - fast_gain;
            slowleak = bp - slow_gain;
            const ex = fastleak - lowcomp;
            if (band < prefix_end) {
                mask[band] = maskValue(ex, bp, db_per_bit, @as(i32, t.hearing_threshold_tab[band >> sr_shift][sr_code]));
            }
            if (!skip_lowcomp) {
                if (bp <= bpn) {
                    begin = band + 1;
                    break;
                }
            }
        }
        const end1: usize = min(band_end, 22);
        band = begin;
        while (band < end1) : (band += 1) {
            const bp: i32 = band_psd[band];
            if (!(is_lfe and band == 6)) {
                lowcomp = calcLowcomp(lowcomp, bp, band_psd[band + 1], @intCast(band));
            }
            fastleak = max(fastleak - fast_decay, bp - fast_gain);
            slowleak = max(slowleak - slow_decay, bp - slow_gain);
            mask[band] = maskValue(max(fastleak - lowcomp, slowleak), bp, db_per_bit, @as(i32, t.hearing_threshold_tab[band >> sr_shift][sr_code]));
        }
        band_begin = 22;
    } else {
        band_begin = band_start;
        fastleak = (s.cpl_fast_leak << 8) + 768;
        slowleak = (s.cpl_slow_leak << 8) + 768;
    }

    // 泄漏衰减 + 激励 + 掩蔽曲线合并成一趟（原先衰减与掩蔽是两趟遍历）
    band = band_begin;
    while (band < band_end) : (band += 1) {
        const bp: i32 = band_psd[band];
        fastleak = max(fastleak - fast_decay, bp - fast_gain);
        slowleak = max(slowleak - slow_decay, bp - slow_gain);
        mask[band] = maskValue(max(fastleak, slowleak), bp, db_per_bit, @as(i32, t.hearing_threshold_tab[band >> sr_shift][sr_code]));
    }

    // delta 位分配
    if (dba_mode == t.DBA_REUSE or dba_mode == t.DBA_NEW) {
        if (dba_nsegs > 8) return true;
        var b: usize = band_start;
        var seg: usize = 0;
        while (seg < dba_nsegs) : (seg += 1) {
            b += dba_offsets[seg];
            const len: usize = dba_lengths[seg];
            if (b >= t.AC3_CRITICAL_BANDS or len > t.AC3_CRITICAL_BANDS - b) return true;
            const val: i32 = dba_values[seg];
            const delta: i32 = if (val >= 4) (val - 3) * 128 else (val - 4) * 128;
            for (mask[b..][0..len]) |*mv| {
                mv.* = @intCast(@as(i32, mv.*) + delta);
            }
            b += len;
        }
    }
    return false;
}

// ---- bap 合并查表 ----
// 把「(psd - m) >> 5 钳到 0..63 后查 bap 表」合成一次查表，省掉每 bin 的
// 两次比较 + 两次条件传送。可取值范围对任意输入都可证：
//   · psd 为 i16，且只由 Psd 写入 3072 - (i8 指数 << 7)，即 [-13184, 19456]；
//   · m = (max(mask - snr - floor, 0) & 0x1FE0) + floor：& 0x1FE0 ≤ 8160，
//     floor 取自 floor_tab（或初值 0）⊆ [-2048, 752]，故 m ∈ [-2048, 8912]
//     （mask 为 i16、snr_offset 为任意 i32 都不越界）。
//   ⇒ a = (psd - m) >> 5 ∈ [-691, 672]；表取 [-704, 703]，两端留余量。
const bap_lut_low: i32 = -704;
const bap_lut_len: usize = 1408;

fn buildBapLut(comptime tab: *const [64]u8) [bap_lut_len]u8 {
    @setEvalBranchQuota(bap_lut_len * 2);
    var lut: [bap_lut_len]u8 = undefined;
    for (0..bap_lut_len) |i| {
        const a: i32 = bap_lut_low + @as(i32, @intCast(i));
        lut[i] = tab[@intCast(@min(@max(a, 0), 63))];
    }
    return lut;
}

/// AC-3 默认 bap 表与 E-AC-3 AHT bap 表各自的展开查表
const bap_lut_ac3: [bap_lut_len]u8 = buildBapLut(&t.bap_tab);
const bap_lut_aht: [bap_lut_len]u8 = buildBapLut(&t.eac3_hebap_tab);

/// 逐 bin 计算 bap（位分配指针）
pub fn bitAllocCalcBap(mask: *const [t.AC3_CRITICAL_BANDS]i16, psd: *const [t.AC3_MAX_COEFS]i16, start: usize, end: usize, snr_offset: i32, floor: i32, bap_tab: *const [64]u8, bap: *[t.AC3_MAX_COEFS]u8) void {
    if (snr_offset == -960) {
        @memset(bap, 0);
        return;
    }
    // 两张展开表都是 comptime 常量，入口判一次指针即可
    const lut: [*]const u8 = if (@intFromPtr(bap_tab) == @intFromPtr(&t.bap_tab)) &bap_lut_ac3 else &bap_lut_aht;
    // 常数偏置合并：m = (max(mask - (snr + floor), 0) & 0x1FE0) + floor
    const bias: i32 = snr_offset + floor;
    var bin: usize = start;
    var band: usize = t.bin_to_band_tab[start];
    // 前 28 个临界带各只有 1 个 bin：直接逐 bin 计算，免去这些带上的
    // 「band_end 计算 + 内层循环起停 + 回边判定」固定开销。
    // 该区段内 bin_to_band_tab[bin] == bin，用一个上界 min(end, 28) 取代
    // 「bin<end 且 band<28」两套条件与独立的 band 计数。
    if (start < 28) {
        band = start;
        const lim: usize = @min(end, 28);
        while (bin < lim) : (bin += 1) {
            const m: i64 = (max(mask[bin] - bias, 0) & 0x1FE0) + floor;
            const a: i64 = (@as(i64, psd[bin]) - m) >> 5;
            bap[bin] = lut[@intCast(a - bap_lut_low)];
        }
        band = bin;
    }
    while (bin < end) {
        const m: i64 = (max(mask[band] - bias, 0) & 0x1FE0) + floor;
        const band_end: usize = min(@as(usize, t.band_start_tab[band + 1]), end);
        band += 1;
        while (bin < band_end) : (bin += 1) {
            const a: i64 = (@as(i64, psd[bin]) - m) >> 5;
            bap[bin] = lut[@intCast(a - bap_lut_low)];
        }
    }
}

// ---------------------------------------------------------------------------
// 单元测试
// ---------------------------------------------------------------------------
const std = @import("std");

test "psd mapping: exp->psd = 3072 - exp<<7" {
    t.initStatic();
    var exp: [t.AC3_MAX_COEFS]i8 = @splat(0);
    exp[0] = 0;
    exp[1] = 8;
    exp[2] = 24;
    var psd: [t.AC3_MAX_COEFS]i16 = undefined;
    var band_psd: [t.AC3_CRITICAL_BANDS]i16 = undefined;
    bitAllocCalcPsd(&exp, 0, 3, &psd, &band_psd);
    try std.testing.expectEqual(@as(i16, 3072), psd[0]);
    try std.testing.expectEqual(@as(i16, 3072 - 8 * 128), psd[1]);
    try std.testing.expectEqual(@as(i16, 3072 - 24 * 128), psd[2]);
}

test "psd_val_tab: matches 3072 - exp<<7 per value" {
    for (0..256) |i| {
        const e: i32 = @as(i8, @bitCast(@as(u8, @intCast(i))));
        try std.testing.expectEqual(@as(i16, @intCast(3072 - (e << 7))), psd_val_tab[i]);
    }
}

test "log_add_ext: matches log_add_tab[min(adr,255)] per value and covers the derived index upper bound" {
    // 扩表长度必须覆盖「可达最大索引」：psd ∈ [-13184, 19456]，
    // 积分不动点 v_max 满足 (v_max - psd_min) >> 1 <= 16449（见 log_add_ext_len 推导）。
    try std.testing.expect(log_add_ext_len > 16449);
    for (0..log_add_ext_len) |i| {
        try std.testing.expectEqual(t.log_add_tab[@min(i, 255)], log_add_ext[i]);
    }
    // 钳位语义：索引 >= 255 与 255 同值
    try std.testing.expectEqual(t.log_add_tab[255], log_add_ext[log_add_ext_len - 1]);
}

test "bap expansion table: matches per-bin clamped lookup (including provable range boundary)" {
    t.initStatic();
    var a: i32 = bap_lut_low;
    while (a < bap_lut_low + @as(i32, @intCast(bap_lut_len))) : (a += 1) {
        const addr: usize = @intCast(if (a < 0) 0 else if (a > 63) 63 else a);
        const idx: usize = @intCast(a - bap_lut_low);
        try std.testing.expectEqual(t.bap_tab[addr], bap_lut_ac3[idx]);
        try std.testing.expectEqual(t.eac3_hebap_tab[addr], bap_lut_aht[idx]);
    }
}

test "bap: strong signal yields high bap, weak signal low bap" {
    t.initStatic();
    var mask: [t.AC3_CRITICAL_BANDS]i16 = @splat(0);
    var psd: [t.AC3_MAX_COEFS]i16 = @splat(0);
    var bap: [t.AC3_MAX_COEFS]u8 = undefined;
    psd[0] = 2816; // 强（exp=2）
    psd[1] = 512;  // 弱（exp=20）
    // mask=0, snr_offset 小 → 强信号 addr 高 → bap 大
    bitAllocCalcBap(&mask, &psd, 0, 2, 0, 0, &t.bap_tab, &bap);
    try std.testing.expect(bap[0] > bap[1]);
}
