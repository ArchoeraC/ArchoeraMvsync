// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: BSD-3-Clause
// EraSync — ArchoeraMvsync 音频内核
//
// ⚠ 衍生作品：移植 / 对照自 WavPack（BSD-3-Clause，David Bryant 等）。
// 上游版权归 WavPack 作者所有；本文件按 BSD-3-Clause 分发，
// 逐文件溯源见 audio-engine/THIRD-PARTY-LICENSES.md。

const std = @import("std");
const Error = @import("../../error.zig").Error;
const io = @import("../../io.zig");
const decoder = @import("../../decoder.zig");
const bitreader = @import("bitreader.zig");
const apev2 = @import("../apev2.zig");

const BitReader = bitreader.BitReader;
const VTable = decoder.Decoder.VTable;

// ---------------------------------------------------------------------------
// 常量（对齐 WavPack 规范 / 验收基准 wavpack.h 取值）
// ---------------------------------------------------------------------------

const MAX_TERMS = 16;
const MAX_TERM = 8;
const header_size = 32;
const WV_MAX_SAMPLES = 150000;
/// 单块内存上限（DATA 最大 ≈ samples×4×2 声道，16MB 为恶意 ckSize 兜底）
const block_cap = 16 * 1024 * 1024;
/// 单包最多块数（声道上限兜底；实际 ≤ 8）
const max_blocks_per_packet = 64;

// 块标志
const F_MONO = 0x00000004;
const F_JOINT_STEREO = 0x00000010;
const F_CROSS_DECORR = 0x00000020;
const F_FLOAT_DATA = 0x00000080;
const F_INT32_DATA = 0x00000100;
const F_FALSE_STEREO = 0x40000000;
const F_DSD_DATA = 0x80000000;
const F_HYBRID_MODE = 0x00000008;
const F_HYBRID_BITRATE = 0x00000200;
const F_HYBRID_BALANCE = 0x00000400;
const F_INITIAL_BLOCK = 0x00000800;
const F_FINAL_BLOCK = 0x00001000;

// metadata ID 标志
const IDF_MASK: u8 = 0x3F;
const IDF_ODD: u8 = 0x40;
const IDF_LONG: u8 = 0x80;

// WP_ID
const ID_DECTERMS = 2;
const ID_DECWEIGHTS = 3;
const ID_DECSAMPLES = 4;
const ID_ENTROPY = 5;
const ID_HYBRID = 6;
const ID_FLOATINFO = 8;
const ID_INT32INFO = 9;
const ID_DATA = 10;
const ID_EXTRABITS = 12;
const ID_CHANINFO = 13;
const ID_SAMPLE_RATE = 0x27;

// float 标志（WV_FLT_*）
const FFLT_SHIFT_ONES = 0x01;
const FFLT_SHIFT_SAME = 0x02;
const FFLT_SHIFT_SENT = 0x04;
const FFLT_ZERO_SENT = 0x08;
const FFLT_ZERO_SIGN = 0x10;

/// 采样率表（wv_rates[16]，索引 = flags>>23 & 0xf；0xf = 自定义走 SAMPLE_RATE）
const rate_table = [16]u32{
    6000,  8000,  9600,  11025, 12000, 16000, 22050,  24000,
    32000, 44100, 48000, 64000, 88200, 96000, 192000, 0,
};

/// 指数表（17 位定点 2^(i/256) 的低字节；与参考实现一致的数据表）
const exp2_table = [256]u8{
    0x00, 0x01, 0x01, 0x02, 0x03, 0x03, 0x04, 0x05, 0x06, 0x06, 0x07, 0x08, 0x08, 0x09, 0x0a, 0x0b,
    0x0b, 0x0c, 0x0d, 0x0e, 0x0e, 0x0f, 0x10, 0x10, 0x11, 0x12, 0x13, 0x13, 0x14, 0x15, 0x16, 0x16,
    0x17, 0x18, 0x19, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1d, 0x1e, 0x1f, 0x20, 0x20, 0x21, 0x22, 0x23,
    0x24, 0x24, 0x25, 0x26, 0x27, 0x28, 0x28, 0x29, 0x2a, 0x2b, 0x2c, 0x2c, 0x2d, 0x2e, 0x2f, 0x30,
    0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x3a, 0x3b, 0x3c, 0x3d,
    0x3e, 0x3f, 0x40, 0x41, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x48, 0x49, 0x4a, 0x4b,
    0x4c, 0x4d, 0x4e, 0x4f, 0x50, 0x51, 0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a,
    0x5b, 0x5c, 0x5d, 0x5e, 0x5e, 0x5f, 0x60, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
    0x6a, 0x6b, 0x6c, 0x6d, 0x6e, 0x6f, 0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79,
    0x7a, 0x7b, 0x7c, 0x7d, 0x7e, 0x7f, 0x80, 0x81, 0x82, 0x83, 0x84, 0x85, 0x87, 0x88, 0x89, 0x8a,
    0x8b, 0x8c, 0x8d, 0x8e, 0x8f, 0x90, 0x91, 0x92, 0x93, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0x9b,
    0x9c, 0x9d, 0x9f, 0xa0, 0xa1, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa8, 0xa9, 0xaa, 0xab, 0xac, 0xad,
    0xaf, 0xb0, 0xb1, 0xb2, 0xb3, 0xb4, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xbc, 0xbd, 0xbe, 0xbf, 0xc0,
    0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc8, 0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf, 0xd0, 0xd2, 0xd3, 0xd4,
    0xd6, 0xd7, 0xd8, 0xd9, 0xdb, 0xdc, 0xdd, 0xde, 0xe0, 0xe1, 0xe2, 0xe4, 0xe5, 0xe6, 0xe8, 0xe9,
    0xea, 0xec, 0xed, 0xee, 0xf0, 0xf1, 0xf2, 0xf4, 0xf5, 0xf6, 0xf8, 0xf9, 0xfa, 0xfc, 0xfd, 0xff,
};

/// 对数表（log2_table，17 位定点小数低字节）
const log2_table = [256]u8{
    0x00, 0x01, 0x03, 0x04, 0x06, 0x07, 0x09, 0x0a, 0x0b, 0x0d, 0x0e, 0x10, 0x11, 0x12, 0x14, 0x15,
    0x16, 0x18, 0x19, 0x1a, 0x1c, 0x1d, 0x1e, 0x20, 0x21, 0x22, 0x24, 0x25, 0x26, 0x28, 0x29, 0x2a,
    0x2c, 0x2d, 0x2e, 0x2f, 0x31, 0x32, 0x33, 0x34, 0x36, 0x37, 0x38, 0x39, 0x3b, 0x3c, 0x3d, 0x3e,
    0x3f, 0x41, 0x42, 0x43, 0x44, 0x45, 0x47, 0x48, 0x49, 0x4a, 0x4b, 0x4d, 0x4e, 0x4f, 0x50, 0x51,
    0x52, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x5c, 0x5d, 0x5e, 0x5f, 0x60, 0x61, 0x62, 0x63,
    0x64, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x6b, 0x6c, 0x6d, 0x6e, 0x6f, 0x70, 0x71, 0x72, 0x73, 0x74,
    0x76, 0x77, 0x78, 0x79, 0x7a, 0x7b, 0x7c, 0x7d, 0x7e, 0x7f, 0x80, 0x81, 0x82, 0x83, 0x84, 0x85,
    0x86, 0x87, 0x88, 0x89, 0x8a, 0x8b, 0x8c, 0x8d, 0x8e, 0x8f, 0x90, 0x91, 0x92, 0x93, 0x94, 0x95,
    0x96, 0x97, 0x98, 0x99, 0x9a, 0x9b, 0x9b, 0x9c, 0x9d, 0x9e, 0x9f, 0xa0, 0xa1, 0xa2, 0xa3, 0xa4,
    0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xa9, 0xaa, 0xab, 0xac, 0xad, 0xae, 0xaf, 0xb0, 0xb1, 0xb2, 0xb2,
    0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xb9, 0xba, 0xbb, 0xbc, 0xbd, 0xbe, 0xbf, 0xc0, 0xc0,
    0xc1, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xcb, 0xcb, 0xcc, 0xcd, 0xce,
    0xcf, 0xd0, 0xd0, 0xd1, 0xd2, 0xd3, 0xd4, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd8, 0xd9, 0xda, 0xdb,
    0xdc, 0xdc, 0xdd, 0xde, 0xdf, 0xe0, 0xe0, 0xe1, 0xe2, 0xe3, 0xe4, 0xe4, 0xe5, 0xe6, 0xe7, 0xe7,
    0xe8, 0xe9, 0xea, 0xea, 0xeb, 0xec, 0xed, 0xee, 0xee, 0xef, 0xf0, 0xf1, 0xf1, 0xf2, 0xf3, 0xf4,
    0xf4, 0xf5, 0xf6, 0xf7, 0xf7, 0xf8, 0xf9, 0xf9, 0xfa, 0xfb, 0xfc, 0xfc, 0xfd, 0xfe, 0xff, 0xff,
};

// ---------------------------------------------------------------------------
// 数学原语（17 位定点对数/指数域）
// ---------------------------------------------------------------------------

/// 2^(val/256)（17 位定点）。整数部分 > 31 → 溢出哨兵（真实数据不会出现）。
fn wpExp2(val: i16) i32 {
    var v: i32 = val;
    var neg = false;
    if (v < 0) {
        v = -v;
        neg = true;
    }
    var res: i32 = @as(i32, exp2_table[@as(u8, @truncate(@as(u32, @bitCast(v))))]) | 0x100;
    const shift: i32 = v >> 8;
    if (shift > 31) return std.math.minInt(i32);
    res = if (shift > 9) res << @intCast(shift - 9) else res >> @intCast(9 - shift);
    return if (neg) -res else res;
}

/// 最高位索引（floor(log2(x))，x > 0）
fn log2Floor(x: u32) u6 {
    return @intCast(31 - @clz(x));
}

/// 256·log2(val)（17 位定点）
fn wpLog2(val: u32) i32 {
    if (val == 0) return 0;
    if (val == 1) return 256;
    const v = val +% (val >> 9);
    const bits: i32 = @intCast(@as(u32, log2Floor(v)) + 1);
    const frac: u32 = if (bits < 9)
        (v << @intCast(9 - bits)) & 0xFF
    else
        (v >> @intCast(bits - 9)) & 0xFF;
    return (bits << 8) + @as(i32, log2_table[frac]);
}

/// 慢电平衰减（17 位定点，算术右移 = floor）
inline fn levelDecay(a: i32) i32 {
    return (a + 0x80) >> 8;
}

// ---------------------------------------------------------------------------
// 数据结构
// ---------------------------------------------------------------------------

/// 去相关项（自适应预测器状态）
const Decorr = struct {
    delta: i32 = 0,
    value: i32 = 0,
    weightA: i32 = 0,
    weightB: i32 = 0,
    samplesA: [MAX_TERM]i32 = @splat(0),
    samplesB: [MAX_TERM]i32 = @splat(0),
};

/// 声道熵解码状态
const WvChannel = struct {
    median: [3]i32 = @splat(0),
    slow_level: i32 = 0,
    error_limit: i32 = 0,
    bitrate_acc: u32 = 0,
    bitrate_delta: u32 = 0,
};

/// 输出格式（对齐 验收基准 三种输出）
const OutFmt = enum { s16, s32, float };

/// 单块解码上下文（解析 + 熵解码 + 去相关共用）
const BlockCtx = struct {
    crc: u32 = 0,
    crc_extra_bits: u32 = 0,
    samples: u32 = 0,
    frame_flags: u32 = 0,
    sample_rate: u32 = 0,
    terms: usize = 0,
    decorr: [MAX_TERMS]Decorr = @splat(.{}),
    ch: [2]WvChannel = @splat(.{}),
    zero: bool = false,
    one: bool = false,
    zeroes: u32 = 0,
    extra_bits: u32 = 0,
    and_: i32 = 0,
    or_: i32 = 0,
    shift: u5 = 0,
    post_shift: u5 = 0,
    hybrid: bool = false,
    hybrid_bitrate: bool = false,
    hybrid_maxclip: i32 = 0,
    hybrid_minclip: i32 = 0,
    float_flag: u8 = 0,
    float_shift: u5 = 0,
    float_max_exp: i32 = 0,
    stereo: bool = false,
    stereo_in: bool = false,
    joint: bool = false,
    got_extra_bits: bool = false,
    out_fmt: OutFmt = .s16,
    data_br: BitReader = undefined,
    extra_bits_br: BitReader = undefined,
};

// ---------------------------------------------------------------------------
// 熵解码
// ---------------------------------------------------------------------------

/// 区间尾部：k 个符号的 zigzag 编码（LSB-first 位流）。
/// 与 getValueLossless 一并内联进 unpack 循环：位读取状态可留在寄存器，避免逐样本往返内存。
inline fn getTail(br: *BitReader, k: u32) Error!u32 {
    if (k < 1) return 0;
    if (k == 1) return @intCast(try br.readBit()); // p=0,e=0：等价于读 1 位
    const p = log2Floor(k);
    const e: u32 = (@as(u32, 1) << @intCast(p + 1)) -% k -% 1;
    var res = try br.readBits(@intCast(p));
    if (res >= e) {
        res = res *% 2 -% e +% @as(u32, try br.readBit());
    }
    return res;
}

/// GET_MED(n)：median[n]>>4 + 1（≥ 1）
inline fn getMed(c: *const WvChannel, n: u3) i32 {
    return (c.median[n] >> 4) + 1;
}

/// GET_MED(n) 的裸中位数数组版本（供本地化熵解码快路径使用）
inline fn getMedIn(m: *const [3]i32, n: u3) i32 {
    return (m[n] >> 4) + 1;
}

/// 有符号截断除法（除数为 2 的幂 1<<k，k∈0..7）。
/// 负值先补 (div-1) 再算术右移 = floor((x+div-1)/div) = trunc(x/div)，
/// 与 @divTrunc 逐位一致，同时避开运行期变量除法的 idiv（热点每样本 1~3 次）。
inline fn divTruncPow2(x: i32, k: u5) i32 {
    const div: i32 = @as(i32, 1) << k;
    return (x + ((x >> 31) & (div - 1))) >> k;
}

/// DEC_MED(n) 裸数组版本：以 2 的幂收敛（C 语义：u32 回绕 + 截断除法）。
/// 标 inline 且 n 为常量时 k/div 全部常量折叠。
/// acc >= 0 时截断除法即算术右移（合法码流中中位数恒非负），负值走冷分支
/// 保持逐位一致；predict-never 分支既缩短中位数更新依赖链，也少若干调整指令。
inline fn decMedIn(m: *[3]i32, n: u3) void {
    const k: u5 = @intCast(7 - @as(u32, n));
    const div: i32 = @as(i32, 1) << k;
    const v: i32 = m[n];
    const acc: i32 = @bitCast(@as(u32, @bitCast(v)) +% (@as(u32, @intCast(div)) -% 2));
    var quot: i32 = undefined;
    if (acc >= 0) {
        quot = acc >> k;
    } else {
        @branchHint(.unlikely);
        quot = divTruncPow2(acc, k);
    }
    m[n] = @bitCast(@as(u32, @bitCast(v)) -% (@as(u32, @bitCast(quot)) *% 2));
}

/// INC_MED(n) 裸数组版本：以 5 的幂放大
inline fn incMedIn(m: *[3]i32, n: u3) void {
    const k: u5 = @intCast(7 - @as(u32, n));
    const div: i32 = @as(i32, 1) << k;
    const v: i32 = m[n];
    const acc: i32 = @bitCast(@as(u32, @bitCast(v)) +% @as(u32, @intCast(div)));
    var quot: i32 = undefined;
    if (acc >= 0) {
        quot = acc >> k;
    } else {
        @branchHint(.unlikely);
        quot = divTruncPow2(acc, k);
    }
    m[n] = @bitCast(@as(u32, @bitCast(v)) +% (@as(u32, @bitCast(quot)) *% 5));
}

/// DEC_MED(n)：以 2 的幂收敛（C 语义：u32 回绕 + 截断除法）
fn decMed(c: *WvChannel, n: u3) void {
    decMedIn(&c.median, n);
}

/// INC_MED(n)：以 5 的幂放大
fn incMed(c: *WvChannel, n: u3) void {
    incMedIn(&c.median, n);
}

/// 混合模式错误上限更新（仅声道 0 触发，见 getValueGeneral）
fn updateErrorLimit(b: *BlockCtx) Error!void {
    var brv: [2]i32 = undefined;
    var sl: [2]i32 = undefined;
    var i: usize = 0;
    while (i <= @intFromBool(b.stereo_in)) : (i += 1) {
        if (b.ch[i].bitrate_acc > std.math.maxInt(u32) - b.ch[i].bitrate_delta) return error.Corrupt;
        b.ch[i].bitrate_acc +%= b.ch[i].bitrate_delta;
        brv[i] = @intCast(b.ch[i].bitrate_acc >> 16);
        sl[i] = levelDecay(b.ch[i].slow_level);
    }
    if (b.stereo_in and b.hybrid_bitrate) {
        const balance: i32 = (sl[1] - sl[0] + brv[1] + 1) >> 1;
        if (balance > brv[0]) {
            brv[1] = brv[0] * 2;
            brv[0] = 0;
        } else if (-balance > brv[0]) {
            brv[0] *= 2;
            brv[1] = 0;
        } else {
            brv[1] = brv[0] + balance;
            brv[0] -= balance;
        }
    }
    i = 0;
    while (i <= @intFromBool(b.stereo_in)) : (i += 1) {
        b.ch[i].error_limit = if (b.hybrid_bitrate)
            (if (sl[i] - brv[i] > -0x100) wpExp2(@bitCast(@as(u16, @truncate(@as(u32, @bitCast(sl[i] - brv[i] + 0x100)))))) else 0)
        else
            wpExp2(@bitCast(@as(u16, @truncate(@as(u32, @bitCast(brv[i]))))));
    }
}

/// 熵解码一个样本（未去相关）。位流不足 → Corrupt。
/// 普通/混合通用路径（hybrid 或 hybrid_bitrate 开启时）。
fn getValueGeneral(b: *BlockCtx, br: *BitReader, channel: usize) Error!i32 {
    const c = &b.ch[channel];
    var t: i32 = 0;

    // 零块压缩：两声道 median[0] 均 < 2 且无挂起位时，游程编码
    if (b.ch[0].median[0] < 2 and b.ch[1].median[0] < 2 and !b.zero and !b.one) {
        if (b.zeroes != 0) {
            b.zeroes -= 1;
            if (b.zeroes != 0) {
                c.slow_level -= levelDecay(c.slow_level);
                return 0;
            }
        } else {
            const zr = try readZeroRun(br.*);
            br.* = zr.br;
            b.zeroes = zr.z;
            if (b.zeroes != 0) {
                b.ch[0].median = [_]i32{ 0, 0, 0 };
                b.ch[1].median = [_]i32{ 0, 0, 0 };
                c.slow_level -= levelDecay(c.slow_level);
                return 0;
            }
        }
    }

    // 主 unary 前缀（含 16 → 32 位扩展的逃逸路径）
    t = try readUnaryCode(b, br);

    // 混合模式：每对样本（声道 0）更新错误上限
    if (b.hybrid and channel == 0) {
        try updateErrorLimit(b);
    }

    // median 区间 → base/add
    var base: i32 = 0;
    var add: i32 = 0;
    if (t == 0) {
        add = getMedIn(&c.median, 0) - 1;
        decMedIn(&c.median, 0);
    } else if (t == 1) {
        base = getMedIn(&c.median, 0);
        add = getMedIn(&c.median, 1) - 1;
        incMedIn(&c.median, 0);
        decMedIn(&c.median, 1);
    } else if (t == 2) {
        base = getMedIn(&c.median, 0) + getMedIn(&c.median, 1);
        add = getMedIn(&c.median, 2) - 1;
        incMedIn(&c.median, 0);
        incMedIn(&c.median, 1);
        decMedIn(&c.median, 2);
    } else {
        const t_u: u32 = @bitCast(t);
        base = @bitCast(@as(u32, @bitCast(getMedIn(&c.median, 0))) +% @as(u32, @bitCast(getMedIn(&c.median, 1))) +%
            @as(u32, @bitCast(getMedIn(&c.median, 2))) *% (t_u -% 2));
        add = getMedIn(&c.median, 2) - 1;
        incMedIn(&c.median, 0);
        incMedIn(&c.median, 1);
        incMedIn(&c.median, 2);
    }

    // 误差限路径：error_limit==0 走区间尾部，否则逐位二分逼近
    var ret: i32 = 0;
    if (c.error_limit == 0) {
        ret = @bitCast(@as(u32, @bitCast(base)) +% (try getTail(br, @intCast(add))));
    } else {
        var mid: i32 = @bitCast((@as(u32, @bitCast(base)) *% 2 +% @as(u32, @bitCast(add)) +% 1) >> 1);
        while (add > c.error_limit) {
            if (try br.readBit() == 1) {
                add = @bitCast(@as(u32, @bitCast(add)) -% (@as(u32, @bitCast(mid)) -% @as(u32, @bitCast(base))));
                base = mid;
            } else {
                add = @bitCast(@as(u32, @bitCast(mid)) -% @as(u32, @bitCast(base)) -% 1);
            }
            mid = @bitCast((@as(u32, @bitCast(base)) *% 2 +% @as(u32, @bitCast(add)) +% 1) >> 1);
        }
        ret = mid;
    }

    // 符号位 + 混合码率慢电平跟踪
    const sign = try br.readBit();
    if (b.hybrid_bitrate) {
        c.slow_level +%= wpLog2(@bitCast(ret)) - levelDecay(c.slow_level);
    }
    return if (sign != 0) ~ret else ret;
}

/// 无损熵解码的本地化状态：中位数/挂起位/游程计数全部落在栈局部变量上。
/// 避免逐样本经 BlockCtx 指针读写（与位流写指针存在别名顾虑，难以常驻寄存器）。
const FastEntropy = struct {
    med: [2][3]i32,
    slow: [2]i32,
    /// 挂起位状态：0 = 无挂起，1 = 下一调用先消费零位（返回 0），2 = 下一调用 +1 并消费一位
    /// （原 zero/one 两标志恒互斥，合并为单一状态减少逐样本判断与状态槽）
    pending: u8,
    zeroes: u32,
};

/// 写回块上下文（循环结束后一次性提交，语义与逐样本原地修改一致）
inline fn commitFastEntropy(b: *BlockCtx, st: *const FastEntropy) void {
    b.ch[0].median = st.med[0];
    b.ch[1].median = st.med[1];
    b.ch[0].slow_level = st.slow[0];
    b.ch[1].slow_level = st.slow[1];
    b.zero = st.pending == 1;
    b.one = st.pending == 2;
    b.zeroes = st.zeroes;
}

/// 无损专用熵解码快路径（hybrid 与 hybrid_bitrate 均关闭的块）。
/// 语义与 getValueGeneral 完全一致：此模式 error_limit 恒为 0（仅混合模式更新），
/// 故尾部恒走 getTail、无 slow_level 跟踪；热路径少两处标志判断。
/// 状态走 FastEntropy 局部变量，channel 为编译期常量。
inline fn getValueLossless(st: *FastEntropy, br: *BitReader, comptime channel: usize) Error!i32 {
    const c = &st.med[channel];

    // 零块压缩：两声道 median[0] 均 < 2 且无挂起位时，游程编码
    if (st.med[0][0] < 2 and st.med[1][0] < 2 and st.pending == 0) {
        if (st.zeroes != 0) {
            st.zeroes -= 1;
            if (st.zeroes != 0) {
                st.slow[channel] -= levelDecay(st.slow[channel]);
                return 0;
            }
        } else {
            const zr = try readZeroRun(br.*);
            br.* = zr.br;
            st.zeroes = zr.z;
            if (st.zeroes != 0) {
                st.med[0] = .{ 0, 0, 0 };
                st.med[1] = .{ 0, 0, 0 };
                st.slow[channel] -= levelDecay(st.slow[channel]);
                return 0;
            }
        }
    }

    // 主 unary 前缀（含 16 → 32 位扩展的逃逸路径）
    const t = try readUnaryLossless(st, br);

    // median 区间 → base/add
    var base: i32 = 0;
    var add: i32 = 0;
    if (t == 0) {
        add = getMedIn(c, 0) - 1;
        decMedIn(c, 0);
    } else if (t == 1) {
        base = getMedIn(c, 0);
        add = getMedIn(c, 1) - 1;
        incMedIn(c, 0);
        decMedIn(c, 1);
    } else if (t == 2) {
        base = getMedIn(c, 0) + getMedIn(c, 1);
        add = getMedIn(c, 2) - 1;
        incMedIn(c, 0);
        incMedIn(c, 1);
        decMedIn(c, 2);
    } else {
        const t_u: u32 = @bitCast(t);
        base = @bitCast(@as(u32, @bitCast(getMedIn(c, 0))) +% @as(u32, @bitCast(getMedIn(c, 1))) +%
            @as(u32, @bitCast(getMedIn(c, 2))) *% (t_u -% 2));
        add = getMedIn(c, 2) - 1;
        incMedIn(c, 0);
        incMedIn(c, 1);
        incMedIn(c, 2);
    }

    // 区间尾部 + 符号位（error_limit 恒 0，无混合码率慢电平）
    // 尾部与符号位合并读取：连续两位一次取出，减少位缓存移位与分支
    return getTailSigned(br, @intCast(add), base);
}

/// 尾部 + 符号位合并解码（语义与 getTail 后接 readBit 逐位一致）。
/// k==1 与 res>=e 两处原本连续调用两次 readBit，合并为一次 readBits(2)。
inline fn getTailSigned(br: *BitReader, k: u32, base: i32) Error!i32 {
    // 热路径是 k≥2（常规区间尾部）；k<2 的短区间与尾部符号合并放冷分支，
    // 每样本少两次比较/分支。
    if (k >= 2) {
        const p = log2Floor(k);
        const e: u32 = (@as(u32, 1) << @intCast(p + 1)) -% k -% 1;
        const res0 = try br.readBits(@intCast(p));
        if (res0 >= e) {
            @branchHint(.likely);
            // 额外 1 位与符号位合并：一次读 2 位（v 低 2 位：bit0 额外位，bit1 符号位）
            const v = try br.readBits(2);
            const res = res0 *% 2 -% e +% (v & 1);
            const ret: i32 = @bitCast(@as(u32, @bitCast(base)) +% res);
            return if ((v & 2) != 0) ~ret else ret;
        }
        const s = try br.readBit();
        const ret: i32 = @bitCast(@as(u32, @bitCast(base)) +% res0);
        return if (s != 0) ~ret else ret;
    }
    if (k == 1) {
        @branchHint(.unlikely);
        const v = try br.readBits(2);
        const ret: i32 = @bitCast(@as(u32, @bitCast(base)) +% (v & 1));
        return if ((v & 2) != 0) ~ret else ret;
    }
    const s = try br.readBit();
    return if (s != 0) ~base else base;
}

/// 无损快路径 unary 前缀：与 readUnaryCode 逐位一致，但状态走 FastEntropy
inline fn readUnaryLossless(st: *FastEntropy, br: *BitReader) Error!i32 {
    if (st.pending == 1) {
        st.pending = 0;
        return 0;
    }
    var t: i32 = @intCast(try br.readUnary0(33));
    if (t == 16) {
        const e = try readUnaryEscape(br.*, t);
        br.* = e.br;
        t = e.t;
    }
    const odd: u8 = @intCast(t & 1);
    // pending 此时只能是 0 或 2（2 表示上一奇数位待加 1）
    t = (t >> 1) + @as(i32, st.pending >> 1);
    st.pending = 1 + odd; // odd=0 → 1（下一调用先返回 0），odd=1 → 2（下一调用 +1）
    return t;
}

/// 零块游程读取的返回值：带出更新后的位流状态（按值传递，避免取局部位流地址）
const ZeroRun = struct { br: BitReader, z: u32 };

/// 零块游程长度读取（冷路径：游程起始时调用，从热循环抽离）
/// 按值收进位流状态：调用点无需取局部 BitReader 地址，热循环状态可完全 SROA 进寄存器。
noinline fn readZeroRun(br: BitReader) Error!ZeroRun {
    var b = br;
    var z: u32 = try b.readUnary0(33);
    if (z >= 2) {
        if (z >= 32) return error.Corrupt;
        z = (try b.readBits(@intCast(z - 1))) | (@as(u32, 1) << @intCast(z - 1));
    }
    return .{ .br = b, .z = z };
}

/// 主 unary 前缀取到 16 时的 32 位扩展解码返回值（带出更新后的位流状态）
const UnaryEscape = struct { br: BitReader, t: i32 };

/// 主 unary 前缀取到 16 时的 32 位扩展解码（冷路径，从热循环抽离，避免内联膨胀）
noinline fn readUnaryEscape(br: BitReader, t_in: i32) Error!UnaryEscape {
    var b = br;
    var t: i32 = t_in;
    const t2: u32 = try b.readUnary0(33);
    if (t2 < 2) {
        t += @intCast(t2);
    } else {
        if (t2 >= 32) return error.Corrupt;
        const ext: u32 = (try b.readBits(@intCast(t2 - 1))) | (@as(u32, 1) << @intCast(t2 - 1));
        t +%= @as(i32, @bitCast(ext));
    }
    return .{ .br = b, .t = t };
}

/// 主 unary 前缀解码（含 16 → 32 位扩展逃逸路径）：
/// 消费 b.zero/b.one 挂起位并写回下一挂起位状态。
inline fn readUnaryCode(b: *BlockCtx, br: *BitReader) Error!i32 {
    if (b.zero) {
        b.zero = false;
        return 0;
    }
    var t: i32 = @intCast(try br.readUnary0(33));
    if (t == 16) {
        const e = try readUnaryEscape(br.*, t);
        br.* = e.br;
        t = e.t;
    }
    const odd = (t & 1) != 0;
    if (b.one) {
        t = (t >> 1) + 1;
    } else {
        t >>= 1;
    }
    b.one = odd;
    b.zero = !odd;
    return t;
}

/// 整数样本成形：extrabits 补全 → 符号/位深调整 → 混合限幅 → post_shift 顶对齐
fn valueToInteger(b: *BlockCtx, crc: *u32, s_in: i32) Error!i32 {
    var s: u32 = @bitCast(s_in);
    if (b.extra_bits != 0) {
        s *%= @as(u32, 1) << @intCast(b.extra_bits);
        if (b.got_extra_bits and b.extra_bits_br.remainingBits() >= b.extra_bits) {
            s |= try b.extra_bits_br.readBits(@intCast(b.extra_bits));
            crc.* = crc.* *% 9 +% (s & 0xffff) *% 3 +% (s >> 16);
        }
    }
    var bit: u32 = (s & @as(u32, @bitCast(b.and_))) | @as(u32, @bitCast(b.or_));
    bit = ((s +% bit) << @intCast(b.shift)) -% bit;
    if (b.hybrid) {
        bit = @bitCast(std.math.clamp(@as(i32, @bitCast(bit)), b.hybrid_minclip, b.hybrid_maxclip));
    }
    return @bitCast(bit << @intCast(b.post_shift));
}

/// float 样本重建：尾数移位 + 指数恢复（含 extrabits 尾数补充路径）
fn valueToFloat(b: *BlockCtx, crc: *u32, s_in: i32) f32 {
    var s: i32 = s_in;
    var sign: u1 = 0;
    var exp: i32 = b.float_max_exp;

    if (s != 0) {
        s = @bitCast(@as(u32, @bitCast(s)) *% (@as(u32, 1) << @intCast(b.float_shift)));
        sign = if (s < 0) 1 else 0;
        if (sign == 1) s = @bitCast(-%@as(u32, @bitCast(s)));
        if (s >= 0x1000000) {
            if (b.got_extra_bits and (b.extra_bits_br.readBit() catch 0) != 0) {
                s = @bitCast(b.extra_bits_br.readBits(23) catch 0);
            } else {
                s = 0;
            }
            exp = 255;
        } else if (exp != 0) {
            var shift: i32 = 23 - @as(i32, log2Floor(@intCast(s)));
            exp = b.float_max_exp;
            if (exp <= shift) {
                exp -= 1;
                shift = exp;
            }
            exp -= shift;
            if (shift != 0) {
                s <<= @intCast(shift);
                if ((b.float_flag & FFLT_SHIFT_ONES) != 0 or
                    (b.got_extra_bits and (b.float_flag & FFLT_SHIFT_SAME) != 0 and (b.extra_bits_br.readBit() catch 0) != 0))
                {
                    s |= (@as(i32, 1) << @intCast(shift)) - 1;
                } else if (b.got_extra_bits and (b.float_flag & FFLT_SHIFT_SENT) != 0) {
                    s |= @bitCast(b.extra_bits_br.readBits(@intCast(shift)) catch 0);
                }
            }
        } else {
            exp = b.float_max_exp;
        }
        s &= 0x7fffff;
    } else {
        sign = 0;
        exp = 0; // 对齐参考：S==0 时 exp 归零（首样本静音 → 0.0）
        if (b.got_extra_bits and (b.float_flag & FFLT_ZERO_SENT) != 0) {
            if ((b.extra_bits_br.readBit() catch 0) != 0) {
                s = @bitCast(b.extra_bits_br.readBits(23) catch 0);
                if (b.float_max_exp >= 25) exp = @bitCast(b.extra_bits_br.readBits(8) catch 0);
                sign = b.extra_bits_br.readBit() catch 0;
            } else if ((b.float_flag & FFLT_ZERO_SIGN) != 0) {
                sign = b.extra_bits_br.readBit() catch 0;
            }
        }
    }

    crc.* = crc.* *% 27 +% @as(u32, @intCast(s)) *% 9 +% @as(u32, @intCast(exp)) *% 3 +% sign;
    const u: u32 = (@as(u32, sign) << 31) | (@as(u32, @intCast(exp)) << 23) | @as(u32, @intCast(s));
    return @bitCast(u);
}

// ---------------------------------------------------------------------------
// 去相关权重
// ---------------------------------------------------------------------------

/// s16 快速路径：u32 模乘 + 512，int 算术右移 10（对齐参考实现的乘法技巧）
inline fn applyWeightS16(weight: i32, sample: i32) i32 {
    const acc: u32 = @as(u32, @bitCast(weight *% sample)) +% 512;
    return @as(i32, @bitCast(acc)) >> 10;
}

/// s32/float 精确路径：i64 乘 + 512 >> 10
inline fn applyWeightWide(weight: i32, sample: i32) i32 {
    const prod: i64 = @as(i64, weight) * sample + 512;
    return @as(i32, @intCast(prod >> 10));
}

/// 自适应权重更新（±delta，钳位 ±1024）
inline fn updateWeightClip(w: *i32, delta: i32) void {
    const clip: i32 = 1024;
    w.* += delta;
    if (w.* > clip) {
        w.* = clip;
    } else if (w.* < -clip) {
        w.* = -clip;
    }
}

/// UPDATE_WEIGHT_CLIP 语义（值形式）：samples 与 input 异号 → -delta，同号 → +delta，钳位 ±1024。
/// 全分支消除（cmov 形式）：样本符号分支在音频数据上约 50% 不可预测，分支版
/// 在 cross/self 项上是主要周期开销；标量选择 + 无条件钳位与分支版逐位一致
/// （输入权重初始化与更新后均落在 ±1024 内，钳位对未更新情形为恒等）。
inline fn updateWeightClipSigned(w_in: i32, delta: i32, samples: i32, input: i32) i32 {
    const nz: i32 = -@as(i32, @intFromBool(samples != 0 and input != 0));
    const sgn: i32 = (input ^ samples) >> 31; // 同号 0，异号 -1
    const step: i32 = ((delta ^ sgn) - sgn) & nz; // 异号 -delta，同号 +delta，任一为零则 0
    const w = w_in + step;
    return @min(@max(w, -1024), 1024);
}

/// t>0 项的无钳位权重更新（与原逐样本内联表达式逐位一致）
inline fn updateWeightNoClip(w_in: i32, delta: i32, samples: i32, input: i32) i32 {
    const nz: i32 = -@as(i32, @intFromBool(samples != 0 and input != 0));
    const step: i32 = (((@as(i32, (input ^ samples) >> 30)) & 2) - 1) * delta;
    return w_in - (step & nz);
}

/// 编译期常量 delta 的权重更新（delta=1/2 时 `*delta` 折叠为 lea/取反，每更新省 1 条指令）
inline fn updateWeightNoClipS(comptime spec: bool, comptime spec_delta: i32, w_in: i32, delta: i32, samples: i32, input: i32) i32 {
    const d: i32 = if (spec) spec_delta else delta;
    const nz: i32 = -@as(i32, @intFromBool(samples != 0 and input != 0));
    const step: i32 = (((@as(i32, (input ^ samples) >> 30)) & 2) - 1) * d;
    return w_in - (step & nz);
}

/// 编译期常量 delta 的带钳位权重更新（语义同 updateWeightClipSigned）
inline fn updateWeightClipSignedS(comptime spec: bool, comptime spec_delta: i32, w_in: i32, delta: i32, samples: i32, input: i32) i32 {
    const d: i32 = if (spec) spec_delta else delta;
    const nz: i32 = -@as(i32, @intFromBool(samples != 0 and input != 0));
    const sgn: i32 = (input ^ samples) >> 31;
    const step: i32 = ((d ^ sgn) - sgn) & nz;
    const w = w_in + step;
    return @min(@max(w, -1024), 1024);
}

// ---------------------------------------------------------------------------
// 样本解包（熵解码 → 去相关逐项遍历 → joint + CRC + 成形）
// ---------------------------------------------------------------------------

/// 去相关加权（按输出格式 comptime 分派：s16 走模乘技巧，s32/float 走 i64 精确路径）
inline fn applyWeight(comptime fmt: OutFmt, weight: i32, sample: i32) i32 {
    return if (fmt == .s16) applyWeightS16(weight, sample) else applyWeightWide(weight, sample);
}

/// 历史递推预测（t>8 且奇/偶）：与原始 u32 回绕表达式逐位一致
inline fn histOdd(s0: i32, s1: i32) i32 {
    return @bitCast(@as(u32, @bitCast(s0)) *% 2 -% @as(u32, @bitCast(s1)));
}
inline fn histEven(s0: i32, s1: i32) i32 {
    return @as(i32, @bitCast(@as(u32, @bitCast(s0)) *% 3 -% @as(u32, @bitCast(s1)))) >> 1;
}

/// 去相关项类型（块内恒定：d.value 在块解析后不变，逐样本循环外一次分类）
const StereoTermMode = enum { hist_odd, hist_even, indexed, self_pred, cross, cross3 };

/// stereo 单去相关项遍历整块平面：权重/历史样本全部驻留局部变量，
/// 每样本无 d.value 分支；项间仍按原顺序串行（每项依赖前一项同一样本输出）。
fn decorrStereoPass(
    comptime fmt: OutFmt,
    comptime mode: StereoTermMode,
    comptime spec: bool,
    comptime spec_delta: i32,
    d: *Decorr,
    samples: usize,
    pl: [*]i32,
    pr: [*]i32,
) void {
    const delta = d.delta;
    var wa = d.weightA;
    var wb = d.weightB;
    switch (mode) {
        .hist_odd, .hist_even => {
            var sa0 = d.samplesA[0];
            var sa1 = d.samplesA[1];
            var sb0 = d.samplesB[0];
            var sb1 = d.samplesB[1];
            var i: usize = 0;
            while (i < samples) : (i += 1) {
                const a = if (comptime mode == .hist_odd) histOdd(sa0, sa1) else histEven(sa0, sa1);
                const bv = if (comptime mode == .hist_odd) histOdd(sb0, sb1) else histEven(sb0, sb1);
                const l_val = pl[i];
                const r_val = pr[i];
                const l2 = l_val + applyWeight(fmt, wa, a);
                const r2 = r_val + applyWeight(fmt, wb, bv);
                wa = updateWeightNoClipS(spec, spec_delta, wa, delta, a, l_val);
                wb = updateWeightNoClipS(spec, spec_delta, wb, delta, bv, r_val);
                sa1 = sa0;
                sa0 = l2;
                sb1 = sb0;
                sb0 = r2;
                pl[i] = l2;
                pr[i] = r2;
            }
            d.samplesA[0] = sa0;
            d.samplesA[1] = sa1;
            d.samplesB[0] = sb0;
            d.samplesB[1] = sb1;
        },
        .indexed => {
            const t_usize: usize = @intCast(d.value);
            // 历史样本定位：前 t 个样本取块头历史 samplesA/B[0..t]，
            // 其后第 i 个样本的历史即本项在 i-t 处已就地写回的输出（pl/pr[i-t]）。
            // 与 8 槽环形缓冲语义逐位一致，但省去环形读写的偏移计算与额外访存。
            const init_n = @min(samples, t_usize);
            var i: usize = 0;
            while (i < init_n) : (i += 1) {
                const a = d.samplesA[i];
                const bv = d.samplesB[i];
                const l_val = pl[i];
                const r_val = pr[i];
                const l2 = l_val + applyWeight(fmt, wa, a);
                const r2 = r_val + applyWeight(fmt, wb, bv);
                wa = updateWeightNoClipS(spec, spec_delta, wa, delta, a, l_val);
                wb = updateWeightNoClipS(spec, spec_delta, wb, delta, bv, r_val);
                pl[i] = l2;
                pr[i] = r2;
            }
            if (i < samples) {
                // 主循环（i ≥ t）：延迟样本直接读本项已写回的平面（指针回退 t 个样本）
                const lag_bytes = t_usize * @sizeOf(i32);
                const pl_lag: [*]i32 = @ptrFromInt(@intFromPtr(pl) - lag_bytes);
                const pr_lag: [*]i32 = @ptrFromInt(@intFromPtr(pr) - lag_bytes);
                // 8 样本展开：读写下标均为编译期常量偏移，无逐样本掩码/回绕
                while (i + 8 <= samples) : (i += 8) {
                    inline for (0..8) |k| {
                        const a = pl_lag[i + k];
                        const bv = pr_lag[i + k];
                        const l_val = pl[i + k];
                        const r_val = pr[i + k];
                        const l2 = l_val + applyWeight(fmt, wa, a);
                        const r2 = r_val + applyWeight(fmt, wb, bv);
                        wa = updateWeightNoClipS(spec, spec_delta, wa, delta, a, l_val);
                        wb = updateWeightNoClipS(spec, spec_delta, wb, delta, bv, r_val);
                        pl[i + k] = l2;
                        pr[i + k] = r2;
                    }
                }
                while (i < samples) : (i += 1) {
                    const a = pl_lag[i];
                    const bv = pr_lag[i];
                    const l_val = pl[i];
                    const r_val = pr[i];
                    const l2 = l_val + applyWeight(fmt, wa, a);
                    const r2 = r_val + applyWeight(fmt, wb, bv);
                    wa = updateWeightNoClipS(spec, spec_delta, wa, delta, a, l_val);
                    wb = updateWeightNoClipS(spec, spec_delta, wb, delta, bv, r_val);
                    pl[i] = l2;
                    pr[i] = r2;
                }
            }
        },
        .self_pred => {
            // 自预测：L 用上一 R；R 用更新后的 L2；保存 R
            var sa0 = d.samplesA[0];
            var i: usize = 0;
            while (i < samples) : (i += 1) {
                const a = sa0;
                const l_val = pl[i];
                const r_val = pr[i];
                const l2 = l_val + applyWeight(fmt, wa, a);
                wa = updateWeightClipSignedS(spec, spec_delta, wa, delta, a, l_val);
                const r2 = r_val + applyWeight(fmt, wb, l2);
                wb = updateWeightClipSignedS(spec, spec_delta, wb, delta, l2, r_val);
                sa0 = r2;
                pl[i] = l2;
                pr[i] = r2;
            }
            d.samplesA[0] = sa0;
        },
        .cross => {
            // t=-2 及未识别负项：R 用 samplesB[0]；L 用更新后的 R2；samplesB[0] = L
            var sb0 = d.samplesB[0];
            var i: usize = 0;
            while (i < samples) : (i += 1) {
                const bv = sb0;
                const l_val = pl[i];
                const r_val = pr[i];
                const r2 = r_val + applyWeight(fmt, wb, bv);
                wb = updateWeightClipSignedS(spec, spec_delta, wb, delta, bv, r_val);
                const l2 = l_val + applyWeight(fmt, wa, r2);
                wa = updateWeightClipSignedS(spec, spec_delta, wa, delta, r2, l_val);
                sb0 = l2;
                pl[i] = l2;
                pr[i] = r2;
            }
            d.samplesB[0] = sb0;
        },
        .cross3 => {
            // t=-3：L 用旧 samplesA[0]；samplesA[0] = R
            var sa0 = d.samplesA[0];
            var sb0 = d.samplesB[0];
            var i: usize = 0;
            while (i < samples) : (i += 1) {
                const bv = sb0;
                const l_val = pl[i];
                const r_val = pr[i];
                const r2 = r_val + applyWeight(fmt, wb, bv);
                wb = updateWeightClipSignedS(spec, spec_delta, wb, delta, bv, r_val);
                const pred_a = sa0;
                sa0 = r2;
                const l2 = l_val + applyWeight(fmt, wa, pred_a);
                wa = updateWeightClipSignedS(spec, spec_delta, wa, delta, pred_a, l_val);
                sb0 = l2;
                pl[i] = l2;
                pr[i] = r2;
            }
            d.samplesA[0] = sa0;
            d.samplesB[0] = sb0;
        },
    }
    d.weightA = wa;
    d.weightB = wb;
}

/// delta 特化分派：s16 立体声热路径按 delta=1/2 实例化（覆盖实测样本 99.6%+），
/// 其余 delta 与 s32/float 走通用实例（不增加这些格式的代码体积）。
inline fn decorrStereoPassDispatch(
    comptime fmt: OutFmt,
    comptime mode: StereoTermMode,
    d: *Decorr,
    samples: usize,
    pl: [*]i32,
    pr: [*]i32,
) void {
    if (comptime fmt == .s16) {
        switch (d.delta) {
            1 => decorrStereoPass(fmt, mode, true, 1, d, samples, pl, pr),
            2 => decorrStereoPass(fmt, mode, true, 2, d, samples, pl, pr),
            else => decorrStereoPass(fmt, mode, false, 0, d, samples, pl, pr),
        }
    } else {
        decorrStereoPass(fmt, mode, false, 0, d, samples, pl, pr);
    }
}

/// stereo 去相关总调度：仅在项循环外分类一次 d.value
fn decorrStereo(comptime fmt: OutFmt, b: *BlockCtx, plane_l: []i32, plane_r: []i32) void {
    const samples: usize = b.samples;
    const pl = plane_l.ptr;
    const pr = plane_r.ptr;
    var ti: usize = 0;
    while (ti < b.terms) : (ti += 1) {
        const d = &b.decorr[ti];
        const t = d.value;
        if (t > 8) {
            if ((t & 1) != 0) {
                decorrStereoPassDispatch(fmt, .hist_odd, d, samples, pl, pr);
            } else {
                decorrStereoPassDispatch(fmt, .hist_even, d, samples, pl, pr);
            }
        } else if (t > 0) {
            decorrStereoPassDispatch(fmt, .indexed, d, samples, pl, pr);
        } else if (t == -1) {
            decorrStereoPassDispatch(fmt, .self_pred, d, samples, pl, pr);
        } else if (t == -3) {
            decorrStereoPassDispatch(fmt, .cross3, d, samples, pl, pr);
        } else {
            decorrStereoPassDispatch(fmt, .cross, d, samples, pl, pr);
        }
    }
}

/// mono 去相关项类型
const MonoTermMode = enum { hist_odd, hist_even, indexed };

/// mono 单去相关项遍历整块平面
fn decorrMonoPass(
    comptime fmt: OutFmt,
    comptime mode: MonoTermMode,
    d: *Decorr,
    samples: usize,
    pp: [*]i32,
) void {
    const delta = d.delta;
    var wa = d.weightA;
    switch (mode) {
        .hist_odd, .hist_even => {
            var sa0 = d.samplesA[0];
            var sa1 = d.samplesA[1];
            var i: usize = 0;
            while (i < samples) : (i += 1) {
                const a = if (comptime mode == .hist_odd) histOdd(sa0, sa1) else histEven(sa0, sa1);
                const t_val = pp[i];
                const s_val = t_val + applyWeight(fmt, wa, a);
                wa = updateWeightNoClip(wa, delta, a, t_val);
                sa1 = sa0;
                sa0 = s_val;
                pp[i] = s_val;
            }
            d.samplesA[0] = sa0;
            d.samplesA[1] = sa1;
        },
        .indexed => {
            const t_usize: usize = @intCast(d.value);
            var sa = d.samplesA;
            var pos: usize = 0;
            var i: usize = 0;
            while (i < samples) : (i += 1) {
                const a = sa[pos];
                const j = (pos + t_usize) & 7;
                const t_val = pp[i];
                const s_val = t_val + applyWeight(fmt, wa, a);
                wa = updateWeightNoClip(wa, delta, a, t_val);
                sa[j] = s_val;
                pp[i] = s_val;
                pos = (pos + 1) & 7;
            }
            d.samplesA = sa;
        },
    }
    d.weightA = wa;
}

/// mono 去相关总调度
fn decorrMono(comptime fmt: OutFmt, b: *BlockCtx, plane: []i32) void {
    const samples: usize = b.samples;
    const pp = plane.ptr;
    var ti: usize = 0;
    while (ti < b.terms) : (ti += 1) {
        const d = &b.decorr[ti];
        const t = d.value;
        if (t > 8) {
            if ((t & 1) != 0) {
                decorrMonoPass(fmt, .hist_odd, d, samples, pp);
            } else {
                decorrMonoPass(fmt, .hist_even, d, samples, pp);
            }
        } else {
            decorrMonoPass(fmt, .indexed, d, samples, pp);
        }
    }
}

/// stereo 熵解码阶段：两平面写入去相关前的原始样本
fn decodeEntropyStereo(b: *BlockCtx, br: *BitReader, plane_l: []i32, plane_r: []i32) Error!void {
    const samples: usize = b.samples;
    const pl = plane_l.ptr;
    const pr = plane_r.ptr;
    if (!b.hybrid and !b.hybrid_bitrate) {
        var st = FastEntropy{
            .med = .{ b.ch[0].median, b.ch[1].median },
            .slow = .{ b.ch[0].slow_level, b.ch[1].slow_level },
            .pending = 0,
            .zeroes = 0,
        };
        var lbr = br.*;
        // 计数式遍历：剩余样本数兼作循环变量（指针自增推平寻址的 4 倍缩放），
        // 每样本少一次「索引 vs 上界」比较，且不再需要同时常驻索引与上界两个寄存器
        var left: usize = samples;
        var pw_l = pl;
        var pw_r = pr;
        // 2 帧展开：L/R 内联副本由 2 份增至 4 份，位缓存/中位数状态的寄存器
        // 映射在展开体间保持一致，显著减少循环回边与跨声道状态搬移（实测耗时 −10%+）
        while (left >= 2) : (left -= 2) {
            pw_l[0] = try getValueLossless(&st, &lbr, 0);
            pw_r[0] = try getValueLossless(&st, &lbr, 1);
            pw_l[1] = try getValueLossless(&st, &lbr, 0);
            pw_r[1] = try getValueLossless(&st, &lbr, 1);
            pw_l += 2;
            pw_r += 2;
        }
        if (left != 0) {
            pw_l[0] = try getValueLossless(&st, &lbr, 0);
            pw_r[0] = try getValueLossless(&st, &lbr, 1);
        }
        br.* = lbr;
        commitFastEntropy(b, &st);
    } else {
        b.zero = false;
        b.one = false;
        b.zeroes = 0;
        var i: usize = 0;
        while (i < samples) : (i += 1) {
            pl[i] = try getValueGeneral(b, br, 0);
            pr[i] = try getValueGeneral(b, br, 1);
        }
    }
}

/// mono 熵解码阶段
fn decodeEntropyMono(b: *BlockCtx, br: *BitReader, plane: []i32) Error!void {
    const samples: usize = b.samples;
    const pp = plane.ptr;
    if (!b.hybrid and !b.hybrid_bitrate) {
        var st = FastEntropy{
            .med = .{ b.ch[0].median, b.ch[1].median },
            .slow = .{ b.ch[0].slow_level, b.ch[1].slow_level },
            .pending = 0,
            .zeroes = 0,
        };
        var lbr = br.*;
        var i: usize = 0;
        // 2 样本展开：与 stereo 同理减少状态寄存器的循环回边搬移
        while (i + 2 <= samples) : (i += 2) {
            pp[i] = try getValueLossless(&st, &lbr, 0);
            pp[i + 1] = try getValueLossless(&st, &lbr, 0);
        }
        while (i < samples) : (i += 1) {
            pp[i] = try getValueLossless(&st, &lbr, 0);
        }
        br.* = lbr;
        commitFastEntropy(b, &st);
    } else {
        b.zero = false;
        b.one = false;
        b.zeroes = 0;
        var i: usize = 0;
        while (i < samples) : (i += 1) {
            pp[i] = try getValueGeneral(b, br, 0);
        }
    }
}

/// stereo 收尾阶段：s16 越界防护 → joint 反变换 → CRC → 样本成形（原地覆盖平面）
fn finishStereo(comptime fmt: OutFmt, b: *BlockCtx, plane_l: []i32, plane_r: []i32) Error!void {
    const samples: usize = b.samples;
    const joint = b.joint;
    const extra_bits = b.extra_bits;
    var plain_int: bool = if (comptime fmt == .float) false else (!b.hybrid and b.and_ == 0 and b.or_ == 0 and b.shift == 0 and
        (extra_bits == 0 or (!b.got_extra_bits and extra_bits < 32)));
    var plain_shift: u5 = b.post_shift;
    if (comptime fmt != .float) {
        if (plain_int and extra_bits != 0) {
            const total: u32 = extra_bits + @as(u32, b.post_shift);
            if (total >= 32) {
                plain_int = false;
            } else {
                plain_shift = @intCast(total);
            }
        }
    }
    const pl = plane_l.ptr;
    const pr = plane_r.ptr;
    // joint 为块级常量：按 comptime 展开两份循环，避免逐样本 cmov 选择 joint 结果
    const pair = if (joint)
        try finishStereoLoop(fmt, true, b, plain_int, plain_shift, pl, pr, samples)
    else
        try finishStereoLoop(fmt, false, b, plain_int, plain_shift, pl, pr, samples);
    try checkCrc(b, pair.crc, pair.crc_extra);
}

const CrcPair = struct { crc: u32, crc_extra: u32 };

/// finishStereo 的逐样本主体（joint 为编译期常量）
fn finishStereoLoop(
    comptime fmt: OutFmt,
    comptime joint: bool,
    b: *BlockCtx,
    plain_int: bool,
    plain_shift: u5,
    pl: [*]i32,
    pr: [*]i32,
    samples: usize,
) Error!CrcPair {
    var crc: u32 = 0xFFFFFFFF;
    var crc_extra: u32 = 0xFFFFFFFF;
    var i: usize = 0;
    while (i < samples) : (i += 1) {
        var l_val = pl[i];
        var r_val = pr[i];
        // s16 大样本越界防护（对齐参考：decorr 之后、joint 之前）
        if (comptime fmt == .s16) {
            const big: i64 = @as(i64, @abs(l_val)) + @as(i64, @abs(r_val));
            if (big > (1 << 19)) return error.Corrupt;
        }
        // joint 反变换（对齐参考：L += (R -= L>>1)，算术右移）
        if (comptime joint) {
            r_val = r_val - (l_val >> 1);
            l_val = l_val + r_val;
        }
        // 两声道 CRC 合并为一次乘 9：与原 crc*3+l 再 *3+r 模 2^32 逐位等价
        crc = crc *% 9 +% (@as(u32, @bitCast(l_val)) *% 3 +% @as(u32, @bitCast(r_val)));
        if (plain_int) {
            if (plain_shift == 0) {
                pl[i] = l_val;
                pr[i] = r_val;
            } else {
                pl[i] = @bitCast(@as(u32, @bitCast(l_val)) << plain_shift);
                pr[i] = @bitCast(@as(u32, @bitCast(r_val)) << plain_shift);
            }
        } else switch (fmt) {
            .s16, .s32 => {
                pl[i] = try valueToInteger(b, &crc_extra, l_val);
                pr[i] = try valueToInteger(b, &crc_extra, r_val);
            },
            .float => {
                pl[i] = @bitCast(valueToFloat(b, &crc_extra, l_val));
                pr[i] = @bitCast(valueToFloat(b, &crc_extra, r_val));
            },
        }
    }
    return .{ .crc = crc, .crc_extra = crc_extra };
}

/// mono 收尾阶段：CRC → 样本成形（原地覆盖平面）
fn finishMono(comptime fmt: OutFmt, b: *BlockCtx, plane: []i32) Error!void {
    const samples: usize = b.samples;
    const extra_bits = b.extra_bits;
    var plain_int: bool = if (comptime fmt == .float) false else (!b.hybrid and b.and_ == 0 and b.or_ == 0 and b.shift == 0 and
        (extra_bits == 0 or (!b.got_extra_bits and extra_bits < 32)));
    var plain_shift: u5 = b.post_shift;
    if (comptime fmt != .float) {
        if (plain_int and extra_bits != 0) {
            const total: u32 = extra_bits + @as(u32, b.post_shift);
            if (total >= 32) {
                plain_int = false;
            } else {
                plain_shift = @intCast(total);
            }
        }
    }
    const pp = plane.ptr;
    var crc: u32 = 0xFFFFFFFF;
    var crc_extra: u32 = 0xFFFFFFFF;
    var i: usize = 0;
    while (i < samples) : (i += 1) {
        const s_val = pp[i];
        crc = crc *% 3 +% @as(u32, @bitCast(s_val));
        if (plain_int) {
            if (plain_shift == 0) {
                pp[i] = s_val;
            } else {
                pp[i] = @bitCast(@as(u32, @bitCast(s_val)) << plain_shift);
            }
        } else switch (fmt) {
            .s16, .s32 => pp[i] = try valueToInteger(b, &crc_extra, s_val),
            .float => pp[i] = @bitCast(valueToFloat(b, &crc_extra, s_val)),
        }
    }
    try checkCrc(b, crc, crc_extra);
}

/// stereo 解包。planes 已按 packet_samples 分块（plane_l/plane_r 各一独立块）。
/// 三阶段：熵解码（原始值）→ 逐项去相关遍历 → joint + CRC + 成形。
/// fmt 为 comptime 参数：格式判断从逐样本循环提到函数实例化期。
fn unpackStereo(
    comptime fmt: OutFmt,
    b: *BlockCtx,
    br: *BitReader,
    plane_l: []i32,
    plane_r: []i32,
) Error!void {
    try decodeEntropyStereo(b, br, plane_l, plane_r);
    decorrStereo(fmt, b, plane_l, plane_r);
    try finishStereo(fmt, b, plane_l, plane_r);
}

/// mono 解包（单平面）
fn unpackMono(
    comptime fmt: OutFmt,
    b: *BlockCtx,
    br: *BitReader,
    plane: []i32,
) Error!void {
    try decodeEntropyMono(b, br, plane);
    decorrMono(fmt, b, plane);
    try finishMono(fmt, b, plane);
}

/// CRC 校验（数据流 + extrabits 流）
fn checkCrc(b: *BlockCtx, crc: u32, crc_extra: u32) Error!void {
    if (crc != b.crc) return error.Corrupt;
    if (b.got_extra_bits and crc_extra != b.crc_extra_bits) return error.Corrupt;
}

// ---------------------------------------------------------------------------
// 容器：块解析
// ---------------------------------------------------------------------------

/// 解析单个 wvpk 块（buf = 完整块，≥ 32 字节）。
/// 填充 BlockCtx：块头派生 + metadata（terms/weights/samples/entropy/…）+ 主位流。
fn parseBlock(b: *BlockCtx, buf: []const u8) Error!void {
    b.samples = std.mem.readInt(u32, buf[20..24], .little);
    b.frame_flags = std.mem.readInt(u32, buf[24..28], .little);
    b.crc = std.mem.readInt(u32, buf[28..32], .little);
    const flags = b.frame_flags;

    b.stereo = (flags & F_MONO) == 0;
    b.stereo_in = b.stereo;
    b.joint = (flags & F_JOINT_STEREO) != 0;
    b.hybrid = (flags & F_HYBRID_MODE) != 0;
    b.hybrid_bitrate = (flags & F_HYBRID_BITRATE) != 0;

    // 输出格式与位深派生（flags&3：0=8bit 1=16bit 2=24bit 3=32bit）
    const is_float = (flags & F_FLOAT_DATA) != 0;
    const is_s16 = !is_float and (flags & 0x03) <= 1;
    b.out_fmt = if (is_float) .float else if (is_s16) .s16 else .s32;
    const bpp: i32 = if (b.out_fmt == .s16) 2 else 4;
    const orig_bpp: i32 = @as(i32, @intCast((flags & 0x03) + 1)) << 3;
    const post_shift_i: i32 = bpp * 8 - orig_bpp + @as(i32, @intCast((flags >> 13) & 0x1f));
    if (post_shift_i < 0 or post_shift_i > 31) return error.Corrupt;
    b.post_shift = @intCast(post_shift_i);

    if (b.hybrid) {
        b.hybrid_maxclip = (@as(i32, 1) << @intCast(orig_bpp - 1)) - 1;
        b.hybrid_minclip = @bitCast(@as(u32, 0xFFFFFFFF) << @intCast(orig_bpp - 1));
    }

    const sr: u32 = (flags >> 23) & 0xf;
    b.sample_rate = rate_table[sr];

    // ---- metadata 遍历（字节消耗对齐参考实现）----
    var got_terms = false;
    var got_weights = false;
    var got_samples = false;
    var got_entropy = false;
    var got_hybrid = false;
    var got_float = false;
    var got_pcm = false;
    var pos: usize = header_size;
    while (pos + 2 <= buf.len) {
        const id = buf[pos];
        pos += 1;
        var size: usize = buf[pos];
        pos += 1;
        if ((id & IDF_LONG) != 0) {
            if (pos + 2 > buf.len) break;
            size |= @as(usize, std.mem.readInt(u16, buf[pos..][0..2], .little)) << 8;
            pos += 2;
        }
        size <<= 1; // 字节数 = 字数 × 2
        const ssize = size;
        if ((id & IDF_ODD) != 0) size -%= 1;
        if (size > buf.len - pos) break; // 越界（含 ODD 下溢为巨大值）→ 终止解析

        switch (id & IDF_MASK) {
            ID_DECTERMS => {
                if (size > MAX_TERMS) {
                    pos += ssize;
                    continue;
                }
                b.terms = size;
                for (0..size) |i| {
                    const val = buf[pos + i];
                    const d = &b.decorr[size - i - 1];
                    d.delta = @as(i32, val) >> 5;
                    d.value = @as(i32, val & 0x1F) - 5;
                }
                pos += size;
                got_terms = true;
            },
            ID_DECWEIGHTS => {
                if (!got_terms) {
                    pos += ssize; // 参考实现无消耗 continue（潜在死循环），此处跳过防挂死
                    continue;
                }
                const weights = size >> @intFromBool(b.stereo_in);
                if (weights > MAX_TERMS or weights > b.terms) {
                    pos += ssize;
                    continue;
                }
                var wi: usize = 0;
                while (wi < weights) : (wi += 1) {
                    const d = &b.decorr[b.terms - wi - 1];
                    var t: i32 = @as(i32, @as(i8, @bitCast(buf[pos]))) * 8;
                    pos += 1;
                    if (t > 0) t +%= (t + 64) >> 7;
                    d.weightA = t;
                    if (b.stereo_in) {
                        t = @as(i32, @as(i8, @bitCast(buf[pos]))) * 8;
                        pos += 1;
                        if (t > 0) t +%= (t + 64) >> 7;
                        d.weightB = t;
                    }
                }
                got_weights = true;
            },
            ID_DECSAMPLES => {
                if (!got_terms) {
                    pos += ssize;
                    continue;
                }
                const limit = (size - 2) >> @intFromBool(b.stereo_in);
                var t: i32 = 0;
                var i: usize = b.terms;
                while (i > 0) {
                    i -= 1;
                    if (t >= limit) break;
                    const d = &b.decorr[i];
                    if (d.value > 8) {
                        d.samplesA[0] = wpExp2(@bitCast(std.mem.readInt(u16, buf[pos..][0..2], .little)));
                        pos += 2;
                        d.samplesA[1] = wpExp2(@bitCast(std.mem.readInt(u16, buf[pos..][0..2], .little)));
                        pos += 2;
                        t += 4;
                        if (b.stereo_in) {
                            d.samplesB[0] = wpExp2(@bitCast(std.mem.readInt(u16, buf[pos..][0..2], .little)));
                            pos += 2;
                            d.samplesB[1] = wpExp2(@bitCast(std.mem.readInt(u16, buf[pos..][0..2], .little)));
                            pos += 2;
                            t += 4;
                        }
                    } else if (d.value < 0) {
                        d.samplesA[0] = wpExp2(@bitCast(std.mem.readInt(u16, buf[pos..][0..2], .little)));
                        pos += 2;
                        d.samplesB[0] = wpExp2(@bitCast(std.mem.readInt(u16, buf[pos..][0..2], .little)));
                        pos += 2;
                        t += 4;
                    } else if (d.value != 0) {
                        for (0..@intCast(d.value)) |j| {
                            d.samplesA[j] = wpExp2(@bitCast(std.mem.readInt(u16, buf[pos..][0..2], .little)));
                            pos += 2;
                            if (b.stereo_in) {
                                d.samplesB[j] = wpExp2(@bitCast(std.mem.readInt(u16, buf[pos..][0..2], .little)));
                                pos += 2;
                            }
                        }
                        t += d.value * 2 * (1 + @as(i32, @intFromBool(b.stereo_in)));
                    } else break;
                }
                got_samples = true;
            },
            ID_ENTROPY => {
                if (size != 6 * (1 + @as(usize, @intFromBool(b.stereo_in)))) {
                    pos += ssize;
                    continue;
                }
                for (0..1 + @as(usize, @intFromBool(b.stereo_in))) |j| {
                    for (0..3) |m| {
                        b.ch[j].median[m] = wpExp2(@bitCast(std.mem.readInt(u16, buf[pos..][0..2], .little)));
                        pos += 2;
                    }
                }
                got_entropy = true;
            },
            ID_HYBRID => {
                var hsize: i32 = @intCast(size);
                if (b.hybrid_bitrate) {
                    for (0..1 + @as(usize, @intFromBool(b.stereo_in))) |i| {
                        b.ch[i].slow_level = wpExp2(@bitCast(std.mem.readInt(u16, buf[pos..][0..2], .little)));
                        pos += 2;
                        hsize -= 2;
                    }
                }
                for (0..1 + @as(usize, @intFromBool(b.stereo_in))) |i| {
                    b.ch[i].bitrate_acc = @as(u32, std.mem.readInt(u16, buf[pos..][0..2], .little)) << 16;
                    pos += 2;
                    hsize -= 2;
                }
                if (hsize > 0) {
                    for (0..1 + @as(usize, @intFromBool(b.stereo_in))) |i| {
                        b.ch[i].bitrate_delta = @bitCast(wpExp2(@bitCast(std.mem.readInt(u16, buf[pos..][0..2], .little))));
                        pos += 2;
                    }
                } else {
                    for (0..1 + @as(usize, @intFromBool(b.stereo_in))) |i|
                        b.ch[i].bitrate_delta = 0;
                }
                got_hybrid = true;
            },
            ID_INT32INFO => {
                if (size != 4) {
                    if (ssize >= 4) {
                        pos += ssize - 4;
                    } else {
                        pos = buf.len;
                    }
                    continue;
                }
                const v0 = buf[pos];
                const v1 = buf[pos + 1];
                const v2 = buf[pos + 2];
                const v3 = buf[pos + 3];
                pos += 4;
                if (v0 > 30) {
                    pos += ssize; // 参考实现无消耗 continue；此处跳过防挂死
                    continue;
                }
                b.extra_bits = v0;
                if (v1 != 0) b.shift = @intCast(v1);
                if (v2 != 0) {
                    b.and_ = 1;
                    b.or_ = 1;
                    b.shift = @intCast(v2);
                }
                if (v3 != 0) {
                    b.and_ = 1;
                    b.shift = @intCast(v3);
                }
                if (b.shift > 31) {
                    b.and_ = 0;
                    b.or_ = 0;
                    b.shift = 0;
                    pos += ssize;
                    continue;
                }
                // 32-bit 有损按 24-bit 限幅（对齐参考实现的特殊处理）
                if (b.hybrid and bpp == 4 and b.post_shift < 8 and b.shift > 8) {
                    b.post_shift += 8;
                    b.shift -= 8;
                    b.hybrid_maxclip >>= 8;
                    b.hybrid_minclip >>= 8;
                }
            },
            ID_FLOATINFO => {
                if (size != 4) {
                    pos += ssize;
                    continue;
                }
                b.float_flag = buf[pos];
                b.float_shift = @intCast(buf[pos + 1]);
                b.float_max_exp = buf[pos + 2];
                pos += 4;
                if (b.float_shift > 31) {
                    b.float_shift = 0;
                    pos += ssize;
                    continue;
                }
                got_float = true;
            },
            ID_DATA => {
                b.data_br = BitReader.init(buf[pos..][0..size]);
                pos += size;
                got_pcm = true;
            },
            ID_EXTRABITS => {
                if (size <= 4) {
                    pos += size;
                    continue;
                }
                b.extra_bits_br = BitReader.init(buf[pos..][0..size]);
                b.crc_extra_bits = b.extra_bits_br.readBits(32) catch 0;
                pos += size;
                b.got_extra_bits = true;
            },
            ID_CHANINFO => {
                if (size <= 1) return error.Corrupt;
                pos += 1; // chan
                switch (size - 2) {
                    0 => pos += 1,
                    1 => pos += 2,
                    2 => pos += 3,
                    3 => pos += 4,
                    4 => pos += 6, // 1 保留 + 1 chan_hi + 3 chmask
                    5 => pos += 7, // 1 保留 + 1 chan_hi + 4 chmask
                    else => {},
                }
            },
            ID_SAMPLE_RATE => {
                if (size != 3) return error.Corrupt;
                b.sample_rate = @as(u32, buf[pos]) | (@as(u32, buf[pos + 1]) << 8) | (@as(u32, buf[pos + 2]) << 16);
                pos += 3;
            },
            else => {
                pos += size;
            },
        }
        if ((id & IDF_ODD) != 0) pos += 1;
    }

    // 主位流必需元数据完备性（对齐参考实现）
    if (got_pcm) {
        if (!got_terms or !got_weights or !got_samples or !got_entropy) return error.Corrupt;
        if (b.hybrid and !got_hybrid) return error.Corrupt;
        if (!got_float and b.out_fmt == .float) return error.Corrupt;
    } else {
        return error.Corrupt;
    }

    // extrabits 流样本数一致性（非 float 文件，位流长度须 ≥ samples·extra_bits·声道数）
    if (b.got_extra_bits and b.out_fmt != .float) {
        const wanted = b.samples *% b.extra_bits << @intFromBool(b.stereo_in);
        if (b.extra_bits_br.remainingBits() < wanted) b.got_extra_bits = false;
    }
}

// ---------------------------------------------------------------------------
// 解码会话：包（packet）驱动
// ---------------------------------------------------------------------------

const MAX_CHANNELS = 8;

const BlockHeader = struct {
    block_index: u64,
    block_samples: u32,
    flags: u32,
    total: usize,
};

const WvCtx = struct {
    allocator: std.mem.Allocator,
    reader: io.Reader,
    sample_rate: u32,
    channels: u8,
    total_samples: u64,
    out_bps: u8,
    is_float: bool,
    block_buf: []u8,
    planes: []i32,
    pkt: []u8,
    pkt_samples: usize,
    pkt_block_index: u64,
    cursor: usize,
    samples_done: u64,
};

const vtable = VTable{
    .read = readImpl,
    .seek_ms = seekMsImpl,
    .position_ms = positionMsImpl,
    .position_samples = positionSamplesImpl,
    .deinit = deinitImpl,
};

fn positionSamplesImpl(ctx: *anyopaque) i64 {
    const f: *WvCtx = @ptrCast(@alignCast(ctx));
    return @intCast(f.samples_done);
}

/// 读一个完整块到 block_buf；文件尾 / 魔数不符 → null；块大小越界 → Corrupt
fn readBlock(ctx: *WvCtx) Error!?BlockHeader {
    var head: [header_size]u8 = undefined;
    const n = try ctx.reader.peek(&head);
    if (n < header_size) return null;
    if (!std.mem.eql(u8, head[0..4], "wvpk")) return null;
    const ck_size: u32 = std.mem.readInt(u32, head[4..8], .little);
    const total: u64 = @as(u64, ck_size) + 8;
    if (total < header_size or total > block_cap) return error.Corrupt;
    const t: usize = @intCast(total);
    if (ctx.block_buf.len < t) ctx.block_buf = try ctx.allocator.realloc(ctx.block_buf, t);
    const got = try ctx.reader.read(ctx.block_buf[0..t]);
    if (got < t) return error.Corrupt;
    return .{
        .block_index = std.mem.readInt(u32, head[16..20], .little),
        .block_samples = std.mem.readInt(u32, head[20..24], .little),
        .flags = std.mem.readInt(u32, head[24..28], .little),
        .total = t,
    };
}

/// 解码一个完整包（INITIAL..FINAL 块序列）到 planes 并交错进 pkt。
/// false = 文件尾（无更多包）。返回后 reader 位于下一包起点。
fn decodePacket(ctx: *WvCtx) Error!bool {
    const first = (try readBlock(ctx)) orelse return false;
    const packet_samples: usize = first.block_samples;
    if (packet_samples == 0 or packet_samples > WV_MAX_SAMPLES) return error.Corrupt;
    const pkt_float = (first.flags & F_FLOAT_DATA) != 0;
    const pkt_s16 = !pkt_float and (first.flags & 0x03) <= 1;
    const pkt_fmt: OutFmt = if (pkt_float) .float else if (pkt_s16) .s16 else .s32;
    const bpp: usize = if (pkt_fmt == .s16) 2 else 4;

    var ch_offset: usize = 0;
    var block_no: usize = 0;
    var bh = first;
    while (true) {
        if (bh.block_samples != packet_samples) return error.Corrupt;
        var b = std.mem.zeroes(BlockCtx);
        try parseBlock(&b, ctx.block_buf[0..bh.total]);
        const blk_float = (b.frame_flags & F_FLOAT_DATA) != 0;
        const blk_s16 = !blk_float and (b.frame_flags & 0x03) <= 1;
        const blk_fmt: OutFmt = if (blk_float) .float else if (blk_s16) .s16 else .s32;
        if (block_no > 0 and blk_fmt != pkt_fmt) return error.Corrupt;

        const planes_need = packet_samples * (ch_offset + @as(usize, @intFromBool(b.stereo)) + 1);
        if (ctx.planes.len < planes_need) ctx.planes = try ctx.allocator.realloc(ctx.planes, planes_need);
        const base = ch_offset * packet_samples;
        if (b.stereo_in) {
            switch (blk_fmt) {
                .s16 => try unpackStereo(.s16, &b, &b.data_br, ctx.planes[base..][0..packet_samples], ctx.planes[base + packet_samples ..][0..packet_samples]),
                .s32 => try unpackStereo(.s32, &b, &b.data_br, ctx.planes[base..][0..packet_samples], ctx.planes[base + packet_samples ..][0..packet_samples]),
                .float => try unpackStereo(.float, &b, &b.data_br, ctx.planes[base..][0..packet_samples], ctx.planes[base + packet_samples ..][0..packet_samples]),
            }
        } else {
            switch (blk_fmt) {
                .s16 => try unpackMono(.s16, &b, &b.data_br, ctx.planes[base..][0..packet_samples]),
                .s32 => try unpackMono(.s32, &b, &b.data_br, ctx.planes[base..][0..packet_samples]),
                .float => try unpackMono(.float, &b, &b.data_br, ctx.planes[base..][0..packet_samples]),
            }
            if (b.stereo) // 伪立体声：单声道样本复制到第二平面
                @memcpy(ctx.planes[base + packet_samples ..][0..packet_samples], ctx.planes[base..][0..packet_samples]);
        }
        ch_offset += 1 + @as(usize, @intFromBool(b.stereo));
        if (ch_offset > MAX_CHANNELS) return error.Corrupt;

        if (ctx.sample_rate == 0) ctx.sample_rate = b.sample_rate;
        if (block_no == 0) {
            ctx.is_float = blk_float;
            ctx.out_bps = if (pkt_fmt == .s16) 16 else 32;
        }
        if ((bh.flags & F_FINAL_BLOCK) != 0) break;
        block_no += 1;
        if (block_no >= max_blocks_per_packet) return error.Corrupt;
        bh = (try readBlock(ctx)) orelse return error.Corrupt;
    }
    if (ch_offset == 0 or ctx.sample_rate == 0) return error.Corrupt;
    if (ctx.channels == 0) {
        ctx.channels = @intCast(ch_offset);
    } else if (ctx.channels != ch_offset) {
        return error.Corrupt;
    }

    const pkt_bytes = packet_samples * ch_offset * bpp;
    if (ctx.pkt.len < pkt_bytes) ctx.pkt = try ctx.allocator.realloc(ctx.pkt, pkt_bytes);
    interleavePkt(ctx, packet_samples, ch_offset, pkt_fmt);
    ctx.pkt_samples = packet_samples;
    ctx.pkt_block_index = first.block_index;
    ctx.cursor = 0;
    return true;
}

/// 平面 → 交错原生 PCM（小端；float 为 IEEE 位模式）
fn interleavePkt(ctx: *WvCtx, samples: usize, channels: usize, fmt: OutFmt) void {
    const planes = ctx.planes;
    const pkt = ctx.pkt;
    if (channels == 2) {
        const pl = planes.ptr;
        const pr = planes.ptr + samples;
        switch (fmt) {
            .s16 => {
                const dst: [*]align(1) i16 = @ptrCast(pkt.ptr);
                var i: usize = 0;
                while (i < samples) : (i += 1) {
                    dst[i * 2] = @truncate(pl[i]);
                    dst[i * 2 + 1] = @truncate(pr[i]);
                }
            },
            .s32, .float => {
                const dst: [*]align(1) i32 = @ptrCast(pkt.ptr);
                var i: usize = 0;
                while (i < samples) : (i += 1) {
                    dst[i * 2] = pl[i];
                    dst[i * 2 + 1] = pr[i];
                }
            },
        }
        return;
    }
    const bpp: usize = if (fmt == .s16) 2 else 4;
    const stride = samples;
    const frame = channels * bpp;
    for (0..samples) |i| {
        for (0..channels) |c| {
            const v: i32 = planes[c * stride + i];
            const off = i * frame + c * bpp;
            switch (fmt) {
                .s16 => std.mem.writeInt(i16, pkt[off..][0..2], @truncate(v), .little),
                .s32 => std.mem.writeInt(i32, pkt[off..][0..4], v, .little),
                .float => std.mem.writeInt(u32, pkt[off..][0..4], @bitCast(v), .little),
            }
        }
    }
}

/// 块头扫描定位目标样本所在包（含缓冲包内命中优化）
fn seekToSample(f: *WvCtx, target: u64) Error!void {
    if (f.pkt_samples > 0 and target >= f.pkt_block_index and target < f.pkt_block_index + f.pkt_samples) {
        f.cursor = @intCast(target - f.pkt_block_index);
        f.samples_done = target;
        return;
    }
    try f.reader.seek(0, .start);
    var pos: u64 = 0;
    while (true) {
        var head: [header_size]u8 = undefined;
        const n = try f.reader.peek(&head);
        if (n < header_size or !std.mem.eql(u8, head[0..4], "wvpk")) {
            // 扫描至文件尾：目标超出 → 置 EOF
            f.pkt_samples = 0;
            f.cursor = 0;
            f.samples_done = f.total_samples;
            return;
        }
        const ck: u32 = std.mem.readInt(u32, head[4..8], .little);
        const total: u64 = @as(u64, ck) + 8;
        if (total < header_size or total > block_cap) return error.Corrupt;
        const block_index: u64 = std.mem.readInt(u32, head[16..20], .little);
        const block_samples: u64 = std.mem.readInt(u32, head[20..24], .little);
        const fl: u32 = std.mem.readInt(u32, head[24..28], .little);
        if ((fl & F_INITIAL_BLOCK) != 0 and target >= block_index and target < block_index + block_samples) {
            try f.reader.seek(@intCast(pos), .start);
            if (!try decodePacket(f)) return error.Corrupt;
            f.cursor = @intCast(target - f.pkt_block_index);
            f.samples_done = target;
            return;
        }
        pos += total;
        try f.reader.seek(@intCast(pos), .start);
    }
}

// ---------------------------------------------------------------------------
// VTable + 入口
// ---------------------------------------------------------------------------

fn readImpl(ctx: *anyopaque, out: []u8, max_samples: usize, out_channels: *u8) Error!usize {
    const f: *WvCtx = @ptrCast(@alignCast(ctx));
    out_channels.* = f.channels;
    if (f.channels == 0 or max_samples == 0 or out.len == 0) return 0;
    const frame_bytes = @as(usize, f.channels) * (f.out_bps / 8);
    const cap = @min(max_samples, out.len / frame_bytes);
    var produced: usize = 0;
    while (produced < cap) {
        if (f.cursor < f.pkt_samples) {
            const avail = f.pkt_samples - f.cursor;
            const take = @min(avail, cap - produced);
            const bytes = take * frame_bytes;
            @memcpy(out[produced * frame_bytes ..][0..bytes], f.pkt[f.cursor * frame_bytes ..][0..bytes]);
            f.cursor += take;
            f.samples_done += take;
            produced += take;
        } else if (!try decodePacket(f)) {
            break; // EOF
        }
    }
    return produced;
}

fn seekMsImpl(ctx: *anyopaque, ms: i64) Error!void {
    const f: *WvCtx = @ptrCast(@alignCast(ctx));
    var target: u64 = if (ms <= 0)
        0
    else
        @intCast((@as(u128, @intCast(ms)) * f.sample_rate) / 1000);
    if (f.total_samples > 0 and target > f.total_samples) target = f.total_samples;
    try seekToSample(f, target);
}

fn positionMsImpl(ctx: *anyopaque) i64 {
    const f: *WvCtx = @ptrCast(@alignCast(ctx));
    if (f.sample_rate == 0) return 0;
    return @intCast((f.samples_done * 1000) / f.sample_rate);
}

fn deinitImpl(ctx: *anyopaque) void {
    const f: *WvCtx = @ptrCast(@alignCast(ctx));
    if (f.block_buf.len > 0) f.allocator.free(f.block_buf);
    if (f.planes.len > 0) f.allocator.free(f.planes);
    if (f.pkt.len > 0) f.allocator.free(f.pkt);
    f.reader.deinit();
    f.allocator.destroy(f);
}

fn buildInfo(ctx: *WvCtx) decoder.Info {
    var duration_us: i64 = 0;
    var known: decoder.DurationKnown = .unknown;
    if (ctx.total_samples > 0 and ctx.sample_rate > 0) {
        duration_us = @intCast((@as(u128, ctx.total_samples) * 1_000_000) / ctx.sample_rate);
        known = .exact;
    }
    return .{
        .sample_rate = ctx.sample_rate,
        .channels = ctx.channels,
        .bits_per_sample = ctx.out_bps,
        .is_float = ctx.is_float,
        .duration_us = duration_us,
        .duration_known = known,
        .codec_name = "wavpack",
        .format_name = "wv",
        .metadata = .{},
    };
}

/// 打开 WavPack：校验首块头（魔数/版本/DSD）→ 解码首包确定声道/采样率/位深。
/// 成功时 Decoder 接管 `reader` 所有权（deinit 关闭）。DSD / 版本不符 → UnsupportedFormat。
pub fn open(allocator: std.mem.Allocator, reader: *io.Reader, info: *decoder.Info) Error!decoder.Decoder {
    var head: [header_size]u8 = undefined;
    const n = try reader.peek(&head);
    if (n < header_size) return error.Corrupt;
    if (!std.mem.eql(u8, head[0..4], "wvpk")) return error.UnsupportedFormat;
    const version: u16 = std.mem.readInt(u16, head[8..10], .little);
    if (version < 0x402 or version > 0x410) return error.UnsupportedFormat;
    const flags: u32 = std.mem.readInt(u32, head[24..28], .little);
    if ((flags & F_DSD_DATA) != 0) return error.UnsupportedFormat;
    const total_samples: u32 = std.mem.readInt(u32, head[12..16], .little);

    const ctx = try allocator.create(WvCtx);
    errdefer allocator.destroy(ctx);
    ctx.* = .{
        .allocator = allocator,
        .reader = reader.*,
        .sample_rate = 0,
        .channels = 0,
        .total_samples = if (total_samples == 0xFFFFFFFF) 0 else total_samples,
        .out_bps = 16,
        .is_float = false,
        .block_buf = &.{},
        .planes = &.{},
        .pkt = &.{},
        .pkt_samples = 0,
        .pkt_block_index = 0,
        .cursor = 0,
        .samples_done = 0,
    };
    errdefer deinitCtxBuffers(ctx);
    if (!try decodePacket(ctx)) return error.Corrupt;
    if (ctx.channels == 0 or ctx.sample_rate == 0) return error.Corrupt;
    info.* = buildInfo(ctx);
    return .{ .vtable = &vtable, .ctx = @ptrCast(ctx) };
}

// ---------------------------------------------------------------------------
// 元数据专用快路径（probe-only，§8.4.2①）：读首包各块头解析声道/采样率/位深，
// 不展开音频平面、不交错 PCM；尾部 APEv2 标签。
// ---------------------------------------------------------------------------

const MetaCtx = struct {
    allocator: std.mem.Allocator,
    reader: io.Reader,
    sample_rate: u32,
    channels: u8,
    total_samples: u64,
    out_bps: u8,
    is_float: bool,
    tags: apev2.Tags = .{},
};

fn metaDeinit(p: *anyopaque) void {
    const ctx: *MetaCtx = @ptrCast(@alignCast(p));
    ctx.tags.deinit(ctx.allocator);
    ctx.reader.deinit();
    ctx.allocator.destroy(ctx);
}

pub fn openMeta(allocator: std.mem.Allocator, reader: *io.Reader, info: *decoder.Info) Error!decoder.MetadataSession {
    var head: [header_size]u8 = undefined;
    const n = try reader.peek(&head);
    if (n < header_size) return error.Corrupt;
    if (!std.mem.eql(u8, head[0..4], "wvpk")) return error.UnsupportedFormat;
    const version: u16 = std.mem.readInt(u16, head[8..10], .little);
    if (version < 0x402 or version > 0x410) return error.UnsupportedFormat;
    const flags0: u32 = std.mem.readInt(u32, head[24..28], .little);
    if ((flags0 & F_DSD_DATA) != 0) return error.UnsupportedFormat;
    const total_samples: u32 = std.mem.readInt(u32, head[12..16], .little);

    var wv = WvCtx{
        .allocator = allocator,
        .reader = reader.*,
        .sample_rate = 0,
        .channels = 0,
        .total_samples = if (total_samples == 0xFFFFFFFF) 0 else total_samples,
        .out_bps = 16,
        .is_float = false,
        .block_buf = &.{},
        .planes = &.{},
        .pkt = &.{},
        .pkt_samples = 0,
        .pkt_block_index = 0,
        .cursor = 0,
        .samples_done = 0,
    };
    errdefer deinitCtxBuffers(&wv);

    var channels: usize = 0;
    var block_no: usize = 0;
    while (true) {
        const bh = (try readBlock(&wv)) orelse return error.Corrupt;
        var b = std.mem.zeroes(BlockCtx);
        try parseBlock(&b, wv.block_buf[0..bh.total]);
        if (block_no == 0) {
            wv.sample_rate = b.sample_rate;
            const fl = (b.frame_flags & F_FLOAT_DATA) != 0;
            const s16 = !fl and (b.frame_flags & 0x03) <= 1;
            wv.out_bps = if (s16) 16 else 32;
            wv.is_float = fl;
        }
        channels += 1 + @as(usize, @intFromBool(b.stereo));
        if (channels > MAX_CHANNELS) return error.Corrupt;
        if ((bh.flags & F_FINAL_BLOCK) != 0) break;
        block_no += 1;
        if (block_no >= max_blocks_per_packet) return error.Corrupt;
    }
    if (channels == 0 or wv.sample_rate == 0) return error.Corrupt;
    wv.channels = @intCast(channels);

    const ctx = try allocator.create(MetaCtx);
    errdefer allocator.destroy(ctx);
    ctx.* = .{
        .allocator = allocator,
        .reader = reader.*,
        .sample_rate = wv.sample_rate,
        .channels = wv.channels,
        .total_samples = wv.total_samples,
        .out_bps = wv.out_bps,
        .is_float = wv.is_float,
    };
    errdefer ctx.tags.deinit(allocator);

    const fsize = try reader.size();
    ctx.tags = apev2.parse(allocator, reader, fsize) catch .{};

    var duration_us: i64 = 0;
    var known: decoder.DurationKnown = .unknown;
    if (ctx.total_samples > 0 and ctx.sample_rate > 0) {
        duration_us = @intCast((@as(u128, ctx.total_samples) * 1_000_000) / ctx.sample_rate);
        known = .exact;
    }
    info.* = .{
        .sample_rate = ctx.sample_rate,
        .channels = ctx.channels,
        .bits_per_sample = ctx.out_bps,
        .is_float = ctx.is_float,
        .duration_us = duration_us,
        .duration_known = known,
        .codec_name = "wavpack",
        .format_name = "wv",
        .metadata = ctx.tags.meta,
    };
    deinitCtxBuffers(&wv);
    return .{ .ctx = @ptrCast(ctx), .deinit_fn = metaDeinit };
}

/// 释放 ctx 缓冲（open 错误路径与 deinit 共用）
fn deinitCtxBuffers(ctx: *WvCtx) void {    if (ctx.block_buf.len > 0) ctx.allocator.free(ctx.block_buf);
    if (ctx.planes.len > 0) ctx.allocator.free(ctx.planes);
    if (ctx.pkt.len > 0) ctx.allocator.free(ctx.pkt);
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

test "wpExp2 fixed-point exponent" {
    // 参考实现语义：res = table|0x100，再 >>(9-int)（int = val>>8）
    try std.testing.expectEqual(@as(i32, 0), wpExp2(0));
    try std.testing.expectEqual(@as(i32, 1), wpExp2(256));
    try std.testing.expectEqual(@as(i32, 2), wpExp2(512));
    try std.testing.expectEqual(@as(i32, -1), wpExp2(-256));
    try std.testing.expectEqual(@as(i32, -2), wpExp2(-512));
    try std.testing.expectEqual(@as(i32, std.math.minInt(i32)), wpExp2(32000));
}

test "wpLog2 fixed-point logarithm" {
    try std.testing.expectEqual(@as(i32, 0), wpLog2(0));
    try std.testing.expectEqual(@as(i32, 256), wpLog2(1));
    try std.testing.expectEqual(@as(i32, 768), wpLog2(4)); // log2(4)=2 → 512 + 小数
    try std.testing.expectEqual(@as(i32, 2816), wpLog2(1024)); // log2(1024)=10 → 2560 + 小数
}

test "median adapts and converges" {
    var c = WvChannel{};
    c.median[0] = 0x100;
    const m0 = getMed(&c, 0);
    decMed(&c, 0);
    try std.testing.expect(getMed(&c, 0) < m0);
    incMed(&c, 0);
    incMed(&c, 0);
    try std.testing.expect(getMed(&c, 0) > m0);
}

test "getTail zigzag range" {
    // k=4：p=2, e=3。数据 0x05（LSB 位序 1,0,1）：读 2 位 = 0b01 = 1 < 3 → res = 1
    const data = [_]u8{0x05};
    var br = BitReader.init(&data);
    try std.testing.expectEqual(@as(u32, 1), try getTail(&br, 4));
    // k=1：p=0, e=0：读 0 位，res=0 >= 0 → 再读 1 位（当前 bit2=1）→ 1
    try std.testing.expectEqual(@as(u32, 1), try getTail(&br, 1));
}
