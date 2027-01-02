// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: LGPL-2.1-or-later
// EraSync — ArchoeraMvsync 音频内核
//
// ⚠ 衍生作品：移植 / 转录自 FFmpeg（LGPL-2.1-or-later）对应源文件。
// 上游版权归 FFmpeg 作者所有；本文件中移植部分及本项目改动均按
// LGPL-2.1-or-later 分发，逐文件溯源见 audio-engine/THIRD-PARTY-LICENSES.md。

//! DVD-Audio AOB（MPEG-PS 私有流 0xA0）→ pcm_dvda 解码
//!
//! 容器层镜像 验收基准 libavformat/mpeg.c（mpegps_read_pes_header /
//! mpegps_read_packet）：在 MPEG-2 Program Stream 中跳过 pack/system/padding，
//! 解析 PES 可选头，取 private_stream_1 的子流 0xA0；子流首 6 字节字节 5 为
//! 0x80 时属 DVD-Video PCM（pcm_dvd，不支持）跳过，其余为 pcm_dvda。
//! 解码层镜像 libavcodec/pcm-dvda.c：每包 11B 私有头（private_header_length
//! 计后续头长含 stuffing）+ 若干 2 样本块；两组声道（group2 先存），16/24-bit
//! 大端主字 +（24-bit 组）低字节；输出按声道布局掩码的升序位序映射。
//! 16-bit 组输出 s16，含 24-bit 组时输出左对齐 s32（对齐 验收基准 FFMAX bits
//! 选择 S16/S32 与 `<<16 | low<<8` 语义）。时长未知（与 mpegps 解复用一致）。

const std = @import("std");
const Error = @import("../error.zig").Error;
const io = @import("../io.zig");
const decoder = @import("../decoder.zig");

const VTable = decoder.Decoder.VTable;

// ---------------------------------------------------------------------------
// 声道分配表（US 6,580,671 FIG. 26 / pcm-dvda.c 83-108）
// ---------------------------------------------------------------------------

const CH_L: u8 = 0x01; // AV_CH_FRONT_LEFT
const CH_R: u8 = 0x02; // AV_CH_FRONT_RIGHT
const CH_C: u8 = 0x04; // AV_CH_FRONT_CENTER
const CH_LFE: u8 = 0x08; // AV_CH_LOW_FREQUENCY
const CH_LS: u8 = 0x10; // AV_CH_BACK_LEFT
const CH_RS: u8 = 0x20; // AV_CH_BACK_RIGHT
const CH_S: u8 = 0x40; // AV_CH_BACK_CENTER

const Assignment = struct {
    group1: u8,
    group2: u8,
    /// stream 序声道掩码（第一组在前、第二组在后；十进制 0 = 未用）
    channels: [6]u8,
};

fn makeAssignment(group1: u8, group2: u8, ch: []const u8) Assignment {
    var a = Assignment{ .group1 = group1, .group2 = group2, .channels = .{ 0, 0, 0, 0, 0, 0 } };
    @memcpy(a.channels[0..ch.len], ch);
    return a;
}

const assignments = [21]Assignment{
    makeAssignment(1, 0, &.{CH_C}),
    makeAssignment(2, 0, &.{ CH_L, CH_R }),
    makeAssignment(2, 1, &.{ CH_L, CH_R, CH_S }),
    makeAssignment(2, 2, &.{ CH_L, CH_R, CH_LS, CH_RS }),
    makeAssignment(2, 1, &.{ CH_L, CH_R, CH_LFE }),
    makeAssignment(2, 2, &.{ CH_L, CH_R, CH_LFE, CH_S }),
    makeAssignment(2, 3, &.{ CH_L, CH_R, CH_LFE, CH_LS, CH_RS }),
    makeAssignment(2, 1, &.{ CH_L, CH_R, CH_C }),
    makeAssignment(2, 2, &.{ CH_L, CH_R, CH_C, CH_S }),
    makeAssignment(2, 3, &.{ CH_L, CH_R, CH_C, CH_LS, CH_RS }),
    makeAssignment(2, 2, &.{ CH_L, CH_R, CH_C, CH_LFE }),
    makeAssignment(2, 3, &.{ CH_L, CH_R, CH_C, CH_LFE, CH_S }),
    makeAssignment(2, 4, &.{ CH_L, CH_R, CH_C, CH_LFE, CH_LS, CH_RS }),
    makeAssignment(3, 1, &.{ CH_L, CH_R, CH_C, CH_S }),
    makeAssignment(3, 2, &.{ CH_L, CH_R, CH_C, CH_LS, CH_RS }),
    makeAssignment(3, 1, &.{ CH_L, CH_R, CH_C, CH_LFE }),
    makeAssignment(3, 2, &.{ CH_L, CH_R, CH_C, CH_LFE, CH_S }),
    makeAssignment(3, 3, &.{ CH_L, CH_R, CH_C, CH_LFE, CH_LS, CH_RS }),
    makeAssignment(4, 1, &.{ CH_L, CH_R, CH_LS, CH_RS, CH_LFE }),
    makeAssignment(4, 1, &.{ CH_L, CH_R, CH_LS, CH_RS, CH_C }),
    makeAssignment(4, 2, &.{ CH_L, CH_R, CH_LS, CH_RS, CH_C, CH_LFE }),
};

/// pcm_dvda 私有头解析后的流配置（镜像 pcm-dvda.c parse_header）
const Config = struct {
    group_channels: [2]u8,
    group_bits: [2]u8, // 16 / 24（0 = 组不存在）
    group_map: [2][6]u8, // stream 序声道 → 输出声道序号（布局掩码升序位序）
    channels: u8,
    sample_rate: u32,
    out_bps: u8, // 16：S16；32：S32（含 24-bit 组，左对齐）
    block_size: usize, // 一组 2 样本的所有声道字节数
    quant_field: u8,
    freq_field: u8,
    assignment: u8,
};

/// 解析 11 字节 PCMDVDAHeader 的配置字段（pcm-dvda.c 144-249）。
/// 20-bit / 混合采样率 / 通道布局之外 → UnsupportedFormat 或 Corrupt。
fn parseConfig(header: []const u8) Error!Config {
    if (header.len < 11) return error.Corrupt;
    const assign = header[9] & 0x1f;
    if (assign > 20) return error.Corrupt;
    const a = assignments[assign];

    var gch = [2]u8{ a.group1, a.group2 };
    var gbits = [2]u8{ 0, 0 };
    var grate = [2]u32{ 0, 0 };
    const quant_field = header[6];
    const freq_field = header[7];

    for (0..2) |i| {
        const q: u8 = if (i == 0) quant_field >> 4 else quant_field & 0x0f;
        const f: u8 = if (i == 0) freq_field >> 4 else freq_field & 0x0f;
        // 0xf 表示第二组不存在
        if (i == 1 and (q == 0x0f or f == 0x0f)) gch[1] = 0;
        if (gch[i] == 0) continue;
        if (q > 2 or (f & 7) > 2) return error.Corrupt;
        const bits: u8 = 16 + 4 * q;
        if (bits == 20) return error.UnsupportedFormat; // 验收基准 avpriv_request_sample
        gbits[i] = bits;
        const base: u32 = if ((f & 8) != 0) 44100 else 48000;
        grate[i] = base << @intCast(f & 7);
    }
    if (gch[1] != 0 and grate[1] != grate[0]) return error.UnsupportedFormat;
    const channels: u8 = gch[0] + gch[1];
    if (channels < 1 or channels > 6) return error.Corrupt;
    const sample_rate = grate[0];
    if (sample_rate < 1 or sample_rate > 4_000_000) return error.Corrupt;

    const total_bits: usize = @as(usize, gch[0]) * gbits[0] + @as(usize, gch[1]) * gbits[1];
    const block_size = (2 * total_bits) / 8;
    if (block_size == 0) return error.Corrupt;

    var mask: u8 = 0;
    for (0..channels) |i| mask |= a.channels[i];
    var group_map = [2][6]u8{ .{ 0, 0, 0, 0, 0, 0 }, .{ 0, 0, 0, 0, 0, 0 } };
    for (0..channels) |i| {
        const ch_bit = a.channels[i];
        const pos: u8 = @intCast(@popCount(mask & (ch_bit - 1)));
        if (i < gch[0]) {
            group_map[0][i] = pos;
        } else {
            group_map[1][i - gch[0]] = pos;
        }
    }
    const max_bits = @max(gbits[0], gbits[1]);
    return .{
        .group_channels = gch,
        .group_bits = gbits,
        .group_map = group_map,
        .channels = channels,
        .sample_rate = sample_rate,
        .out_bps = if (max_bits == 16) 16 else 32,
        .block_size = block_size,
        .quant_field = quant_field,
        .freq_field = freq_field,
        .assignment = assign,
    };
}

fn sameConfig(a: Config, b: Config) bool {
    return a.quant_field == b.quant_field and
        a.freq_field == b.freq_field and
        a.assignment == b.assignment and
        a.channels == b.channels and
        a.sample_rate == b.sample_rate and
        a.out_bps == b.out_bps and
        a.block_size == b.block_size;
}

// ---------------------------------------------------------------------------
// MPEG-PS 私有流 0xA0 扫描
// ---------------------------------------------------------------------------

const PacketStart = struct {
    /// 已读入的 11 字节 PCMDVDAHeader（reader 当前位于 payload 偏移 11）
    header: [11]u8,
    header_size: usize, // 3 + private_header_length（含 stuffing）
    payload_len: usize, // 子流 payload 总字节（含 11B 头）
    cfg: Config,
};

fn readByte(reader: *io.Reader) Error!?u8 {
    return reader.readByte();
}

fn readBe16(reader: *io.Reader) Error!?u16 {
    const a = (try readByte(reader)) orelse return null;
    const b = (try readByte(reader)) orelse return null;
    return (@as(u16, a) << 8) | b;
}

fn skipForward(reader: *io.Reader, n: usize) Error!void {
    if (n > 0) try reader.seek(@intCast(n), .current);
}

fn readExact(reader: *io.Reader, buf: []u8) Error!bool {
    var got: usize = 0;
    while (got < buf.len) {
        const n = try reader.read(buf[got..]);
        if (n == 0) return false;
        got += n;
    }
    return true;
}

/// 扫描 `00 00 01 xx` 起始码（xx 已消费）。`limit_pos` 非空时越过上限返回 null
/// （打开阶段用于快速放弃普通视频 MPEG-PS，避免全文件扫描）。
fn nextStartCode(reader: *io.Reader, limit_pos: ?u64) Error!?u8 {
    var state: u32 = 0;
    while (true) {
        if (limit_pos) |lp| if (reader.pos >= lp) return null;
        const b = (try readByte(reader)) orelse return null;
        state = ((state << 8) | b) & 0xffffff;
        if (state == 1) return try readByte(reader);
    }
}

const PrivateResult = union(enum) {
    skip,
    dvda: PacketStart,
};

/// 解析 private_stream_1 PES（`len` = 长度字段值，reader 位于长度字段之后）。
/// 镜像 mpeg.c mpegps_read_pes_header：可选头（MPEG-1/2、PTS/DTS、扩展 skip），
/// 子流 id 0xA0 且字节 5 != 0x80（非 DVD-Video pcm_dvd）→ pcm_dvda 候选。
fn parsePrivate1(reader: *io.Reader, len: usize) Error!PrivateResult {
    var rem = len;
    if (rem == 0) return error.Corrupt;
    var c: u8 = 0;
    while (true) {
        if (rem == 0) return error.Corrupt;
        const b = (try readByte(reader)) orelse return error.Corrupt;
        rem -= 1;
        if (b != 0xff) {
            c = b;
            break;
        }
    }
    if ((c & 0xc0) == 0x40) {
        if (rem < 2) return error.Corrupt;
        _ = try readByte(reader) orelse return error.Corrupt;
        c = try readByte(reader) orelse return error.Corrupt;
        rem -= 2;
    }
    if ((c & 0xe0) == 0x20) {
        if (rem < 4) return error.Corrupt;
        try skipForward(reader, 4);
        rem -= 4;
        if ((c & 0x10) != 0) {
            if (rem < 5) return error.Corrupt;
            try skipForward(reader, 5);
            rem -= 5;
        }
    } else if ((c & 0xc0) == 0x80) {
        if (rem < 2) return error.Corrupt;
        _ = try readByte(reader) orelse return error.Corrupt; // flags
        const hlen = (try readByte(reader)) orelse return error.Corrupt;
        rem -= 2;
        if (@as(usize, hlen) > rem) return error.Corrupt;
        try skipForward(reader, hlen);
        rem -= hlen;
    } else if (c != 0x0f) {
        if (rem > 0) try skipForward(reader, rem);
        return .skip;
    }
    if (rem == 0) return error.Corrupt;
    const sub = (try readByte(reader)) orelse return error.Corrupt;
    rem -= 1;
    if (sub != 0xa0) {
        if (rem > 0) try skipForward(reader, rem);
        return .skip;
    }
    if (rem < 11) return error.Corrupt;
    var header: [11]u8 = undefined;
    if (!try readExact(reader, &header)) return error.Corrupt;
    if (header[5] == 0x80) {
        // DVD-Video LPCM（pcm_dvd）：不支持，跳过该包继续找 pcm_dvda
        try skipForward(reader, rem - 11);
        return .skip;
    }
    const cfg = try parseConfig(&header);
    const header_size = 3 + @as(usize, header[2]);
    if (header_size < 11 or header_size > rem) return error.Corrupt;
    return .{ .dvda = .{
        .header = header,
        .header_size = header_size,
        .payload_len = rem,
        .cfg = cfg,
    } };
}

/// 从 reader 当前位置起找下一个 pcm_dvda 包。返回时 reader 位于该包 payload
/// 偏移 11（已消费 11B 头），剩余 `payload_len - 11` 字节待读/跳过。
fn scanNextDvda(reader: *io.Reader, limit_pos: ?u64) Error!?PacketStart {
    while (try nextStartCode(reader, limit_pos)) |code| {
        switch (code) {
            0xbd => {
                const len = (try readBe16(reader)) orelse return null;
                switch (try parsePrivate1(reader, len)) {
                    .skip => continue,
                    .dvda => |ps| return ps,
                }
            },
            // system header / program stream map / padding / private_stream_2：
            // 均为 2 字节长度 + payload，直接跳过
            0xbb, 0xbc, 0xbe, 0xbf => {
                const len = (try readBe16(reader)) orelse return null;
                try skipForward(reader, len);
            },
            // 其它 PES 流（视频/音频）：len>0 直接跳过；len==0 的未定长流不适用于 AOB
            0xc0...0xef => {
                const len = (try readBe16(reader)) orelse return null;
                try skipForward(reader, len);
            },
            else => {},
        }
    }
    return null;
}

// ---------------------------------------------------------------------------
// 解码器上下文
// ---------------------------------------------------------------------------

const Ctx = struct {
    allocator: std.mem.Allocator,
    reader: io.Reader,
    cfg: Config,
    channels: u8,
    sample_rate: u32,
    out_bps: u8,
    width: u8,
    /// 当前包 payload（含 11B 头 + stuffing + 音频数据）；跨 read 复用
    payload: []u8,
    payload_len: usize,
    /// 下一个待解码块在 payload 内的偏移
    data_pos: usize,
    have_packet: bool,
    /// 已输出/当前定位的绝对帧位置
    pos_frames: u64,
};

fn loadPacket(ctx: *Ctx, ps: PacketStart) Error!void {
    if (!sameConfig(ps.cfg, ctx.cfg)) return error.Corrupt;
    if (ctx.payload.len < ps.payload_len) {
        ctx.payload = ctx.allocator.realloc(ctx.payload, ps.payload_len) catch return error.OutOfMemory;
    }
    ctx.payload_len = ps.payload_len;
    @memcpy(ctx.payload[0..11], &ps.header);
    if (ps.payload_len > 11) {
        if (!try readExact(&ctx.reader, ctx.payload[11..ps.payload_len])) return error.Corrupt;
    }
    ctx.data_pos = ps.header_size;
    ctx.have_packet = true;
}

fn loadNextPacket(ctx: *Ctx) Error!bool {
    const ps = (try scanNextDvda(&ctx.reader, null)) orelse return false;
    try loadPacket(ctx, ps);
    return true;
}

/// 解码 `blocks` 个 2 样本块（payload 起始 `data_pos`，按组 2→1 逆序读取）。
fn decodeBlocks(ctx: *Ctx, out: []u8, blocks: usize) void {
    const ch: usize = ctx.channels;
    const width: usize = ctx.width;
    const cfg = &ctx.cfg;
    for (0..blocks) |bi| {
        var p = ctx.data_pos + bi * cfg.block_size;
        var vals: [16]u32 = undefined; // 2 帧 × ≤6 声道
        var gi: usize = 2;
        while (gi > 0) {
            gi -= 1;
            const gc: usize = cfg.group_channels[gi];
            if (gc == 0) continue;
            const gb = cfg.group_bits[gi];
            const map = cfg.group_map[gi];
            // 主字（大端 16-bit）× 2 样本，每样本遍历该组声道
            for (0..2) |n| {
                for (0..gc) |j| {
                    const v = std.mem.readInt(u16, ctx.payload[p..][0..2], .big);
                    p += 2;
                    const idx = n * ch + map[j];
                    vals[idx] = if (ctx.out_bps == 16) @as(u32, v) else (@as(u32, v) << 16);
                }
            }
            if (gb == 24) {
                for (0..2) |n| {
                    for (0..gc) |j| {
                        const low = ctx.payload[p];
                        p += 1;
                        vals[n * ch + map[j]] |= @as(u32, low) << 8;
                    }
                }
            }
        }
        const base = bi * 2 * ch * width;
        for (0..2) |n| {
            for (0..ch) |c| {
                const off = base + (n * ch + c) * width;
                const v = vals[n * ch + c];
                if (width == 2) {
                    std.mem.writeInt(u16, out[off..][0..2], @truncate(v), .little);
                } else {
                    std.mem.writeInt(u32, out[off..][0..4], v, .little);
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// VTable
// ---------------------------------------------------------------------------

const vtable = VTable{
    .read = readImpl,
    .seek_ms = seekMsImpl,
    .position_ms = positionMsImpl,
    .position_samples = positionSamplesImpl,
    .deinit = deinitImpl,
};

fn readImpl(ctxp: *anyopaque, out: []u8, max_samples: usize, out_channels: *u8) Error!usize {
    const ctx: *Ctx = @ptrCast(@alignCast(ctxp));
    out_channels.* = ctx.channels;
    const frame_bytes = @as(usize, ctx.channels) * ctx.width;
    if (max_samples < 2 or out.len < 2 * frame_bytes) return 0;
    const max_blocks = @min(max_samples / 2, out.len / (2 * frame_bytes));
    if (max_blocks == 0) return 0;

    var produced_blocks: usize = 0;
    while (produced_blocks < max_blocks) {
        if (!ctx.have_packet) {
            if (!try loadNextPacket(ctx)) break;
        }
        const avail_bytes = ctx.payload_len -| ctx.data_pos;
        const avail_blocks = avail_bytes / ctx.cfg.block_size;
        if (avail_blocks == 0) {
            ctx.have_packet = false;
            continue;
        }
        const take = @min(max_blocks - produced_blocks, avail_blocks);
        const out_off = produced_blocks * 2 * frame_bytes;
        decodeBlocks(ctx, out[out_off..], take);
        ctx.data_pos += take * ctx.cfg.block_size;
        produced_blocks += take;
        ctx.pos_frames += @as(u64, take) * 2;
        if (ctx.payload_len -| ctx.data_pos < ctx.cfg.block_size) ctx.have_packet = false;
    }
    return produced_blocks * 2;
}

fn seekMsImpl(ctxp: *anyopaque, ms: i64) Error!void {
    const ctx: *Ctx = @ptrCast(@alignCast(ctxp));
    const target_u: u128 = if (ms <= 0)
        0
    else
        (@as(u128, @intCast(ms)) * ctx.sample_rate) / 1000;
    const target: u64 = if (target_u > std.math.maxInt(u64)) std.math.maxInt(u64) else @intCast(target_u);
    const aligned = target & ~@as(u64, 1);

    ctx.have_packet = false;
    ctx.pos_frames = 0;
    try ctx.reader.seek(0, .start);

    var acc: u64 = 0;
    while (true) {
        const ps = (try scanNextDvda(&ctx.reader, null)) orelse break;
        if (!sameConfig(ps.cfg, ctx.cfg)) return error.Corrupt;
        const data_bytes = ps.payload_len - ps.header_size;
        const blocks = data_bytes / ctx.cfg.block_size;
        const frames = @as(u64, blocks) * 2;
        if (aligned < acc + frames) {
            const skip_blocks: usize = @intCast((aligned - acc) / 2);
            try loadPacket(ctx, ps);
            ctx.data_pos = ps.header_size + skip_blocks * ctx.cfg.block_size;
            ctx.pos_frames = acc + @as(u64, skip_blocks) * 2;
            return;
        }
        acc += frames;
        try skipForward(&ctx.reader, ps.payload_len - 11);
    }
    ctx.pos_frames = acc;
}

fn positionMsImpl(ctxp: *anyopaque) i64 {
    const ctx: *Ctx = @ptrCast(@alignCast(ctxp));
    return @intCast((@as(u128, ctx.pos_frames) * 1000) / ctx.sample_rate);
}

fn positionSamplesImpl(ctxp: *anyopaque) i64 {
    const ctx: *Ctx = @ptrCast(@alignCast(ctxp));
    return @intCast(ctx.pos_frames);
}

fn deinitImpl(ctxp: *anyopaque) void {
    const ctx: *Ctx = @ptrCast(@alignCast(ctxp));
    if (ctx.payload.len > 0) ctx.allocator.free(ctx.payload);
    ctx.reader.deinit();
    ctx.allocator.destroy(ctx);
}

pub fn open(allocator: std.mem.Allocator, reader: *io.Reader, info: *decoder.Info) Error!decoder.Decoder {
    // 仅在前 256 KiB 内找首个 0xA0 pcm_dvda 包：普通 MPEG-PS 视频快速回退 FFmpeg
    const limit_pos = reader.pos +| 256 * 1024;
    const ps = (try scanNextDvda(reader, limit_pos)) orelse return error.UnsupportedFormat;
    const ctx = try allocator.create(Ctx);
    errdefer allocator.destroy(ctx);
    ctx.* = .{
        .allocator = allocator,
        .reader = reader.*,
        .cfg = ps.cfg,
        .channels = ps.cfg.channels,
        .sample_rate = ps.cfg.sample_rate,
        .out_bps = ps.cfg.out_bps,
        .width = if (ps.cfg.out_bps == 16) 2 else 4,
        .payload = &.{},
        .payload_len = 0,
        .data_pos = 0,
        .have_packet = false,
        .pos_frames = 0,
    };
    errdefer if (ctx.payload.len > 0) allocator.free(ctx.payload);
    try loadPacket(ctx, ps);

    info.* = .{
        .sample_rate = ctx.sample_rate,
        .channels = ctx.channels,
        .bits_per_sample = ctx.out_bps,
        .is_float = false,
        .duration_us = -1,
        .duration_known = .unknown,
        .codec_name = "pcm_dvda",
        .format_name = "mpeg",
        .metadata = .{},
    };
    return .{ .vtable = &vtable, .ctx = @ptrCast(ctx) };
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

test "mpegps/dvda: channel assignment table and layout mapping (assignment 18: L R LE LS RS)" {
    // 5.1（4+1 分组），24-bit/组，48k：assignment=18，q1=q2=2，f1=f2=0
    var h: [11]u8 = .{ 0, 0, 8, 0, 0, 0, 0x22, 0x00, 0, 18, 0 };
    const cfg = try parseConfig(&h);
    try testing.expectEqual(@as(u8, 5), cfg.channels);
    try testing.expectEqual(@as(u32, 48000), cfg.sample_rate);
    try testing.expectEqual(@as(u8, 32), cfg.out_bps);
    try testing.expectEqual(@as(usize, 30), cfg.block_size);
    try testing.expectEqual([2]u8{ 4, 1 }, cfg.group_channels);
    try testing.expectEqual([2]u8{ 24, 24 }, cfg.group_bits);
    try testing.expectEqualSlices(u8, &.{ 0, 1, 3, 4 }, cfg.group_map[0][0..4]);
    try testing.expectEqual(@as(u8, 2), cfg.group_map[1][0]);

    // 20-bit 组 → UnsupportedFormat（验收基准 avpriv_request_sample）
    h[6] = 0x12;
    h[7] = 0x0f;
    try testing.expectError(error.UnsupportedFormat, parseConfig(&h));
    // assignment > 20 → Corrupt
    h[6] = 0x22;
    h[7] = 0x00;
    h[9] = 21;
    try testing.expectError(error.Corrupt, parseConfig(&h));
}

// ---- 集成黄金夹具（由 ffmpeg n9.1：ffmpeg -i <aob> -f s16le/s32le 生成）----

const dvda_mono_aob = [_]u8{
    0x00, 0x00, 0x01, 0xBA, 0x44, 0x00, 0x04, 0x00, 0x04, 0x01, 0x01, 0x89,
    0xC3, 0xF8, 0x00, 0x00, 0x01, 0xBD, 0x00, 0x6F, 0x80, 0x00, 0x00, 0xA0,
    0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x0F, 0x0F, 0x00, 0x00, 0x00, 0xD1,
    0x20, 0xD2, 0x5D, 0xD3, 0x9A, 0xD4, 0xD7, 0xD6, 0x14, 0xD7, 0x51, 0xD8,
    0x8E, 0xD9, 0xCB, 0xDB, 0x08, 0xDC, 0x45, 0xDD, 0x82, 0xDE, 0xBF, 0xDF,
    0xFC, 0xE1, 0x39, 0xE2, 0x76, 0xE3, 0xB3, 0xE4, 0xF0, 0xE6, 0x2D, 0xE7,
    0x6A, 0xE8, 0xA7, 0xE9, 0xE4, 0xEB, 0x21, 0xEC, 0x5E, 0xED, 0x9B, 0xEE,
    0xD8, 0xF0, 0x15, 0xF1, 0x52, 0xF2, 0x8F, 0xF3, 0xCC, 0xF5, 0x09, 0xF6,
    0x46, 0xF7, 0x83, 0xF8, 0xC0, 0xF9, 0xFD, 0xFB, 0x3A, 0xFC, 0x77, 0xFD,
    0xB4, 0xFE, 0xF1, 0x00, 0x2E, 0x01, 0x6B, 0x02, 0xA8, 0x03, 0xE5, 0x05,
    0x22, 0x06, 0x5F, 0x07, 0x9C, 0x08, 0xD9, 0x0A, 0x16, 0x0B, 0x53, 0x00,
    0x00, 0x01, 0xBD, 0x00, 0x6F, 0x80, 0x00, 0x00, 0xA0, 0x00, 0x00, 0x08,
    0x00, 0x00, 0x00, 0x0F, 0x0F, 0x00, 0x00, 0x00, 0x0C, 0x90, 0x0D, 0xCD,
    0x0F, 0x0A, 0x10, 0x47, 0x11, 0x84, 0x12, 0xC1, 0x13, 0xFE, 0x15, 0x3B,
    0x16, 0x78, 0x17, 0xB5, 0x18, 0xF2, 0x1A, 0x2F, 0x1B, 0x6C, 0x1C, 0xA9,
    0x1D, 0xE6, 0x1F, 0x23, 0x20, 0x60, 0x21, 0x9D, 0x22, 0xDA, 0x24, 0x17,
    0x25, 0x54, 0x26, 0x91, 0x27, 0xCE, 0x29, 0x0B, 0x2A, 0x48, 0x2B, 0x85,
    0x2C, 0xC2, 0x2D, 0xFF, 0x2F, 0x3C, 0x30, 0x79, 0x31, 0xB6, 0x32, 0xF3,
    0x34, 0x30, 0x35, 0x6D, 0x36, 0xAA, 0x37, 0xE7, 0x39, 0x24, 0x3A, 0x61,
    0x3B, 0x9E, 0x3C, 0xDB, 0x3E, 0x18, 0x3F, 0x55, 0x40, 0x92, 0x41, 0xCF,
    0x43, 0x0C, 0x44, 0x49, 0x45, 0x86, 0x46, 0xC3,
};

const dvda_mono_pcm = [_]u8{
    0x20, 0xD1, 0x5D, 0xD2, 0x9A, 0xD3, 0xD7, 0xD4, 0x14, 0xD6, 0x51, 0xD7,
    0x8E, 0xD8, 0xCB, 0xD9, 0x08, 0xDB, 0x45, 0xDC, 0x82, 0xDD, 0xBF, 0xDE,
    0xFC, 0xDF, 0x39, 0xE1, 0x76, 0xE2, 0xB3, 0xE3, 0xF0, 0xE4, 0x2D, 0xE6,
    0x6A, 0xE7, 0xA7, 0xE8, 0xE4, 0xE9, 0x21, 0xEB, 0x5E, 0xEC, 0x9B, 0xED,
    0xD8, 0xEE, 0x15, 0xF0, 0x52, 0xF1, 0x8F, 0xF2, 0xCC, 0xF3, 0x09, 0xF5,
    0x46, 0xF6, 0x83, 0xF7, 0xC0, 0xF8, 0xFD, 0xF9, 0x3A, 0xFB, 0x77, 0xFC,
    0xB4, 0xFD, 0xF1, 0xFE, 0x2E, 0x00, 0x6B, 0x01, 0xA8, 0x02, 0xE5, 0x03,
    0x22, 0x05, 0x5F, 0x06, 0x9C, 0x07, 0xD9, 0x08, 0x16, 0x0A, 0x53, 0x0B,
    0x90, 0x0C, 0xCD, 0x0D, 0x0A, 0x0F, 0x47, 0x10, 0x84, 0x11, 0xC1, 0x12,
    0xFE, 0x13, 0x3B, 0x15, 0x78, 0x16, 0xB5, 0x17, 0xF2, 0x18, 0x2F, 0x1A,
    0x6C, 0x1B, 0xA9, 0x1C, 0xE6, 0x1D, 0x23, 0x1F, 0x60, 0x20, 0x9D, 0x21,
    0xDA, 0x22, 0x17, 0x24, 0x54, 0x25, 0x91, 0x26, 0xCE, 0x27, 0x0B, 0x29,
    0x48, 0x2A, 0x85, 0x2B, 0xC2, 0x2C, 0xFF, 0x2D, 0x3C, 0x2F, 0x79, 0x30,
    0xB6, 0x31, 0xF3, 0x32, 0x30, 0x34, 0x6D, 0x35, 0xAA, 0x36, 0xE7, 0x37,
    0x24, 0x39, 0x61, 0x3A, 0x9E, 0x3B, 0xDB, 0x3C, 0x18, 0x3E, 0x55, 0x3F,
    0x92, 0x40, 0xCF, 0x41, 0x0C, 0x43, 0x49, 0x44, 0x86, 0x45, 0xC3, 0x46,
};

const dvda_mixed_aob = [_]u8{
    0x00, 0x00, 0x01, 0xBA, 0x44, 0x00, 0x04, 0x00, 0x04, 0x01, 0x01, 0x89,
    0xC3, 0xF8, 0x00, 0x00, 0x01, 0xBD, 0x00, 0x2F, 0x80, 0x00, 0x00, 0xA0,
    0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x20, 0x00, 0x00, 0x04, 0x00, 0x43,
    0x21, 0x89, 0xAC, 0x12, 0x34, 0xDC, 0xBA, 0x7F, 0xFF, 0x80, 0x00, 0x56,
    0x99, 0xFF, 0x00, 0x04, 0xD2, 0xFF, 0xFF, 0x01, 0x02, 0xFB, 0xFA, 0xFF,
    0xFF, 0x00, 0x00, 0x03, 0xFA, 0xFF, 0x01,
};

const dvda_mixed_pcm = [_]u8{
    0x00, 0x56, 0x34, 0x12, 0x00, 0x99, 0xBA, 0xDC, 0x00, 0x00, 0x21, 0x43,
    0x00, 0xFF, 0xFF, 0x7F, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0xAC, 0x89,
    0x00, 0x03, 0x02, 0x01, 0x00, 0xFA, 0xFA, 0xFB, 0x00, 0x00, 0xD2, 0x04,
    0x00, 0xFF, 0xFF, 0xFF, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF,
};

const dvda_51_aob = [_]u8{
    0x00, 0x00, 0x01, 0xBA, 0x44, 0x00, 0x04, 0x00, 0x04, 0x01, 0x01, 0x89,
    0xC3, 0xF8, 0x00, 0x00, 0x01, 0xBD, 0x00, 0x4B, 0x80, 0x00, 0x00, 0xA0,
    0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x22, 0x00, 0x00, 0x12, 0x00, 0xE0,
    0x01, 0xE0, 0x04, 0x12, 0xFA, 0xE0, 0x00, 0xE0, 0x00, 0xE0, 0x01, 0xE0,
    0x02, 0xE0, 0x03, 0xE0, 0x04, 0xE0, 0x05, 0xE0, 0x06, 0x00, 0x89, 0x9B,
    0x24, 0xE8, 0x71, 0x83, 0x0C, 0xE0, 0x08, 0xE0, 0x0C, 0xE2, 0xCA, 0xE0,
    0x07, 0xE0, 0x08, 0xE0, 0x09, 0xE0, 0x09, 0xE0, 0x0B, 0xE0, 0x0C, 0xE0,
    0x0D, 0xE0, 0x0D, 0xD0, 0x59, 0x6B, 0xF4, 0xB8, 0x41, 0x53, 0xDC, 0x00,
    0x00, 0x01, 0xBD, 0x00, 0x4B, 0x80, 0x00, 0x00, 0xA0, 0x00, 0x00, 0x08,
    0x00, 0x00, 0x00, 0x22, 0x00, 0x00, 0x12, 0x00, 0xE0, 0x10, 0xE0, 0x14,
    0xB2, 0x9A, 0xE0, 0x0F, 0xE0, 0x10, 0xE0, 0x11, 0xE0, 0x11, 0xE0, 0x13,
    0xE0, 0x14, 0xE0, 0x15, 0xE0, 0x15, 0xA0, 0x29, 0x3B, 0xC4, 0x88, 0x11,
    0x23, 0xAC, 0xE0, 0x18, 0xE0, 0x1C, 0x82, 0x6A, 0xE0, 0x17, 0xE0, 0x17,
    0xE0, 0x19, 0xE0, 0x19, 0xE0, 0x1B, 0xE0, 0x1B, 0xE0, 0x1C, 0xE0, 0x1D,
    0x70, 0xF9, 0x0B, 0x94, 0x58, 0xE1, 0xF3, 0x7C, 0x00, 0x00, 0x01, 0xBD,
    0x00, 0x4B, 0x80, 0x00, 0x00, 0xA0, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00,
    0x22, 0x00, 0x00, 0x12, 0x00, 0xE0, 0x20, 0xE0, 0x24, 0x52, 0x3A, 0xE0,
    0x1F, 0xE0, 0x1F, 0xE0, 0x20, 0xE0, 0x21, 0xE0, 0x23, 0xE0, 0x23, 0xE0,
    0x24, 0xE0, 0x25, 0x40, 0xC9, 0xDB, 0x64, 0x28, 0xB1, 0xC3, 0x4C, 0xE0,
    0x28, 0xE0, 0x2C, 0x22, 0x0A, 0xE0, 0x27, 0xE0, 0x27, 0xE0, 0x28, 0xE0,
    0x29, 0xE0, 0x2A, 0xE0, 0x2B, 0xE0, 0x2C, 0xE0, 0x2D, 0x10, 0x99, 0xAB,
    0x34, 0xF8, 0x81, 0x93, 0x1C,
};

const dvda_51_pcm = [_]u8{
    0x00, 0x00, 0x00, 0xE0, 0x00, 0x89, 0x00, 0xE0, 0x00, 0x12, 0x01, 0xE0,
    0x00, 0x9B, 0x01, 0xE0, 0x00, 0x24, 0x02, 0xE0, 0x00, 0xE8, 0x03, 0xE0,
    0x00, 0x71, 0x04, 0xE0, 0x00, 0xFA, 0x04, 0xE0, 0x00, 0x83, 0x05, 0xE0,
    0x00, 0x0C, 0x06, 0xE0, 0x00, 0xD0, 0x07, 0xE0, 0x00, 0x59, 0x08, 0xE0,
    0x00, 0xE2, 0x08, 0xE0, 0x00, 0x6B, 0x09, 0xE0, 0x00, 0xF4, 0x09, 0xE0,
    0x00, 0xB8, 0x0B, 0xE0, 0x00, 0x41, 0x0C, 0xE0, 0x00, 0xCA, 0x0C, 0xE0,
    0x00, 0x53, 0x0D, 0xE0, 0x00, 0xDC, 0x0D, 0xE0, 0x00, 0xA0, 0x0F, 0xE0,
    0x00, 0x29, 0x10, 0xE0, 0x00, 0xB2, 0x10, 0xE0, 0x00, 0x3B, 0x11, 0xE0,
    0x00, 0xC4, 0x11, 0xE0, 0x00, 0x88, 0x13, 0xE0, 0x00, 0x11, 0x14, 0xE0,
    0x00, 0x9A, 0x14, 0xE0, 0x00, 0x23, 0x15, 0xE0, 0x00, 0xAC, 0x15, 0xE0,
    0x00, 0x70, 0x17, 0xE0, 0x00, 0xF9, 0x17, 0xE0, 0x00, 0x82, 0x18, 0xE0,
    0x00, 0x0B, 0x19, 0xE0, 0x00, 0x94, 0x19, 0xE0, 0x00, 0x58, 0x1B, 0xE0,
    0x00, 0xE1, 0x1B, 0xE0, 0x00, 0x6A, 0x1C, 0xE0, 0x00, 0xF3, 0x1C, 0xE0,
    0x00, 0x7C, 0x1D, 0xE0, 0x00, 0x40, 0x1F, 0xE0, 0x00, 0xC9, 0x1F, 0xE0,
    0x00, 0x52, 0x20, 0xE0, 0x00, 0xDB, 0x20, 0xE0, 0x00, 0x64, 0x21, 0xE0,
    0x00, 0x28, 0x23, 0xE0, 0x00, 0xB1, 0x23, 0xE0, 0x00, 0x3A, 0x24, 0xE0,
    0x00, 0xC3, 0x24, 0xE0, 0x00, 0x4C, 0x25, 0xE0, 0x00, 0x10, 0x27, 0xE0,
    0x00, 0x99, 0x27, 0xE0, 0x00, 0x22, 0x28, 0xE0, 0x00, 0xAB, 0x28, 0xE0,
    0x00, 0x34, 0x29, 0xE0, 0x00, 0xF8, 0x2A, 0xE0, 0x00, 0x81, 0x2B, 0xE0,
    0x00, 0x0A, 0x2C, 0xE0, 0x00, 0x93, 0x2C, 0xE0, 0x00, 0x1C, 0x2D, 0xE0,
};

fn openAob(data: []const u8, info: *decoder.Info) Error!decoder.Decoder {
    var reader = io.Reader.openMem(data);
    return open(testing.allocator, &reader, info);
}

fn readAll(dec: *decoder.Decoder, info: decoder.Info, chunk_frames: usize, allocator: std.mem.Allocator) ![]u8 {
    var list = std.ArrayList(u8).empty;
    errdefer list.deinit(allocator);
    var buf: [256]u8 = undefined;
    const width: usize = info.bits_per_sample / 8;
    while (true) {
        var ch: u8 = 0;
        const n = try dec.read(&buf, chunk_frames, &ch);
        try testing.expectEqual(info.channels, ch);
        if (n == 0) break;
        const nbytes = n * info.channels * width;
        try list.appendSlice(allocator, buf[0..nbytes]);
    }
    return list.toOwnedSlice(allocator);
}

test "mpegps/dvda integration: mono 16-bit decode, cross-packet read and sample-level seek" {
    var info: decoder.Info = undefined;
    var dec = try openAob(&dvda_mono_aob, &info);
    defer dec.deinit();
    try testing.expectEqual(@as(u32, 48000), info.sample_rate);
    try testing.expectEqual(@as(u8, 1), info.channels);
    try testing.expectEqual(@as(u8, 16), info.bits_per_sample);
    try testing.expectEqual(false, info.is_float);
    try testing.expectEqualStrings("pcm_dvda", info.codec_name);
    try testing.expectEqualStrings("mpeg", info.format_name);
    try testing.expectEqual(decoder.DurationKnown.unknown, info.duration_known);
    try testing.expectEqual(@as(i64, -1), info.duration_us);
    try testing.expectEqual(@as(i64, 0), dec.positionSamples());

    // 7 帧请求（跨块边界；每块 2 帧）→ 每次最多 6 帧
    const all = try readAll(&dec, info, 7, testing.allocator);
    defer testing.allocator.free(all);
    try testing.expectEqualSlices(u8, &dvda_mono_pcm, all);
    try testing.expectEqual(@as(i64, 96), dec.positionSamples());
    try testing.expectEqual(@as(i64, 2), dec.positionMs());

    // seek 1ms = 48 帧：定位到第 2 包起点
    try dec.seekMs(1);
    try testing.expectEqual(@as(i64, 48), dec.positionSamples());
    try testing.expectEqual(@as(i64, 1), dec.positionMs());
    const tail = try readAll(&dec, info, 5, testing.allocator);
    defer testing.allocator.free(tail);
    try testing.expectEqualSlices(u8, dvda_mono_pcm[48 * 2 ..], tail);

    // seek 0：回到起点并可再次读首 10 帧（含跨块 read）
    try dec.seekMs(0);
    try testing.expectEqual(@as(i64, 0), dec.positionSamples());
    var out: [40]u8 = undefined;
    var ch: u8 = 0;
    try testing.expectEqual(@as(usize, 10), try dec.read(&out, 10, &ch));
    try testing.expectEqualSlices(u8, dvda_mono_pcm[0 .. 10 * 2], out[0 .. 10 * 2]);

    // 超出时长 seek → EOF 位置，read 返回 0
    try dec.seekMs(999);
    try testing.expectEqual(@as(i64, 96), dec.positionSamples());
    try testing.expectEqual(@as(usize, 0), try dec.read(&out, 10, &ch));
}

test "mpegps/dvda integration: 5.1 24-bit multi-group + layout mapping (L R LFE LS RS) == baseline s32" {
    var info: decoder.Info = undefined;
    var dec = try openAob(&dvda_51_aob, &info);
    defer dec.deinit();
    try testing.expectEqual(@as(u8, 5), info.channels);
    try testing.expectEqual(@as(u8, 32), info.bits_per_sample);
    try testing.expectEqual(@as(u32, 48000), info.sample_rate);
    try testing.expectEqualStrings("pcm_dvda", info.codec_name);

    const all = try readAll(&dec, info, 3, testing.allocator);
    defer testing.allocator.free(all);
    try testing.expectEqualSlices(u8, &dvda_51_pcm, all);
}

test "mpegps/dvda integration: mixed quantization groups (24-bit + 16-bit -> S32 left aligned) == baseline s32" {
    var info: decoder.Info = undefined;
    var dec = try openAob(&dvda_mixed_aob, &info);
    defer dec.deinit();
    try testing.expectEqual(@as(u8, 3), info.channels);
    try testing.expectEqual(@as(u8, 32), info.bits_per_sample);
    try testing.expectEqual(@as(u32, 48000), info.sample_rate);
    try testing.expectEqualSlices(u8, &[_]u8{ 0x00, 0x00, 0x01, 0xba }, dvda_mixed_aob[0..4]); // 夹具自检

    const all = try readAll(&dec, info, 3, testing.allocator);
    defer testing.allocator.free(all);
    try testing.expectEqualSlices(u8, &dvda_mixed_pcm, all);
}

