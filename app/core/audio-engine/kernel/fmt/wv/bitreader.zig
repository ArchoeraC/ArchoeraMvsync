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

pub const BitReader = struct {
    /// 下一个未装载字节的指针（游标与数据切片合并为 ptr/end，热循环少一个常驻寄存器）
    /// allowzero：BlockCtx 经 std.mem.zeroes 初始化时要求可清零指针
    ptr: [*]allowzero const u8,
    /// 数据末尾（不含）
    end: [*]allowzero const u8,
    /// 位缓存：低 `bits_avail` 位为未消费位，下一位在 bit 0（LSB-first）
    cache: u64 = 0,
    /// 缓存中未消费位数（0..64）
    /// 声明为 u32 而非 u8：寄存器里恒为 32 位零扩展值，热路径无需逐次 movzx
    /// （u8 的 8 位运算会使高 24 位成为垃圾，任何 32 位使用都要补一条 movzx）
    bits_avail: u32 = 0,

    pub fn init(data: []const u8) BitReader {
        return .{ .ptr = data.ptr, .end = data.ptr + data.len };
    }

    /// 剩余可读位数（未装载字节 + 缓存内剩余位）
    pub fn remainingBits(self: *const BitReader) usize {
        return (@intFromPtr(self.end) - @intFromPtr(self.ptr)) * 8 + self.bits_avail;
    }

    /// 把 cache 补到接近满（最多 8 字节）；无可用数据且缓存为空 → Corrupt。
    inline fn refill(self: *BitReader) Error!void {
        // 快路径：缓存为空且剩余 ≥8 字节 → 一次 64 位装载（LSB-first 与逐字节等价）
        if (self.bits_avail == 0 and @intFromPtr(self.end) - @intFromPtr(self.ptr) >= 8) {
            self.cache = std.mem.readInt(u64, @as(*const [8]u8, @ptrCast(self.ptr)), .little);
            self.ptr += 8;
            self.bits_avail = 64;
            return;
        }
        while (self.bits_avail <= 56 and @intFromPtr(self.end) - @intFromPtr(self.ptr) >= 8) {
            const word = std.mem.readInt(u64, @as(*const [8]u8, @ptrCast(self.ptr)), .little);
            const add_bytes: u32 = (64 - self.bits_avail) >> 3;
            const mask: u64 = (@as(u64, 1) << @intCast(add_bytes * 8)) - 1;
            self.cache |= (word & mask) << @intCast(self.bits_avail);
            self.ptr += add_bytes;
            self.bits_avail += add_bytes * 8;
        }
        while (self.bits_avail <= 56 and @intFromPtr(self.ptr) < @intFromPtr(self.end)) {
            self.cache |= @as(u64, self.ptr[0]) << @intCast(self.bits_avail);
            self.ptr += 1;
            self.bits_avail += 8;
        }
        if (self.bits_avail == 0) return error.Corrupt;
    }

    /// 读 1 位（LSB-first）
    pub inline fn readBit(self: *BitReader) Error!u1 {
        if (self.bits_avail == 0) try self.refill();
        const v: u1 = @intCast(self.cache & 1);
        self.cache >>= 1;
        self.bits_avail -= 1;
        return v;
    }

    /// 读 n 位（0..=32），LSB-first 组装为无符号整数。
    /// 剩余不足 → error.Corrupt。
    pub inline fn readBits(self: *BitReader, n: u6) Error!u32 {
        if (n > 32) return error.Corrupt;
        if (n == 0) return 0;
        if (self.bits_avail < n) {
            try self.refill();
            if (self.bits_avail < n) return error.Corrupt;
        }
        const mask: u64 = (@as(u64, 1) << n) - 1;
        const out: u32 = @truncate(self.cache & mask);
        self.cache >>= n;
        self.bits_avail -= n;
        return out;
    }

    /// unary：数连续 1 位直到首个 0（0 被消耗）；无 0 时消耗 max 位并返回 max。
    /// stop 位为 0；max 为读取上限（超限即返回 max 且不报错）。
    pub inline fn readUnary0(self: *BitReader, max: u8) Error!u32 {
        const limit: u32 = max;
        // 快路径（max=33 时热路径）：一次 ctz 内命中且跨字节留在缓存内
        if (limit == 33) {
            if (self.bits_avail == 0) try self.refill();
            const avail0: u32 = self.bits_avail;
            const ones0: u32 = @ctz(~self.cache);
            // 两次比较代替 `@min(avail0, 33)`：省掉常量装载 + cmov，
            // 两个比较在正常码流下都极易预测（ones0 远小于 33，且落在缓存内）
            if (ones0 < avail0 and ones0 < 33) {
                const take0: u32 = ones0 + 1;
                self.cache >>= @intCast(take0);
                self.bits_avail -= take0;
                return ones0;
            }
        }
        var count: u32 = 0;
        while (count < limit) {
            if (self.bits_avail == 0) try self.refill();
            const avail: u32 = self.bits_avail;
            const ones: u32 = @ctz(~self.cache);
            const room: u32 = limit - count;
            if (ones < avail and ones < room) {
                const take: u32 = ones + 1;
                if (take == 64) {
                    self.cache = 0;
                } else {
                    self.cache >>= @intCast(take);
                }
                self.bits_avail -= @intCast(take);
                return count + ones;
            }
            const take: u32 = @min(@min(ones, avail), room);
            if (take == 64) {
                self.cache = 0;
            } else {
                self.cache >>= @intCast(take);
            }
            self.bits_avail -= @intCast(take);
            count += take;
        }
        return count;
    }
};

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;

test "wv bitreader: LSB-first bit order + cross-byte reads" {
    // 0x6C = 0b01101100（bit0..7 = 0,0,1,1,0,1,1,0）
    var br = BitReader.init(&.{ 0x6C, 0xB1 });
    try testing.expectEqual(@as(u32, 0b100), try br.readBits(3)); // bit0..2 = 0,0,1
    try testing.expectEqual(@as(u32, 0b01101), try br.readBits(5)); // bit3..7 = 1,0,1,1,0
    // 0xB1 = 0b10110001（bit0..7 = 1,0,0,0,1,1,0,1）→ LSB 组装 = 0xB1 = 177
    try testing.expectEqual(@as(u32, 177), try br.readBits(8));
    try testing.expectEqual(@as(usize, 0), br.remainingBits());
}

test "wv bitreader: readBits out of range -> Corrupt" {
    var br = BitReader.init(&.{ 0xFF, 0xFF });
    _ = try br.readBits(16);
    try testing.expectError(error.Corrupt, br.readBits(1));
    try testing.expectError(error.Corrupt, br.readBits(33));
}

test "wv bitreader: readBit one bit at a time (LSB first)" {
    // 0x1B = 0b00011011 → 位序：1,1,0,1,1,0,0,0
    var br = BitReader.init(&.{0x1B});
    const expect = [_]u1{ 1, 1, 0, 1, 1, 0, 0, 0 };
    for (expect) |e| {
        try testing.expectEqual(e, try br.readBit());
    }
}

test "wv bitreader: readUnary0 (stop=0) semantics" {
    // 0x13 = 0b00010011：LSB 起 1,1,0 → unary = 2；随后 bit3=0 → unary = 0
    var br = BitReader.init(&.{0x13});
    try testing.expectEqual(@as(u32, 2), try br.readUnary0(33));
    try testing.expectEqual(@as(u32, 0), try br.readUnary0(33));
    // 全 1 流：max 内未遇 0 → 消耗 max 位并返回 max
    var br1 = BitReader.init(&.{ 0xFF, 0xFF, 0xFF, 0xFF, 0xFF });
    try testing.expectEqual(@as(u32, 33), try br1.readUnary0(33));
    try testing.expectEqual(@as(usize, 7), br1.remainingBits()); // 40 - 33
}
