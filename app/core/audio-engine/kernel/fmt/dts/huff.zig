// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: LGPL-2.1-or-later
// EraSync — ArchoeraMvsync 音频内核
//
// ⚠ 衍生作品：移植 / 转录自 FFmpeg（LGPL-2.1-or-later）对应源文件。
// 上游版权归 FFmpeg 作者所有；本文件中移植部分及本项目改动均按
// LGPL-2.1-or-later 分发，逐文件溯源见 audio-engine/THIRD-PARTY-LICENSES.md。

const std = @import("std");
const BitReader = @import("../aac/bitreader.zig").BitReader;
const hft = @import("huff_tables.zig");

pub const Entry = struct { code: u32, bits: u8, sym: i16 };

pub const max_entries = 129;

/// 快路径前缀查表位数（表长 2^prefix_bits）
pub const prefix_bits: u6 = 8;
const prefix_table_len = @as(usize, 1) << prefix_bits;

/// 前缀查表项：len == 0 表示前缀未覆盖（长码或非法前缀 → 回退慢路径）。
const FastEntry = struct { sym: i16 = 0, len: u8 = 0 };

/// 单张 VLC：最多 129 条（码长 ≤ 16）。
pub const Huff = struct {
    entries: [max_entries]Entry = @splat(.{ .code = 0, .bits = 0, .sym = 0 }),
    start: [32]u16 = @splat(0),
    count: [32]u16 = @splat(0),
    size: u16 = 0,
    max_len: u8 = 0,
    /// 前缀查表：码长 ≤ prefix_bits 的码字按前缀展开，O(1) 命中
    fast: [prefix_table_len]FastEntry = @splat(.{ .sym = 0, .len = 0 }),

    pub fn isReady(self: *const Huff) bool {
        return self.size != 0;
    }
};

/// 由 (sym, len) 平行数组构建（comptime）。len==0 项跳过。
pub fn mk(comptime sym: []const i16, comptime len: []const u8, comptime off: i16) Huff {
    @setEvalBranchQuota(1_000_000);
    var h: Huff = .{};
    var code: u64 = 0;
    var n: usize = 0;
    for (sym, len) |s, l| {
        if (l == 0) continue;
        std.debug.assert(l <= 16);
        std.debug.assert(n < max_entries);
        h.entries[n] = .{ .code = @intCast(code), .bits = l, .sym = s + off };
        code += @as(u64, 1) << @intCast(32 - l);
        n += 1;
        if (l > h.max_len) h.max_len = l;
    }
    h.size = @intCast(n);
    // 插入排序：(bits, code) 升序
    var i: usize = 1;
    while (i < n) : (i += 1) {
        const e = h.entries[i];
        var j: usize = i;
        while (j > 0) {
            const p = h.entries[j - 1];
            const less = p.bits < e.bits or (p.bits == e.bits and p.code < e.code);
            if (less) break;
            h.entries[j] = p;
            j -= 1;
        }
        h.entries[j] = e;
    }
    // 按码长分组
    for (h.entries[0..n]) |e| h.count[e.bits] += 1;
    var acc: u16 = 0;
    var b: usize = 0;
    while (b < 32) : (b += 1) {
        h.start[b] = acc;
        acc += h.count[b];
    }
    // 前缀查表：码长 ≤ prefix_bits 的码字按其前 bits 位展开到 fast 表；
    // 前缀码无歧义，各码展开区间互不重叠；更长/非法前缀保持 len==0（回退慢路径）。
    for (h.entries[0..n]) |e| {
        if (e.bits > @as(u8, prefix_bits)) continue;
        const top: u32 = e.code >> @intCast(32 - @as(u32, e.bits));
        const span: usize = @as(usize, 1) << @intCast(@as(u32, prefix_bits) - e.bits);
        const base: usize = @as(usize, top) << @intCast(@as(u32, prefix_bits) - e.bits);
        for (h.fast[base .. base + span]) |*slot| slot.* = .{ .sym = e.sym, .len = e.bits };
    }
    return h;
}

/// 从 bp 起取 64 位大端窗口（最高位对齐到 bp）；尾部不足 8 字节按右补 0，
/// 与 BitReader.loadWord 的取位语义一致。
inline fn windowAt(data: []const u8, bp: usize) u64 {
    const byte_pos = bp >> 3;
    const off: u6 = @intCast(bp & 7);
    var word: u64 = 0;
    if (byte_pos + 8 <= data.len) {
        word = std.mem.readInt(u64, data[byte_pos..][0..8], .big);
    } else {
        var i: usize = 0;
        while (i < 8 and byte_pos + i < data.len) : (i += 1) {
            word = (word << 8) | data[byte_pos + i];
        }
        word <<= @intCast((8 - i) * 8);
    }
    return word << off;
}

/// 解一个符号（含偏移后的值）。无匹配 / 越界 → error.Corrupt。
/// inline：调用点热（parseScale / 子帧头 / 批量回退），内联免去每次调用开销，
/// 且便于调用方复用已加载的 br.data/bit_pos。
pub inline fn decode(h: *const Huff, br: *BitReader) !i16 {
    const bp = br.bit_pos;
    const total = br.data.len * 8;
    // 快路径：剩余位数 ≥ prefix_bits 时取一次 64 位窗口，最高 prefix_bits 位查前缀表；
    // 命中（码长 ≤ prefix_bits）直接推进 bit_pos 返回。较原 showBits 路径省去
    // 重复的边界判断与 bit_pos 存取。
    var aligned: u64 = 0;
    const fast_tried = bp + prefix_bits <= total;
    if (fast_tried) {
        aligned = windowAt(br.data, bp);
        const fe = h.fast[@as(u8, @truncate(aligned >> 56))];
        if (fe.len != 0) {
            br.bit_pos = bp + fe.len;
            return fe.sym;
        }
    }
    // 慢路径：未命中（长码 / 非法前缀）或尾部不足时，复用同一个 64 位窗口按码长
    // 逐长度判定（entries 按 (bits, code) 排序，区间内二分查找）。不再逐位 readBits(1)。
    // 消耗口径与原逐位路径一致：命中于 len 时 bit_pos = bp + len；找不到或位耗尽
    // 时推进到 bp + min(max_len, 剩余位数) 并返回 Corrupt。
    const rem = if (bp < total) total - bp else 0;
    const limit: usize = @min(@as(usize, h.max_len), rem);
    if (limit == 0) return error.Corrupt;
    if (!fast_tried) aligned = windowAt(br.data, bp);
    // 前缀表已覆盖全部长度 ≤ prefix_bits 的码字：表未命中即不存在该长度的匹配，
    // 慢路径只需从 prefix_bits+1 起判定（与逐长度扫描结果一致）。
    var len: usize = if (fast_tried) prefix_bits + 1 else 1;
    while (len <= limit) : (len += 1) {
        // aligned 的最高 len 位即累计码字（等价于原逐位 acc）
        const acc: u32 = @truncate(aligned >> @intCast(@as(u7, 64) - @as(u7, @intCast(len))));
        const s = h.start[len];
        const e = s + h.count[len];
        var lo = s;
        var hi = e;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            // 码字 MSB 左对齐：取其前 len 位与 acc 比较
            const norm = h.entries[mid].code >> @intCast(32 - len);
            if (norm < acc) lo = mid + 1 else hi = mid;
        }
        if (lo < e and (h.entries[lo].code >> @intCast(32 - len)) == acc) {
            br.bit_pos = bp + len;
            return h.entries[lo].sym;
        }
    }
    br.bit_pos = bp + limit;
    return error.Corrupt;
}

const empty_huff: Huff = .{};
pub const quant_tables: [10][7]Huff = .{
    .{ mk(&hft.quant_0_0_sym, &hft.quant_0_0_len, -1), empty_huff, empty_huff, empty_huff, empty_huff, empty_huff, empty_huff },
    .{ mk(&hft.quant_1_0_sym, &hft.quant_1_0_len, -2), mk(&hft.quant_1_1_sym, &hft.quant_1_1_len, -2), mk(&hft.quant_1_2_sym, &hft.quant_1_2_len, -2), empty_huff, empty_huff, empty_huff, empty_huff },
    .{ mk(&hft.quant_2_0_sym, &hft.quant_2_0_len, -3), mk(&hft.quant_2_1_sym, &hft.quant_2_1_len, -3), mk(&hft.quant_2_2_sym, &hft.quant_2_2_len, -3), empty_huff, empty_huff, empty_huff, empty_huff },
    .{ mk(&hft.quant_3_0_sym, &hft.quant_3_0_len, -4), mk(&hft.quant_3_1_sym, &hft.quant_3_1_len, -4), mk(&hft.quant_3_2_sym, &hft.quant_3_2_len, -4), empty_huff, empty_huff, empty_huff, empty_huff },
    .{ mk(&hft.quant_4_0_sym, &hft.quant_4_0_len, -6), mk(&hft.quant_4_1_sym, &hft.quant_4_1_len, -6), mk(&hft.quant_4_2_sym, &hft.quant_4_2_len, -6), empty_huff, empty_huff, empty_huff, empty_huff },
    .{ mk(&hft.quant_5_0_sym, &hft.quant_5_0_len, -8), mk(&hft.quant_5_1_sym, &hft.quant_5_1_len, -8), mk(&hft.quant_5_2_sym, &hft.quant_5_2_len, -8), mk(&hft.quant_5_3_sym, &hft.quant_5_3_len, -8), mk(&hft.quant_5_4_sym, &hft.quant_5_4_len, -8), mk(&hft.quant_5_5_sym, &hft.quant_5_5_len, -8), mk(&hft.quant_5_6_sym, &hft.quant_5_6_len, -8) },
    .{ mk(&hft.quant_6_0_sym, &hft.quant_6_0_len, -12), mk(&hft.quant_6_1_sym, &hft.quant_6_1_len, -12), mk(&hft.quant_6_2_sym, &hft.quant_6_2_len, -12), mk(&hft.quant_6_3_sym, &hft.quant_6_3_len, -12), mk(&hft.quant_6_4_sym, &hft.quant_6_4_len, -12), mk(&hft.quant_6_5_sym, &hft.quant_6_5_len, -12), mk(&hft.quant_6_6_sym, &hft.quant_6_6_len, -12) },
    .{ mk(&hft.quant_7_0_sym, &hft.quant_7_0_len, -16), mk(&hft.quant_7_1_sym, &hft.quant_7_1_len, -16), mk(&hft.quant_7_2_sym, &hft.quant_7_2_len, -16), mk(&hft.quant_7_3_sym, &hft.quant_7_3_len, -16), mk(&hft.quant_7_4_sym, &hft.quant_7_4_len, -16), mk(&hft.quant_7_5_sym, &hft.quant_7_5_len, -16), mk(&hft.quant_7_6_sym, &hft.quant_7_6_len, -16) },
    .{ mk(&hft.quant_8_0_sym, &hft.quant_8_0_len, -32), mk(&hft.quant_8_1_sym, &hft.quant_8_1_len, -32), mk(&hft.quant_8_2_sym, &hft.quant_8_2_len, -32), mk(&hft.quant_8_3_sym, &hft.quant_8_3_len, -32), mk(&hft.quant_8_4_sym, &hft.quant_8_4_len, -32), mk(&hft.quant_8_5_sym, &hft.quant_8_5_len, -32), mk(&hft.quant_8_6_sym, &hft.quant_8_6_len, -32) },
    .{ mk(&hft.quant_9_0_sym, &hft.quant_9_0_len, -64), mk(&hft.quant_9_1_sym, &hft.quant_9_1_len, -64), mk(&hft.quant_9_2_sym, &hft.quant_9_2_len, -64), mk(&hft.quant_9_3_sym, &hft.quant_9_3_len, -64), mk(&hft.quant_9_4_sym, &hft.quant_9_4_len, -64), mk(&hft.quant_9_5_sym, &hft.quant_9_5_len, -64), mk(&hft.quant_9_6_sym, &hft.quant_9_6_len, -64) },
};
pub const bitalloc_tables: [5]Huff = .{ mk(&hft.bitalloc_0_sym, &hft.bitalloc_0_len, 1), mk(&hft.bitalloc_1_sym, &hft.bitalloc_1_len, 1), mk(&hft.bitalloc_2_sym, &hft.bitalloc_2_len, 1), mk(&hft.bitalloc_3_sym, &hft.bitalloc_3_len, 1), mk(&hft.bitalloc_4_sym, &hft.bitalloc_4_len, 1) };
pub const scalef_tables: [5]Huff = .{ mk(&hft.scalef_0_sym, &hft.scalef_0_len, -64), mk(&hft.scalef_1_sym, &hft.scalef_1_len, -64), mk(&hft.scalef_2_sym, &hft.scalef_2_len, -64), mk(&hft.scalef_3_sym, &hft.scalef_3_len, -64), mk(&hft.scalef_4_sym, &hft.scalef_4_len, -64) };
pub const tmode_tables: [4]Huff = .{ mk(&hft.tmode_0_sym, &hft.tmode_0_len, 0), mk(&hft.tmode_1_sym, &hft.tmode_1_len, 0), mk(&hft.tmode_2_sym, &hft.tmode_2_len, 0), mk(&hft.tmode_3_sym, &hft.tmode_3_len, 0) };

test "dts huff: derived codebook is consistent (no prefix conflict, positive code lengths)" {
    // 逐表：较短的码不得是较长码的前缀（前缀码性质）
    for (&quant_tables) |*book| {
        for (book) |*tbl| {
            if (tbl.size == 0) continue;
            for (tbl.entries[0..tbl.size], 0..) |a, i| {
                for (tbl.entries[0..tbl.size], 0..) |b, j| {
                    if (i == j) continue;
                    if (a.bits < b.bits) {
                        const ah = a.code >> @intCast(32 - a.bits);
                        const bh = b.code >> @intCast(32 - a.bits);
                        try std.testing.expect(ah != bh);
                    }
                }
            }
        }
    }
    for (scalef_tables) |t| try std.testing.expectEqual(@as(u16, 129), t.size);
    for (bitalloc_tables) |t| try std.testing.expectEqual(@as(u16, 12), t.size);
    for (tmode_tables) |t| try std.testing.expectEqual(@as(u16, 4), t.size);
}

test "dts huff: per-symbol encode/decode round trip" {
    // 对每个表每一条：把 len 位码字写入字节流并回读
    const tables = [_][]const Huff{
        &.{quant_tables[0][0]},
        &.{scalef_tables[2]},
        &.{bitalloc_tables[0]},
        &.{tmode_tables[1]},
    };
    for (tables) |list| {
        for (list) |*tbl| {
            for (tbl.entries[0..tbl.size]) |e| {
                var bytes: [4]u8 = .{ 0, 0, 0, 0 };
                var bpos: usize = 0;
                while (bpos < e.bits) : (bpos += 1) {
                    const bit: u1 = @intCast((e.code >> @intCast(31 - bpos)) & 1);
                    if (bit == 1) bytes[bpos >> 3] |= @as(u8, 1) << @intCast(7 - (bpos & 7));
                }
                var br = BitReader.init(&bytes);
                const got = try decode(tbl, &br);
                try std.testing.expectEqual(e.sym, got);
                try std.testing.expectEqual(@as(usize, e.bits), br.bit_pos);
            }
        }
    }
}
