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
const pvqmod = @import("pvq.zig");
const kiss = @import("kissfft.zig");
const tables = @import("celt_tables.zig");
const ct = @import("celt_types.zig");
const opus_vec = @import("vec.zig");

const Rc = rcmod.Rc;
const Pvq = pvqmod.Pvq;
const CeltFrame = ct.CeltFrame;
const CeltBlock = ct.CeltBlock;
const CELT_MAX_BANDS = ct.CELT_MAX_BANDS;
const CELT_MAX_FRAME_SIZE = ct.CELT_MAX_FRAME_SIZE;
const CELT_VECTORS = ct.CELT_VECTORS;
const CELT_ALLOC_STEPS = ct.CELT_ALLOC_STEPS;
const CELT_FINE_OFFSET = ct.CELT_FINE_OFFSET;
const CELT_MAX_FINE_BITS = ct.CELT_MAX_FINE_BITS;
const CELT_QTHETA_OFFSET = ct.CELT_QTHETA_OFFSET;
const CELT_QTHETA_OFFSET_TWOPHASE = ct.CELT_QTHETA_OFFSET_TWOPHASE;
const CELT_POSTFILTER_MINPERIOD = ct.CELT_POSTFILTER_MINPERIOD;
const CELT_ENERGY_SILENCE = ct.CELT_ENERGY_SILENCE;
const FLT_EPSILON = ct.FLT_EPSILON;
const SPREAD_AGGRESSIVE = ct.SPREAD_AGGRESSIVE;
const CELT_SHORT_BLOCKSIZE = ct.CELT_SHORT_BLOCKSIZE;
const CELT_OVERLAP = ct.CELT_OVERLAP;
const CELT_NORM_SCALE = ct.CELT_NORM_SCALE;
const M_SQRT2: f64 = 1.41421356237309504880;

const Error = @import("../../error.zig").Error;

// ---------------------------------------------------------------------------
// 后滤波参数（parse_postfilter）
// ---------------------------------------------------------------------------

fn parsePostfilter(f: *CeltFrame, rc: *Rc, consumed_in: u32) u32 {
    var consumed = consumed_in;
    for (0..2) |i| {
        const block = &f.block[i];
        block.pf_period_new = 0;
        block.pf_gain_new = 0;
        block.pf_tapset_new = 0;
        block.pf_gains_new = .{ 0, 0, 0 };
    }

    if (f.start_band == 0 and consumed + 16 <= @as(u32, @intCast(f.framebits))) {
        const pfbit = rc.decLog(1);

        const has_postfilter = pfbit != 0;

        if (has_postfilter) {
            const octave = rc.decUint(6);
            const rawoct = rc.getRaw(4 + octave);
            const rawq = rc.getRaw(3);

            const period = (@as(i32, @intCast(16)) << @intCast(octave)) + @as(i32, @bitCast(rawoct)) - 1;
            const gain = 0.09375 * (@as(f32, @floatFromInt(rawq)) + 1.0);
            var tapset: i32 = 0;
            if (rc.tell() + 2 <= @as(u32, @intCast(f.framebits))) {
                tapset = @intCast(rc.decCdf(&tables.era_celt_model_tapset));
            }
            for (0..2) |i| {
                const block = &f.block[i];
                block.pf_period_new = @max(period, CELT_POSTFILTER_MINPERIOD);
                block.pf_tapset_new = tapset;
                block.pf_gain_new = gain;
                block.pf_gains_new[0] = gain * tables.era_celt_postfilter_taps[@as(usize, @intCast(tapset)) * 3 + 0];
                block.pf_gains_new[1] = gain * tables.era_celt_postfilter_taps[@as(usize, @intCast(tapset)) * 3 + 1];
                block.pf_gains_new[2] = gain * tables.era_celt_postfilter_taps[@as(usize, @intCast(tapset)) * 3 + 2];
            }
        }
        consumed = rc.tell();
    }
    return consumed;
}

// ---------------------------------------------------------------------------
// 能量解码
// ---------------------------------------------------------------------------

fn decodeCoarseEnergy(f: *CeltFrame, rc: *Rc) void {
    var prev: [2]f32 = .{ 0, 0 };
    const size_idx = @as(usize, @intCast(f.size));
    var alpha = tables.era_celt_alpha_coef[@intCast(f.size)];
    const beta_int: [4]i32 = .{ 30147, 22282, 12124, 6554 };
    var beta: f32 = @floatFromInt(beta_int[@intCast(f.size)]);
    beta = beta / 32768.0;
    var model = tables.era_celt_coarse_energy_dist[size_idx * 84 + 0 ..];

    // 内层调用 rc.* 时编译器无法证明不与 f 字段别名，波段/声道/帧长先取到局部
    const start_band = f.start_band;
    const end_band = f.end_band;
    const channels: usize = @intCast(f.channels);
    const framebits = f.framebits;

    if (rc.tell() + 3 <= @as(u32, @intCast(framebits)) and rc.decLog(3) != 0) {
        alpha = 0.0;
        beta = 4915.0 / 32768.0;
        model = tables.era_celt_coarse_energy_dist[size_idx * 84 + 42 ..];
    }

    for (0..CELT_MAX_BANDS) |i| {
        if (i < start_band or i >= end_band) {
            // 带外清零（无 RC 读写，顺序无关）
            for (0..channels) |j| f.block[j].energy[i] = 0.0;
            continue;
        }
        // mband = min(i, 20)；循环 i 恒 ≤ 20，直接取 i
        const k = i << 1;
        const symbol_base = @as(u32, model[k]) << 7;
        const decay = @as(u32, model[k + 1]) << 6;
        for (0..channels) |j| {
            const block = &f.block[j];
            var value: f32 = 0;
            const available = framebits - @as(i32, @bitCast(rc.tell()));
            if (available >= 15) {
                const sym = rc.decLaplace(symbol_base, decay);
                value = @floatFromInt(sym);
            } else if (available >= 2) {
                const x: i32 = @intCast(rc.decCdf(&tables.era_celt_model_tapset));
                value = @floatFromInt((x >> 1) ^ -(x & 1));
            } else if (available >= 1) {
                value = -@as(f32, @floatFromInt(rc.decLog(1)));
            } else {
                value = -1;
            }
            const tmp = @max(-9.0, block.energy[i]) * alpha + prev[j] + value;
            block.energy[i] = tmp;
            prev[j] = prev[j] + value - beta * value;
        }
    }
}

fn decodeTfChanges(f: *CeltFrame, rc: *Rc) void {
    var diff: i32 = 0;
    var tf_select = false;
    var tf_changed: i32 = 0;
    const transient = f.transient;
    const framebits = f.framebits;
    const start_band = f.start_band;
    const end_band = f.end_band;
    var bits: i32 = if (transient) 2 else 4;

    // tf_select 表基址：size*8 + transient*4（rc 调用不改 f，可外提复用）
    const tf_base = @as(usize, @intCast(f.size)) * 8 + @as(usize, @intFromBool(transient)) * 4;

    const consumed0 = rc.tell();
    const tf_select_bit = f.size != 0 and consumed0 + @as(u32, @intCast(bits)) + 1 <= @as(u32, @intCast(framebits));

    var i = start_band;
    while (i < end_band) : (i += 1) {
        if (rc.tell() + @as(u32, @intCast(bits)) + @intFromBool(tf_select_bit) <= @as(u32, @intCast(framebits))) {
            diff ^= @as(i32, @bitCast(rc.decLog(@intCast(bits))));
            tf_changed |= diff;
        }
        f.tf_change[i] = diff;
        bits = if (transient) 4 else 5;
    }

    if (tf_select_bit and
        tables.era_celt_tf_select[tf_base + 0 * 2 + @as(usize, @intCast(tf_changed))] !=
            tables.era_celt_tf_select[tf_base + 1 * 2 + @as(usize, @intCast(tf_changed))])
    {
        tf_select = rc.decLog(1) != 0;
    }

    const tf_sel_base = tf_base + @as(usize, @intFromBool(tf_select)) * 2;
    for (start_band..end_band) |j| {
        f.tf_change[j] = tables.era_celt_tf_select[tf_sel_base + @as(usize, @intCast(f.tf_change[j]))];
    }
}

fn decodeFineEnergy(f: *CeltFrame, rc: *Rc) void {
    const channels: usize = @intCast(f.channels);
    for (f.start_band..f.end_band) |i| {
        const fb = f.fine_bits[i];
        if (fb == 0) continue;
        // 波段内按位数量与缩放因子对两声道相同，提到声道循环外
        const fine_bits: u32 = @intCast(fb);
        const scale_f: f32 = @floatFromInt(@as(u32, 1) << @intCast(14 - fb));
        for (0..channels) |j| {
            const block = &f.block[j];
            const q2 = rc.getRaw(fine_bits);
            const offset = (@as(f32, @floatFromInt(q2)) + 0.5) *
                scale_f * (1.0 / 16384.0) - 0.5;
            block.energy[i] += offset;
        }
    }
}

fn decodeFinalEnergy(f: *CeltFrame, rc: *Rc) void {
    const framebits = f.framebits;
    const start_band = f.start_band;
    const end_band = f.end_band;
    const channels_i = f.channels;
    const channels: usize = @intCast(channels_i);
    var bits_left = framebits - @as(i32, @bitCast(rc.tell()));
    var priority: usize = 0;
    while (priority < 2) : (priority += 1) {
        var i = start_band;
        while (i < end_band and bits_left >= channels_i) : (i += 1) {
            const fb = f.fine_bits[i];
            if (f.fine_priority[i] != (priority == 1) or fb >= CELT_MAX_FINE_BITS) continue;
            const scale_f: f32 = @floatFromInt(@as(u32, 1) << @intCast(14 - fb - 1));
            for (0..channels) |j| {
                const block = &f.block[j];
                const q2 = rc.getRaw(1);
                const offset = (@as(f32, @floatFromInt(q2)) - 0.5) *
                    scale_f * (1.0 / 16384.0);
                block.energy[i] += offset;
                bits_left -= 1;
            }
        }
    }
}

// ---------------------------------------------------------------------------
// 位分配（ff_celt_bitalloc）
// ---------------------------------------------------------------------------

fn normc(bits: i32, channels: i32, size: i32) i32 {
    return @as(i32, bits) << @intCast(channels - 1 + size) >> 2;
}

fn bitalloc(f: *CeltFrame, rc: *Rc) void {
    var i: usize = 0;
    var low: i32 = 0;
    var high: i32 = 0;
    var total: i32 = 0;
    var done: i32 = 0;
    var bandbits: i32 = 0;
    var remaining: i32 = 0;
    var tbits_8ths: i32 = 0;
    var skip_startband = f.start_band;
    var skip_bit: i32 = 0;
    var intensitystereo_bit: i32 = 0;
    var dualstereo_bit: i32 = 0;
    var dynalloc: i32 = 6;
    var extrabits: i32 = 0;

    var boost: [CELT_MAX_BANDS]i32 = @splat(0);
    var trim_offset: [CELT_MAX_BANDS]i32 = @splat(0);
    var threshold: [CELT_MAX_BANDS]i32 = @splat(0);
    var bits1: [CELT_MAX_BANDS]i32 = @splat(0);
    var bits2: [CELT_MAX_BANDS]i32 = @splat(0);

    // 位分配期间不变的帧参数取到局部：调用 rc.* 后编译器无法证明 f 字段未被改写
    const framebits = f.framebits;
    const size_i = f.size;
    const channels_i = f.channels;
    const start_band = f.start_band;
    const end_band = f.end_band;
    const transient = f.transient;
    const ch_shift = channels_i << 3;

    // Spread
    if (rc.tell() + 4 <= @as(u32, @intCast(framebits))) {
        f.spread = @intCast(rc.decCdf(&tables.era_celt_model_spread));
    } else {
        f.spread = ct.SPREAD_NORMAL;
    }

    // caps
    const caps_row = @as(usize, @intCast(size_i)) * 42 + (@as(usize, @intCast(channels_i)) - 1) * 21;
    for (0..CELT_MAX_BANDS) |b| {
        f.caps[b] = normc((@as(i32, tables.era_celt_static_caps[caps_row + b]) + 64) * @as(i32, tables.era_celt_freq_range[b]), channels_i, size_i);
    }

    // Band boosts
    tbits_8ths = framebits << 3;
    i = start_band;
    while (i < end_band) : (i += 1) {
        const quanta = @as(i32, tables.era_celt_freq_range[i]) << @intCast(channels_i - 1 + size_i);
        var b_dynalloc = dynalloc;
        const cap_i = f.caps[i];
        const q = @min(quanta << 3, @max(6 << 3, quanta));
        while (rc.tellFrac() + @as(u32, @bitCast(b_dynalloc << 3)) < @as(u32, @bitCast(tbits_8ths)) and boost[i] < cap_i) {
            // 原实现里由 alloc_boost 计算出的 is_boost 未被使用（死计算），在此省去
            const is_boost_dec = rc.decLog(@intCast(b_dynalloc));
            if (is_boost_dec == 0) break;
            boost[i] += q;
            tbits_8ths -= q;
            b_dynalloc = 1;
        }
        if (boost[i] != 0) dynalloc = @max(dynalloc - 1, 2);
    }

    // Allocation trim
    f.alloc_trim = 5;
    if (rc.tellFrac() + (6 << 3) <= @as(u32, @bitCast(tbits_8ths))) {
        f.alloc_trim = @intCast(rc.decCdf(&tables.era_celt_model_alloc_trim));
    }

    // Anti-collapse bit reservation
    tbits_8ths = (framebits << 3) - @as(i32, @bitCast(rc.tellFrac())) - 1;
    f.anticollapse_needed = 0;
    if (transient and size_i >= 2 and tbits_8ths >= ((size_i + 2) << 3)) {
        f.anticollapse_needed = 1 << 3;
    }
    tbits_8ths -= f.anticollapse_needed;

    // Band skip bit reservation
    if (tbits_8ths >= 1 << 3) skip_bit = 1 << 3;
    tbits_8ths -= skip_bit;

    // Intensity/dual stereo bit reservation
    if (channels_i == 2) {
        intensitystereo_bit = tables.era_celt_log2_frac[end_band - start_band];
        if (intensitystereo_bit <= tbits_8ths) {
            tbits_8ths -= intensitystereo_bit;
            if (tbits_8ths >= 1 << 3) {
                dualstereo_bit = 1 << 3;
                tbits_8ths -= 1 << 3;
            }
        } else {
            intensitystereo_bit = 0;
        }
    }

    // Trim offsets
    const trim = f.alloc_trim - 5 - size_i;
    const duration = size_i + 3;
    const scale = duration + channels_i - 1;
    for (start_band..end_band) |b| {
        const band = @as(i32, tables.era_celt_freq_range[b]) * @as(i32, @intCast(end_band - b - 1));
        threshold[b] = @max(3 * @as(i32, tables.era_celt_freq_range[b]) << @intCast(duration) >> 4, channels_i << 3);
        trim_offset[b] = (trim * (band << @intCast(scale))) >> 6; // 算术右移（C 语义）
        if (@as(i32, tables.era_celt_freq_range[b]) << @intCast(size_i) == 1) {
            trim_offset[b] -= channels_i << 3;
        }
    }

    // 三分法
    low = 1;
    high = CELT_VECTORS - 1;
    while (low <= high) {
        const center = (low + high) >> 1;
        done = 0;
        total = 0;
        var j = end_band;
        const alloc_row = @as(usize, @intCast(center)) * CELT_MAX_BANDS;
        while (j > start_band) {
            j -= 1;
            bandbits = normc(@as(i32, tables.era_celt_freq_range[j]) * @as(i32, tables.era_celt_static_alloc[alloc_row + j]), channels_i, size_i);
            if (bandbits != 0) bandbits = @max(bandbits + trim_offset[j], 0);
            bandbits += boost[j];
            if (bandbits >= threshold[j] or done != 0) {
                done = 1;
                total += @min(bandbits, f.caps[j]);
            } else if (bandbits >= ch_shift) {
                total += ch_shift;
            }
        }
        if (total > tbits_8ths) {
            high = center - 1;
        } else {
            low = center + 1;
        }
    }
    // C 语义：high = low--（high 取旧 low，low 减一）
    high = low;
    low = high - 1;

    // 第二分法
    const row_low = @as(usize, @intCast(low)) * CELT_MAX_BANDS;
    const row_high = @as(usize, @intCast(high)) * CELT_MAX_BANDS;
    const high_capped = high >= CELT_VECTORS;
    const low_nz = low != 0;
    for (start_band..end_band) |b| {
        bits1[b] = normc(@as(i32, tables.era_celt_freq_range[b]) * @as(i32, tables.era_celt_static_alloc[row_low + b]), channels_i, size_i);
        bits2[b] = if (high_capped)
            f.caps[b]
        else
            normc(@as(i32, tables.era_celt_freq_range[b]) * @as(i32, tables.era_celt_static_alloc[row_high + b]), channels_i, size_i);

        if (bits1[b] != 0) bits1[b] = @max(bits1[b] + trim_offset[b], 0);
        if (bits2[b] != 0) bits2[b] = @max(bits2[b] + trim_offset[b], 0);

        if (low_nz) bits1[b] += boost[b];
        bits2[b] += boost[b];

        if (boost[b] != 0) skip_startband = b;
        bits2[b] = @max(bits2[b] - bits1[b], 0);
    }

    // 第三分法
    low = 0;
    high = 1 << CELT_ALLOC_STEPS;
    for (0..CELT_ALLOC_STEPS) |_| {
        const center = (low + high) >> 1;
        done = 0;
        total = 0;
        var j = end_band;
        while (j > start_band) {
            j -= 1;
            // bits1/bits2/center 均非负：@divTrunc(..., 64) 与算术右移 6 等价且更省指令
            bandbits = bits1[j] + ((center * bits2[j]) >> CELT_ALLOC_STEPS);
            if (bandbits >= threshold[j] or done != 0) {
                done = 1;
                total += @min(bandbits, f.caps[j]);
            } else if (bandbits >= ch_shift) {
                total += ch_shift;
            }
        }
        if (total > tbits_8ths) {
            high = center;
        } else {
            low = center;
        }
    }

    // 最终分配
    done = 0;
    total = 0;
    var j = end_band;
    while (j > start_band) {
        j -= 1;
        bandbits = bits1[j] + ((low * bits2[j]) >> CELT_ALLOC_STEPS);
        if (bandbits >= threshold[j] or done != 0) {
            done = 1;
        } else {
            bandbits = if (bandbits >= ch_shift) ch_shift else 0;
        }
        bandbits = @min(bandbits, f.caps[j]);
        f.pulses[j] = bandbits;
        total += bandbits;
    }

    // Band skipping
    f.coded_bands = end_band;
    while (true) {
        var allocation: i32 = 0;
        j = f.coded_bands - 1;
        if (j == skip_startband) {
            tbits_8ths += skip_bit;
            break;
        }
        remaining = tbits_8ths - total;
        const cb_j1: i32 = @intCast(tables.era_celt_freq_bands[j + 1] - tables.era_celt_freq_bands[start_band]);
        bandbits = @divTrunc(remaining, cb_j1);
        remaining -= bandbits * cb_j1;
        allocation = f.pulses[j] + bandbits * @as(i32, tables.era_celt_freq_range[j]);
        allocation += @max(remaining - @as(i32, @intCast(tables.era_celt_freq_bands[j] - tables.era_celt_freq_bands[start_band])), 0);

        if (allocation >= @max(threshold[j], (channels_i + 1) << 3)) {
            const do_not_skip = rc.decLog(1) != 0;
            if (do_not_skip) break;
            total += 1 << 3;
            allocation -= 1 << 3;
        }
        total -= f.pulses[j];
        if (intensitystereo_bit != 0) {
            total -= intensitystereo_bit;
            intensitystereo_bit = tables.era_celt_log2_frac[j - start_band];
            total += intensitystereo_bit;
        }
        f.pulses[j] = if (allocation >= ch_shift) ch_shift else 0;
        total += f.pulses[j];
        f.coded_bands -= 1;
        if (f.coded_bands == 0) break;
    }

    // IS start band
    f.intensity_stereo = 0;
    f.dual_stereo = false;
    if (intensitystereo_bit != 0) {
        f.intensity_stereo = start_band + @as(usize, rc.decUint(@as(u32, @intCast(f.coded_bands + 1 - start_band))));
    }

    // DS flag
    if (f.intensity_stereo <= start_band) {
        tbits_8ths += dualstereo_bit;
    } else if (dualstereo_bit != 0) {
        f.dual_stereo = rc.decLog(1) != 0;
    }

    // 剩余位分配给低带
    remaining = tbits_8ths - total;
    const cb_coded: i32 = @intCast(tables.era_celt_freq_bands[f.coded_bands] - tables.era_celt_freq_bands[start_band]);
    bandbits = @divTrunc(remaining, cb_coded);
    remaining -= bandbits * cb_coded;
    for (start_band..f.coded_bands) |b| {
        const bits = @min(remaining, @as(i32, tables.era_celt_freq_range[b]));
        f.pulses[b] += bits + bandbits * @as(i32, tables.era_celt_freq_range[b]);
        remaining -= bits;
    }

    // 最终确定分配
    const ch_minus_1 = channels_i - 1;
    const ch_plus_2 = channels_i + 2;
    i = start_band;
    while (i < f.coded_bands) : (i += 1) {
        const N = @as(i32, tables.era_celt_freq_range[i]) << @intCast(size_i);
        const prev_extra = extrabits;
        f.pulses[i] += extrabits;

        if (N > 1) {
            var dof: i32 = 0;
            var temp: i32 = 0;
            var fine_bits: i32 = 0;
            var max_bits: i32 = 0;
            var offset: i32 = 0;

            extrabits = @max(f.pulses[i] - f.caps[i], 0);
            f.pulses[i] -= extrabits;

            dof = N * channels_i + @intFromBool(channels_i == 2 and N > 2 and !f.dual_stereo and i < f.intensity_stereo);
            temp = dof * (@as(i32, tables.era_celt_log_freq_range[i]) + (size_i << 3));
            offset = @divTrunc(temp, 2) - dof * CELT_FINE_OFFSET;
            if (N == 2) offset += dof << 1;

            if (f.pulses[i] + offset < 2 * (dof << 3)) {
                offset += temp >> 2;
            } else if (f.pulses[i] + offset < 3 * (dof << 3)) {
                offset += temp >> 3;
            }

            fine_bits = @divTrunc(f.pulses[i] + offset + (dof << 2), dof << 3);
            max_bits = @min(@divTrunc(f.pulses[i] >> 3, @as(i32, 1) << @intCast(ch_minus_1)), CELT_MAX_FINE_BITS);
            max_bits = @max(max_bits, 0);
            f.fine_bits[i] = @max(@min(fine_bits, max_bits), 0);

            f.fine_priority[i] = (f.fine_bits[i] * (dof << 3) >= f.pulses[i] + offset);
            f.pulses[i] -= f.fine_bits[i] << @intCast(ch_minus_1) << 3;
        } else {
            extrabits = @max(f.pulses[i] - ch_shift, 0);
            f.pulses[i] -= extrabits;
            f.fine_bits[i] = 0;
            f.fine_priority[i] = true;
        }

        if (extrabits > 0) {
            var fineextra = @min(extrabits >> @intCast(ch_plus_2), CELT_MAX_FINE_BITS - f.fine_bits[i]);
            f.fine_bits[i] += fineextra;
            fineextra = fineextra << @intCast(ch_plus_2);
            f.fine_priority[i] = (fineextra >= extrabits - prev_extra);
            extrabits -= fineextra;
        }
    }
    f.remaining = extrabits;

    // 跳过的带全部用于 fine energy
    i = f.coded_bands;
    while (i < end_band) : (i += 1) {
        f.fine_bits[i] = @divTrunc(f.pulses[i], @as(i32, 1) << @intCast(ch_minus_1) << 3);
        f.pulses[i] = 0;
        f.fine_priority[i] = f.fine_bits[i] < 1;
    }
}

// ---------------------------------------------------------------------------
// quant_bands（ff_celt_quant_bands）
// ---------------------------------------------------------------------------

fn quantBands(f: *CeltFrame, pvq: *Pvq, rc: *Rc) void {
    var norm1: [2 * 8 * 100]f32 = undefined;
    const norm2 = norm1[8 * 100 ..];

    const totalbits = (f.framebits << 3) - f.anticollapse_needed;
    var update_lowband = true;
    var lowband_offset: usize = 0;

    // 循环不变字段取到局部（quantBand 只改 f.remaining/remaining2 等，不动这些字段）
    const start_band = f.start_band;
    const end_band = f.end_band;
    const coded_bands = f.coded_bands;
    const intensity_stereo = f.intensity_stereo;
    const blocks = f.blocks;
    const channels = f.channels;
    const stereo_channels = channels == 2;
    const last_ch: usize = @intCast(channels - 1);
    const size_u: u6 = @intCast(f.size);
    const size_i32 = f.size;
    const spread = f.spread;
    var dual_stereo = f.dual_stereo;
    const blk0 = &f.block[0];
    const blk_last = &f.block[last_ch];
    const tf_change = &f.tf_change;
    const cm_init: u32 = (@as(u32, 1) << @intCast(blocks)) - 1;
    const start_freq_u8 = tables.era_celt_freq_bands[start_band];
    const start_freq_i32 = @as(i32, start_freq_u8);

    var i: usize = start_band;
    while (i < end_band) : (i += 1) {
        var cm: [2]u32 = .{ cm_init, cm_init };
        const fb_i = tables.era_celt_freq_bands[i];
        const fr_i = tables.era_celt_freq_range[i];
        const band_offset = @as(usize, fb_i) << size_u;
        const band_size = @as(usize, fr_i) << size_u;
        const X = blk0.coeffs[band_offset..][0..band_size];
        const Y = if (stereo_channels) f.block[1].coeffs[band_offset..][0..band_size] else null;

        const consumed = rc.tellFrac();
        var effective_lowband: i32 = -1;
        var b: i32 = 0;

        if (i != start_band) f.remaining -= @intCast(consumed);
        f.remaining2 = totalbits - @as(i32, @intCast(consumed)) - 1;
        if (i <= coded_bands - 1) {
            // 除数只可能是 1/2/3：按常量除法展开（@divTrunc 语义），避免每带一次变长整除
            const rem_bands: i32 = @intCast(coded_bands - i);
            const curr_balance = if (rem_bands >= 3)
                @divTrunc(f.remaining, 3)
            else if (rem_bands == 2)
                @divTrunc(f.remaining, 2)
            else
                f.remaining;
            b = @min(f.remaining2 + 1, f.pulses[i] + curr_balance);
            b = @min(b, (1 << 14) - 1);
        }

        // fb_i -% fr_i 保持在 u8 域计算，保留原回绕比较语义
        if ((fb_i -% fr_i >= start_freq_u8 or i == start_band + 1) and
            (update_lowband or lowband_offset == 0))
        {
            lowband_offset = i;
        }

        if (i == start_band + 1) {
            // Hybrid Folding（RFC 8251 §9）
            const count = (@as(usize, tables.era_celt_freq_range[i]) - @as(usize, tables.era_celt_freq_range[i - 1])) << size_u;
            @memcpy(norm1[band_offset..][0..count], norm1[band_offset - count ..][0..count]);
            if (stereo_channels) @memcpy(norm2[band_offset..][0..count], norm2[band_offset - count ..][0..count]);
        }

        var norm_loc1: ?[]const f32 = null;
        var norm_loc2: ?[]const f32 = null;
        if (lowband_offset != 0 and (spread != SPREAD_AGGRESSIVE or blocks > 1 or tf_change[i] < 0)) {
            const efl = @max(start_freq_i32, @as(i32, tables.era_celt_freq_bands[lowband_offset]) - @as(i32, fr_i));
            var foldstart = lowband_offset;
            while (true) {
                foldstart -= 1;
                if (@as(i32, tables.era_celt_freq_bands[foldstart]) <= efl) break;
            }
            var foldend = lowband_offset - 1;
            while (foldend + 1 < i and @as(i32, tables.era_celt_freq_bands[foldend + 1]) < efl + @as(i32, fr_i)) foldend += 1;

            cm[0] = 0;
            cm[1] = 0;
            var j = foldstart;
            while (j < foldend + 1) : (j += 1) {
                cm[0] |= blk0.collapse_masks[j];
                cm[1] |= blk_last.collapse_masks[j];
            }
            effective_lowband = @intCast(efl);
            norm_loc1 = norm1[@as(usize, @intCast(efl)) << size_u ..];
            norm_loc2 = if (stereo_channels) norm2[@as(usize, @intCast(efl)) << size_u ..] else null;
        }

        if (dual_stereo and i == intensity_stereo) {
            dual_stereo = false;
            f.dual_stereo = false;
            const j = @as(usize, start_freq_u8) << size_u;
            opus_vec.avgHalfInPlace(norm1[j..band_offset], norm2[j..band_offset]);
        }

        const norm_loc1_slice = if (effective_lowband != -1) norm_loc1 else null;
        const norm_loc2_slice = if (effective_lowband != -1) norm_loc2 else null;

        if (dual_stereo) {
            cm[0] = pvqmod.quantBand(pvq, f, rc, i, X, null, band_size, b >> 1, blocks, norm_loc1_slice, size_i32, norm1[band_offset..], 0, 1.0, cm[0]);
            cm[1] = pvqmod.quantBand(pvq, f, rc, i, Y.?, null, band_size, b >> 1, blocks, norm_loc2_slice, size_i32, norm2[band_offset..], 0, 1.0, cm[1]);
        } else {
            cm[0] = pvqmod.quantBand(pvq, f, rc, i, X, Y, band_size, b, blocks, norm_loc1_slice, size_i32, norm1[band_offset..], 0, 1.0, cm[0] | cm[1]);
            cm[1] = cm[0];
        }

        blk0.collapse_masks[i] = @truncate(cm[0]);
        blk_last.collapse_masks[i] = @truncate(cm[1]);
        f.remaining += f.pulses[i] + @as(i32, @intCast(consumed));

        update_lowband = (b > @as(i32, @intCast(band_size << 3)));
    }
}

// ---------------------------------------------------------------------------
// anticollapse / denormalize
// ---------------------------------------------------------------------------

fn processAnticollapse(f: *CeltFrame) void {
    const start_band = f.start_band;
    const end_band = f.end_band;
    const channels_i = f.channels;
    const channels: usize = @intCast(channels_i);
    const size_u: u6 = @intCast(f.size);
    const step: usize = @as(usize, 1) << size_u;
    // 子块掩码全 1 时本带无需填充噪声
    const full_mask: u8 = @intCast((@as(usize, 1) << @intCast(step)) - 1);
    for (start_band..end_band) |i| {
        const freq_range = @as(usize, tables.era_celt_freq_range[i]);
        const n = freq_range << size_u;
        const band_offset = @as(usize, tables.era_celt_freq_bands[i]) << size_u;
        const depth = @divTrunc(1 + f.pulses[i], @as(i32, @intCast(n)));
        const thresh: f32 = @floatCast(@exp2(-1.0 - 0.125 * @as(f64, @floatFromInt(depth))));
        const sqrt_1: f32 = 1.0 / @sqrt(@as(f32, @floatFromInt(n)));
        for (0..channels) |c| {
            const block = &f.block[c];
            var renormalize = false;
            const xptr = block.coeffs[band_offset..][0..n];
            var prev: [2]f32 = .{ block.prev_energy[0][i], block.prev_energy[1][i] };
            if (channels_i == 1) {
                const block1 = &f.block[1];
                prev[0] = @max(prev[0], block1.prev_energy[0][i]);
                prev[1] = @max(prev[1], block1.prev_energy[1][i]);
            }
            var ediff = block.energy[i] - @min(prev[0], prev[1]);
            ediff = @max(0, ediff);
            var r: f32 = @floatCast(@exp2(1.0 - @as(f64, ediff)));
            if (f.size == 3) r *= @floatCast(M_SQRT2);
            r = @min(thresh, r) * sqrt_1;
            const mask = block.collapse_masks[i];
            if (mask != full_mask) {
                // RNG 状态提到局部（序列与 celtRng 一致）；±r 的符号位直接拼入 f32 位型，
                // 消逐样本随机分支。r ≥ 0（thresh>0、sqrt_1>0），-r 即符号位置位，位级一致。
                const rbits: u32 = @bitCast(r);
                var seed = f.seed;
                const xp: [*]f32 = xptr.ptr;
                for (0..step) |k| {
                    if ((mask & (@as(u8, 1) << @intCast(k))) == 0) {
                        var p = xp + k;
                        for (0..freq_range) |_| {
                            seed = 1664525 *% seed +% 1013904223;
                            const sgn: u32 = ((seed & 0x8000) ^ 0x8000) << 16;
                            p[0] = @bitCast(rbits | sgn);
                            p += step;
                        }
                        renormalize = true;
                    }
                }
                f.seed = seed;
            }
            if (renormalize) ct.renormalizeVector(xptr, 1.0);
        }
    }
}

fn denormalize(f: *CeltFrame, block: *CeltBlock, data: []f32) void {
    const start_band = f.start_band;
    const end_band = f.end_band;
    const size_u: u6 = @intCast(f.size);
    for (start_band..end_band) |i| {
        const dst = data[@as(usize, tables.era_celt_freq_bands[i]) << size_u ..];
        const log_norm = block.energy[i] + tables.era_celt_mean_energy[i];
        // libopus FLOAT celt_exp2_db：celt_exp2(PSHR32(x, DB_SHIFT-10))，float 下 PSHR32=恒等，
        // celt_exp2(x)=exp(0.6931471805599453094·x)（double 计算后截断 f32）。
        const norm: f32 = @floatCast(@exp(0.6931471805599453094 * @as(f64, @min(log_norm, 32.0))));
        const count = @as(usize, tables.era_celt_freq_range[i]) << size_u;
        opus_vec.scaleInPlace(dst[0..count], norm);
    }
}

// ---------------------------------------------------------------------------
// 后滤波（celt_postfilter + transition + comb）
// ---------------------------------------------------------------------------

/// libopus comb_filter_const：稳态梳状滤波，顺序累加匹配 MAC16_16
fn combFilterConst(buf: []f32, base: usize, t: i32, n: usize, g10: f32, g11: f32, g12: f32) void {
    const tu: usize = @intCast(t);
    // 前置四抽头（保持原切片索引的前置校验/下溢语义）
    var x4 = buf[base - tu - 2];
    var x3 = buf[base - tu - 1];
    var x2 = buf[base - tu];
    var x1 = buf[base - tu + 1];
    // 写指针 p 与延迟线读指针 j 外提：每样本不再重复下标运算与边界检查
    // （p/j 同源，编译器按可能别名逐元素重读，原地反馈语义不变）
    const p: [*]f32 = buf.ptr + base;
    const jp: [*]const f32 = buf.ptr + (base - tu + 2);
    for (0..n) |i| {
        const x0 = jp[i];
        // MAC16_16 顺序：x[i] + g10*x2 → + g11*(x1+x3) → + g12*(x0+x4)
        var tmp = p[i] + g10 * x2;
        tmp += g11 * (x1 + x3);
        tmp += g12 * (x0 + x4);
        p[i] = tmp;
        x4 = x3;
        x3 = x2;
        x2 = x1;
        x1 = x0;
    }
}

/// libopus comb_filter：跃迁 + 常量两段
fn combFilter(buf: []f32, base: usize, t0_in: i32, t1_in: i32, n: usize, g0: f32, g1: f32, tapset0: i32, tapset1: i32, overlap: usize) void {
    if (g0 == 0.0 and g1 == 0.0) return; // x==y 时 OPUS_MOVE 为 no-op
    const t0: i32 = @max(t0_in, CELT_POSTFILTER_MINPERIOD);
    const t1: i32 = @max(t1_in, CELT_POSTFILTER_MINPERIOD);
    const g00 = g0 * tables.era_celt_postfilter_taps[@as(usize, @intCast(tapset0)) * 3 + 0];
    const g01 = g0 * tables.era_celt_postfilter_taps[@as(usize, @intCast(tapset0)) * 3 + 1];
    const g02 = g0 * tables.era_celt_postfilter_taps[@as(usize, @intCast(tapset0)) * 3 + 2];
    const g10 = g1 * tables.era_celt_postfilter_taps[@as(usize, @intCast(tapset1)) * 3 + 0];
    const g11 = g1 * tables.era_celt_postfilter_taps[@as(usize, @intCast(tapset1)) * 3 + 1];
    const g12 = g1 * tables.era_celt_postfilter_taps[@as(usize, @intCast(tapset1)) * 3 + 2];

    const t1u: usize = @intCast(t1);
    const t0u: usize = @intCast(t0);
    var x1 = buf[base + 1 - t1u];
    var x2 = buf[base - t1u];
    var x3 = buf[base - 1 - t1u];
    var x4 = buf[base - 2 - t1u];
    // 若滤波器未变化则无需 overlap
    var ov = overlap;
    if (g0 == g1 and t0 == t1 and tapset0 == tapset1) ov = 0;
    if (ov != 0) {
        // 写指针、旧抽头延迟线、新抽头延迟线基址外提（偏移关系与原下标逐一对应）
        const p: [*]f32 = buf.ptr + base;
        const q: [*]const f32 = buf.ptr + (base - t0u - 2);
        const r: [*]const f32 = buf.ptr + (base - t1u - 2);
        for (0..ov) |i| {
            // f = window[i]²（f32 运行时乘法，与 libopus MULT_COEF 一致）
            const f = tables.era_celt_window[i] * tables.era_celt_window[i];
            const x0 = r[i + 4];
            const d = p[i];
            // MULT_COEF_32(MULT_COEF((1-f),g0*),x[...]) 顺序
            p[i] = d +
                (1.0 - f) * g00 * q[i + 2] +
                (1.0 - f) * g01 * (q[i + 3] + q[i + 1]) +
                (1.0 - f) * g02 * (q[i + 4] + q[i]) +
                f * g10 * x2 +
                f * g11 * (x1 + x3) +
                f * g12 * (x0 + x4);
            x4 = x3;
            x3 = x2;
            x2 = x1;
            x1 = x0;
        }
    }
    if (g1 == 0) return; // x==y 时 OPUS_MOVE 为 no-op
    combFilterConst(buf, base + ov, t1, n - ov, g10, g11, g12);
}

/// celt_synthesis 后滤波（libopus 两次 comb_filter + out_syn 状态机）
fn postfilterApply(f: *CeltFrame, block: *CeltBlock, out_syn: usize) void {
    const len = f.blocksize * f.blocks;
    const short = @as(usize, @intCast(f.mdct.shortMdctSize));
    const overlap = CELT_OVERLAP;

    // 第一次：N=shortMdctSize，old → current
    combFilter(&block.buf, out_syn, block.pf_period_old, block.pf_period, short, block.pf_gain_old, block.pf_gain, block.pf_tapset_old, block.pf_tapset, overlap);
    if (f.size != 0) {
        // 第二次：N-shortMdctSize，current → new（LM!=0）
        combFilter(&block.buf, out_syn + short, block.pf_period, block.pf_period_new, len - short, block.pf_gain, block.pf_gain_new, block.pf_tapset, block.pf_tapset_new, overlap);
    }
    // 状态更新（libopus）
    block.pf_period_old = block.pf_period;
    block.pf_gain_old = block.pf_gain;
    block.pf_tapset_old = block.pf_tapset;
    block.pf_period = block.pf_period_new;
    block.pf_gain = block.pf_gain_new;
    block.pf_tapset = block.pf_tapset_new;
    if (f.size != 0) {
        block.pf_period_old = block.pf_period;
        block.pf_gain_old = block.pf_gain;
        block.pf_tapset_old = block.pf_tapset;
    }
}

// ---------------------------------------------------------------------------
// 去加重
// ---------------------------------------------------------------------------

fn deemphasis(y: []f32, x: []const f32, coeff_in: f32, len: usize, accum: bool) f32 {
    var mem = coeff_in;
    const c = 0.850006103515625; // libopus float build coef0 = QCONST16(0.850006103515625,15)
    // 指针外提：逐样本下标不再重复做边界检查（运算顺序不变）
    const xp: [*]const f32 = x.ptr;
    var i: usize = 0;
    // 快路径（CELT-only）：IIR 仍串行，但把 `r → f32` 的转换与存储 8 lane 一起做，
    // 消去逐样本 `cvtsi2ss`+`mulss`。逐 lane 运算顺序与标量相同，逐样本一致。
    if (!accum) {
        const inv: f32 = 1.0 / 8388608.0;
        while (i + 8 <= len) : (i += 8) {
            var ri: [8]i32 = undefined;
            for (0..8) |k| {
                const tmp = xp[i + k] + 1e-30 + mem;
                mem = c * tmp;
                ri[k] = lrintfEven(tmp * 256.0);
            }
            opus_vec.intToFloatScale(ri[0..8], y[i..][0..8], inv);
        }
    }
    const yp: [*]f32 = y.ptr;
    while (i < len) : (i += 1) {
        // libopus deemphasis_stereo_simple (float)：tmp = x + VERY_SMALL + m
        const tmp = xp[i] + 1e-30 + mem;
        mem = c * tmp;
        if (accum) {
            // accum=1：SIG2RES(tmp)=(1/32768)*tmp，float 域累加（不量化）
            yp[i] += (1.0 / 32768.0) * tmp;
        } else {
            // accum=0：参考输出 RES2INT24(SIG2RES(tmp)) 再 RES2FLOAT。
            // SIG2RES=×2^-15、RES2INT24=float2int(×2^23) —— 两次乘 2 的幂、逐级精确，
            // 合并为 tmp×2^8（消一次 mulss）；量化用无分支就近偶数舍入（位级等同 C
            // lrintf）；回写 r×2^-23 亦精确。输出与旧实现逐样本一致。
            const r: i32 = lrintfEven(tmp * 256.0);
            yp[i] = @as(f32, @floatFromInt(r)) / 8388608.0;
        }
    }
    return mem;
}

/// 去加重（双声道交错版）。
///
/// 去加重是**一阶 IIR**：每样本 `tmp = x + 1e-30 + mem; mem = c*tmp`，两条指令
/// 串行相依，实测约 6 周/样本（远高于 6 条指令所需的发射带宽），即被**延迟**
/// 而非吞吐卡住。两个声道的链彼此独立，交错推进可让两条链互相填充对方的延迟
/// 槽，in-order 上等于把每样本周期数摊薄近一半。
///
/// 每个声道内部的运算序列、顺序与临时精度与单声道 `deemphasis` 逐条相同
/// （仅把两条链放进同一循环体），故逐样本输出一致。
fn deemphasisPair(
    y0: []f32,
    x0: []const f32,
    m0_in: f32,
    y1: []f32,
    x1: []const f32,
    m1_in: f32,
    len: usize,
    accum: bool,
) [2]f32 {
    var mem0 = m0_in;
    var mem1 = m1_in;
    const c = 0.850006103515625; // libopus float build coef0 = QCONST16(0.850006103515625,15)
    const xp0: [*]const f32 = x0.ptr;
    const xp1: [*]const f32 = x1.ptr;
    const yp0: [*]f32 = y0.ptr;
    const yp1: [*]f32 = y1.ptr;
    var i: usize = 0;
    if (!accum) {
        const inv: f32 = 1.0 / 8388608.0;
        while (i + 8 <= len) : (i += 8) {
            var r0: [8]f32 = undefined;
            var r1: [8]f32 = undefined;
            for (0..8) |k| {
                const t0 = xp0[i + k] + 1e-30 + mem0;
                mem0 = c * t0;
                r0[k] = lrintfEvenF(t0 * 256.0) * inv;
                const t1 = xp1[i + k] + 1e-30 + mem1;
                mem1 = c * t1;
                r1[k] = lrintfEvenF(t1 * 256.0) * inv;
            }
            for (0..8) |k| y0[i + k] = r0[k];
            for (0..8) |k| y1[i + k] = r1[k];
        }
    }
    while (i < len) : (i += 1) {
        const t0 = xp0[i] + 1e-30 + mem0;
        mem0 = c * t0;
        const t1 = xp1[i] + 1e-30 + mem1;
        mem1 = c * t1;
        if (accum) {
            yp0[i] += (1.0 / 32768.0) * t0;
            yp1[i] += (1.0 / 32768.0) * t1;
        } else {
            const r0: i32 = lrintfEven(t0 * 256.0);
            const r1: i32 = lrintfEven(t1 * 256.0);
            yp0[i] = @as(f32, @floatFromInt(r0)) / 8388608.0;
            yp1[i] = @as(f32, @floatFromInt(r1)) / 8388608.0;
        }
    }
    return .{ mem0, mem1 };
}

/// C99 lrintf 等价：round-to-nearest-even，**无分支、无 libm 调用**。
///
/// double magic：`x + 1.5·2^52` 把结果抬到 ulp=1 的区间，加法按当前舍入模式
/// （就近偶数）取整，再减回 magic 得精确整数。对 |x| < 2^51 全程精确（音频路径远
/// 小于此），与 C `lrintf`（IEEE 就近偶数）逐样本一致。
///
/// 动机：Zig 的 `@trunc`/`@round` 在无 SSE4.1 的基线目标下会降级为 libm
/// `truncf`/`roundf` **每样本一次调用**（见 decode-optimization 热区），此实现规避之。
inline fn lrintfEvenF(x: f32) f32 {
    const magic: f64 = 6755399441055744.0;
    const xd: f64 = x;
    return @floatCast((xd + magic) - magic);
}

inline fn lrintfEven(x: f32) i32 {
    const magic: f64 = 6755399441055744.0; // 1.5 * 2^52
    const xd: f64 = x;
    return @intFromFloat((xd + magic) - magic);
}

// ---------------------------------------------------------------------------
// 帧解码（ff_celt_decode_frame）
// ---------------------------------------------------------------------------

/// 解码一帧 CELT（频谱 → 时域）。`output` 各声道浮点缓冲（长度 = frame_size）。
/// `data` 为帧数据（rawbits 尾部需 decRawInit 已设置）。返回声道输出数。
pub fn decodeFrame(
    f: *CeltFrame,
    rc: *Rc,
    output: [2][]f32,
    channels: i32,
    frame_size: usize,
    start_band: usize,
    end_band: usize,
    accum: bool,
) Error!usize {
    var pvq = Pvq{};
    if (channels != 1 and channels != 2) return error.Corrupt;
    if (start_band > end_band or end_band > CELT_MAX_BANDS) return error.Corrupt;

    f.silence = false;
    f.transient = false;
    f.anticollapse = false;
    f.flushed = false;
    f.channels = channels;
    f.start_band = start_band;
    f.end_band = end_band;
    f.framebits = @intCast(rc.rb.bytes * 8);

    const size = std.math.log2_int(usize, frame_size / CELT_SHORT_BLOCKSIZE);
    if (size > ct.CELT_MAX_LOG_BLOCKS or frame_size != CELT_SHORT_BLOCKSIZE * (@as(usize, 1) << size)) {
        return error.Corrupt;
    }
    f.size = @intCast(size);

    if (f.output_channels == 0) f.output_channels = channels;

    for (0..@intCast(f.channels)) |i| {
        @memset(&f.block[i].coeffs, 0);
        @memset(&f.block[i].collapse_masks, 0);
    }

    var consumed = rc.tell();
    // 静音标志
    if (consumed >= @as(u32, @bitCast(f.framebits))) {
        f.silence = true;
    } else if (consumed == 1) {
        f.silence = rc.decLog(15) != 0;
    }
    if (f.silence) {
        consumed = @intCast(f.framebits);
        rc.total_bits += @as(u32, @intCast(f.framebits)) - rc.tell();
    }

    if (start_band == 0) {
        consumed = parsePostfilter(f, rc, consumed);
    }

    if (f.size != 0 and consumed + 3 <= @as(u32, @bitCast(f.framebits))) {
        f.transient = rc.decLog(3) != 0;
    }
    f.blocks = if (f.transient) @as(u32, 1) << @intCast(f.size) else 1;
    f.blocksize = frame_size / f.blocks;

    if (channels == 1) {
        for (0..CELT_MAX_BANDS) |i| {
            f.block[0].energy[i] = @max(f.block[0].energy[i], f.block[1].energy[i]);
        }
    }

    decodeCoarseEnergy(f, rc);

    decodeTfChanges(f, rc);
    bitalloc(f, rc);
    decodeFineEnergy(f, rc);

    quantBands(f, &pvq, rc);

    if (f.anticollapse_needed != 0) f.anticollapse = rc.getRaw(1) != 0;

    decodeFinalEnergy(f, rc);

    if (f.anticollapse) processAnticollapse(f);

    for (0..@intCast(f.channels)) |i| {
        const block = &f.block[i];
        denormalize(f, block, block.coeffs[0..]);
    }

    // stereo → mono downmix / mono → stereo upmix（libopus celt_synthesis C/CC 语义）
    const out_ch = f.output_channels;
    if (out_ch < f.channels) {
        // CC==1&&C==2：freq[i] = 0.5*freq[i] + 0.5*freq2[i]
        const c0 = f.block[0].coeffs[0..frame_size];
        const c1 = f.block[1].coeffs[0..frame_size];
        for (0..frame_size) |i| c0[i] = 0.5 * c0[i] + 0.5 * c1[i];
    } else if (out_ch > f.channels) {
        @memcpy(f.block[1].coeffs[0..frame_size], f.block[0].coeffs[0..frame_size]);
    }

    if (f.silence) {
        for (0..2) |bi| {
            const block = &f.block[bi];
            for (0..CELT_MAX_BANDS) |j| block.energy[j] = CELT_ENERGY_SILENCE;
            @memset(&block.coeffs, 0);
        }
    }
    // 逆 MDCT + 重叠相加 + 后滤波 + 去加重（libopus out_syn 模型）
    const out_syn = 2048 - frame_size;
    const nblocks = f.blocks;
    const blocksize = f.blocksize;
    const mdct_shift: usize = if (f.transient) ct.CELT_MAX_LOG_BLOCKS else @as(usize, @intCast(ct.CELT_MAX_LOG_BLOCKS - f.size));
    const mdct_stride: usize = if (f.transient) nblocks else 1;
    for (0..@intCast(out_ch)) |i| {
        const block = &f.block[i];
        // OPUS_MOVE(decode_mem, decode_mem+N, 2048-N+overlap)
        opus_vec.copyForwardsGap8(block.buf[0..].ptr, block.buf[frame_size..].ptr, 2048 - frame_size + CELT_OVERLAP);
        var j: usize = 0;
        while (j < nblocks) : (j += 1) {
            const dst_off = out_syn + j * blocksize;
            kiss.cltMdctBackward(&f.mdct, block.coeffs[j..frame_size], block.buf[dst_off .. dst_off + blocksize + CELT_OVERLAP], &tables.era_celt_window, CELT_OVERLAP, mdct_shift, mdct_stride);
        }

        // 后滤波（作用于 out_syn）
        postfilterApply(f, block, out_syn);
    }

    // 去加重（读 out_syn[0..N]）。双声道时两条 IIR 链交错推进：二者完全独立，
    // 交错只改变发射顺序、不改任何声道的运算序列，故输出逐样本一致。
    if (out_ch == 2) {
        const m = deemphasisPair(
            output[0][0..frame_size],
            f.block[0].buf[out_syn..][0..frame_size],
            f.block[0].emph_coeff,
            output[1][0..frame_size],
            f.block[1].buf[out_syn..][0..frame_size],
            f.block[1].emph_coeff,
            frame_size,
            accum,
        );
        f.block[0].emph_coeff = m[0];
        f.block[1].emph_coeff = m[1];
    } else {
        f.block[0].emph_coeff = deemphasis(output[0][0..frame_size], f.block[0].buf[out_syn..][0..frame_size], f.block[0].emph_coeff, frame_size, accum);
    }

    for (0..@intCast(out_ch)) |i| {
        const block = &f.block[i];
        // isnormal 语义：非有限 / 次正规 / 0 → 置 0
        if (!(std.math.isFinite(block.emph_coeff) and @abs(block.emph_coeff) >= std.math.floatMin(f32) and block.emph_coeff != 0)) {
            block.emph_coeff = 0.0;
        }
    }

    if (channels == 1) {
        @memcpy(f.block[1].energy[0..CELT_MAX_BANDS], f.block[0].energy[0..CELT_MAX_BANDS]);
    }

    const transient = f.transient;
    for (0..2) |bi| {
        const block = &f.block[bi];
        if (!transient) {
            @memcpy(block.prev_energy[1][0..CELT_MAX_BANDS], block.prev_energy[0][0..CELT_MAX_BANDS]);
            @memcpy(block.prev_energy[0][0..CELT_MAX_BANDS], block.energy[0..CELT_MAX_BANDS]);
        } else {
            for (0..CELT_MAX_BANDS) |j| {
                block.prev_energy[0][j] = @min(block.prev_energy[0][j], block.energy[j]);
            }
        }
        for (0..start_band) |j| {
            block.prev_energy[0][j] = CELT_ENERGY_SILENCE;
            block.energy[j] = 0.0;
        }
        for (end_band..CELT_MAX_BANDS) |j| {
            block.prev_energy[0][j] = CELT_ENERGY_SILENCE;
            block.energy[j] = 0.0;
        }
    }

    f.seed = rc.range;
    return @intCast(out_ch);
}
