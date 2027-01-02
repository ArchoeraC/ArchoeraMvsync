// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: LGPL-2.1-or-later
// EraSync — ArchoeraMvsync 音频内核
//
// ⚠ 衍生作品：移植 / 转录自 FFmpeg（LGPL-2.1-or-later）对应源文件。
// 上游版权归 FFmpeg 作者所有；本文件中移植部分及本项目改动均按
// LGPL-2.1-or-later 分发，逐文件溯源见 audio-engine/THIRD-PARTY-LICENSES.md。

const std = @import("std");
const c = @import("ctx.zig");
const t = @import("tables.zig");
const decoder = @import("../../decoder.zig");
const io = @import("../../io.zig");

// ---------------------------------------------------------------------------
// LSB-first 位读取（验收基准 GetBitContext 语义）
// ---------------------------------------------------------------------------

pub const BitReader = struct {
    data: []const u8,
    pos: usize = 0,

    pub fn init(data: []const u8) BitReader {
        return .{ .data = data };
    }

    /// 验收基准 UNCHECKED 位读取：越界读 padding（0），不报错（与 C get_bits 一致）。
    fn readBit(self: *BitReader) u1 {
        var b: u1 = 0;
        if (self.pos < self.data.len * 8) {
            b = @intCast((self.data[self.pos >> 3] >> @intCast(7 - (self.pos & 7))) & 1);
        }
        self.pos += 1;
        return @intCast(b);
    }

    /// 读 n 位（MSB-first，验收基准 get_bits 语义），第一个读的位在结果高位。
    pub fn readBits(self: *BitReader, n: u6) u32 {
        if (n == 0) return 0;
        var out: u32 = 0;
        var i: u6 = 0;
        while (i < n) : (i += 1) {
            out = (out << 1) | @as(u32, self.readBit());
        }
        return out;
    }

    pub fn readBitsLong(self: *BitReader, n: usize) u32 {
        var out: u32 = 0;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            out = (out << 1) | @as(u32, self.readBit());
        }
        return out;
    }

    pub fn readSBits(self: *BitReader, n: u6) i32 {
        const v = self.readBits(n);
        const sign: u32 = @as(u32, 1) << @as(u5, @intCast(n - 1));
        if ((v & sign) != 0) return @as(i32, @bitCast(v | (~@as(u32, 0) << @as(u5, @intCast(n)))));
        return @intCast(v);
    }

    pub fn skipBits(self: *BitReader, n: usize) void {
        self.pos += n;
    }

    pub fn bitsCount(self: *const BitReader) usize {
        return self.pos;
    }
};

// ---------------------------------------------------------------------------
// CRC / 校验（对照 mlp.c）
// ---------------------------------------------------------------------------

/// av_crc 表生成（验收基准 av_crc_init，MSB-first：左移 + av_bswap32）。
fn crcTableMsb(bits: u8, poly: u32) [256]u32 {
    var ctx: [256]u32 = undefined;
    for (0..256) |i| {
        var cv: u32 = @as(u32, @intCast(i)) << 24;
        for (0..8) |_| {
            const mask: u32 = if ((cv & 0x80000000) != 0) (poly << @intCast(32 - bits)) else 0;
            cv = (cv << 1) ^ mask;
        }
        ctx[i] = @byteSwap(cv);
    }
    return ctx;
}

/// av_crc 查表（验收基准 av_crc）。
fn avCrc(ctx: *const [256]u32, init: u32, data: []const u8) u32 {
    var crc = init;
    for (data) |b| {
        crc = ctx[(crc & 0xFF) ^ b] ^ (crc >> 8);
    }
    return crc;
}

/// CRC-8 多项式 0x63（验收基准 av_crc，初始 0x3c 用于 checksum8）。
fn crc8_63(data: []const u8, len: usize, init: u8) u8 {
    const ctx = crcTableMsb(8, 0x63);
    return @intCast(avCrc(&ctx, init, data[0..len]) & 0xFF);
}

/// CRC-16 多项式 0x002D（验收基准 av_crc）。
fn crc16_2d(data: []const u8, len: usize) u16 {
    const ctx = crcTableMsb(16, 0x002D);
    return @intCast(avCrc(&ctx, 0, data[0..len]) & 0xFFFF);
}

/// CRC-8 多项式 0x1D（AV_CRC_8_EBU），用于 restart_checksum。
fn crc8_1d(data: []const u8, len: usize, init: u8) u8 {
    const ctx = crcTableMsb(8, 0x1D);
    return @intCast(avCrc(&ctx, init, data[0..len]) & 0xFF);
}

fn checksum16(buf: []const u8, size: usize) u16 {
    const crc = crc16_2d(buf, size - 2);
    return crc ^ (@as(u16, buf[size - 2]) | (@as(u16, buf[size - 1]) << 8));
}

fn checksum8(buf: []const u8, size: usize) u8 {
    // crc_63[0xa2] == 0x3c 作为初值
    const checksum = crc8_63(buf, size - 1, 0x3c);
    return checksum ^ buf[size - 1];
}

fn restartChecksum(buf: []const u8, bit_size: usize) u8 {
    const num_bytes = (bit_size + 2) / 8;
    var crc: u32 = crc8_1d(buf, num_bytes - 1, buf[0] & 0xC0);
    crc ^= buf[num_bytes - 1];
    var i: usize = 0;
    while (i < ((bit_size + 2) & 7)) : (i += 1) {
        crc <<= 1;
        if ((crc & 0x100) != 0) crc ^= 0x11D;
        crc ^= (buf[num_bytes] >> @intCast(7 - i)) & 1;
    }
    return @truncate(crc);
}

fn xor32To8(v: u32) u8 {
    var x = v;
    x ^= x >> 16;
    x ^= x >> 8;
    return @intCast(x);
}

fn calculateParity(buf: []const u8, size: usize) u8 {
    var scratch: u32 = 0;
    for (buf[0..size]) |b| scratch ^= b;
    return xor32To8(scratch);
}

// ---------------------------------------------------------------------------
// Huffman VLC 解码（对照 mlpdec.c get_vlc2 + ff_mlp_huffman_tables）
// 码字 MSB-first 累积；表 {code, bits}，code 左对齐。
// ---------------------------------------------------------------------------

fn decodeHuffman(br: *BitReader, codebook: usize) i32 {
    const tbl = &t.huffman_tables[codebook - 1];
    const nsyms = t.huff_syms[codebook - 1];
    var code: u32 = 0;
    var len: usize = 0;
    while (len < 9) : (len += 1) {
        code = (code << 1) | @as(u32, br.readBit());
        var s: usize = 0;
        while (s < nsyms) : (s += 1) {
            if (tbl[s][1] == len + 1 and tbl[s][0] == code) return @intCast(s);
        }
    }
    return -1;
}

// ---------------------------------------------------------------------------
// 解析：主同步 / 重启头 / 滤波 / 矩阵 / 声道 / 解码参数
// ---------------------------------------------------------------------------

const MLPHeaderInfo = struct {
    stream_type: u8 = 0,
    header_size: i32 = 0,
    group1_bits: u8 = 0,
    group2_bits: u8 = 0,
    group1_samplerate: i32 = 0,
    group2_samplerate: i32 = 0,
    channel_arrangement: i32 = 0,
    channels_mlp: i32 = 0,
    channels_thd_stream1: i32 = 0,
    channels_thd_stream2: i32 = 0,
    channel_layout_mlp: u64 = 0,
    channel_layout_thd_stream1: u64 = 0,
    channel_layout_thd_stream2: u64 = 0,
    access_unit_size: i32 = 0,
    access_unit_size_pow2: i32 = 0,
    is_vbr: u8 = 0,
    peak_bitrate: i32 = 0,
    num_substreams: i32 = 0,
    extended_substream_info: i32 = 0,
    substream_info: i32 = 0,
    channel_modifier_thd_stream0: i32 = 0,
    channel_modifier_thd_stream1: i32 = 0,
    channel_modifier_thd_stream2: i32 = 0,
};

fn mlpSamplerate(in: i32) i32 {
    if (in == 0xF) return 0;
    const base: i32 = if ((in & 8) != 0) 44100 else 48000;
    return base << @as(u5, @intCast(in & 7));
}

fn truehdChannels(chanmap: i32) i32 {
    var channels: i32 = 0;
    var i: usize = 0;
    while (i < 13) : (i += 1) {
        channels += @as(i32, t.thd_chancount[i]) * @intFromBool(((chanmap >> @intCast(i)) & 1) != 0);
    }
    return channels;
}

fn truehdLayout(chanmap: i32) u64 {
    var layout: u64 = 0;
    var i: usize = 0;
    while (i < 13) : (i += 1) {
        layout |= @as(u64, t.thd_layout[i]) * @intFromBool(((chanmap >> @intCast(i)) & 1) != 0);
    }
    return layout;
}

fn isMajorSyncAt(buf: []const u8, off: usize) bool {
    if (buf.len < off + 4) return false;
    return buf[off] == 0xf8 and buf[off + 1] == 0x72 and buf[off + 2] == 0x6f and
        (buf[off + 3] == 0xba or buf[off + 3] == 0xbb);
}

fn majorSyncSize(buf: []const u8) i32 {
    if (buf.len < 28) return -1;
    if (@as(u32, buf[0]) << 24 | @as(u32, buf[1]) << 16 | @as(u32, buf[2]) << 8 | buf[3] == 0xf8726fba) {
        const has_extension = buf[25] & 1;
        if (has_extension != 0) {
            const extensions = buf[26] >> 4;
            return 28 + 2 + @as(i32, extensions) * 2;
        }
    }
    return 28;
}

fn readMajorSync(s: *c.Ctx, br: *BitReader, buf: []const u8) !void {
    _ = buf;
    const ms = br.data;
    var mh: MLPHeaderInfo = .{};
    var ratebits: i32 = 0;
    const header_size = majorSyncSize(ms);
    if (header_size < 0 or ms.len < @as(usize, @intCast(header_size))) return error.Corrupt;

    const cksum = checksum16(ms, @intCast(header_size - 2));
    const stored = @as(u16, ms[@intCast(header_size - 2)]) | (@as(u16, ms[@intCast(header_size - 1)]) << 8);
    if (cksum != stored) return error.Corrupt;

    const sync = br.readBits(24);
    if (sync != 0xf8726f) return error.Corrupt;

    mh.stream_type = @intCast(br.readBits(8));
    mh.header_size = header_size;

    if (mh.stream_type == 0xbb) {
        mh.group1_bits = t.mlp_quants[br.readBits(4)];
        mh.group2_bits = t.mlp_quants[br.readBits(4)];
        ratebits = @intCast(br.readBits(4));
        mh.group1_samplerate = mlpSamplerate(ratebits);
        mh.group2_samplerate = mlpSamplerate(@intCast(br.readBits(4)));
        br.skipBits(11);
        mh.channel_arrangement = @intCast(br.readBits(5));
        mh.channels_mlp = t.mlp_channels[@intCast(mh.channel_arrangement)];
        mh.channel_layout_mlp = t.mlp_layout[@intCast(mh.channel_arrangement)];
    } else if (mh.stream_type == 0xba) {
        mh.group1_bits = 24;
        mh.group2_bits = 0;
        ratebits = @intCast(br.readBits(4));
        mh.group1_samplerate = mlpSamplerate(ratebits);
        mh.group2_samplerate = 0;
        br.skipBits(4);
        mh.channel_modifier_thd_stream0 = @intCast(br.readBits(2));
        mh.channel_modifier_thd_stream1 = @intCast(br.readBits(2));
        mh.channel_arrangement = @intCast(br.readBits(5));
        mh.channels_thd_stream1 = truehdChannels(mh.channel_arrangement);
        mh.channel_layout_thd_stream1 = truehdLayout(mh.channel_arrangement);
        mh.channel_modifier_thd_stream2 = @intCast(br.readBits(2));
        const ca2: i32 = @intCast(br.readBits(13));
        mh.channels_thd_stream2 = truehdChannels(ca2);
        mh.channel_layout_thd_stream2 = truehdLayout(ca2);
    } else return error.Corrupt;

    mh.access_unit_size = @as(i32, 40) << @as(u5, @intCast(ratebits & 7));
    mh.access_unit_size_pow2 = @as(i32, 64) << @as(u5, @intCast(ratebits & 7));
    br.skipBits(48);
    mh.is_vbr = @intCast(br.readBits(1));
    mh.peak_bitrate = (@as(i32, @intCast(br.readBits(15))) * mh.group1_samplerate + 8) >> 4;
    mh.num_substreams = @intCast(br.readBits(4));
    br.skipBits(2);
    mh.extended_substream_info = @intCast(br.readBits(2));
    mh.substream_info = @intCast(br.readBits(8));

    // 跳到主同步头末尾（C：skip_bits_long((header_size-18)*8)）
    br.skipBits((@as(usize, @intCast(header_size)) - 18) * 8);

    if (mh.group1_bits == 0) return error.Corrupt;
    if (mh.group1_samplerate == 0 or mh.group1_samplerate > 192000) return error.Corrupt;
    if (mh.access_unit_size > c.MAX_BLOCKSIZE) return error.Corrupt;
    if (mh.num_substreams == 0 or mh.num_substreams > c.MAX_SUBSTREAMS) return error.Corrupt;

    s.major_sync_header_size = mh.header_size;
    s.access_unit_size = mh.access_unit_size;
    s.access_unit_size_pow2 = mh.access_unit_size_pow2;
    s.num_substreams = @intCast(mh.num_substreams);
    s.extended_substream_info = @intCast(mh.extended_substream_info);
    s.substream_info = @intCast(mh.substream_info);
    s.max_decoded_substream = @min(@as(u8, @intCast(mh.num_substreams)) - 1, 2);
    s.group1_bits = mh.group1_bits;
    s.group1_samplerate = mh.group1_samplerate;
    s.sample_rate = mh.group1_samplerate;

    // 声道数（TrueHD 用 stream2 或 stream1 的声道布局计数）
    if (mh.stream_type == 0xba) {
        s.stream_type = 0xba;
        s.is_atmos = (s.num_substreams == 4 and s.substream_info >> 7 == 1);
        // 8-channel 优先，其次 6-channel
        if (mh.channels_thd_stream2 != 0) {
            s.channels = @intCast(mh.channels_thd_stream2);
        } else {
            s.channels = @intCast(mh.channels_thd_stream1);
        }
    } else {
        s.stream_type = 0xbb;
        s.channels = @intCast(mh.channels_mlp);
    }
    if (mh.stream_type == 0xba) {
        s.substream[1].mask = mh.channel_layout_thd_stream1;
        // 与验收基准 read_major_sync 的 TrueHD 布局选择一致：单/双/多 substream
        // 的 mask 必须显式落定，否则 restart header 的 ch_assign 映射会把 0 当作
        // 「无声道」→ thdExtractChannel 失败 → 首帧 Corrupt。
        if (mh.channels_thd_stream1 == 2 and mh.channels_thd_stream2 == 2)
            s.substream[0].mask = 0x3; // stereo：FL|FR
        if (mh.num_substreams > 1) s.substream[0].mask = 0x3;
        if (mh.num_substreams == 1 and mh.channels_thd_stream1 == 1 and mh.channels_thd_stream2 == 1)
            s.substream[0].mask = 0x4; // mono：FC
        if (mh.num_substreams > 2) {
            if (mh.channel_layout_thd_stream2 != 0) {
                s.substream[2].mask = mh.channel_layout_thd_stream2;
            } else {
                s.substream[2].mask = mh.channel_layout_thd_stream1;
            }
        }
        if (mh.num_substreams == 2) s.substream[1].mask = mh.channel_layout_thd_stream2;
    } else {
        // MLP：首 substream 为 stereo（多 substream 时），布局由 layout_mlp
        // 落在最后一个 substream 上（对齐验收基准 substr = num>1）。
        if (mh.num_substreams > 1) {
            s.substream[0].mask = 0x3;
            s.substream[1].mask = mh.channel_layout_mlp;
        } else {
            s.substream[0].mask = mh.channel_layout_mlp;
        }
    }
    s.out_channels = s.channels;
    s.params_valid = 1;
}

fn thdExtractChannel(layout: u64, index_in: u32) i32 {
    var index = index_in;
    if (@popCount(layout) <= index) return -1;
    var i: usize = 0;
    while (i < t.thd_channel_order.len) : (i += 1) {
        const ch = t.thd_channel_order[i];
        if ((layout & (@as(u64, 1) << @as(u6, @intCast(ch)))) != 0) {
            if (index == 0) return ch;
            index -= 1;
        }
    }
    return -1;
}

fn channelIndexInMask(mask: u64, ch: u32) i32 {
    if (ch >= 64 or (mask & (@as(u64, 1) << @as(u6, @intCast(ch)))) == 0) return -1;
    return @popCount(mask & ((@as(u64, 1) << @as(u6, @intCast(ch))) - 1));
}

// ---------------------------------------------------------------------------
// 重启头 + 滤波/矩阵/声道/解码参数（对照 mlpdec.c read_*）
// ---------------------------------------------------------------------------

fn readRestartHeader(s: *c.Ctx, br: *BitReader, buf: []const u8, substr: usize) !void {
    const st = &s.substream[substr];
    const std_max_matrix_channel: u8 = if (s.stream_type == 0xbb) c.MAX_MATRIX_CHANNEL_MLP else c.MAX_MATRIX_CHANNEL_TRUEHD;
    const start_pos = br.pos;

    const sync_word = br.readBits(13);
    if (sync_word != (0x31ea >> 1)) return error.Corrupt;

    const noise_type = br.readBits(1);
    if (s.stream_type == 0xbb and noise_type != 0) return error.Corrupt;

    br.skipBits(16); // output timestamp

    const min_channel: u8 = @intCast(br.readBits(4));
    const max_channel: u8 = @intCast(br.readBits(4));
    const max_matrix_channel: u8 = @intCast(br.readBits(4));

    if (max_matrix_channel > std_max_matrix_channel) return error.Corrupt;
    const ch_range: i32 = @as(i32, max_channel) - @as(i32, min_channel) + 1;
    if (ch_range < 1 or ch_range > 64 or @as(i32, max_channel) + 1 > c.MAX_CHANNELS) return error.Corrupt;

    st.min_channel = min_channel;
    st.max_channel = max_channel;
    st.coded_channels = ((@as(u64, 1) << @as(u6, @intCast(ch_range))) - 1) << @as(u6, @intCast(min_channel));
    st.max_matrix_channel = max_matrix_channel;
    st.noise_type = @intCast(noise_type);

    st.noise_shift = @intCast(br.readBits(4));
    st.noisegen_seed = br.readBits(23);
    br.skipBits(19);
    st.data_check_present = @intCast(br.readBits(1));

    const lossless_check = br.readBits(8);
    if (substr == s.max_decoded_substream and st.lossless_check_data != 0xffffffff) {
        _ = lossless_check;
    }
    br.skipBits(16);

    @memset(&st.ch_assign, 0);
    var ch: usize = 0;
    while (ch <= st.max_matrix_channel) : (ch += 1) {
        var ch_assign: u8 = @intCast(br.readBits(6));
        if (s.stream_type == 0xba) {
            const channel = thdExtractChannel(st.mask, ch_assign);
            if (channel < 0) return error.Corrupt;
            const mapped = channelIndexInMask(st.mask, @intCast(channel));
            if (mapped < 0) return error.Corrupt;
            ch_assign = @intCast(mapped);
        }
        if (ch_assign > st.max_matrix_channel) return error.Corrupt;
        st.ch_assign[ch_assign] = @intCast(ch);
    }

    // restart_checksum 覆盖 restart header 自身（不含前面 2 位块标记），
    // 再加紧随其后的 8 位校验字；按位（非字节对齐）计算，与 mlpdec.c 一致。
    const header_bits = br.pos - start_pos;
    if (br.pos + 8 > buf.len * 8) return error.Corrupt;
    const stored_checksum: u8 = @intCast(br.readBits(8));
    if (restartChecksum(buf, header_bits) != stored_checksum) return error.Corrupt;

    st.param_presence_flags = 0xff;
    st.num_primitive_matrices = 0;
    st.blocksize = 8;
    st.lossless_check_data = 0;
    @memset(&st.output_shift, 0);
    @memset(&st.quant_step_size, 0);

    ch = st.min_channel;
    while (ch <= st.max_channel) : (ch += 1) {
        const cp = &st.channel_params[ch];
        cp.filter_params[c.FIR].order = 0;
        cp.filter_params[c.IIR].order = 0;
        cp.filter_params[c.FIR].shift = 0;
        cp.filter_params[c.IIR].shift = 0;
        cp.huff_offset = 0;
        cp.sign_huff_offset = -(1 << 23);
        cp.codebook = 0;
        cp.huff_lsbs = 24;
    }
}

fn readFilterParams(s: *c.Ctx, br: *BitReader, substr: usize, channel: usize, filter: usize) !void {
    const st = &s.substream[substr];
    const fp = &st.channel_params[channel].filter_params[filter];
    const max_order: u32 = if (filter != 0) c.MAX_IIR_ORDER else c.MAX_FIR_ORDER;

    if (s.filter_changed[channel][filter] > 1) return error.Corrupt;
    s.filter_changed[channel][filter] += 1;

    fp.state_present = false;
    const order: u32 = br.readBits(4);
    if (order > max_order) return error.Corrupt;
    fp.order = @intCast(order);

    if (order > 0) {
        const fcoeff = &st.channel_params[channel].coeff[filter];
        fp.shift = @intCast(br.readBits(4));
        const coeff_bits: u32 = br.readBits(5);
        const coeff_shift: u32 = br.readBits(3);
        if (coeff_bits < 1 or coeff_bits > 16) return error.Corrupt;
        if (coeff_bits + coeff_shift > 16) return error.Corrupt;

        var i: usize = 0;
        while (i < order) : (i += 1) {
            fcoeff[i] = (br.readSBits(@intCast(coeff_bits))) * (@as(i32, 1) << @as(u5, @intCast(coeff_shift)));
        }

        if ((br.readBits(1)) != 0) {
            if (filter == c.FIR) return error.Corrupt;
            const state_bits: u32 = br.readBits(4);
            const state_shift: u32 = br.readBits(4);
            fp.state_present = true;
            i = 0;
            while (i < order) : (i += 1) {
                fp.state[i] = if (state_bits != 0)
                    (br.readSBits(@intCast(state_bits))) * (@as(i32, 1) << @as(u5, @intCast(state_shift)))
                else
                    0;
            }
        }
    }
}

/// restart 后首个 decoding params 是否不依赖旧滤波器历史。
///
/// FIR 的历史只能从重启头前的旧状态延续（该解析器不允许 FIR 携带 state，
/// 带 state 直接 Corrupt），重置 Ctx 后无法复原，因此必须 order==0。
/// IIR 若在本次参数块中显式携带 state，重置后可直接重建；否则同样不安全。
fn restartFiltersSafe(st: *const c.SubStream) bool {
    var ch: usize = st.min_channel;
    while (ch <= st.max_channel) : (ch += 1) {
        const fir = &st.channel_params[ch].filter_params[c.FIR];
        const iir = &st.channel_params[ch].filter_params[c.IIR];
        if (fir.order != 0) return false;
        if (iir.order != 0 and !iir.state_present) return false;
    }
    return true;
}

fn readMatrixParams(s: *c.Ctx, br: *BitReader, substr: usize) !void {
    const st = &s.substream[substr];
    const max_primitive_matrices: u32 = if (s.stream_type == 0xbb) c.MAX_MATRICES_MLP else c.MAX_MATRICES_TRUEHD;

    if (s.matrix_changed > 1) return error.Corrupt;
    s.matrix_changed += 1;

    st.num_primitive_matrices = @intCast(br.readBits(4));
    if (st.num_primitive_matrices > max_primitive_matrices) {
        st.num_primitive_matrices = 0;
        @memset(&st.matrix_out_ch, 0);
        return error.Corrupt;
    }

    var mat: usize = 0;
    while (mat < st.num_primitive_matrices) : (mat += 1) {
        st.matrix_out_ch[mat] = @intCast(br.readBits(4));
        const frac_bits: u32 = br.readBits(4);
        st.lsb_bypass[mat] = @intCast(br.readBits(1));

        if (st.matrix_out_ch[mat] > st.max_matrix_channel) {
            st.num_primitive_matrices = 0;
            @memset(&st.matrix_out_ch, 0);
            return error.Corrupt;
        }
        if (frac_bits > 14) {
            st.num_primitive_matrices = 0;
            @memset(&st.matrix_out_ch, 0);
            return error.Corrupt;
        }

        var max_chan: u32 = st.max_matrix_channel;
        if (st.noise_type == 0) max_chan += 2;

        var ch: usize = 0;
        while (ch <= max_chan) : (ch += 1) {
            var coeff_val: i32 = 0;
            if ((br.readBits(1)) != 0) {
                coeff_val = br.readSBits(@intCast(frac_bits + 2));
            }
            st.matrix_coeff[mat][ch] = coeff_val * (@as(i32, 1) << @as(u5, @intCast(14 - frac_bits)));
        }

        if (st.noise_type != 0)
            st.matrix_noise_shift[mat] = @intCast(br.readBits(4))
        else
            st.matrix_noise_shift[mat] = 0;
    }
}

fn readChannelParams(s: *c.Ctx, br: *BitReader, substr: usize, ch: usize) !void {
    const st = &s.substream[substr];
    const cp = &st.channel_params[ch];
    const fir = &cp.filter_params[c.FIR];
    const iir = &cp.filter_params[c.IIR];

    if ((st.param_presence_flags & c.PARAM_FIR) != 0) {
        const fp = br.readBits(1);
        if (fp != 0) try readFilterParams(s, br, substr, ch, c.FIR);
    }
    if ((st.param_presence_flags & c.PARAM_IIR) != 0) {
        if ((br.readBits(1)) != 0) try readFilterParams(s, br, substr, ch, c.IIR);
    }

    if (fir.order + iir.order > 8) return error.Corrupt;
    if (fir.order != 0 and iir.order != 0 and fir.shift != iir.shift) return error.Corrupt;
    if (fir.order == 0 and iir.order != 0) fir.shift = iir.shift;

    if ((st.param_presence_flags & c.PARAM_HUFFOFFSET) != 0) {
        if ((br.readBits(1)) != 0) cp.huff_offset = @intCast(br.readSBits(15));
    }

    cp.codebook = @intCast(br.readBits(2));
    cp.huff_lsbs = @intCast(br.readBits(5));
    if (cp.codebook > 0 and cp.huff_lsbs > 24) return error.Corrupt;
}

fn readDecodingParams(s: *c.Ctx, br: *BitReader, substr: usize) !void {
    const st = &s.substream[substr];
    var recompute_sho: u32 = 0;

    if ((st.param_presence_flags & c.PARAM_PRESENCE) != 0) {
        if ((br.readBits(1)) != 0) {
            st.param_presence_flags = @intCast(br.readBits(8));
        }
    }

    if ((st.param_presence_flags & c.PARAM_BLOCKSIZE) != 0) {
        if ((br.readBits(1)) != 0) {
            st.blocksize = @intCast(br.readBits(9));
            if (st.blocksize < 8 or st.blocksize > s.access_unit_size) return error.Corrupt;
        }
    }

    if ((st.param_presence_flags & c.PARAM_MATRIX) != 0) {
        if ((br.readBits(1)) != 0) try readMatrixParams(s, br, substr);
    }

    if ((st.param_presence_flags & c.PARAM_OUTSHIFT) != 0) {
        if ((br.readBits(1)) != 0) {
            var ch: usize = 0;
            while (ch <= st.max_matrix_channel) : (ch += 1) {
                st.output_shift[ch] = @intCast(br.readSBits(4));
                if (st.output_shift[ch] < 0) st.output_shift[ch] = 0;
            }
        }
    }

    if ((st.param_presence_flags & c.PARAM_QUANTSTEP) != 0) {
        if ((br.readBits(1)) != 0) {
            var ch: usize = 0;
            while (ch <= st.max_channel) : (ch += 1) {
                st.quant_step_size[ch] = @intCast(br.readBits(4));
                recompute_sho |= @as(u32, 1) << @as(u5, @intCast(ch));
            }
        }
    }

    var ch: usize = st.min_channel;
    while (ch <= st.max_channel) : (ch += 1) {
        if ((br.readBits(1)) != 0) {
            recompute_sho |= @as(u32, 1) << @as(u5, @intCast(ch));
            try readChannelParams(s, br, substr, ch);
        }
    }

    ch = 0;
    while (ch <= st.max_channel) : (ch += 1) {
        if ((recompute_sho & (@as(u32, 1) << @as(u5, @intCast(ch)))) != 0) {
            const cp = &st.channel_params[ch];
            if (cp.codebook > 0 and cp.huff_lsbs < st.quant_step_size[ch]) {
                st.quant_step_size[ch] = 0;
            }
            cp.sign_huff_offset = calculateSignHuff(s, substr, ch);
        }
    }
}

fn calculateSignHuff(s: *c.Ctx, substr: usize, ch: usize) i32 {
    const st = &s.substream[substr];
    const cp = &st.channel_params[ch];
    const lsb_bits: i32 = @as(i32, cp.huff_lsbs) - @as(i32, st.quant_step_size[ch]);
    const sign_shift: i32 = lsb_bits + (if (cp.codebook != 0) @as(i32, 2) - @as(i32, cp.codebook) else -1);
    var sign_huff_offset: i32 = cp.huff_offset;

    if (cp.codebook > 0) sign_huff_offset -= @as(i32, 7) << @as(u5, @intCast(lsb_bits));
    if (sign_shift >= 0) sign_huff_offset -= @as(i32, 1) << @as(u5, @intCast(sign_shift));

    return sign_huff_offset;
}

// ---------------------------------------------------------------------------
// 块数据 + 滤波 + 矩阵 + 输出（对照 mlpdec.c / mlpdsp.c）
// ---------------------------------------------------------------------------

fn readHuffChannels(s: *c.Ctx, br: *BitReader, substr: usize, pos: usize) !void {
    const st = &s.substream[substr];
    var mat: usize = 0;
    while (mat < st.num_primitive_matrices) : (mat += 1) {
        if (st.lsb_bypass[mat] != 0) {
            s.bypassed_lsbs[pos + st.blockpos][mat] = @intCast(br.readBits(1));
        }
    }

    var channel: usize = st.min_channel;
    while (channel <= st.max_channel) : (channel += 1) {
        const cp = &st.channel_params[channel];
        const codebook: u32 = cp.codebook;
        const quant_step_size: u32 = st.quant_step_size[channel];
        const lsb_bits: i32 = @as(i32, cp.huff_lsbs) - @as(i32, @intCast(quant_step_size));
        var result: i32 = 0;

        if (codebook > 0) {
            result = decodeHuffman(br, codebook);
        }

        if (lsb_bits > 0) {
            result = (result << @as(u5, @intCast(lsb_bits))) + @as(i32, @intCast(br.readBitsLong(@intCast(lsb_bits))));
        }

        result += cp.sign_huff_offset;
        result *%= @as(i32, 1) << @as(u5, @intCast(quant_step_size));

        s.sample_buffer[pos + st.blockpos][channel] = result;
    }
}

fn mlpFilterChannel(
    state: *[c.MAX_BLOCKSIZE + c.MAX_FIR_ORDER]i32,
    iirbuf: *[c.MAX_BLOCKSIZE + c.MAX_IIR_ORDER]i32,
    fircoeff: []const i32,
    iircoeff: []const i32,
    firorder: usize,
    iirorder: usize,
    filter_shift: u32,
    mask: i32,
    blocksize: usize,
    sample_buffer: *[c.MAX_BLOCKSIZE][c.MAX_CHANNELS]i32,
    channel: usize,
    blockpos: usize,
) void {
    var i: usize = 0;
    while (i < blocksize) : (i += 1) {
        const residual = sample_buffer[blockpos + i][channel];
        var accum: i64 = 0;
        var order: usize = 0;
        while (order < firorder) : (order += 1) accum += @as(i64, state[order]) * fircoeff[order];
        while (order < firorder + iirorder) : (order += 1) accum += @as(i64, iirbuf[order - firorder]) * iircoeff[order - firorder];

        accum = accum >> @intCast(filter_shift);
        const result = (@as(i32, @intCast(accum)) + residual) & mask;

        // 反向填充 firbuf/iirbuf（C：*--firbuf）
        var k: usize = c.MAX_FIR_ORDER - 1;
        while (k > 0) : (k -= 1) state[k] = state[k - 1];
        state[0] = result;

        var k2: usize = c.MAX_IIR_ORDER - 1;
        while (k2 > 0) : (k2 -= 1) iirbuf[k2] = iirbuf[k2 - 1];
        iirbuf[0] = result - @as(i32, @intCast(accum));

        sample_buffer[blockpos + i][channel] = result;
    }
}

fn filterChannel(s: *c.Ctx, substr: usize, channel: usize) void {
    const st = &s.substream[substr];
    const fircoeff = &st.channel_params[channel].coeff[c.FIR];
    const iircoeff = &st.channel_params[channel].coeff[c.IIR];
    var state_buffer: [c.MAX_BLOCKSIZE + c.MAX_FIR_ORDER]i32 = @splat(0);
    var iir_buf: [c.MAX_BLOCKSIZE + c.MAX_IIR_ORDER]i32 = @splat(0);
    const fir = &st.channel_params[channel].filter_params[c.FIR];
    const iir = &st.channel_params[channel].filter_params[c.IIR];
    const filter_shift: u32 = fir.shift;
    const mask = c.msbMask(st.quant_step_size[channel]);

    // 拷贝滤波器状态
    var i: usize = 0;
    while (i < c.MAX_FIR_ORDER) : (i += 1) state_buffer[i] = fir.state[i];
    i = 0;
    while (i < c.MAX_IIR_ORDER) : (i += 1) iir_buf[i] = iir.state[i];

    mlpFilterChannel(&state_buffer, &iir_buf, fircoeff, iircoeff, fir.order, iir.order, filter_shift, mask, st.blocksize, &s.sample_buffer, channel, st.blockpos);

    // 保存滤波器状态（滤波历史在 state_buffer[0..MAX_FIR_ORDER-1]）
    i = 0;
    while (i < c.MAX_FIR_ORDER) : (i += 1) fir.state[i] = state_buffer[i];
    i = 0;
    while (i < c.MAX_IIR_ORDER) : (i += 1) iir.state[i] = iir_buf[i];
}

fn readBlockData(s: *c.Ctx, br: *BitReader, substr: usize) !void {
    const st = &s.substream[substr];
    if (st.blockpos + st.blocksize > s.access_unit_size) return error.Corrupt;

    var i: usize = 0;
    while (i < st.blocksize) : (i += 1) {
        try readHuffChannels(s, br, substr, i);
    }

    var ch: usize = st.min_channel;
    while (ch <= st.max_channel) : (ch += 1) filterChannel(s, substr, ch);

    st.blockpos += st.blocksize;
}

fn generate2NoiseChannels(s: *c.Ctx, substr: usize) void {
    const st = &s.substream[substr];
    var seed: u32 = st.noisegen_seed;
    const maxchan: u32 = st.max_matrix_channel;
    var i: usize = 0;
    const nshift: u5 = @intCast(st.noise_shift);
    while (i < st.blockpos) : (i += 1) {
        const seed_shr7: u16 = @truncate(seed >> 7);
        const n1: i8 = @bitCast(@as(u8, @truncate(seed >> 15)));
        const n2: i8 = @bitCast(@as(u8, @truncate(seed_shr7)));
        s.sample_buffer[i][maxchan + 1] = @as(i32, n1) * (@as(i32, 1) << nshift);
        s.sample_buffer[i][maxchan + 2] = @as(i32, n2) * (@as(i32, 1) << nshift);
        seed = (seed << 16) ^ seed_shr7 ^ (@as(u32, seed_shr7) << 5);
    }
    st.noisegen_seed = seed;
}

fn fillNoiseBuffer(s: *c.Ctx, substr: usize) void {
    const st = &s.substream[substr];
    var seed: u32 = st.noisegen_seed;
    var i: usize = 0;
    while (i < @as(usize, @intCast(s.access_unit_size_pow2))) : (i += 1) {
        const seed_shr15: u8 = @truncate(seed >> 15);
        s.noise_buffer[i] = t.noise_table[seed_shr15];
        seed = (seed << 8) ^ seed_shr15 ^ (@as(u32, seed_shr15) << 5);
    }
    st.noisegen_seed = seed;
}

fn rematrixChannel(
    samples: *[c.MAX_BLOCKSIZE][c.MAX_CHANNELS]i32,
    coeffs: []const i32,
    bypassed_lsbs: *[c.MAX_BLOCKSIZE][c.MAX_CHANNELS]i8,
    noise_buffer: []const i8,
    index: usize,
    mat: usize,
    dest_ch: usize,
    blockpos: usize,
    maxchan: usize,
    matrix_noise_shift: u32,
    access_unit_size_pow2: usize,
    mask: i32,
) void {
    const index2: i32 = 2 * @as(i32, @intCast(index)) + 1;
    var idx: i32 = @intCast(index);
    var i: usize = 0;
    while (i < blockpos) : (i += 1) {
        var accum: i64 = 0;
        var src_ch: usize = 0;
        while (src_ch <= maxchan) : (src_ch += 1) {
            accum += @as(i64, samples[i][src_ch]) * coeffs[src_ch];
        }

        if (matrix_noise_shift != 0) {
            idx &= @as(i32, @intCast(access_unit_size_pow2)) - 1;
            accum += @as(i64, noise_buffer[@as(usize, @intCast(idx))]) * (@as(i64, 1) << @as(u6, @intCast(matrix_noise_shift + 7)));
            idx += index2;
        }

        samples[i][dest_ch] = (@as(i32, @truncate(accum >> 14)) & mask);
        samples[i][dest_ch] +%= @as(i32, bypassed_lsbs[i][mat]);
    }
}

/// 解码输出样本宽度（字节）：group1_bits ≤ 16 → 原生 s16（高 16 位，沿用
/// 既有截断次序）；> 16（MLP 20/24、TrueHD 24）→ 原生打包 s24（低 24 位，
/// 小端）。内部分样本域恒为 24-bit（restart 头默认 huff_lsbs=24，
/// sign_huff_offset=-(1<<23)），与上游 mlpdec pack_output 的 is32 分支同域：
/// 上游 s32 左对齐写 `sample << 8`，此处 s24 写同一 24-bit 值（右对齐 3 字节）。
fn outSampleBytes(group1_bits: u8) u8 {
    return if (group1_bits <= 16) 2 else 3;
}

/// 写出给定宽度（comptime）的 PCM 样本，`out_pos` 以**样本**计。
fn writeSample(comptime sample_bytes: u8, out: []u8, sample_pos: usize, sample: i32) void {
    const off = sample_pos * sample_bytes;
    if (sample_bytes == 2) {
        // 16-bit：保留原 `@truncate(sample >> 8)`（算术右移 + 截断，精度中性）
        std.mem.writeInt(i16, out[off..][0..2], @truncate(sample >> 8), .little);
    } else {
        // 24-bit：低 24 位原样打包（与 lossless_check 的 `sample & 0xffffff` 同域）
        const v: u32 = @as(u32, @bitCast(sample)) & 0xffffff;
        out[off] = @truncate(v);
        out[off + 1] = @truncate(v >> 8);
        out[off + 2] = @truncate(v >> 16);
    }
}

fn packOutput(
    comptime sample_bytes: u8,
    lossless_check_data: i32,
    blockpos: usize,
    sample_buffer: *[c.MAX_BLOCKSIZE][c.MAX_CHANNELS]i32,
    out: []u8,
    out_pos: *usize,
    ch_assign: []const u8,
    output_shift: []const i8,
    max_matrix_channel: usize,
) i32 {
    var lcd = lossless_check_data;
    var i: usize = 0;
    while (i < blockpos) : (i += 1) {
        var out_ch: usize = 0;
        while (out_ch <= max_matrix_channel) : (out_ch += 1) {
            const mat_ch = ch_assign[out_ch];
            const sample = sample_buffer[i][mat_ch] *% (@as(i32, 1) << @as(u5, @intCast(output_shift[mat_ch])));
            lcd ^= @bitCast((@as(u32, @bitCast(sample)) & 0xffffff) << @as(u5, @intCast(mat_ch)));
            writeSample(sample_bytes, out, out_pos.*, sample);
            out_pos.* += 1;
        }
    }
    return lcd;
}

fn outputData(s: *c.Ctx, substr: usize, out: []u8, out_pos: *usize, sample_bytes: u8) !void {
    const st = &s.substream[substr];
    if (st.blockpos == 0 and st.end_of_stream != 0) return;
    if (st.blockpos == 0) return error.Corrupt;

    var maxchan: usize = st.max_matrix_channel;
    if (st.noise_type == 0) {
        generate2NoiseChannels(s, substr);
        maxchan += 2;
    } else {
        fillNoiseBuffer(s, substr);
    }

    var mat: usize = 0;
    while (mat < st.num_primitive_matrices) : (mat += 1) {
        const dest_ch: usize = st.matrix_out_ch[mat];
        rematrixChannel(
            &s.sample_buffer,
            &st.matrix_coeff[mat],
            &s.bypassed_lsbs,
            &s.noise_buffer,
            st.num_primitive_matrices - mat,
            mat,
            dest_ch,
            st.blockpos,
            maxchan,
            st.matrix_noise_shift[mat],
            @intCast(s.access_unit_size_pow2),
            c.msbMask(st.quant_step_size[dest_ch]),
        );
    }

    switch (sample_bytes) {
        2 => st.lossless_check_data = packOutput(
            2,
            st.lossless_check_data,
            st.blockpos,
            &s.sample_buffer,
            out,
            out_pos,
            &st.ch_assign,
            &st.output_shift,
            st.max_matrix_channel,
        ),
        3 => st.lossless_check_data = packOutput(
            3,
            st.lossless_check_data,
            st.blockpos,
            &s.sample_buffer,
            out,
            out_pos,
            &st.ch_assign,
            &st.output_shift,
            st.max_matrix_channel,
        ),
        else => unreachable,
    }
}

// ---------------------------------------------------------------------------
// 访问单元（帧）解码
// ---------------------------------------------------------------------------

fn readAccessUnit(s: *c.Ctx, buf: []const u8, out: []u8, out_pos: *usize, sample_bytes: u8) !usize {
    if (buf.len < 4) return error.Corrupt;
    s.au_safe = false;

    const length: usize = (@as(usize, buf[0]) << 8 | buf[1]) & 0xfff;
    const length2 = length * 2;
    if (length2 < 4 or length2 > buf.len) return error.Corrupt;

    var header_size: usize = 4;
    var br = BitReader.init(buf[4 .. 4 + (length2 - 4)]);

    s.is_major_sync_unit = 0;
    // 检查主同步（show 31 位）
    const saved_pos = br.pos;
    if (br.readBits(31) == (0xf8726fba >> 1)) {
        br.pos = saved_pos; // show 语义：主同步检查不消费位
        try readMajorSync(s, &br, buf);
        s.is_major_sync_unit = 1;
        header_size += @as(usize, @intCast(s.major_sync_header_size));
    } else {
        br.pos = saved_pos;
    }

    var substream_start: usize = 0;
    var substr_header_size: usize = 0;

    if (s.params_valid == 0) {
        return 0;
    }

    var substream_parity_present: [c.MAX_SUBSTREAMS]u8 = @splat(0);
    var substream_data_len: [c.MAX_SUBSTREAMS]u16 = @splat(0);

    var substr: usize = 0;
    while (substr < s.num_substreams) : (substr += 1) {
        const extraword_present = br.readBits(1);
        const nonrestart_substr = br.readBits(1);
        const checkdata_present = br.readBits(1);
        br.skipBits(1);
        const end: usize = @as(usize, br.readBits(12)) * 2;
        substr_header_size += 2;

        if (extraword_present != 0) {
            if (s.stream_type == 0xbb) return error.Corrupt;
            br.skipBits(16);
            substr_header_size += 2;
        }

        if (length2 < 4 + substr_header_size) return error.Corrupt;

        if ((nonrestart_substr ^ @as(u1, @intCast(s.is_major_sync_unit))) == 0) return error.Corrupt;

        substream_parity_present[substr] = @intCast(checkdata_present);
        if (end < substream_start) {
            return error.Corrupt;
        }
        substream_data_len[substr] = @intCast(end - substream_start);
        substream_start = end;
    }

    const parity_bits = calculateParity(buf, 4) ^ calculateParity(buf[header_size .. header_size + substr_header_size], substr_header_size);
    if ((((parity_bits >> 4) ^ parity_bits) & 0xF) != 0xF) return error.Corrupt;

    const data_start: usize = header_size + substr_header_size;
    var substream_buf_pos = data_start;

    var au_restart_ok = true;
    substr = 0;
    while (substr <= s.max_decoded_substream) : (substr += 1) {
        const st = &s.substream[substr];
        const sub_len = substream_data_len[substr];
        if (sub_len == 0) {
            // 该 substream 在本 AU 没有数据，不可能读到 restart header。
            au_restart_ok = false;
            continue;
        }

        var sbr = BitReader.init(buf[substream_buf_pos .. substream_buf_pos + sub_len]);
        if (s.mlp_dbg < 30 and substr == 1 and s.frame_count >= 8 and s.frame_count <= 11) {
            for (0..1) |_| {}
        }
        s.matrix_changed = 0;
        s.filter_changed = @splat(@splat(0));

        st.blockpos = 0;
        st.end_of_stream = 0;

        // 只以本 AU 内实际解析到的 restart header 判定安全，不依赖
        // substream.restart_seen 的跨 AU 残留。
        var saw_restart = false;
        var restart_filters_ok = true;

        while (true) {
            if ((sbr.readBits(1)) != 0) {
                var restart_now = false;
                if ((sbr.readBits(1)) != 0) {
                    // 各子流共同构成输出，不能用后续子流的成功掩盖当前子流损坏。
                    try readRestartHeader(s, &sbr, sbr.data, substr);
                    st.restart_seen = 1;
                    saw_restart = true;
                    restart_now = true;
                }
                if (st.restart_seen == 0) return error.Corrupt;
                try readDecodingParams(s, &sbr, substr);
                if (restart_now) {
                    // 只检查 restart 后**第一个** decoding params 块：后续块是
                    // 该 AU 内部的顺序变化，重启点本身不依赖它们。
                    if (!restartFiltersSafe(st)) restart_filters_ok = false;
                    restart_now = false;
                }
            }

            if (st.restart_seen == 0) return error.Corrupt;

            // 声道重叠跳过（简化：仅当 substream 通道不重叠）
            if (substr != s.max_decoded_substream and
                (st.coded_channels & s.substream[s.max_decoded_substream].coded_channels) != 0)
            {
                break;
            }

            try readBlockData(s, &sbr, substr);
            if (sbr.bitsCount() >= sub_len * 8) break;

            if ((sbr.readBits(1)) != 0) break;
        }

        // 最后一块后按 16 位对齐；校验字不属于结束标记。仅 TrueHD 有裁尾长度。
        const tail = ((sbr.bitsCount() + 15) / 16) * 2;
        const payload_end = sub_len -| @as(usize, substream_parity_present[substr]) * 2;
        if (s.stream_type == 0xba and tail + 4 == payload_end) {
            if (trueHdPadding(sbr.data[tail..payload_end])) |padding| {
                st.end_of_stream = 1;
                st.blockpos -|= padding;
            }
        }
        if (!saw_restart or !restart_filters_ok) au_restart_ok = false;

        substream_buf_pos += sub_len;
    }

    s.au_safe = s.is_major_sync_unit == 1 and au_restart_ok;
    try outputData(s, s.max_decoded_substream, out, out_pos, sample_bytes);
    return length2;
}

// ---------------------------------------------------------------------------
// 解码器 VTable
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// 稀疏独立重启点索引
// ---------------------------------------------------------------------------

/// 索引上限：每项 = AU 起点 + 首样本累计位置 + safe 标志。满后隔项抽稀并
/// 步长翻倍，保证内存/扫描成本有界（禁止无界增长）。
pub const MAX_INDEX_ENTRIES = 65_536;

/// 首次 seek 时惰性前向扫描的字节预算（只读长度前缀/头，不完整解码）。
/// 超过预算就停在已确认位置，由调用方用最近安全点解码剩余段。
const SCAN_BYTE_BUDGET: usize = 16 * 1024 * 1024;

pub const IndexEntry = struct {
    /// AU 起点（2 字节长度前缀的绝对偏移）
    offset: u64,
    /// 该 AU 首样本的整曲累计位置（样本，非毫秒）
    sample_pos: i64,
    /// 可从此处重置 Ctx 独立解码（见 Ctx.au_safe）
    safe: bool,
};

/// 流参数指纹：major sync 改变 access_unit_size / substream 数量 / 布局时
/// 停止索引，避免把不同参数域的重启点混用。
const StreamSig = struct {
    stream_type: u8 = 0,
    access_unit_size: i32 = 0,
    access_unit_size_pow2: i32 = 0,
    num_substreams: u8 = 0,
    max_decoded_substream: u8 = 0,
    sample_rate: i32 = 0,
    out_channels: u8 = 0,
    masks: [c.MAX_SUBSTREAMS]u64 = @splat(0),

    fn fromCtx(s: *const c.Ctx) StreamSig {
        var sig: StreamSig = .{
            .stream_type = s.stream_type,
            .access_unit_size = s.access_unit_size,
            .access_unit_size_pow2 = s.access_unit_size_pow2,
            .num_substreams = s.num_substreams,
            .max_decoded_substream = s.max_decoded_substream,
            .sample_rate = s.sample_rate,
            .out_channels = s.out_channels,
        };
        for (0..c.MAX_SUBSTREAMS) |i| sig.masks[i] = s.substream[i].mask;
        return sig;
    }

    fn eql(a: StreamSig, b: StreamSig) bool {
        return a.stream_type == b.stream_type and
            a.access_unit_size == b.access_unit_size and
            a.access_unit_size_pow2 == b.access_unit_size_pow2 and
            a.num_substreams == b.num_substreams and
            a.max_decoded_substream == b.max_decoded_substream and
            a.sample_rate == b.sample_rate and
            a.out_channels == b.out_channels and
            std.mem.eql(u64, a.masks[0..], b.masks[0..]);
    }
};

const DecoderCtx = struct {
    allocator: std.mem.Allocator,
    reader: io.Reader,
    sample_rate: i32 = 0,
    channels: u8 = 0,
    /// 输出样本宽度（字节）：2 = s16，3 = 打包 s24；由 open 预解析的
    /// major sync `group1_bits` 决定，整个解码会话固定（不随流内头变化）。
    sample_bytes: u8 = 2,
    ctx: c.Ctx = .{},

    frame_buf: [65536]u8 = undefined,
    /// 原生交错 PCM 字节缓冲；容量按 24-bit（3 字节/样本）预留。
    out: [16384 * 3]u8 = undefined,
    /// 已解出、待发样本数（以**样本**计，非字节）
    out_len: usize = 0,
    out_pos: usize = 0,
    eof: bool = false,
    first: bool = true,
    total_samples: i64 = 0,

    // ---- 稀疏重启点索引 ----
    idx: std.ArrayList(IndexEntry) = .empty,
    /// 相邻索引项的最小样本间隔（默认 sample_rate/2 = 500 ms）
    idx_stride: i64 = 1,
    /// 下一索引项允许的最小样本位置
    idx_next_sample: i64 = 0,
    /// 测试可覆盖的容量上限；生产恒为 MAX_INDEX_ENTRIES
    idx_cap: usize = MAX_INDEX_ENTRIES,
    /// 首次 lazy seek 扫描的字节预算。本地文件/内存源不设人为上限（顺序
    /// 扫描受文件大小约束且远 cheap 于整段重解）；可寻址回调源保留
    /// SCAN_BYTE_BUDGET；测试可调小以覆盖预算耗尽回退路径。
    idx_scan_budget: usize = SCAN_BYTE_BUDGET,
    /// false = 不做索引/回退扫描（前向-only 回调源、参数域变化、分配失败）
    idx_enabled: bool = true,
    /// 命中非零安全 entry 的次数（测试观测用）
    index_seek_hits: usize = 0,
    sig: StreamSig = .{},
    sig_valid: bool = false,
    /// 已解析/已解码到的最远边界（用于惰性扫描不重复回走）
    coverage_offset: u64 = 0,
    coverage_sample: i64 = 0,
};

/// 索引抽稀：保留偶数项（含首项），步长翻倍。
fn thinIndex(f: *DecoderCtx) void {
    const items = f.idx.items;
    var w: usize = 0;
    var i: usize = 0;
    while (i < items.len) : (i += 2) {
        items[w] = items[i];
        w += 1;
    }
    f.idx.shrinkRetainingCapacity(w);
    f.idx_stride = @max(1, f.idx_stride * 2);
    f.idx_next_sample = if (f.idx.items.len > 0)
        f.idx.items[f.idx.items.len - 1].sample_pos + f.idx_stride
    else
        0;
}

/// 记录一个候选安全点。按样本步长抽稀，容量满时先抽稀再加。
fn recordIndex(f: *DecoderCtx, offset: u64, sample_pos: i64, safe: bool) void {
    if (!f.idx_enabled or !f.reader.random_access) return;
    if (sample_pos < f.idx_next_sample) return;
    if (f.idx.items.len > 0) {
        const last = f.idx.items[f.idx.items.len - 1];
        if (offset < last.offset) return;
        if (offset == last.offset) {
            if (sample_pos == last.sample_pos and safe == last.safe) return;
            // 同一 AU 的位置漂移：丢弃旧项后重新落定（位置假设失效）
            f.idx.shrinkRetainingCapacity(f.idx.items.len - 1);
            f.idx_next_sample = if (f.idx.items.len > 0)
                f.idx.items[f.idx.items.len - 1].sample_pos + f.idx_stride
            else
                0;
            if (sample_pos < f.idx_next_sample) return;
        }
    }
    if (f.idx.items.len >= @max(@as(usize, 2), f.idx_cap)) thinIndex(f);
    f.idx.append(f.allocator, .{ .offset = offset, .sample_pos = sample_pos, .safe = safe }) catch {
        f.idx_enabled = false;
        return;
    };
    f.idx_next_sample = sample_pos + f.idx_stride;
}

/// 顺序解码路径的增量索引：仅在真正解码过该 AU 后调用，样本位置精确。
fn observeDecodedAu(f: *DecoderCtx, au_offset: u64, au_sample: i64, length2: usize, frame_samples: i64) void {
    if (!f.reader.random_access) return;
    if (f.ctx.is_major_sync_unit == 1) {
        const sig = StreamSig.fromCtx(&f.ctx);
        if (!f.sig_valid) {
            f.sig = sig;
            f.sig_valid = true;
        } else if (!StreamSig.eql(f.sig, sig)) {
            // 流参数域变化：旧 entry 仍属旧域，停止新增/扫描，seek 回退顺序重解。
            f.idx_enabled = false;
        }
    }
    if (f.ctx.au_safe) recordIndex(f, au_offset, au_sample, true);
    const end_off = au_offset + @as(u64, @intCast(length2));
    const end_sample = au_sample + frame_samples;
    if (end_off > f.coverage_offset) f.coverage_offset = end_off;
    if (end_sample > f.coverage_sample) f.coverage_sample = end_sample;
}

/// 纯头解析结果：非 major sync 的 AU 必然不是重启点（仍需按长度前缀前进）。
const ProbeResult = union(enum) {
    non_major,
    major: struct {
        safe: bool,
        aus: i32,
    },
};

/// 只解析一个 AU 的 major sync / substream 头 / restart 头 / 首个 decoding
/// params，不读块数据、不做滤波/矩阵/PCM 输出。返回 null = 结构性无法继续
/// 扫描（长度非法、major sync 校验失败、流参数域变化）。
fn probeSafeRestart(f: *DecoderCtx, au: []const u8) ?ProbeResult {
    if (au.len < 4) return null;
    const length: usize = (@as(usize, au[0]) << 8 | au[1]) & 0xfff;
    const length2 = length * 2;
    if (length2 != au.len or length2 < 4) return null;
    if (!isMajorSyncAt(au, 4)) return .non_major;

    // 用 Ctx 副本解析，绝不污染当前解码会话（滤波器状态 / noise seed 等）。
    var probe = f.ctx;
    var br = BitReader.init(au[4..length2]);
    readMajorSync(&probe, &br, au) catch return null;

    const sig = StreamSig.fromCtx(&probe);
    if (f.sig_valid and !StreamSig.eql(f.sig, sig)) {
        // 流参数域变化：旧索引项不再可信，停用索引并让 seek 回退顺序重解。
        f.idx_enabled = false;
        return null;
    }
    if (!f.sig_valid) {
        f.sig = sig;
        f.sig_valid = true;
    }
    if (probe.access_unit_size <= 0) return null;

    const header_size: usize = 4 + @as(usize, @intCast(probe.major_sync_header_size));
    var substream_start: usize = 0;
    var substr_header_size: usize = 0;
    var substream_data_len: [c.MAX_SUBSTREAMS]u16 = @splat(0);

    var substr: usize = 0;
    while (substr < probe.num_substreams) : (substr += 1) {
        const extraword_present = br.readBits(1);
        const nonrestart_substr = br.readBits(1);
        _ = br.readBits(1); // checkdata_present（安全判定不依赖）
        br.skipBits(1);
        const end: usize = @as(usize, br.readBits(12)) * 2;
        substr_header_size += 2;

        if (extraword_present != 0) {
            if (probe.stream_type == 0xbb) return null;
            br.skipBits(16);
            substr_header_size += 2;
        }
        if (length2 < 4 + substr_header_size) return null;
        // major sync AU 的 substream 必须带 restart header（nonrestart=0）
        if ((nonrestart_substr ^ @as(u1, 1)) == 0) return null;
        if (end < substream_start) return null;
        substream_data_len[substr] = @intCast(end - substream_start);
        substream_start = end;
    }

    var substream_buf_pos: usize = header_size + substr_header_size;
    if (substream_buf_pos > length2) return null;

    // 与 readAccessUnit 相同的 substream 头 parity 校验；不通过的头即使能解析
    // 也不是可解码 AU，不能作为安全点。
    const parity_bits = calculateParity(au, 4) ^
        calculateParity(au[header_size .. header_size + substr_header_size], substr_header_size);
    if ((((parity_bits >> 4) ^ parity_bits) & 0xF) != 0xF)
        return .{ .major = .{ .safe = false, .aus = probe.access_unit_size } };

    substr = 0;
    while (substr <= probe.max_decoded_substream) : (substr += 1) {
        const sub_len = substream_data_len[substr];
        if (sub_len == 0) return .{ .major = .{ .safe = false, .aus = probe.access_unit_size } };
        if (substream_buf_pos + sub_len > length2) return null;

        var sbr = BitReader.init(au[substream_buf_pos .. substream_buf_pos + sub_len]);
        probe.matrix_changed = 0;
        probe.filter_changed = @splat(@splat(0));
        const st = &probe.substream[substr];
        st.blockpos = 0;
        st.end_of_stream = 0;

        // 必须是 restart header（1,1），随后紧跟首个 decoding params。
        if (sbr.readBits(1) != 1 or sbr.readBits(1) != 1)
            return .{ .major = .{ .safe = false, .aus = probe.access_unit_size } };
        readRestartHeader(
            &probe,
            &sbr,
            au[substream_buf_pos .. substream_buf_pos + sub_len],
            substr,
        ) catch return .{ .major = .{ .safe = false, .aus = probe.access_unit_size } };
        st.restart_seen = 1;
        readDecodingParams(&probe, &sbr, substr) catch
            return .{ .major = .{ .safe = false, .aus = probe.access_unit_size } };
        if (!restartFiltersSafe(st))
            return .{ .major = .{ .safe = false, .aus = probe.access_unit_size } };

        substream_buf_pos += sub_len;
    }

    return .{ .major = .{ .safe = true, .aus = probe.access_unit_size } };
}

fn trueHdPadding(word: []const u8) ?u16 {
    if (word[0] != 0xd2 or word[1] != 0x34 or word[2] & 0x20 == 0) return null;
    return (@as(u16, word[2] & 0x1f) << 8) | word[3];
}

/// 首次前进 seek 的惰性扫描：从 coverage 边界按长度前缀前进，只解析到
/// restart / 首个 decoding params，记录安全点；不做完整解码。
fn scanIndexTo(f: *DecoderCtx, target: i64) !void {
    if (!f.idx_enabled or !f.reader.random_access) return;
    if (target <= f.coverage_sample) return;

    try f.reader.seek(@intCast(f.coverage_offset), .start);
    var off = f.coverage_offset;
    var sample = f.coverage_sample;
    var aus: i32 = if (f.sig_valid) f.sig.access_unit_size else f.ctx.access_unit_size;
    var budget: usize = f.idx_scan_budget;

    // 预算只约束本次扫描的逻辑读取；不足一个完整 AU 时不推进覆盖边界。
    while (sample < target and budget >= 4) {
        var hdr: [4]u8 = undefined;
        var got: usize = 0;
        while (got < 4) {
            const n = f.reader.read(hdr[got..]) catch |err| switch (err) {
                error.Aborted => return err,
                else => return,
            };
            if (n == 0) return;
            got += n;
        }

        const length = (@as(usize, hdr[0]) << 8 | hdr[1]) & 0xfff;
        const length2 = length * 2;
        if (length2 < 4 or length2 > f.frame_buf.len or length2 > budget) return;
        budget -= length2;

        f.frame_buf[0] = hdr[0];
        f.frame_buf[1] = hdr[1];
        f.frame_buf[2] = hdr[2];
        f.frame_buf[3] = hdr[3];
        var got2: usize = 4;
        while (got2 < length2) {
            const n = f.reader.read(f.frame_buf[got2..length2]) catch |err| switch (err) {
                error.Aborted => return err,
                else => return,
            };
            if (n == 0) return; // 截断尾帧：不推进 coverage
            got2 += n;
        }

        const res = probeSafeRestart(f, f.frame_buf[0..length2]) orelse return;
        switch (res) {
            .non_major => {},
            .major => |m| {
                if (m.aus > 0) aus = m.aus;
                if (m.safe) recordIndex(f, off, sample, true);
            },
        }

        // 扫描器不解块，无法确认结束标记的位对齐。疑似裁尾时停在该 AU 前，
        // 让实际解码确定样本数，避免把填充写进 coverage。校验字可有可无。
        if (f.sig.stream_type == 0xba) {
            for ([_]usize{ 4, 6 }) |back| {
                if (length2 >= back and trueHdPadding(f.frame_buf[length2 - back .. length2]) != null) return;
            }
        }
        off += length2;
        if (aus <= 0) return;
        // 完整 AU 的样本数 = major sync access_unit_size（FFmpeg frame_size 语义）；
        // 仅尾部 padding/截断 AU 可能更短，前进目标不超过它时位置精确。
        sample += aus;
        f.coverage_offset = off;
        f.coverage_sample = sample;
    }
}

/// 回到指定样本位置：重置解码上下文、待发窗口与 EOF，保留索引。
fn resetTo(f: *DecoderCtx, offset: u64, sample_pos: i64) !void {
    try f.reader.seek(@intCast(offset), .start);
    f.ctx = .{};
    f.total_samples = sample_pos;
    f.first = true;
    f.out_pos = 0;
    f.out_len = 0;
    f.eof = false;
}

/// 从当前位置解码到 target；目标落在帧内时保留该帧并跳过前导样本。
fn decodeToTarget(f: *DecoderCtx, target: i64) !void {
    while (f.total_samples < target) {
        const ok = try decodeFrame(f);
        if (!ok) break; // EOF / 截断尾帧
        const frame_samples: i64 = if (f.ctx.out_channels != 0)
            @intCast(f.out_len / f.ctx.out_channels)
        else
            0;
        if (f.total_samples + frame_samples >= target) {
            const skip = @max(0, target - f.total_samples);
            f.out_pos = @intCast(@min(skip, frame_samples));
            f.total_samples = target;
            if (f.out_pos * f.ctx.out_channels >= f.out_len) {
                f.out_pos = 0;
                f.out_len = 0;
            }
            return;
        }
        f.total_samples += frame_samples;
    }
    f.out_pos = 0;
    f.out_len = 0;
}

/// 二分查找样本位置 <= target 的最后一个索引项。
fn findLastEntryLE(f: *const DecoderCtx, target: i64) ?usize {
    const items = f.idx.items;
    var lo: usize = 0;
    var hi: usize = items.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (items[mid].sample_pos <= target) lo = mid + 1 else hi = mid;
    }
    if (lo == 0) return null;
    return lo - 1;
}

/// 尝试一个索引候选点。返回 false = 该候选解码失败，可回退更早 entry；
/// Aborted 透传，其余错误按候选失败处理。
fn tryIndexCandidate(f: *DecoderCtx, e: IndexEntry, target: i64) !bool {
    resetTo(f, e.offset, e.sample_pos) catch |err| switch (err) {
        error.Aborted => return err,
        else => return false,
    };
    decodeToTarget(f, target) catch |err| switch (err) {
        error.Aborted => return err,
        else => return false,
    };
    return true;
}

fn seekFromStartToTarget(f: *DecoderCtx, target: i64) !void {
    f.reader.seek(0, .start) catch return error.UnsupportedFormat;
    f.ctx = .{};
    f.total_samples = 0;
    f.first = true;
    f.out_pos = 0;
    f.out_len = 0;
    f.eof = false;
    try decodeToTarget(f, target);
}

fn decodeFrame(f: *DecoderCtx) !bool {
    // 每帧入口先作废上一帧的待发窗口，保证 `false`（EOF/截断）不会让
    // readImpl 在后续调用中重复投放最后一帧；EOF 由 f.eof 粘滞。
    f.out_len = 0;
    f.out_pos = 0;
    // 该 AU 的起点与首样本累计位置（顺序解码时 total_samples 与输出游标一致）
    const au_offset = f.reader.pos;
    const au_sample = f.total_samples;
    // 读 2 字节长度头
    var hdr: [4]u8 = undefined;
    var got: usize = 0;
    while (got < 4) {
        const m = try f.reader.read(hdr[got..]);
        if (m == 0) {
            f.eof = true;
            return false;
        }
        got += m;
    }

    const length = (@as(usize, hdr[0]) << 8 | hdr[1]) & 0xfff;
    const length2 = length * 2;
    if (length2 < 4 or length2 > 65536) return error.Corrupt;

    f.frame_buf[0] = hdr[0];
    f.frame_buf[1] = hdr[1];
    f.frame_buf[2] = hdr[2];
    f.frame_buf[3] = hdr[3];

    while (got < length2) {
        const mr = try f.reader.read(f.frame_buf[got..length2]);
        if (mr == 0) {
            f.eof = true; // 截断尾帧：与 EOF 同为终止，绝不重复投放已有帧
            return false;
        }
        got += mr;
    }

    var out_pos: usize = 0;
    _ = try readAccessUnit(&f.ctx, f.frame_buf[0..length2], &f.out, &out_pos, f.sample_bytes);

    f.out_len = out_pos;

    if (f.first) {
        f.sample_rate = f.ctx.sample_rate;
        f.channels = f.ctx.out_channels;
        f.first = false;
    }

    const frame_samples: i64 = if (f.ctx.out_channels != 0)
        @intCast(f.out_len / f.ctx.out_channels)
    else
        0;
    observeDecodedAu(f, au_offset, au_sample, length2, frame_samples);

    return true;
}

/// 解码输出。`f.eof` 粘滞：EOF 后恒返回 0，绝不重复投放最后一帧
/// （`decodeFrame` 在入口清空待发窗口并在 EOF/截断时置位）。
fn readImpl(ctx: *anyopaque, out: []u8, max_samples: usize, out_channels: *u8) !usize {
    const f: *DecoderCtx = @ptrCast(@alignCast(ctx));
    out_channels.* = f.channels;
    if (f.eof) return 0;
    if (max_samples == 0 or out.len == 0) return 0;

    const frame_bytes = @as(usize, f.channels) * f.sample_bytes;
    if (frame_bytes == 0) return error.Corrupt;
    const cap = @min(max_samples, out.len / frame_bytes);
    var produced: usize = 0;

    while (produced < cap) {
        if (f.out_pos * f.channels >= f.out_len) {
            if (!try decodeFrame(f)) break;
            continue; // out_len==0（跳过帧）或已解出新帧，回到循环顶部
        }
        const avail = (f.out_len / f.channels) - f.out_pos;
        const take = @min(avail, cap - produced);
        f.total_samples += @as(i64, @intCast(take));
        const src_off = f.out_pos * @as(usize, f.channels) * f.sample_bytes;
        @memcpy(
            out[produced * frame_bytes ..][0 .. take * frame_bytes],
            f.out[src_off..][0 .. take * frame_bytes],
        );
        f.out_pos += take;
        produced += take;
    }
    return produced;
}

fn seekMsImpl(ctx: *anyopaque, ms: i64) !void {
    const f: *DecoderCtx = @ptrCast(@alignCast(ctx));
    const sr = f.sample_rate;
    if (sr <= 0) return error.UnsupportedFormat;
    const target: i64 = if (ms <= 0)
        0
    else
        @intCast(@divTrunc(@as(u128, @intCast(ms)) * @as(u128, @intCast(sr)), 1000));

    if (f.reader.random_access and f.idx_enabled) {
        // 首次前进 seek：从已解析边界惰性扫描，补齐到 target 附近的安全点。
        scanIndexTo(f, target) catch |err| switch (err) {
            error.Aborted => return err,
            else => {},
        };

        // 二分定位最近的安全 entry；候选解码失败时用更早 entry 回退。
        if (!f.idx_enabled) return seekFromStartToTarget(f, target);
        if (findLastEntryLE(f, target)) |start| {
            var i = start + 1;
            while (i > 0) {
                i -= 1;
                const e = f.idx.items[i];
                if (!e.safe) continue;
                if (try tryIndexCandidate(f, e, target)) {
                    if (e.sample_pos > 0) f.index_seek_hits += 1;
                    return;
                }
            }
        }
    }

    // 无索引 / 无安全点 / 所有候选失败：回到现有从头重解路径。
    try seekFromStartToTarget(f, target);
}

fn positionMsImpl(ctx: *anyopaque) i64 {
    const f: *DecoderCtx = @ptrCast(@alignCast(ctx));
    if (f.sample_rate <= 0) return 0;
    return @divTrunc(f.total_samples * 1000, @as(i64, f.sample_rate));
}

fn deinitImpl(ctx: *anyopaque) void {
    const f: *DecoderCtx = @ptrCast(@alignCast(ctx));
    const allocator = f.allocator;
    f.idx.deinit(allocator);
    f.reader.deinit();
    allocator.destroy(f);
}

const VTable = decoder.Decoder.VTable;
const vtable = VTable{
    .read = readImpl,
    .seek_ms = seekMsImpl,
    .position_ms = positionMsImpl,
    .position_samples = positionSamplesImpl,
    .deinit = deinitImpl,
};

fn positionSamplesImpl(ctx: *anyopaque) i64 {
    const f: *DecoderCtx = @ptrCast(@alignCast(ctx));
    return f.total_samples;
}

pub fn open(allocator: std.mem.Allocator, reader: *io.Reader, info: *decoder.Info) !decoder.Decoder {
    const f = try allocator.create(DecoderCtx);
    errdefer allocator.destroy(f);
    f.* = .{ .allocator = allocator, .reader = reader.* };
    errdefer f.reader.deinit();

    // 预读首帧，解析主同步获取采样率/声道
    var buf: [256]u8 = undefined;
    var n: usize = 0;
    while (n < buf.len) {
        const count = try f.reader.read(buf[n..]);
        if (count == 0) break;
        n += count;
    }
    var sr: i32 = 0;
    var ch: u8 = 0;
    var aus2: i32 = 0;
    var stream_type: u8 = 0;
    var group1_bits: u8 = 16;
    var ok = false;
    if (n >= 8) {
        const ms_off: usize = if (isMajorSyncAt(buf[0..n], 4)) 4 else if (isMajorSyncAt(buf[0..n], 0)) 0 else 999;
        if (ms_off != 999 and ms_off + 28 <= n) {
            var mh: MLPHeaderInfo = .{};
            // 初始输出规格只需要固定头字段，不读取可选扩展。
            var br = BitReader.init(buf[ms_off..n]);
            if (readMajorSyncInto(&br, &mh)) {
                sr = mh.group1_samplerate;
                stream_type = mh.stream_type;
                group1_bits = mh.group1_bits;
                if (mh.stream_type == 0xba) {
                    ch = if (mh.channels_thd_stream2 != 0) @intCast(mh.channels_thd_stream2) else @intCast(mh.channels_thd_stream1);
                } else {
                    ch = @intCast(mh.channels_mlp);
                }
                aus2 = mh.access_unit_size_pow2;
                ok = true;
            }
        }
    }
    // 回到起点（probe 已消费，这里也消费了 256 字节，seek 回 0）
    try f.reader.seek(0, .start);

    if (ok) {
        f.sample_rate = sr;
        f.channels = ch;
        f.sample_bytes = outSampleBytes(group1_bits);
        f.ctx.sample_rate = sr;
        f.ctx.out_channels = ch;
        f.ctx.access_unit_size_pow2 = aus2;
        f.ctx.params_valid = 1;
    }

    // 稀疏重启点索引：默认按 500 ms 粒度；前向-only 回调源不做索引/回退扫描。
    f.idx_stride = if (f.sample_rate > 0)
        @max(1, @divTrunc(@as(i64, f.sample_rate), 2))
    else
        1;
    if (!f.reader.random_access) f.idx_enabled = false;
    f.idx_scan_budget = if (f.reader.kind == .callback)
        SCAN_BYTE_BUDGET
    else
        std.math.maxInt(usize);

    info.* = .{
        .sample_rate = @intCast(f.sample_rate),
        .channels = f.channels,
        .bits_per_sample = f.sample_bytes * 8,
        .is_float = false,
        .duration_us = 0,
        .duration_known = .unknown,
        .codec_name = if (stream_type == 0xbb) "mlp" else "truehd",
        .format_name = if (stream_type == 0xbb) "mlp" else "truehd",
        .metadata = .{},
    };

    return .{ .vtable = &vtable, .ctx = f };
}

fn readMajorSyncInto(br: *BitReader, mh: *MLPHeaderInfo) bool {
    br.pos = 0;
    _ = br.readBits(24); // sync
    mh.stream_type = @intCast(br.readBits(8));
    mh.header_size = 0;
    if (mh.stream_type == 0xbb) {
        mh.group1_bits = t.mlp_quants[@intCast(br.readBits(4))];
        mh.group2_bits = t.mlp_quants[@intCast(br.readBits(4))];
        const ratebits: i32 = @intCast(br.readBits(4));
        mh.group1_samplerate = mlpSamplerate(ratebits);
        mh.group2_samplerate = mlpSamplerate(@intCast(br.readBits(4)));
        mh.access_unit_size_pow2 = @as(i32, 64) << @as(u5, @intCast(ratebits & 7));
        br.skipBits(11);
        mh.channel_arrangement = @intCast(br.readBits(5));
        mh.channels_mlp = t.mlp_channels[@intCast(mh.channel_arrangement)];
        return true;
    } else if (mh.stream_type == 0xba) {
        mh.group1_bits = 24;
        mh.group2_bits = 0;
        const ratebits: i32 = @intCast(br.readBits(4));
        mh.group1_samplerate = mlpSamplerate(ratebits);
        mh.group2_samplerate = 0;
        mh.access_unit_size_pow2 = @as(i32, 64) << @as(u5, @intCast(ratebits & 7));
        br.skipBits(4);
        _ = br.readBits(2);
        _ = br.readBits(2);
        mh.channel_arrangement = @intCast(br.readBits(5));
        mh.channels_thd_stream1 = truehdChannels(mh.channel_arrangement);
        _ = br.readBits(2);
        const ca2: i32 = @intCast(br.readBits(13));
        mh.channels_thd_stream2 = truehdChannels(ca2);
        return true;
    }
    return false;
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

test "mlp: major sync detects BB (MLP) / BA (TrueHD) at offset 0/4" {
    const bb = [_]u8{ 0xf8, 0x72, 0x6f, 0xbb, 0x00, 0x00, 0x00, 0x00 };
    const ba = [_]u8{ 0xf8, 0x72, 0x6f, 0xba, 0x00, 0x00, 0x00, 0x00 };
    try testing.expect(isMajorSyncAt(&bb, 0));
    try testing.expect(isMajorSyncAt(&ba, 0));

    const inner = [_]u8{ 'A', 'B', 'C', 'D', 0xf8, 0x72, 0x6f, 0xbb, 0x00, 0x00, 0x00, 0x00 };
    try testing.expect(!isMajorSyncAt(&inner, 0));
    try testing.expect(isMajorSyncAt(&inner, 4));

    try testing.expect(!isMajorSyncAt(bb[0..3], 0)); // 不足 4 字节
    const bad = [_]u8{ 0xf8, 0x72, 0x6f, 0xbc, 0x00, 0x00, 0x00, 0x00 };
    try testing.expect(!isMajorSyncAt(&bad, 0));
}

fn decodeMlpToBytes(file: []const u8, want_codec: []const u8, want_ch: u8, want_bits: u8) ![]u8 {
    return decodeMlpToBytesAt(file, want_codec, 48000, want_ch, want_bits);
}

fn decodeMlpToBytesAt(file: []const u8, want_codec: []const u8, want_sr: u32, want_ch: u8, want_bits: u8) ![]u8 {
    var reader = io.Reader.openMem(file);
    var info: decoder.Info = undefined;
    var dec = try open(testing.allocator, &reader, &info);
    defer dec.deinit();
    try testing.expectEqualStrings(want_codec, info.format_name);
    try testing.expectEqual(want_sr, info.sample_rate);
    try testing.expectEqual(want_ch, info.channels);
    try testing.expectEqual(want_bits, info.bits_per_sample);

    const stride = @as(usize, want_ch) * (want_bits / 8);
    var list = std.ArrayList(u8).empty;
    errdefer list.deinit(testing.allocator);
    var buf: [16384]u8 = undefined;
    while (true) {
        var ch: u8 = 0;
        const n = try dec.read(&buf, 1024, &ch);
        if (n == 0) break;
        try testing.expectEqual(want_ch, ch);
        try list.appendSlice(testing.allocator, buf[0 .. n * stride]);
    }
    // EOF 粘滞：到达文件尾后继续读必须恒为 0（此前的 bug 会把最后一帧反复投放）。
    for (0..4) |_| {
        var ch: u8 = 0;
        try testing.expectEqual(@as(usize, 0), try dec.read(&buf, 1024, &ch));
    }
    // 从 EOF 回退、向前、再回到 0，逐字节验证实际落点而非仅检查位置计数。
    for ([_]i64{ 17, 51, 0 }) |ms| {
        try dec.seekMs(ms);
        const target: usize = @intCast(@divTrunc(ms * @as(i64, want_sr), 1000));
        try testing.expectEqual(@as(i64, @intCast(target)), dec.positionSamples());
        var ch: u8 = 0;
        try testing.expectEqual(@as(usize, 97), try dec.read(&buf, 97, &ch));
        try testing.expectEqualSlices(u8, list.items[target * stride ..][0 .. 97 * stride], buf[0 .. 97 * stride]);
    }
    return list.toOwnedSlice(testing.allocator);
}

// 夹具：ffmpeg -c:a mlp/truehd -strict -2，48kHz。
// 注意：仓库既有的 m_test/t_test/m51/t51 实际是 24-bit 容器（major sync
// group1_bits=24，低 8 位并非恒为 0）；因此本内核现按 24-bit 原生产出，
// 其高 16 位与既有 ref_*.s16（ffmpeg -f s16le）逐字节一致——旧参考保留为
// 高半区回归锚点。真正的 group1_bits=16 流由 m16 夹具覆盖。
const m_stereo = @embedFile("samples/m_test.mlp");
const t_stereo = @embedFile("samples/t_test.thd");
const m_51 = @embedFile("samples/m51.mlp");
const t_51 = @embedFile("samples/t51.thd");
const ref_stereo = @embedFile("samples/ref_stereo.s16");
const ref_51 = @embedFile("samples/ref_51.s16");

// 16-bit 源夹具（0.1 s）：
//   ffmpeg -f lavfi -i sine=... -af "pan=stereo|...,aformat=sample_fmts=s16"
//     -c:a pcm_s16le src16.wav
//   ffmpeg -i src16.wav -c:a mlp|truehd -strict -2 m16_stereo.mlp / t16_stereo.thd
//   参考：ffmpeg -f mlp|truehd -i <夹具> -f s16le ref16_stereo.s16
//   m16：MLP 头 group1_bits=16（走 16-bit 原生分支）；
//   t16：TrueHD 头无 group1_bits，恒 24-bit 容器（低 8 位补零）。
const m16_stereo = @embedFile("samples/m16_stereo.mlp");
const t16_stereo = @embedFile("samples/t16_stereo.thd");
const ref16_stereo = @embedFile("samples/ref16_stereo.s16");

// 24-bit 原生输出夹具（group1_bits=24，0.1 s，48kHz 4800 帧）：
//   src24_stereo.wav / src24_51.wav：ffmpeg -f lavfi sine（pan 分声道）→
//     -c:a pcm_s24le
//   m24_*.mlp / t24_*.thd：ffmpeg -i src24_*.wav -c:a mlp|truehd -strict -2
//   参考：ffmpeg -f mlp|truehd -i <夹具> -f s24le ref24_*.s24
//         （与内核输出同为 24-bit 小端打包；已核对 = 源 WAV 逐字节，无损）
const m24_stereo = @embedFile("samples/m24_stereo.mlp");
const t24_stereo = @embedFile("samples/t24_stereo.thd");
const m24_51 = @embedFile("samples/m24_51.mlp");
const t24_51 = @embedFile("samples/t24_51.thd");
const ref24_stereo = @embedFile("samples/ref24_stereo.s24");
const ref24_51 = @embedFile("samples/ref24_51.s24");

// 高采样率夹具（0.1 s，48 kHz 采样数 ×1/×2/×4，96k/192k access_unit_size
// 分别 80/160，仍在 MAX_BLOCKSIZE=160 内）：
//   ffmpeg -f lavfi -i sine=frequency=440:sample_rate=<sr>:duration=0.1
//     -af "pan=stereo|c0=c0|c1=0.5*c0,aformat=sample_fmts=s32"
//     -c:a pcm_s24le src24_<sr>.wav
//   ffmpeg -i src24_<sr>.wav -c:a mlp|truehd -strict -2 m/t24_<sr>.{mlp,thd}
//   参考：ffmpeg -f mlp|truehd -i <夹具> -f s24le ref24_<sr>.s24
//         （MLP 与 TrueHD 参考一致，且逐字节 == 源 WAV 24-bit payload）
const m24_96k = @embedFile("samples/m24_96k.mlp");
const t24_96k = @embedFile("samples/t24_96k.thd");
const ref24_96k = @embedFile("samples/ref24_96k.s24");
const m24_192k = @embedFile("samples/m24_192k.mlp");
const t24_192k = @embedFile("samples/t24_192k.thd");
const ref24_192k = @embedFile("samples/ref24_192k.s24");

// 7.1 多子流 TrueHD 夹具（0.1 s，48000 Hz，8 声道，2 substream）：
//   sub0 = 0..1（stereo），sub1 = 2..7（6 声道，max_matrix_channel=7，
//   noise_type=1 以满足上游 TrueHD >6 声道要求），major sync 间隔 16 AU。
//   为规避 ffmpeg mlpenc 仅支持到 5.1 的限制，夹具为**无压缩 raw PCM
//   TrueHD**（codebook=0/huff_lsbs=24，每样本 24-bit offset binary；无
//   filter/matrix），由本地脚本按 MLP/TrueHD 语法生成：major sync 复用
//   ffmpeg t24_51 头并改 channel_arrangement8=79（FL/FR/FC/LFE/BL/BR/SL/SR
//   8 声道布局）、重算 major CRC16；restart header 写标准校验字。
//   ref24_71.s24 为 8 声道独立正弦源（每声道频率/幅度不同，专测声道映射），
//   并已核对 ffmpeg -f truehd 解码输出（8ch 7.1）逐字节一致且无告警。
const t24_71 = @embedFile("samples/t24_71.thd");
const ref24_71 = @embedFile("samples/ref24_71.s24");

// MLP 20-bit 夹具（0.1 s，48000 Hz，stereo，group1_bits=20）：
//   源 PCM 量化到 20-bit（24-bit 小端样本低 4 位清零）→ ffmpeg -c:a mlp
//   -strict -2 编码 → 把每个 major sync 的 group1_bits 索引 24→20、重算
//   major CRC16；ffprobe 报告 bits_per_raw_sample=20，ffmpeg -f mlp 解码
//   -f s24le 与源 WAV payload 逐字节一致。内核按 24-bit 打包容器输出，
//   低位 4 位保持 0（参考 ref20_stereo.s24）。
const m20_stereo = @embedFile("samples/m20_stereo.mlp");
const ref20_stereo = @embedFile("samples/ref20_stereo.s24");

/// 既有 s16 参考是 24-bit 流的 16-bit 视图（高 16 位）：逐样本核对 24-bit
/// 原生产出的高两字节，低字节留在 24-bit 域（由 m24/t24 夹具逐字节覆盖）。
fn expectHigh16Matches(got24: []const u8, want_s16: []const u8) !void {
    const samples = want_s16.len / 2;
    try testing.expectEqual(samples * 3, got24.len);
    var i: usize = 0;
    while (i < samples) : (i += 1) {
        try testing.expectEqual(want_s16[i * 2], got24[i * 3 + 1]);
        try testing.expectEqual(want_s16[i * 2 + 1], got24[i * 3 + 2]);
    }
}

/// TrueHD 头部没有 group1_bits 字段，按上游语义恒为 24-bit 容器；16-bit 素材
/// 编码后为 24-bit 域（低 8 位为 0）。核对低字节为 0 且高 16 位 == s16 参考。
fn expect16SourcePaddedTo24(got24: []const u8, want_s16: []const u8) !void {
    const samples = want_s16.len / 2;
    try testing.expectEqual(samples * 3, got24.len);
    var i: usize = 0;
    while (i < samples) : (i += 1) {
        try testing.expectEqual(@as(u8, 0), got24[i * 3]);
        try testing.expectEqual(want_s16[i * 2], got24[i * 3 + 1]);
        try testing.expectEqual(want_s16[i * 2 + 1], got24[i * 3 + 2]);
    }
}

test "mlp: BB stereo (24-bit container) decode, high 16 bits == reference s16" {
    const got = try decodeMlpToBytes(m_stereo, "mlp", 2, 24);
    defer testing.allocator.free(got);
    try expectHigh16Matches(got, ref_stereo);
}

test "mlp: TrueHD BA stereo first read is no longer Corrupt, high 16 bits == reference s16" {
    const got = try decodeMlpToBytes(t_stereo, "truehd", 2, 24);
    defer testing.allocator.free(got);
    try expectHigh16Matches(got, ref_stereo);
}

test "mlp: BB 5.1 decode (24-bit container), high 16 bits == reference s16" {
    const got = try decodeMlpToBytes(m_51, "mlp", 6, 24);
    defer testing.allocator.free(got);
    try expectHigh16Matches(got, ref_51);
}

test "mlp: TrueHD BA 5.1 decode (24-bit container), high 16 bits == reference s16" {
    const got = try decodeMlpToBytes(t_51, "truehd", 6, 24);
    defer testing.allocator.free(got);
    try expectHigh16Matches(got, ref_51);
}

test "mlp: BB group1_bits=16 stereo == reference s16 (native 16-bit branch)" {
    const got = try decodeMlpToBytes(m16_stereo, "mlp", 2, 16);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, ref16_stereo, got);
}

test "mlp: TrueHD 16-bit source (24-bit container) high 16 bits == reference s16, low 8 bits zeroed" {
    const got = try decodeMlpToBytes(t16_stereo, "truehd", 2, 24);
    defer testing.allocator.free(got);
    try expect16SourcePaddedTo24(got, ref16_stereo);
}

test "mlp: BB 24-bit stereo == reference s24 (group1_bits=24 native 24-bit)" {
    const got = try decodeMlpToBytes(m24_stereo, "mlp", 2, 24);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, ref24_stereo, got);
}

test "mlp: TrueHD 24-bit stereo == reference s24 (BA high precision path)" {
    const got = try decodeMlpToBytes(t24_stereo, "truehd", 2, 24);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, ref24_stereo, got);
}

test "mlp: BB 24-bit 5.1 == reference s24 (multi-channel + high precision)" {
    const got = try decodeMlpToBytes(m24_51, "mlp", 6, 24);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, ref24_51, got);
}

test "mlp: TrueHD 24-bit 5.1 == reference s24 (stream mask + high precision)" {
    const got = try decodeMlpToBytes(t24_51, "truehd", 6, 24);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, ref24_51, got);
}

test "mlp: MLP 20-bit (group1_bits=20) in a 24-bit container == reference s24, low 4 bits kept" {
    const got = try decodeMlpToBytes(m20_stereo, "mlp", 2, 24);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, ref20_stereo, got);
    // 20-bit 源在 24-bit 容器中低 4 位恒 0；逐样本确认没有位错位/截断。
    var i: usize = 0;
    while (i < got.len) : (i += 3) try testing.expectEqual(@as(u8, 0), got[i] & 0x0f);
}

test "mlp: 96k/192k MLP/TrueHD full PCM == reference s24 (high sample rate)" {
    const cases = [_]struct {
        file: []const u8,
        codec: []const u8,
        sr: u32,
        ref: []const u8,
    }{
        .{ .file = m24_96k, .codec = "mlp", .sr = 96000, .ref = ref24_96k },
        .{ .file = t24_96k, .codec = "truehd", .sr = 96000, .ref = ref24_96k },
        .{ .file = m24_192k, .codec = "mlp", .sr = 192000, .ref = ref24_192k },
        .{ .file = t24_192k, .codec = "truehd", .sr = 192000, .ref = ref24_192k },
    };
    for (cases) |cs| {
        const got = try decodeMlpToBytesAt(cs.file, cs.codec, cs.sr, 2, 24);
        defer testing.allocator.free(got);
        try testing.expectEqualSlices(u8, cs.ref, got);
    }
}

test "TrueHD: 7.1 multi-substream (8ch, 2 substreams) full PCM == reference s24 (channel mapping)" {
    const got = try decodeMlpToBytes(t24_71, "truehd", 8, 24);
    defer testing.allocator.free(got);
    try testing.expectEqualSlices(u8, ref24_71, got);
}

test "mlp: restart header checksum validation (tampered bits must Corrupt)" {
    // m_test 首 AU（232 字节）restart header 的校验字从 substream 数据起始
    // 第 399 bit 开始；byte 50 的最高位是校验字第 2 位（原 0→1 即失配）。
    var bad: [m_stereo.len]u8 = undefined;
    @memcpy(&bad, m_stereo);
    bad[50] ^= 0x80;
    var reader = io.Reader.openMem(&bad);
    var info: decoder.Info = undefined;
    var dec = try open(testing.allocator, &reader, &info);
    defer dec.deinit();
    var buf: [4096]u8 = undefined;
    var ch: u8 = 0;
    try testing.expectError(error.Corrupt, dec.read(&buf, 256, &ch));
}

// ---------------------------------------------------------------------------
// 稀疏独立重启点索引（Phase 0 / seek / 抽稀 / 截断）
// ---------------------------------------------------------------------------

test "TrueHD 7.1: first substream checksum failure builds no index and decode returns Corrupt" {
    const bad = try testing.allocator.dupe(u8, t24_71);
    defer testing.allocator.free(bad);
    // 首 AU 的双声道子流从字节 36 开始，校验字跨字节 51、52。
    bad[52] ^= 0x80;
    var dec = try openIndexCase(bad, "truehd", 8, 24);
    defer dec.deinit();
    const f = indexCtx(&dec);
    try scanIndexTo(f, 1);
    try testing.expect(f.coverage_sample > 0);
    try testing.expectEqual(@as(usize, 0), f.idx.items.len);
    try dec.seekMs(0);
    var buf: [40 * 8 * 3]u8 = undefined;
    var ch: u8 = 0;
    try testing.expectError(error.Corrupt, dec.read(&buf, 40, &ch));
    try testing.expectEqual(@as(i64, 0), dec.positionSamples());
}

test "MLP: scan budget short of the header, one byte short and exactly covering the first AU" {
    var dec = try openIndexCase(m_stereo, "mlp", 2, 24);
    defer dec.deinit();
    const f = indexCtx(&dec);
    const size = ((@as(usize, m_stereo[0]) << 8 | m_stereo[1]) & 0xfff) * 2;
    for ([_]usize{ 3, size - 1, size }) |limit| {
        f.idx_scan_budget = limit;
        try scanIndexTo(f, 1000);
        try testing.expect(f.reader.pos <= limit);
        try testing.expectEqual(@as(u64, if (limit == size) size else 0), f.coverage_offset);
    }
}

const IndexCase = struct {
    name: []const u8,
    file: []const u8,
    codec: []const u8,
    channels: u8,
    bits: u8,
};

const index_cases = [_]IndexCase{
    .{ .name = "m16-2.0", .file = m16_stereo, .codec = "mlp", .channels = 2, .bits = 16 },
    .{ .name = "t16-2.0", .file = t16_stereo, .codec = "truehd", .channels = 2, .bits = 24 },
    .{ .name = "m24-2.0", .file = m24_stereo, .codec = "mlp", .channels = 2, .bits = 24 },
    .{ .name = "t24-2.0", .file = t24_stereo, .codec = "truehd", .channels = 2, .bits = 24 },
    .{ .name = "m24-5.1", .file = m24_51, .codec = "mlp", .channels = 6, .bits = 24 },
    .{ .name = "t24-5.1", .file = t24_51, .codec = "truehd", .channels = 6, .bits = 24 },
    .{ .name = "m-test", .file = m_stereo, .codec = "mlp", .channels = 2, .bits = 24 },
    .{ .name = "t-test", .file = t_stereo, .codec = "truehd", .channels = 2, .bits = 24 },
    .{ .name = "m51", .file = m_51, .codec = "mlp", .channels = 6, .bits = 24 },
    .{ .name = "t51", .file = t_51, .codec = "truehd", .channels = 6, .bits = 24 },
    .{ .name = "m20-2.0", .file = m20_stereo, .codec = "mlp", .channels = 2, .bits = 24 },
    .{ .name = "m24-96k", .file = m24_96k, .codec = "mlp", .channels = 2, .bits = 24 },
    .{ .name = "t24-96k", .file = t24_96k, .codec = "truehd", .channels = 2, .bits = 24 },
    .{ .name = "m24-192k", .file = m24_192k, .codec = "mlp", .channels = 2, .bits = 24 },
    .{ .name = "t24-192k", .file = t24_192k, .codec = "truehd", .channels = 2, .bits = 24 },
    .{ .name = "t24-7.1", .file = t24_71, .codec = "truehd", .channels = 8, .bits = 24 },
};

fn openIndexCase(file: []const u8, codec: []const u8, channels: u8, bits: u8) !decoder.Decoder {
    var reader = io.Reader.openMem(file);
    var info: decoder.Info = undefined;
    var dec = try open(testing.allocator, &reader, &info);
    errdefer dec.deinit();
    try testing.expectEqualStrings(codec, info.format_name);
    try testing.expectEqual(channels, info.channels);
    try testing.expectEqual(bits, info.bits_per_sample);
    return dec;
}

fn indexCtx(dec: *decoder.Decoder) *DecoderCtx {
    return @ptrCast(@alignCast(dec.ctx));
}

fn decodeAll(dec: *decoder.Decoder, channels: u8, sample_bytes: u8) ![]u8 {
    const frame_bytes = @as(usize, channels) * sample_bytes;
    var list = std.ArrayList(u8).empty;
    errdefer list.deinit(testing.allocator);
    var buf: [16384]u8 = undefined;
    while (true) {
        var ch: u8 = 0;
        const n = try dec.read(&buf, 1024, &ch);
        if (n == 0) break;
        try testing.expectEqual(channels, ch);
        try list.appendSlice(testing.allocator, buf[0 .. n * frame_bytes]);
    }
    return list.toOwnedSlice(testing.allocator);
}

test "TrueHD: the tail block of 4801 frames drops 39 frames, first seek past the tail matches sequential decode" {
    // ffmpeg -f lavfi -i sine=r=48000 -af atrim=end_sample=4801 -ac 2 -c:a truehd -strict -2
    const file = @embedFile("samples/t_tail.thd");
    var dec = try openIndexCase(file, "truehd", 2, 24);
    defer dec.deinit();
    try dec.seekMs(101);
    try testing.expectEqual(@as(i64, 4801), dec.positionSamples());
    try testing.expectEqual(@as(i64, 4801), indexCtx(&dec).coverage_sample);
    try dec.seekMs(0);
    const pcm = try decodeAll(&dec, 2, 3);
    defer testing.allocator.free(pcm);
    try testing.expectEqual(@as(usize, 4801 * 6), pcm.len);
    try dec.seekMs(100);
    var buf: [240]u8 = undefined;
    var ch: u8 = 0;
    try testing.expectEqual(@as(usize, 1), try dec.read(&buf, 40, &ch));
    try testing.expectEqualSlices(u8, pcm[4800 * 6 ..], buf[0..6]);
    try testing.expectEqual(@as(usize, 0), try dec.read(&buf, 40, &ch));
}

fn countMajorSyncs(file: []const u8) usize {
    var off: usize = 0;
    var majors: usize = 0;
    while (off + 4 <= file.len) {
        const length = (@as(usize, file[off]) << 8 | file[off + 1]) & 0xfff;
        const length2 = length * 2;
        if (length2 < 4 or off + length2 > file.len) break;
        if (isMajorSyncAt(file, off + 4)) majors += 1;
        off += length2;
    }
    return majors;
}

fn expectDecodedSamples(
    ref: []const u8,
    got: []const u8,
    sample_offset: usize,
    samples: usize,
    channels: u8,
    bits: u8,
) !void {
    const frame_bytes = @as(usize, channels) * (bits / 8);
    try testing.expectEqual(samples * frame_bytes, got.len);
    try testing.expectEqualSlices(
        u8,
        ref[sample_offset * frame_bytes ..][0 .. samples * frame_bytes],
        got,
    );
}

test "mlp: phase 0 verifies every major sync restarts independently and each restart aligns" {
    for (index_cases) |cs| {
        var dec = try openIndexCase(cs.file, cs.codec, cs.channels, cs.bits);
        defer dec.deinit();
        const f = indexCtx(&dec);
        // 每个 AU 都记录一次，便于统计全部 major sync 的安全比例。
        f.idx_stride = 1;
        f.idx_next_sample = 0;

        const ref = try decodeAll(&dec, cs.channels, cs.bits / 8);
        defer testing.allocator.free(ref);
        const total_samples = ref.len / (@as(usize, cs.channels) * (cs.bits / 8));
        const majors = countMajorSyncs(cs.file);
        const safe = f.idx.items.len;

        try testing.expect(majors > 0);
        try testing.expect(safe > 0);
        try testing.expect(safe <= majors);
        // 索引项按 offset/sample 单调；所有记录项必须是 safe。
        var prev_off: u64 = 0;
        var prev_sample: i64 = -1;
        for (f.idx.items) |e| {
            try testing.expect(e.safe);
            try testing.expect(e.offset >= prev_off);
            try testing.expect(e.sample_pos > prev_sample);
            prev_off = e.offset;
            prev_sample = e.sample_pos;
        }

        // 从每个安全点独立重置解码 640 样本（一个 major-sync 间隔），与整曲
        // 顺序解码逐字节比较；窗口结束于下一 restart 之前，专门检验滤波/噪声
        // 历史没有被旧状态污染。
        var tested: usize = 0;
        for (f.idx.items) |e| {
            if (e.sample_pos < 0 or e.sample_pos >= @as(i64, @intCast(total_samples))) continue;
            const remain: usize = total_samples - @as(usize, @intCast(e.sample_pos));
            const window: usize = @min(@as(usize, 640), remain);
            if (window == 0) continue;

            var dec2 = try openIndexCase(cs.file, cs.codec, cs.channels, cs.bits);
            defer dec2.deinit();
            const f2 = indexCtx(&dec2);
            try resetTo(f2, e.offset, e.sample_pos);

            var buf: [640 * 8 * 3]u8 = undefined;
            var ch: u8 = 0;
            const got = try dec2.read(&buf, window, &ch);
            try testing.expectEqual(window, got);
            try testing.expectEqual(cs.channels, ch);
            try expectDecodedSamples(
                ref,
                buf[0 .. got * @as(usize, cs.channels) * (cs.bits / 8)],
                @intCast(e.sample_pos),
                window,
                cs.channels,
                cs.bits,
            );
            tested += 1;
        }
        try testing.expect(tested > 0);

        std.debug.print(
            "mlp/index phase0 {s}: major={d} safe={d} ({d}%), total_samples={d}\n",
            .{ cs.name, majors, safe, safe * 100 / majors, total_samples },
        );
    }
}

test "mlp: sparse index seek sequence (including EOF fallback) matches the whole-track reference byte for byte" {
    const sequences = [_]i64{ 0, 17, 51, 0, 200, 51 };
    for (index_cases) |cs| {
        var dec = try openIndexCase(cs.file, cs.codec, cs.channels, cs.bits);
        defer dec.deinit();
        const f = indexCtx(&dec);
        // 6.7 ms 粒度：短夹具也能覆盖多个安全点（生产默认 500 ms）。
        f.idx_stride = @max(1, @divTrunc(@as(i64, f.sample_rate), 150));
        f.idx_next_sample = 0;

        const ref = try decodeAll(&dec, cs.channels, cs.bits / 8);
        defer testing.allocator.free(ref);
        const frame_bytes = @as(usize, cs.channels) * (cs.bits / 8);
        const total_samples = ref.len / frame_bytes;
        try testing.expect(f.idx.items.len > 1);

        for (sequences) |ms| {
            const target: i64 = @divTrunc(ms * @as(i64, f.sample_rate), 1000);
            if (target < 0 or target >= @as(i64, @intCast(total_samples))) continue;
            try dec.seekMs(ms);
            try testing.expectEqual(target, dec.positionSamples());

            const n: usize = @min(@as(usize, 97), total_samples - @as(usize, @intCast(target)));
            var buf: [97 * 8 * 3]u8 = undefined;
            var ch: u8 = 0;
            const got = try dec.read(&buf, n, &ch);
            try testing.expectEqual(n, got);
            try testing.expectEqual(cs.channels, ch);
            try expectDecodedSamples(ref, buf[0 .. got * frame_bytes], @intCast(target), n, cs.channels, cs.bits);
        }

        // 从 EOF 回退：先排空到 EOF，再 seek 回 17 ms。
        var drain: [16384]u8 = undefined;
        while (true) {
            var ch: u8 = 0;
            if (try dec.read(&drain, 1024, &ch) == 0) break;
        }
        try dec.seekMs(17);
        const target17: i64 = @divTrunc(17 * @as(i64, f.sample_rate), 1000);
        try testing.expectEqual(target17, dec.positionSamples());
        var buf: [97 * 8 * 3]u8 = undefined;
        var ch: u8 = 0;
        const got = try dec.read(&buf, 97, &ch);
        try testing.expectEqual(@as(usize, 97), got);
        try expectDecodedSamples(ref, buf[0 .. got * frame_bytes], @intCast(target17), 97, cs.channels, cs.bits);

        // 至少一次落在非零安全 entry（否则说明索引路径未实际生效）。
        try testing.expect(f.index_seek_hits > 0);
    }
}

test "mlp: corrupted candidate safe point falls back to an earlier entry, still byte exact" {
    const cs = index_cases[6]; // m-test
    var dec = try openIndexCase(cs.file, cs.codec, cs.channels, cs.bits);
    defer dec.deinit();
    const f = indexCtx(&dec);
    f.idx_stride = @max(1, @divTrunc(@as(i64, f.sample_rate), 150));

    const ref = try decodeAll(&dec, cs.channels, cs.bits / 8);
    defer testing.allocator.free(ref);
    const frame_bytes = @as(usize, cs.channels) * (cs.bits / 8);

    const target: i64 = @divTrunc(51 * @as(i64, f.sample_rate), 1000);
    const ci = findLastEntryLE(f, target) orelse return error.TestUnexpectedResult;
    try testing.expect(f.idx.items[ci].sample_pos > 0);
    // 破坏最近候选的 AU 起点（保留 sample_pos），逼 seek 回退更早 entry。
    f.idx.items[ci].offset = 1;

    try dec.seekMs(51);
    try testing.expectEqual(target, dec.positionSamples());
    var buf: [97 * 8 * 3]u8 = undefined;
    var ch: u8 = 0;
    const got = try dec.read(&buf, 97, &ch);
    try testing.expectEqual(@as(usize, 97), got);
    try expectDecodedSamples(ref, buf[0 .. got * frame_bytes], @intCast(target), 97, cs.channels, cs.bits);
    try testing.expect(f.index_seek_hits > 0);
}

test "mlp: without a safe point or with the index disabled the fallback re-decodes from the start, still byte exact" {
    const cs = index_cases[6]; // m-test：0.25 s，含 200 ms 目标
    var dec = try openIndexCase(cs.file, cs.codec, cs.channels, cs.bits);
    defer dec.deinit();
    const f = indexCtx(&dec);
    f.idx_stride = @max(1, @divTrunc(@as(i64, f.sample_rate), 150));

    const ref = try decodeAll(&dec, cs.channels, cs.bits / 8);
    defer testing.allocator.free(ref);
    const frame_bytes = @as(usize, cs.channels) * (cs.bits / 8);
    const total_samples = ref.len / frame_bytes;

    // 模拟「无任何安全点」：禁用索引并清空 entry，seek 必须走原有顺序重解。
    f.idx_enabled = false;
    f.idx.clearRetainingCapacity();
    try dec.seekMs(200);
    const target: i64 = @divTrunc(200 * @as(i64, f.sample_rate), 1000);
    try testing.expectEqual(target, dec.positionSamples());
    var buf: [97 * 8 * 3]u8 = undefined;
    var ch: u8 = 0;
    const got = try dec.read(&buf, 97, &ch);
    try testing.expectEqual(@as(usize, 97), got);
    try expectDecodedSamples(ref, buf[0 .. got * frame_bytes], @intCast(target), 97, cs.channels, cs.bits);
    try testing.expect(total_samples > @as(usize, @intCast(target)));
    try testing.expectEqual(@as(usize, 0), f.index_seek_hits);
}

test "mlp: random_access=false callback source builds no index, seek falls back to sequential re-decode" {
    const cs = index_cases[2]; // m24-2.0
    const Cb = struct {
        data: []const u8,
        pos: usize = 0,

        fn readFn(ctx: *anyopaque, buf: []u8) usize {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (self.pos >= self.data.len) return 0;
            const n = @min(buf.len, self.data.len - self.pos);
            @memcpy(buf[0..n], self.data[self.pos .. self.pos + n]);
            self.pos += n;
            return n;
        }

        fn seekFn(ctx: *anyopaque, off: i64, whence: i32, buffered: usize) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            const base: i64 = switch (whence) {
                0 => 0,
                1 => @as(i64, @intCast(self.pos)) - @as(i64, @intCast(buffered)),
                2 => @intCast(self.data.len),
                else => return false,
            };
            const np = base + off;
            if (np < 0 or np > @as(i64, @intCast(self.data.len))) return false;
            self.pos = @intCast(np);
            return true;
        }
    };
    var cb = Cb{ .data = cs.file };
    const peek_buf = try testing.allocator.alloc(u8, io.peek_buffer_size);
    defer testing.allocator.free(peek_buf);
    var reader = io.Reader.openCallback(.{
        .ctx = @ptrCast(&cb),
        .on_read = Cb.readFn,
        .on_seek = Cb.seekFn,
        .size_hint = cs.file.len,
        .random_access = false,
    }, peek_buf);

    var info: decoder.Info = undefined;
    var dec = try open(testing.allocator, &reader, &info);
    defer dec.deinit();
    const f = indexCtx(&dec);
    try testing.expect(!f.idx_enabled);

    const ref = try decodeAll(&dec, cs.channels, cs.bits / 8);
    defer testing.allocator.free(ref);
    try testing.expectEqual(@as(usize, 0), f.idx.items.len);

    try dec.seekMs(51);
    const target: i64 = @divTrunc(51 * @as(i64, f.sample_rate), 1000);
    try testing.expectEqual(target, dec.positionSamples());
    var buf: [97 * 8 * 3]u8 = undefined;
    var ch: u8 = 0;
    const got = try dec.read(&buf, 97, &ch);
    try testing.expectEqual(@as(usize, 97), got);
    try expectDecodedSamples(ref, buf[0 .. got * @as(usize, cs.channels) * (cs.bits / 8)], @intCast(target), 97, cs.channels, cs.bits);
    try testing.expectEqual(@as(usize, 0), f.index_seek_hits);

    // 可寻址回调源（random_access=true）启用索引并保留 16 MiB 扫描预算。
    var cb2 = Cb{ .data = cs.file };
    var reader2 = io.Reader.openCallback(.{
        .ctx = @ptrCast(&cb2),
        .on_read = Cb.readFn,
        .on_seek = Cb.seekFn,
        .size_hint = cs.file.len,
        .random_access = true,
    }, peek_buf);
    var info2: decoder.Info = undefined;
    var dec2 = try open(testing.allocator, &reader2, &info2);
    defer dec2.deinit();
    const f2 = indexCtx(&dec2);
    try testing.expect(f2.idx_enabled);
    try testing.expectEqual(SCAN_BYTE_BUDGET, f2.idx_scan_budget);
    try dec2.seekMs(51);
    try testing.expectEqual(target, dec2.positionSamples());
    var buf2: [97 * 8 * 3]u8 = undefined;
    var ch2: u8 = 0;
    const got2 = try dec2.read(&buf2, 97, &ch2);
    try testing.expectEqual(@as(usize, 97), got2);
    try expectDecodedSamples(ref, buf2[0 .. got2 * @as(usize, cs.channels) * (cs.bits / 8)], @intCast(target), 97, cs.channels, cs.bits);
}

test "mlp: first seek lazily scans the index and keeps scanning past the target, byte exact vs the whole track" {
    const cs = index_cases[6]; // m-test：0.25 s，含 200 ms 目标
    const ref = try decodeMlpToBytes(cs.file, cs.codec, cs.channels, cs.bits);
    defer testing.allocator.free(ref);
    const frame_bytes = @as(usize, cs.channels) * (cs.bits / 8);
    const total_samples = ref.len / frame_bytes;

    var dec = try openIndexCase(cs.file, cs.codec, cs.channels, cs.bits);
    defer dec.deinit();
    const f = indexCtx(&dec);
    f.idx_stride = @max(1, @divTrunc(@as(i64, f.sample_rate), 150));
    try testing.expectEqual(@as(usize, 0), f.idx.items.len);
    // 本地内存源不设 16 MiB 人为扫描预算上限。
    try testing.expectEqual(std.math.maxInt(usize), f.idx_scan_budget);

    // 未顺序解码任何样本，直接首次 seek：必须靠惰性扫描建立安全点索引。
    for ([_]i64{ 51, 17, 200, 0, 51 }) |ms| {
        try dec.seekMs(ms);
        const target: i64 = @divTrunc(ms * @as(i64, f.sample_rate), 1000);
        if (target >= @as(i64, @intCast(total_samples))) continue;
        try testing.expectEqual(target, dec.positionSamples());
        try testing.expect(f.idx.items.len > 0);
        const n: usize = @min(@as(usize, 97), total_samples - @as(usize, @intCast(target)));
        var buf: [97 * 8 * 3]u8 = undefined;
        var ch: u8 = 0;
        const got = try dec.read(&buf, n, &ch);
        try testing.expectEqual(n, got);
        try expectDecodedSamples(ref, buf[0 .. got * frame_bytes], @intCast(target), n, cs.channels, cs.bits);
    }
    try testing.expect(f.index_seek_hits > 0);
}

test "mlp: exhausted lazy scan budget falls back to bounded re-decode, still byte exact" {
    const cs = index_cases[6]; // m-test：0.25 s，含 200 ms 目标
    const ref = try decodeMlpToBytes(cs.file, cs.codec, cs.channels, cs.bits);
    defer testing.allocator.free(ref);
    const frame_bytes = @as(usize, cs.channels) * (cs.bits / 8);

    var dec = try openIndexCase(cs.file, cs.codec, cs.channels, cs.bits);
    defer dec.deinit();
    const f = indexCtx(&dec);
    f.idx_stride = @max(1, @divTrunc(@as(i64, f.sample_rate), 150));
    f.idx_next_sample = 0;
    // 调小扫描预算（回调源生产默认 16 MiB），迫使扫描在到达目标前停止。
    f.idx_scan_budget = 4096;

    const target: i64 = @divTrunc(200 * @as(i64, f.sample_rate), 1000);
    try scanIndexTo(f, target);
    try testing.expect(f.coverage_sample > 0);
    try testing.expect(f.coverage_sample < target);
    try testing.expect(f.idx.items.len >= 1);

    // 预算停点之后由最近安全点/从头重解接管，位置与 PCM 必须仍然正确。
    try dec.seekMs(200);
    try testing.expectEqual(target, dec.positionSamples());
    var buf: [97 * 8 * 3]u8 = undefined;
    var ch: u8 = 0;
    const got = try dec.read(&buf, 97, &ch);
    try testing.expectEqual(@as(usize, 97), got);
    try expectDecodedSamples(ref, buf[0 .. got * frame_bytes], @intCast(target), 97, cs.channels, cs.bits);
    try testing.expect(f.index_seek_hits > 0);
}

test "mlp: a full index thins every other entry and doubles the step within bounds" {
    var f: DecoderCtx = undefined;
    f.allocator = testing.allocator;
    f.reader = io.Reader.openMem("");
    f.idx = .empty;
    f.idx_stride = 10;
    f.idx_next_sample = 0;
    f.idx_cap = 4;
    f.idx_enabled = true;
    defer f.idx.deinit(testing.allocator);

    var i: usize = 0;
    while (i < 32) : (i += 1) {
        recordIndex(&f, @intCast(i * 100), @intCast(i * 10), true);
        try testing.expect(f.idx.items.len <= f.idx_cap);
    }
    try testing.expect(f.idx.items.len > 1);
    try testing.expect(f.idx_stride > 10);
    // 保留首项 + 单调性（抽稀不破坏二分前提）。
    try testing.expectEqual(@as(i64, 0), f.idx.items[0].sample_pos);
    try testing.expectEqual(@as(u64, 0), f.idx.items[0].offset);
    var prev: i64 = -1;
    for (f.idx.items) |e| {
        try testing.expect(e.sample_pos > prev);
        prev = e.sample_pos;
    }
}

test "mlp: a truncated tail frame stays in bounds and the output is a prefix of the reference" {
    const cs = index_cases[2]; // m24-2.0
    const full = try decodeMlpToBytes(cs.file, cs.codec, cs.channels, cs.bits);
    defer testing.allocator.free(full);

    const cut = cs.file[0 .. cs.file.len - 10];
    var dec = try openIndexCase(cut, cs.codec, cs.channels, cs.bits);
    defer dec.deinit();
    const got = try decodeAll(&dec, cs.channels, cs.bits / 8);
    defer testing.allocator.free(got);

    try testing.expect(got.len > 0);
    try testing.expect(got.len <= full.len);
    try testing.expectEqualSlices(u8, full[0..got.len], got);

    // 截断尾部附近的 seek 与越界 seek 都不得读越界/重复投放。
    try dec.seekMs(95);
    var buf: [97 * 8 * 3]u8 = undefined;
    var ch: u8 = 0;
    _ = try dec.read(&buf, 97, &ch);
    try dec.seekMs(1000);
    try testing.expectEqual(@as(usize, 0), try dec.read(&buf, 97, &ch));
}
