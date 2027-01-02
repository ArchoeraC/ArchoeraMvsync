// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

pub const BitReader = struct {
    buf: []const u8,
    pos: usize = 0, // 位偏移
    limit: usize, // 位上限

    pub fn init(data: []const u8) BitReader {
        return .{ .buf = data, .pos = 0, .limit = data.len * 8 };
    }

    /// 读取 n 位（1<=n<=24，与 minimp3 实际使用一致）。越界返回 0（pos 仍前进）。
    /// 一次大端 32 位窗口取位（去逐字节拼接循环）：`pos <= limit` 保证所需位都落在
    /// buf 内，`(w << s) >> (32 - n)` 把窗口最高 n 位右对齐，与原逐字节拼装逐位一致；
    /// 只有 4 字节窗口越过 buf 尾部（流尾最后 ≤3 字节）时退回逐字节路径，不越界读取。
    pub fn getBits(self: *BitReader, n: u32) u32 {
        std.debug.assert(n >= 1 and n <= 24);
        const s: u32 = @intCast(self.pos & 7);
        const p0: usize = self.pos >> 3;
        self.pos += n;
        if (self.pos > self.limit) return 0;
        if (p0 + 4 <= self.buf.len) {
            const w = std.mem.readInt(u32, self.buf[p0..][0..4], .big);
            return (w << @as(u5, @intCast(s))) >> @as(u5, @intCast(32 - n));
        }
        var acc: u32 = 0;
        var i: usize = 0;
        const total_bits: u32 = s + n;
        while (i * 8 < total_bits) : (i += 1) {
            acc = (acc << 8) | self.buf[p0 + i];
        }
        return (acc >> @as(u5, @intCast(i * 8 - total_bits))) & ((@as(u32, 1) << @as(u5, @intCast(n))) - 1);
    }

    pub fn alignByte(self: *BitReader) void {
        self.pos = (self.pos + 7) & ~@as(usize, 7);
    }

    pub fn bytesRemaining(self: *const BitReader) usize {
        const bitrem = if (self.limit > self.pos) self.limit - self.pos else 0;
        return (bitrem + 7) / 8;
    }
};

const testing = std.testing;
const std = @import("std");

test "get_bits basic read" {
    const data = [_]u8{ 0xAB, 0xCD, 0xEF };
    var br = BitReader.init(&data);
    try testing.expectEqual(@as(u32, 0xA), br.getBits(4));
    try testing.expectEqual(@as(u32, 0xBC), br.getBits(8));
    try testing.expectEqual(@as(u32, 0xDE), br.getBits(8));
    try testing.expectEqual(@as(u32, 0xF), br.getBits(4));
    try testing.expectEqual(@as(usize, 24), br.pos);
}

test "get_bits cross-byte and 24-bit" {
    const data = [_]u8{ 0x12, 0x34, 0x56, 0x78, 0x9A };
    var br = BitReader.init(&data);
    try testing.expectEqual(@as(u32, 0x123456), br.getBits(24));
    try testing.expectEqual(@as(u32, 0x789A), br.getBits(16));
}

test "get_bits out of range returns 0" {
    const data = [_]u8{ 0xFF, 0xFF };
    var br = BitReader.init(&data);
    try testing.expectEqual(@as(u32, 0xFFFF), br.getBits(16));
    try testing.expectEqual(@as(u32, 0), br.getBits(1)); // 越界
    try testing.expectEqual(@as(usize, 17), br.pos);
}

test "get_bits unaligned start" {
    const data = [_]u8{ 0xAA, 0xCC, 0xF0 };
    var br = BitReader.init(&data);
    _ = br.getBits(3); // pos=3
    try testing.expectEqual(@as(u32, 0b0101), br.getBits(4)); // 0xAA 低5位后4位
}

/// 逐位参照实现（优化前语义）：越界返回 0 且 pos 照常前进。
fn refGetBits(buf: []const u8, pos: *usize, n: u32) u32 {
    const start = pos.*;
    pos.* += n;
    if (pos.* > buf.len * 8) return 0;
    var v: u32 = 0;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const bit_pos = start + i;
        const bit: u32 = (buf[bit_pos >> 3] >> @intCast(7 - (bit_pos & 7))) & 1;
        v = (v << 1) | bit;
    }
    return v;
}

test "get_bits fast and slow paths match the bitwise reference (random buffer length x start bit x width)" {
    var prng = std.Random.DefaultPrng.init(0x5eed_0451);
    const rnd = prng.random();
    var data: [16]u8 = undefined;
    rnd.bytes(&data);
    for (1..data.len + 1) |len| {
        const buf = data[0..len];
        // 覆盖所有合法起始位（含跨 4 字节窗口与 buf 尾部不足 4 字节的慢路径）
        var start: usize = 0;
        while (start <= buf.len * 8) : (start += 1) {
            for ([_]u32{ 1, 2, 3, 4, 8, 12, 16, 23, 24 }) |n| {
                var p_ref = start;
                var mine = BitReader.init(buf);
                mine.pos = start;
                const got = mine.getBits(n);
                const want = refGetBits(buf, &p_ref, n);
                try testing.expectEqual(want, got);
                try testing.expectEqual(p_ref, mine.pos);
            }
            // 随机连续读取序列：状态（缓存/pos）在多次调用后仍与逐位参照一致
            var mine = BitReader.init(buf);
            mine.pos = start;
            var p_ref = start;
            var k: usize = 0;
            while (k < 24) : (k += 1) {
                const n = rnd.intRangeAtMost(u32, 1, 24);
                try testing.expectEqual(refGetBits(buf, &p_ref, n), mine.getBits(n));
                try testing.expectEqual(p_ref, mine.pos);
            }
        }
    }
}
