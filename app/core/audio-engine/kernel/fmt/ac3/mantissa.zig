// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: LGPL-2.1-or-later
// EraSync — ArchoeraMvsync 音频内核
//
// ⚠ 衍生作品：移植 / 转录自 FFmpeg（LGPL-2.1-or-later）对应源文件。
// 上游版权归 FFmpeg 作者所有；本文件中移植部分及本项目改动均按
// LGPL-2.1-or-later 分发，逐文件溯源见 audio-engine/THIRD-PARTY-LICENSES.md。

const t = @import("tables.zig");
const Ctx = @import("ctx.zig").Ctx;
const JitterRng = @import("ctx.zig").JitterRng;
const MantGroups = @import("ctx.zig").MantGroups;
const BitReader = @import("../aac/bitreader.zig").BitReader;

/// 每个解码指数的缩放系数：2^-exp（对照 C scale_factors[25]）。
pub const scale_factors = [25]f32{
    0x1p-0,  0x1p-1,  0x1p-2,  0x1p-3,  0x1p-4,
    0x1p-5,  0x1p-6,  0x1p-7,  0x1p-8,  0x1p-9,
    0x1p-10, 0x1p-11, 0x1p-12, 0x1p-13, 0x1p-14,
    0x1p-15, 0x1p-16, 0x1p-17, 0x1p-18, 0x1p-19,
    0x1p-20, 0x1p-21, 0x1p-22, 0x1p-23, 0x1p-24,
};

/// 反量化：mantissa * 2^-exponent（对照 C dequantize_coeff float 路径）。
/// exponent 须在 0..24（C 直接查表，不做边界检查）。
inline fn dequantizeCoeff(mantissa: i32, exponent: i32) f32 {
    const e: usize = @intCast(std.math.clamp(exponent, 0, 24));
    return @as(f32, @floatFromInt(mantissa)) * scale_factors[e];
}

/// 反量化缩放查表（256 项，按 i8 指数的位模式索引）：与 dequantizeCoeff 的
/// 钳位语义逐值一致 —— 负指数钳到 0（2^0 = 1.0），>24 钳到 24（2^-24）。
/// 逐系数省掉 2 次比较 + 2 次条件传送。
const deq_tab: [256]f32 = blk: {
    var tab: [256]f32 = undefined;
    for (0..256) |i| {
        const e: i32 = @as(i8, @bitCast(@as(u8, @intCast(i))));
        tab[i] = scale_factors[@intCast(std.math.clamp(e, 0, 24))];
    }
    break :blk tab;
};

/// 反量化（指数以 i8 位模式直接查表）。
inline fn dequantizeCoeffByte(mantissa: i32, exp_byte: i8) f32 {
    return @as(f32, @floatFromInt(mantissa)) * deq_tab[@as(u8, @bitCast(exp_byte))];
}

/// bap → 有效量化位数（256 项，已含 bap>15 钳到 15 的规则）。
/// 查表取代每个 bap>=6 系数上的「比较 + 条件传送 + 表索引」。
const qbits_by_bap: [256]u6 = blk: {
    var tab: [256]u6 = undefined;
    for (0..256) |i| {
        tab[i] = @intCast(t.quantization_tab[@min(i, 15)]);
    }
    break :blk tab;
};

/// bap → 「保留最高 qbits 位」的掩码（256 项 u64）。
/// 与 qbits_by_bap 配合，把 bap>=6 的「符号扩展 → 左移 (32-qbits) → 算术右移 8」
/// 三步换成「与掩码 + 算术右移 40」两步：掩码取到位于字最高端的 qbits 位有效尾数，
/// 再整体算术右移 40 即得 signext(qbits 位) << (24-qbits)，逐值等价（见单元测试）。
const mask_by_bap: [256]u64 = blk: {
    var tab: [256]u64 = undefined;
    for (0..256) |i| {
        const n: u7 = @intCast(t.quantization_tab[@min(i, 15)]);
        // bap=0 的条目在解码器中不会走到本表；n=0 时移 64 位无定义，置零掩码即可
        tab[i] = if (n == 0) 0 else ~@as(u64, 0) << @intCast(64 - n);
    }
    break :blk tab;
};

/// 8 字节大端窗口加载（窗口起点为 byte_pos）。
/// fast=true：调用方已保证 byte_pos+8 <= data.len，直接单次大端加载；
/// fast=false：窗口越界时逐字节拼接并把不足的位补到最低端（与 BitReader 一致）。
inline fn windowWord(comptime fast: bool, data: []const u8, byte_pos: usize) u64 {
    if (fast or byte_pos + 8 <= data.len)
        return std.mem.readInt(u64, data[byte_pos..][0..8], .big);
    var v: u64 = 0;
    var i: usize = 0;
    while (i < 8 and byte_pos + i < data.len) : (i += 1) {
        v = (v << 8) | data[byte_pos + i];
    }
    return v << @intCast((8 - i) * 8);
}

/// 从本地位游标读 n 位（1..=16），成功写入新游标并返回位值，越界返回 null。
/// fast=true：调用方已保证整段区间的位耗不会越过「8 字节窗口安全区」，
/// 直接单次大端 u64 加载取最高位（省掉每次的剩余位与窗口边界检查）；
/// fast=false：与 BitReader.readBits 逐条等价的检查与尾部拼接。
inline fn readLocal(comptime fast: bool, data: []const u8, len: usize, bp: *usize, n: u6) ?u32 {
    const p = bp.*;
    if (!fast and p + n > len * 8) return null;
    const byte_pos = p >> 3;
    const off: u6 = @intCast(p & 7);
    const word: u64 = windowWord(fast, data, byte_pos);
    bp.* = p + n;
    const aligned: u64 = word << off;
    const rsh: u6 = @intCast(@as(u7, 64) - n);
    return @truncate(aligned >> rsh);
}

/// 逐系数尾数解包 + 反量化的主循环，处理 [freq, end_freq)。
/// fast=true：只要游标仍在 8 字节窗口安全区（bp <= fast_limit）就无检查直读，
/// 触及边界即停在该系数处交由慢路径收尾；fast=false：逐次做边界检查。
/// 两条路径产出的位值、消耗位数与越界失败点逐位一致。
/// 返回 { 是否位流损坏, 已处理到的 freq }。
const LoopResult = struct { err: bool, freq: usize };

/// 解码单个系数的尾数并反量化写入 coeff_row[freq]；返回 true=位流损坏。
/// bap 分档同 ac3DecodeTransformCoeffsCh 的说明。
inline fn coeffBody(
    comptime fast: bool,
    data: []const u8,
    len: usize,
    bp: *usize,
    freq: usize,
    bap: u8,
    dexp_row: []const i8,
    s: *Ctx,
    coeff_row: []f32,
    dither: bool,
    m: *MantGroups,
) bool {
    // 尾数一律以 f32 落定：bap<=5 直接取 f32 表（省掉每系数一次 cvtsi2ss），
    // bap0 抖动与 bap>=6 由位流/PRNG 产生，仅在这两档做一次转换。
    var mant_f: f32 = 0;
    switch (bap) {
        0 => {
            if (dither) {
                const r = s.jitter.next();
                const mantissa: i32 = @bitCast(@as(u32, ((r >> 8) *% 181) >> 8) -% 5931008);
                mant_f = @floatFromInt(mantissa);
            } else {
                // 无位数、无抖动 → 系数恒 0（免去 float 反量化）
                coeff_row[freq] = 0;
                return false;
            }
        },
        1 => {
            if (m.b1 != 0) {
                m.b1 -= 1;
                mant_f = m.b1_mant[@intCast(m.b1)];
            } else {
                const bits = readLocal(fast, data, len, bp, 5) orelse return true;
                mant_f = t.bap1_mantissas_f[bits][0];
                m.b1_mant[1] = t.bap1_mantissas_f[bits][1];
                m.b1_mant[0] = t.bap1_mantissas_f[bits][2];
                m.b1 = 2;
            }
        },
        2 => {
            if (m.b2 != 0) {
                m.b2 -= 1;
                mant_f = m.b2_mant[@intCast(m.b2)];
            } else {
                const bits = readLocal(fast, data, len, bp, 7) orelse return true;
                mant_f = t.bap2_mantissas_f[bits][0];
                m.b2_mant[1] = t.bap2_mantissas_f[bits][1];
                m.b2_mant[0] = t.bap2_mantissas_f[bits][2];
                m.b2 = 2;
            }
        },
        3 => {
            mant_f = t.bap3_mantissas_f[readLocal(fast, data, len, bp, 3) orelse return true];
        },
        4 => {
            if (m.b4 != 0) {
                m.b4 = 0;
                mant_f = m.b4_mant;
            } else {
                const bits = readLocal(fast, data, len, bp, 7) orelse return true;
                mant_f = t.bap4_mantissas_f[bits][0];
                m.b4_mant = t.bap4_mantissas_f[bits][1];
                m.b4 = 1;
            }
        },
        5 => {
            mant_f = t.bap5_mantissas_f[readLocal(fast, data, len, bp, 4) orelse return true];
        },
        else => {
            const qbits: u6 = qbits_by_bap[bap];
            const p = bp.*;
            if (!fast and p + qbits > len * 8) return true;
            const byte_pos = p >> 3;
            const off: u6 = @intCast(p & 7);
            const word = windowWord(fast, data, byte_pos);
            bp.* = p + qbits;
            // 掩码留高位 + 算术右移 40 = signext(qbits 位) << (24-qbits)
            const v: i64 = @as(i64, @bitCast((word << off) & mask_by_bap[bap])) >> 40;
            mant_f = @floatFromInt(@as(i32, @truncate(v)));
        },
    }
    coeff_row[freq] = mant_f * deq_tab[@as(u8, @bitCast(dexp_row[freq]))];
    return false;
}

inline fn decodeCoeffsLoop(
    comptime fast: bool,
    data: []const u8,
    len: usize,
    bp: *usize,
    freq_in: usize,
    end_freq: usize,
    fast_limit: usize,
    s: *Ctx,
    bap_row: []const u8,
    dexp_row: []const i8,
    coeff_row: []f32,
    dither: bool,
    m: *MantGroups,
) LoopResult {
    var freq: usize = freq_in;
    if (!fast) {
        while (freq < end_freq) : (freq += 1) {
            if (coeffBody(false, data, len, bp, freq, bap_row[freq], dexp_row, s, coeff_row, dither, m))
                return .{ .err = true, .freq = freq };
        }
        return .{ .err = false, .freq = freq };
    }
    // 分块无检查直读：单个系数至多耗 16 位，故剩余安全位数 / 16 个系数可整块跳过
    // 「游标越界」判定；块外的收尾回到判定，越界失败点与原逐系数判定一致。
    while (freq < end_freq) {
        if (bp.* > fast_limit) break;
        const safe_cnt: usize = (fast_limit - bp.*) / 16;
        if (safe_cnt == 0) break;
        const stop: usize = @min(end_freq, freq + safe_cnt);
        while (freq < stop) : (freq += 1) {
            if (coeffBody(true, data, len, bp, freq, bap_row[freq], dexp_row, s, coeff_row, dither, m))
                return .{ .err = true, .freq = freq };
        }
    }
    return .{ .err = false, .freq = freq };
}
/// 耦合变换系数（对照 C calc_transform_coeffs_cpl）。
/// 逐耦合带，把耦合声道系数按 cpl_coord 比例写入各在耦合中的声道；
/// 立体声中声道 ch==2 且该带 phase_flags 置位时取反。
pub fn calcTransformCoeffsCpl(s: *Ctx) void {
    var bin: usize = @intCast(s.start_freq[t.CPL_CH]);
    var band: usize = 0;
    while (band < @as(usize, @intCast(s.num_cpl_bands))) : (band += 1) {
        const band_start = bin;
        const band_end = bin + @as(usize, s.cpl_band_sizes[band]);
        var ch: usize = 1;
        while (ch <= @as(usize, @intCast(s.fbw_channels))) : (ch += 1) {
            if (s.channel_in_cpl[ch] != 0) {
                const cpl_coord: f32 = @as(f32, @floatFromInt(s.cpl_coords[ch][band])) * (1.0 / @as(f32, 1 << 23));
                var b: usize = band_start;
                while (b < band_end) : (b += 1) {
                    s.coeffs[ch][b] = s.coeffs[t.CPL_CH][b] * cpl_coord;
                }
                if (ch == 2 and s.phase_flags[band] != 0) {
                    var b2: usize = band_start;
                    while (b2 < band_end) : (b2 += 1) {
                        s.coeffs[2][b2] = -s.coeffs[2][b2];
                    }
                }
            }
        }
        bin = band_end;
    }
}

/// 单声道尾数解包 + 反量化（对照 C ac3_decode_transform_coeffs_ch）。
/// bap 分档：
///   0   ：无位数（抖动时用 LCG 伪随机尾数，否则 0）
///   1   ：3 值 5 位组，m.b1_mant 缓存（表 7.20）
///   2   ：3 值 7 位组，m.b2_mant 缓存（表 7.22）
///   3   ：bap3_mantissas[3 位]（7 级对称量化）
///   4   ：2 值 7 位组，m.b4_mant 缓存（表 7.21）
///   5   ：bap5_mantissas[4 位]（15 级对称量化）
///   6-15：get_sbits(quantization_tab[bap]) 有符号位，符号扩展至 24 位
/// 返回 true=位流损坏。
pub fn ac3DecodeTransformCoeffsCh(s: *Ctx, ch_index: usize, m: *MantGroups) bool {
    const start_freq: usize = @intCast(s.start_freq[ch_index]);
    const end_freq: usize = @intCast(s.end_freq[ch_index]);
    if (end_freq <= start_freq) return false;
    const dither = (ch_index == t.CPL_CH) or (s.dither_flag[ch_index] != 0);
    const gb = &s.gb;
    const bap_row = s.bap[ch_index][0..end_freq];
    const dexp_row = s.dexps[ch_index][0..end_freq];
    const coeff_row = s.coeffs[ch_index][0..end_freq];

    // 本地位游标：把 gb.bit_pos / data / len 提到循环外的寄存器里，
    // 退出（含位流损坏返回）时统一回写，位流推进与逐次 readBits 完全一致。
    const data = gb.data;
    const len = data.len;
    var bp: usize = gb.bit_pos;
    var freq: usize = start_freq;
    // 快路径安全区上界：bp <= (len-8)*8 时既有 (bp>>3)+8 <= len（8 字节窗口可直读），
    // 又有 bp+16 <= len*8（单系数至多读 16 位），因此无需逐位检查。
    // 帧尾 8 字节余量内自动切换到逐次检查的慢路径，失败点不变。
    if (len >= 8) {
        const r = decodeCoeffsLoop(true, data, len, &bp, freq, end_freq, (len - 8) * 8, s, bap_row, dexp_row, coeff_row, dither, m);
        if (r.err) {
            gb.bit_pos = bp;
            return true;
        }
        freq = r.freq;
    }
    if (freq < end_freq) {
        const r = decodeCoeffsLoop(false, data, len, &bp, freq, end_freq, 0, s, bap_row, dexp_row, coeff_row, dither, m);
        gb.bit_pos = bp;
        return r.err;
    }
    gb.bit_pos = bp;
    return false;
}

/// 消除耦合区零尾数抖动（对照 C remove_dithering）。
/// 在耦合中的声道若未用抖动，其耦合区内耦合声道 bap=0 的系数清零。
pub fn removeDithering(s: *Ctx) void {
    var ch: usize = 1;
    while (ch <= @as(usize, @intCast(s.fbw_channels))) : (ch += 1) {
        if (s.dither_flag[ch] == 0 and s.channel_in_cpl[ch] != 0) {
            var i: usize = @intCast(s.start_freq[t.CPL_CH]);
            const e: usize = @intCast(s.end_freq[t.CPL_CH]);
            while (i < e) : (i += 1) {
                if (s.bap[t.CPL_CH][i] == 0) {
                    s.coeffs[ch][i] = 0;
                }
            }
        }
    }
}

fn getSbits(gb: *BitReader, n: u6) !i32 {
    const v = try gb.readBits(n);
    const sign_bit: u32 = @as(u32, 1) << @intCast(n - 1);
    if ((v & sign_bit) != 0) {
        return @as(i32, @bitCast(v | (~@as(u32, 0) << @intCast(n))));
    }
    return @as(i32, @intCast(v));
}

/// AHT 6 点 IDCT（对照 C eac3dec.c idct6，24 位定点）。
/// 中间乘法用 i64 避免 i32 溢出（C 中 int 乘法理论 UB，实际值不越界）。
fn idct6(pre_mant: *[6]i32) void {
    const c0: i64 = t.aht_coeff_0;
    const c1: i64 = t.aht_coeff_1;
    const c2: i64 = t.aht_coeff_2;

    const odd1 = pre_mant[1] - pre_mant[3] - pre_mant[5];

    var even2: i32 = @intCast((@as(i64, pre_mant[2]) * c0) >> 23);
    const tmp: i32 = @intCast((@as(i64, pre_mant[4]) * c1) >> 23);
    const odd0: i32 = @intCast((@as(i64, pre_mant[1] + pre_mant[5]) * c2) >> 23);

    var even0 = pre_mant[0] + (tmp >> 1);
    const even1 = pre_mant[0] - tmp;

    var tmp2 = even0;
    even0 = tmp2 + even2;
    even2 = tmp2 - even2;

    tmp2 = odd0;
    const odd0b = tmp2 + pre_mant[1] + pre_mant[3];
    const odd2 = tmp2 + pre_mant[5] - pre_mant[3];

    pre_mant[0] = even0 + odd0b;
    pre_mant[1] = even1 + odd1;
    pre_mant[2] = even2 + odd2;
    pre_mant[3] = even2 - odd2;
    pre_mant[4] = even1 - odd1;
    pre_mant[5] = even0 - odd0b;
}

/// E-AC-3 AHT 变换系数解码（对照 C ff_eac3_decode_transform_coeffs_aht_ch）。
/// 解码全部 6 块的 pre_mantissa；调用方须在块 0 时调用。
fn decodeTransformCoeffsAht(s: *Ctx, ch: usize) bool {
    const gb = &s.gb;
    const start: usize = @intCast(s.start_freq[ch]);
    const end: usize = @intCast(s.end_freq[ch]);

    const gaq_mode: u32 = gb.readBits(2) catch return true;
    const end_bap: i32 = if (gaq_mode < 2) 12 else 17;

    var gaq_gain: [t.AC3_MAX_COEFS]i32 = undefined;
    var gs: usize = 0;
    if (gaq_mode == 1 or gaq_mode == 2) {
        var bin = start;
        while (bin < end) : (bin += 1) {
            const bap: i32 = s.bap[ch][bin];
            if (bap > 7 and bap < end_bap) {
                gaq_gain[gs] = @intCast((gb.readBits(1) catch return true) << @intCast(gaq_mode - 1));
                gs += 1;
            }
        }
    } else if (gaq_mode == 3) {
        var gc: i32 = 2;
        var bin = start;
        while (bin < end) : (bin += 1) {
            const bap: i32 = s.bap[ch][bin];
            if (bap > 7 and bap < 17) {
                gc += 1;
                if (gc == 3) {
                    var group_code: u32 = gb.readBits(5) catch return true;
                    if (group_code > 26) group_code = 26;
                    const row = t.ungroup_3_in_5_bits_tab[@as(usize, group_code)];
                    gaq_gain[gs] = row[0];
                    gs += 1;
                    gaq_gain[gs] = row[1];
                    gs += 1;
                    gaq_gain[gs] = row[2];
                    gs += 1;
                    gc = 0;
                }
            }
        }
    }

    gs = 0;
    var bin = start;
    while (bin < end) : (bin += 1) {
        const hebap: usize = @intCast(s.bap[ch][bin]);
        const bits: u32 = t.eac3_bits_vs_hebap[hebap];
        if (hebap == 0) {
            for (0..6) |blk| {
                s.pre_mantissa[ch][bin][blk] = @bitCast((s.jitter.next() & 0x7FFFFF) -% 0x400000);
            }
        } else if (hebap < 8) {
            const v: usize = @intCast(gb.readBits(@intCast(bits)) catch return true);
            const vq: *const [6]i16 = switch (hebap) {
                1 => &t.vq_hebap1[v],
                2 => &t.vq_hebap2[v],
                3 => &t.vq_hebap3[v],
                4 => &t.vq_hebap4[v],
                5 => &t.vq_hebap5[v],
                6 => &t.vq_hebap6[v],
                else => &t.vq_hebap7[v],
            };
            for (0..6) |blk| {
                s.pre_mantissa[ch][bin][blk] = @as(i32, vq[blk]) << 8;
            }
        } else {
            const log_gain: u32 = if (gaq_mode != 0 and @as(i32, @intCast(hebap)) < end_bap) blk: {
                const lg: u32 = @intCast(gaq_gain[gs]);
                gs += 1;
                break :blk lg;
            } else 0;
            const gbits: u6 = @intCast(@as(i32, @intCast(bits)) - @as(i32, @intCast(log_gain)));
            for (0..6) |blk| {
                var mant: i32 = getSbits(gb, gbits) catch return true;
                if (log_gain != 0 and mant == -(@as(i32, 1) << @as(u5, @intCast(gbits - 1)))) {
                    const mbits: u6 = @intCast(@as(i32, @intCast(bits)) - (2 - @as(i32, @intCast(log_gain))));
                    mant = getSbits(gb, mbits) catch return true;
                    mant = @as(i32, @bitCast(@as(u32, @bitCast(mant)) << @as(u5, @intCast(23 - (mbits - 1)))));
                    const b: i32 = if (mant >= 0)
                        @as(i32, 1) << @as(u5, @intCast(23 - log_gain))
                    else
                        @as(i32, t.eac3_gaq_remap_2_4_b[hebap - 8][log_gain - 1]) << 8;
                    mant += @as(i32, @intCast((@as(i64, t.eac3_gaq_remap_2_4_a[hebap - 8][log_gain - 1]) * mant) >> 15)) + b;
                } else {
                    mant *= @as(i32, 1) << @as(u5, @intCast(24 - bits));
                    if (log_gain == 0) {
                        mant += @as(i32, @intCast((@as(i64, t.eac3_gaq_remap_1[hebap - 8]) * mant) >> 15));
                    }
                }
                s.pre_mantissa[ch][bin][blk] = mant;
            }
        }
        idct6(&s.pre_mantissa[ch][bin]);
    }
    return false;
}

/// 单声道变换系数分发（对照 C decode_transform_coeffs_ch）。
/// channel_uses_aht 时块 0 解码全部 6 块 pre_mantissa，每块反量化。
pub fn decodeTransformCoeffsCh(s: *Ctx, blk: i32, ch: usize, m: *MantGroups) bool {
    if (s.channel_uses_aht[ch] == 0) {
        return ac3DecodeTransformCoeffsCh(s, ch, m);
    }
    if (blk == 0) {
        if (decodeTransformCoeffsAht(s, ch)) return true;
    }
    const blk_u: usize = @intCast(blk);
    var bin: usize = @intCast(s.start_freq[ch]);
    const end: usize = @intCast(s.end_freq[ch]);
    while (bin < end) : (bin += 1) {
        s.coeffs[ch][bin] = dequantizeCoeffByte(s.pre_mantissa[ch][bin][blk_u], s.dexps[ch][bin]);
    }
    return false;
}

/// 整帧变换系数解码（对照 C decode_transform_coeffs）。
/// 逐声道解码；首个在耦合中的声道之后紧跟耦合声道与 calcTransformCoeffsCpl；
/// 每声道把 [end_freq, 256) 清零；最后 removeDithering。
/// 返回 true=位流损坏。
pub fn decodeTransformCoeffs(s: *Ctx, blk: i32) bool {
    var m: MantGroups = .{};
    var got_cplchan = false;

    const n_ch: usize = @intCast(s.channels);
    var ch: usize = 1;
    while (ch <= n_ch) : (ch += 1) {
        if (decodeTransformCoeffsCh(s, blk, ch, &m)) return true;
        var end: usize = undefined;
        if (s.channel_in_cpl[ch] != 0) {
            if (!got_cplchan) {
                if (decodeTransformCoeffsCh(s, blk, t.CPL_CH, &m)) return true;
                calcTransformCoeffsCpl(s);
                got_cplchan = true;
            }
            end = @intCast(s.end_freq[t.CPL_CH]);
        } else {
            end = @intCast(s.end_freq[ch]);
        }
        while (end < t.AC3_MAX_COEFS) : (end += 1) {
            s.coeffs[ch][end] = 0;
        }
    }

    removeDithering(s);
    return false;
}

// ---------------------------------------------------------------------------
// 单元测试（`zig test mantissa.zig`）
// ---------------------------------------------------------------------------

const std = @import("std");

test "dequantizeCoeff: mantissa=1000 exp=2 → 250.0" {
    // 1000 * 2^-2 = 250.0
    try std.testing.expectEqual(@as(f32, 250.0), dequantizeCoeff(1000, 2));
    try std.testing.expectEqual(@as(f32, 1.0), dequantizeCoeff(1, 0));
    try std.testing.expectEqual(@as(f32, -0.5), dequantizeCoeff(-1, 1));
    try std.testing.expectEqual(@as(f32, 16777216.0), dequantizeCoeff(16777216, 0));
    try std.testing.expectEqual(@as(f32, 1.0), dequantizeCoeff(16777216, 24));
}

test "deq_tab/qbits_by_bap: 256-entry table matches per-value clamping" {
    // 指数以 i8 位模式全枚举：负数钳到 0、>24 钳到 24
    for (0..256) |i| {
        const e: i32 = @as(i8, @bitCast(@as(u8, @intCast(i))));
        for ([_]i32{ -16777215, -5931008, -1, 0, 1, 7190235, 7829367, 16777215 }) |m| {
            try std.testing.expectEqual(dequantizeCoeff(m, e), dequantizeCoeffByte(m, @bitCast(@as(u8, @intCast(i)))));
        }
    }
    // bap → qbits：bap<=15 查表，bap>15 钳到 15（16 位）
    for (0..256) |bap| {
        try std.testing.expectEqual(@as(u6, @intCast(t.quantization_tab[@min(bap, 15)])), qbits_by_bap[bap]);
    }
}

test "bap>=6 mantissa: top-bit align + arithmetic shift right 8 equals sign-extend then shift left" {
    const q = [_]u6{ 5, 6, 7, 8, 9, 10, 11, 12, 14, 16 };
    for (q) |qbits| {
        const mask: u32 = (@as(u32, 1) << @intCast(@as(u32, qbits) - 1) << 1) - 1;
        const sign_bit: u32 = @as(u32, 1) << @intCast(@as(u32, qbits) - 1);
        const cands = [_]u32{ 0, 1, sign_bit - 1, sign_bit, mask, 0x1555 };
        for (cands) |raw0| {
            const raw: u32 = raw0 & mask;
            // 原实现：get_sbits 符号扩展，再 (unsigned) << (24 - qbits)
            const sh: u5 = @intCast(32 - @as(u32, qbits));
            const sbits: i32 = @as(i32, @bitCast(raw << sh)) >> sh;
            const um: u32 = @as(u32, @bitCast(sbits)) << @intCast(24 - @as(u32, qbits));
            const old: i32 = @bitCast(um);
            // 现实现：直接对齐最高位，再算术右移 8 位补符号
            const new: i32 = @as(i32, @bitCast(raw << @intCast(32 - @as(u32, qbits)))) >> 8;
            try std.testing.expectEqual(old, new);
        }
    }
}

test "mask_by_bap + arithmetic shift right 40: matches top-bit align then shift right 8 per value" {
    // 覆盖 bap 6..15（qbits 5..16）以及 >15 的钳位条目
    var bap: usize = 6;
    while (bap < 256) : (bap += 1) {
        const n: u6 = qbits_by_bap[bap];
        const limit: u64 = @as(u64, 1) << n;
        const step: u64 = if (n <= 8) 1 else 101;
        var raw: u64 = 0;
        while (raw < limit) : (raw += step) {
            // 参照：qbits 位无符号值左移到位 31、算术右移 8（旧实现）
            const expect: i32 = @as(i32, @bitCast(@as(u32, @truncate(raw)) << @intCast(32 - @as(u32, n)))) >> 8;
            // 现实现：掩码留高位后整体算术右移 40
            const got: i32 = @truncate(@as(i64, @bitCast((raw << @intCast(64 - @as(u32, n))) & mask_by_bap[bap])) >> 40);
            try std.testing.expectEqual(expect, got);
        }
    }
}

test "windowWord: fast path matches byte-by-byte assembly when the window is complete" {
    var data: [16]u8 = undefined;
    for (0..16) |i| data[i] = @truncate(i * 37 + 11);
    for (0..9) |bp| {
        try std.testing.expectEqual(windowWord(true, &data, bp), windowWord(false, &data, bp));
    }
    // 窗口越界：慢路径把不足的字节补到最低端，仍可正常取值（不越界读）
    const short = data[0..11];
    for ([_]usize{ 4, 5, 6 }) |bp| {
        _ = windowWord(false, short, bp);
    }
}

test "JitterRng: first 14 draws match the reference sequence" {
    var lcg: JitterRng = .{};
    lcg.init(0);
    const expected = [_]u32{
        3871727025, 2377540866, 3249482316, 1094828782, 1054253117,
        298508994,  411131605,  76776409,   1018776758, 2310341264,
        330524499,  777130914,  466047169,  2028893094,
    };
    for (expected) |e| {
        try std.testing.expectEqual(e, lcg.next());
    }
}

test "tables: bap3/bap5 tables match symmetric dequant" {
    t.initStatic();
    try std.testing.expectEqual(@as(i32, -7190235), t.bap3_mantissas[0]);
    try std.testing.expectEqual(@as(i32, 7190235), t.bap3_mantissas[6]);
    try std.testing.expectEqual(@as(i32, -7829367), t.bap5_mantissas[0]);
    try std.testing.expectEqual(@as(i32, 7829367), t.bap5_mantissas[14]);
    try std.testing.expectEqual(@as(i32, 0), t.bap5_mantissas[15]);
}

test "mantissa f32 mirror table: equals i32->f32 per value and dequantizes bit-identically to the integer path" {
    t.initStatic();
    const exact = struct {
        fn chk(iv: i32, fv: f32) !void {
            // |v| <= 2^24 ⇒ i32→f32 精确（f32 尾数 24 位），
            // 故镜像表的常量与运行时 @floatFromInt 必须逐值相等。
            try std.testing.expect(@abs(iv) <= (@as(i32, 1) << 24));
            try std.testing.expectEqual(@as(f32, @floatFromInt(iv)), fv);
        }
    }.chk;
    // bap 1 / 2 / 4（运行时生成的 i32 表 + 对应 f32 镜像）
    for (0..32) |i| {
        for (0..3) |j| try exact(t.bap1_mantissas[i][j], t.bap1_mantissas_f[i][j]);
    }
    for (0..128) |i| {
        for (0..3) |j| try exact(t.bap2_mantissas[i][j], t.bap2_mantissas_f[i][j]);
        for (0..2) |j| try exact(t.bap4_mantissas[i][j], t.bap4_mantissas_f[i][j]);
    }
    // bap 3 / 5（comptime 常量表 + f32 镜像）
    for (0..8) |i| try exact(t.bap3_mantissas[i], t.bap3_mantissas_f[i]);
    for (0..16) |i| try exact(t.bap5_mantissas[i], t.bap5_mantissas_f[i]);

    // 反量化等价：整数路径 (int → f32) * 2^-exp 与 f32 直取 * 2^-exp 逐位一致
    for (0..256) |eb| {
        const e: i8 = @bitCast(@as(u8, @intCast(eb)));
        for (0..32) |i| {
            for (0..3) |j| {
                try std.testing.expectEqual(
                    dequantizeCoeffByte(t.bap1_mantissas[i][j], e),
                    t.bap1_mantissas_f[i][j] * deq_tab[@as(u8, @bitCast(e))],
                );
                try std.testing.expectEqual(
                    dequantizeCoeffByte(t.bap2_mantissas[i][j], e),
                    t.bap2_mantissas_f[i][j] * deq_tab[@as(u8, @bitCast(e))],
                );
            }
        }
        for (0..8) |i| {
            try std.testing.expectEqual(
                dequantizeCoeffByte(t.bap3_mantissas[i], e),
                t.bap3_mantissas_f[i] * deq_tab[@as(u8, @bitCast(e))],
            );
        }
        for (0..16) |i| {
            try std.testing.expectEqual(
                dequantizeCoeffByte(t.bap5_mantissas[i], e),
                t.bap5_mantissas_f[i] * deq_tab[@as(u8, @bitCast(e))],
            );
        }
    }
}
