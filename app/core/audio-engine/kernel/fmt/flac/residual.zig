// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: LGPL-2.1-or-later
// EraSync — ArchoeraMvsync 音频内核
//
// ⚠ 衍生作品：移植 / 转录自 FFmpeg（LGPL-2.1-or-later）对应源文件。
// 上游版权归 FFmpeg 作者所有；本文件中移植部分及本项目改动均按
// LGPL-2.1-or-later 分发，逐文件溯源见 audio-engine/THIRD-PARTY-LICENSES.md。

const std = @import("std");
const Error = @import("../../error.zig").Error;
const bitreader = @import("bitreader.zig");

const BitReader = bitreader.BitReader;

/// 常遇 Rice 参数上限：k ≤ 12 走 comptime 特化，更大的 k 保留变量移位通用路径。
const k_specialized_max: u8 = 12;

/// 解码单个 FLAC Rice 码（有符号）。
/// k ∈ 0..30（rice_esc 已在外层排除）。
/// `k_fixed` 非空时 k 在 comptime 固定：尾部位宽/掩码、`k > 0` 分支与
/// `0xFFFFFFFF >> k` 溢出上限都变成常量，消除每样本的变量移位与分支。
inline fn readGolombImpl(br: *BitReader, k: u8, comptime k_fixed: ?u5) Error!i32 {
    // 前缀：i 个 0 后跟 1 停止位（缓存内批量数零；逐样本一致）
    const i: u32 = try br.readUnary1(63);
    if (i > 63) return error.Corrupt; // 恶意长前缀上限
    const kk: u5 = if (k_fixed) |kf| kf else @intCast(k); // k ≤ 30（rice_esc 已排除）
    // k=0 无尾部；k 为 comptime 常量时该分支被直接消除
    const tail: u32 = if (kk == 0) @as(u32, 0) else try br.readBits(kk);
    // 防 (i << k) 溢出 u32（k 固定时上限为 comptime 常量）
    if (i > (@as(u32, 0xFFFFFFFF) >> kk)) return error.Corrupt;
    const value: u32 = tail | (i << kk);
    // 符号折叠（golomb.h）：(v >> 1) ^ -(v & 1)（无符号取补，等价且无分支）
    return @as(i32, @bitCast((value >> 1) ^ (@as(u32, 0) -% (value & 1))));
}

/// 解码单个 FLAC Rice 码（有符号），通用入口（k 运行时变量）。
pub inline fn readGolombFlac(br: *BitReader, k: u8) Error!i32 {
    return readGolombImpl(br, k, null);
}

/// 解码一个 Rice 分区到 `dst`，k 在 comptime 固定。
/// 位缓存常驻局部变量（不逐样本读写 BitReader 字段），仅 refill 时同步；
/// 一元前缀与 K 位尾部的消费/符号折叠合并为一条热路径。
noinline fn decodeRiceFixed(comptime K: u5, br: *BitReader, dst: []i32) Error!void {
    const maskK: u64 = if (K == 0) 0 else (@as(u64, 1) << K) - 1;
    const ku: u8 = @as(u8, K);
    var cache: u64 = br.cache;
    var avail: u8 = @intCast(br.bits_avail);
    // 指针递增遍历目标切片：区间边界只在进入循环时校验一次
    var slot = dst.ptr;
    const end = dst.ptr + dst.len;
    while (slot != end) : (slot += 1) {
        // ---- 一元前缀（stop=1）：数首个 1 之前的 0 ----
        var i: u32 = 0;
        const bits0: u64 = cache & BitReader.MASKS[avail];
        if (bits0 != 0) {
            // 快路径：当前缓存内即遇停止位（avail==0 时掩码为 0，必走慢路径）
            const hb: u32 = 63 - @as(u32, @clz(bits0)); // 首个被读到的 1（最高置位）
            i = @as(u32, avail) - 1 - hb; // ≤ 63
            avail = @intCast(hb); // 消费 0…0 + 停止位，余下 hb 位
        } else {
            // 慢路径：缓存空/全 0，可能跨多次 refill 累加前缀
            i = avail;
            avail = 0;
            while (true) {
                if (i > 63) return error.Corrupt; // 恶意长前缀上限
                br.cache = cache;
                br.bits_avail = @intCast(avail);
                if (try br.fillCacheFast() == 0) return error.Corrupt;
                cache = br.cache;
                avail = @intCast(br.bits_avail);
                const bits: u64 = cache & BitReader.MASKS[avail];
                if (bits != 0) {
                    const hb: u32 = 63 - @as(u32, @clz(bits));
                    i += @as(u32, avail) - 1 - hb;
                    avail = @intCast(hb);
                    if (i > 63) return error.Corrupt;
                    break;
                }
                i += avail;
                avail = 0;
            }
        }
        // i ≤ 63 且 K ≤ 12 → (i << K) 在 u32 内必不溢出，免去逐样本上限检查
        // ---- K 位尾部 ----
        var tail: u32 = 0;
        if (K > 0) {
            if (avail < ku) {
                br.cache = cache;
                br.bits_avail = @intCast(avail);
                try br.fillTo(@as(u7, K));
                cache = br.cache;
                avail = @intCast(br.bits_avail);
            }
            avail -= ku;
            tail = @intCast((cache >> @intCast(avail)) & maskK);
        }
        const value: u32 = tail | (i << K);
        // 符号折叠（golomb.h）：(v >> 1) ^ -(v & 1)
        slot[0] = @bitCast((value >> 1) ^ (@as(u32, 0) -% (value & 1)));
    }
    br.cache = cache;
    br.bits_avail = @intCast(avail);
}

/// 通用分区路径（k > k_specialized_max）：k 为运行时变量。
fn decodeRiceGeneric(br: *BitReader, dst: []i32, k: u8) Error!void {
    for (dst) |*slot| slot.* = try readGolombImpl(br, k, null);
}

/// 解码一帧全部残差到 `out[0..blocksize]`。
/// warm-up 样本由调用方（subframe.zig）先行写入 out[0..pred_order]。
pub fn decodeResiduals(
    br: *BitReader,
    out: []i32,
    pred_order: usize,
    blocksize: usize,
) Error!void {
    const method_type: u2 = @intCast(try br.readBits(2));
    const rice_order: u4 = @intCast(try br.readBits(4));
    if (method_type > 1) return error.Corrupt;

    const partition_count: usize = @as(usize, 1) << rice_order;
    if (blocksize % partition_count != 0) return error.Corrupt;
    const samples = blocksize >> rice_order;
    if (pred_order > samples) return error.Corrupt;

    const rice_bits: u5 = 4 + @as(u5, method_type);
    const rice_esc: u32 = (@as(u32, 1) << rice_bits) - 1;

    // 写入位置连续推进：warm-up 占 out[0..pred_order)，残差从 out[pred_order] 起。
    // 分区 0 写 samples-pred_order 个，其后各分区写 samples 个（flacdec.c）。
    var pos: usize = pred_order;
    var partition: usize = 0;
    while (partition < partition_count) : (partition += 1) {
        const k = try br.readBits(rice_bits);
        const count = if (partition == 0) samples - pred_order else samples;
        // 分区目标切片：pos..pos+count 的边界与下标计算只做一次，
        // 内层改用指针递增写入（与逐样本 out[pos+j] 等价，越界条件一致）
        const dst = out[pos..][0..count];
        if (k == rice_esc) {
            // escape：5 位原始位宽，读 count 个有符号原始值
            const raw_bits: u5 = @intCast(try br.readBits(5));
            for (dst) |*slot| slot.* = try br.readBitsSigned(raw_bits);
        } else {
            // 常见 k ≤ 12 按 comptime 固定移位特化，其余走通用变量路径
            switch (k) {
                inline 0...k_specialized_max => |kv| try decodeRiceFixed(kv, br, dst),
                else => try decodeRiceGeneric(br, dst, @intCast(k)),
            }
        }
        pos += count;
    }
}

// ---------------------------------------------------------------------------
// 测试
// ---------------------------------------------------------------------------

const testing = std.testing;
const io = @import("../../io.zig");

/// 测试用 MSB-first 位写入器（pub 供 subframe.zig 测试复用）
pub const TestBits = struct {
    bytes: std.ArrayList(u8),
    cache: u8 = 0,
    nbits: u8 = 0,

    pub fn init() TestBits {
        return .{ .bytes = .empty };
    }
    pub fn deinit(self: *TestBits) void {
        self.bytes.deinit(testing.allocator);
    }
    pub fn appendBits(self: *TestBits, value: u32, n: u5) !void {
        var i: u6 = 0; // u6：n 最大 32，i 递增到 32 需越出 u5
        while (i < n) : (i += 1) {
            const bit: u1 = @intCast((value >> @intCast(n - 1 - i)) & 1);
            self.cache = (self.cache << 1) | bit;
            self.nbits += 1;
            if (self.nbits == 8) {
                try self.bytes.append(testing.allocator, self.cache);
                self.cache = 0;
                self.nbits = 0;
            }
        }
    }
    /// Rice 编码一个残差：zigzag(u) → q 个 0 + 1 + k 位尾部
    pub fn appendGolomb(self: *TestBits, k: u5, residual: i32) !void {
        const u: u32 = if (residual >= 0)
            @as(u32, @intCast(residual)) * 2
        else
            @as(u32, @intCast(-residual)) * 2 - 1;
        const q = u >> k;
        const tail = u & ((@as(u32, 1) << k) - 1);
        try self.appendBits(0, @intCast(q)); // 前缀 q 个 0
        try self.appendBits(1, 1); // 停止位
        if (k > 0) try self.appendBits(tail, k);
    }
    pub fn padToByte(self: *TestBits) !void {
        while (self.nbits != 0) try self.appendBits(0, 1);
    }
    pub fn toOwnedSlice(self: *TestBits) ![]u8 {
        try self.padToByte();
        return self.bytes.toOwnedSlice(testing.allocator);
    }
};

fn decodeResidualsBytes(bytes: []const u8, pred_order: usize, blocksize: usize) ![]i32 {
    var r = io.Reader.openMem(bytes);
    var br = BitReader.init(&r);
    const out = try testing.allocator.alloc(i32, blocksize);
    errdefer testing.allocator.free(out);
    try decodeResiduals(&br, out, pred_order, blocksize);
    return out;
}

test "residual: k=0 basic decode and sign folding" {
    // 残差 [0,1,-1,2,-2,3,-3,0] → u=[0,2,1,4,3,6,5,0]（k=0：q=u，无尾部）
    var w = TestBits.init();
    defer w.deinit();
    try w.appendBits(0, 2); // method 0
    try w.appendBits(0, 4); // rice_order 0 → 1 分区，samples=8
    try w.appendBits(0, 4); // 分区 k=0
    for ([_]i32{ 0, 1, -1, 2, -2, 3, -3, 0 }) |res| try w.appendGolomb(0, res);
    const bytes = try w.toOwnedSlice();
    defer testing.allocator.free(bytes);

    const out = try decodeResidualsBytes(bytes, 0, 8);
    defer testing.allocator.free(out);
    try testing.expectEqualSlices(i32, &.{ 0, 1, -1, 2, -2, 3, -3, 0 }, out);
}

test "residual: k=1 decode with tail bits" {
    // 残差 [0,1,-1,2] → u=[0,2,1,4]（k=1：q=u>>1）
    var w = TestBits.init();
    defer w.deinit();
    try w.appendBits(0, 2);
    try w.appendBits(0, 4); // samples=4
    try w.appendBits(1, 4); // 分区 k=1
    for ([_]i32{ 0, 1, -1, 2 }) |res| try w.appendGolomb(1, res);
    const bytes = try w.toOwnedSlice();
    defer testing.allocator.free(bytes);

    const out = try decodeResidualsBytes(bytes, 0, 4);
    defer testing.allocator.free(out);
    try testing.expectEqualSlices(i32, &.{ 0, 1, -1, 2 }, out);
}

test "residual: multiple partitions (rice_order=1, one partition per sample group)" {
    // blocksize=8，rice_order=1 → 2 分区 × 4 样本
    var w = TestBits.init();
    defer w.deinit();
    try w.appendBits(0, 2); // method 0
    try w.appendBits(1, 4); // rice_order 1
    try w.appendBits(0, 4); // 分区 0 的 k=0
    for ([_]i32{ 0, 1, -1, 2 }) |res| try w.appendGolomb(0, res);
    try w.appendBits(0, 4); // 分区 1 的 k=0
    for ([_]i32{ 3, -3, 4, -4 }) |res| try w.appendGolomb(0, res);
    const bytes = try w.toOwnedSlice();
    defer testing.allocator.free(bytes);

    const out = try decodeResidualsBytes(bytes, 0, 8);
    defer testing.allocator.free(out);
    try testing.expectEqualSlices(i32, &.{ 0, 1, -1, 2, 3, -3, 4, -4 }, out);
}

test "residual: first partition skips pred_order warm-up samples" {
    // blocksize=8，pred_order=2：warm-up 占 out[0..2)，
    // 分区 0 写 out[2..4)（samples-pred_order=2），分区 1 写 out[4..8)
    var w = TestBits.init();
    defer w.deinit();
    try w.appendBits(0, 2); // method 0
    try w.appendBits(1, 4); // rice_order 1 → 2 分区 × 4
    try w.appendBits(0, 4); // 分区 0 k=0：写 out[2..4)
    for ([_]i32{ 10, 11 }) |res| try w.appendGolomb(0, res);
    try w.appendBits(0, 4); // 分区 1 k=0：写 out[4..8)
    for ([_]i32{ 1, 2, 3, 4 }) |res| try w.appendGolomb(0, res);
    const bytes = try w.toOwnedSlice();
    defer testing.allocator.free(bytes);

    // 真实用法：warm-up 样本由 subframe 先行写入 out[0..pred_order)
    var r = io.Reader.openMem(bytes);
    var br = BitReader.init(&r);
    const out = try testing.allocator.alloc(i32, 8);
    defer testing.allocator.free(out);
    out[0] = 5;
    out[1] = 6;
    try decodeResiduals(&br, out, 2, 8);
    try testing.expectEqualSlices(i32, &.{ 5, 6, 10, 11, 1, 2, 3, 4 }, out);
}

test "residual: escape encoding (raw signed bit width)" {
    // method 0, order 0, k=rice_esc=15，raw_bits=4，4 个 4 位有符号值
    var w = TestBits.init();
    defer w.deinit();
    try w.appendBits(0, 2); // method 0
    try w.appendBits(0, 4); // order 0 → samples=4
    try w.appendBits(15, 4); // k == rice_esc
    try w.appendBits(4, 5); // raw_bits = 4
    for ([_]i32{ -8, 7, -1, 0 }) |v| try w.appendBits(@bitCast(v), 4);
    const bytes = try w.toOwnedSlice();
    defer testing.allocator.free(bytes);

    const out = try decodeResidualsBytes(bytes, 0, 4);
    defer testing.allocator.free(out);
    try testing.expectEqualSlices(i32, &.{ -8, 7, -1, 0 }, out);
}

test "residual: invalid input -> Corrupt" {
    // method_type = 3
    var w1 = TestBits.init();
    defer w1.deinit();
    try w1.appendBits(3, 2);
    const b1 = try w1.toOwnedSlice();
    defer testing.allocator.free(b1);
    try testing.expectError(error.Corrupt, decodeResidualsBytes(b1, 0, 8));

    // blocksize=8, rice_order=2（4 分区）无法整除 → Corrupt
    var w2 = TestBits.init();
    defer w2.deinit();
    try w2.appendBits(0, 2);
    try w2.appendBits(2, 4);
    const b2 = try w2.toOwnedSlice();
    defer testing.allocator.free(b2);
    try testing.expectError(error.Corrupt, decodeResidualsBytes(b2, 0, 8));

    // pred_order > samples（blocksize=8, order=0 → samples=8, pred_order=9）
    var w3 = TestBits.init();
    defer w3.deinit();
    try w3.appendBits(0, 2);
    try w3.appendBits(0, 4);
    const b3 = try w3.toOwnedSlice();
    defer testing.allocator.free(b3);
    try testing.expectError(error.Corrupt, decodeResidualsBytes(b3, 9, 8));

    // 前缀超过 63 个 0（无停止位）→ Corrupt
    var w4 = TestBits.init();
    defer w4.deinit();
    try w4.appendBits(0, 2);
    try w4.appendBits(0, 4);
    try w4.appendBits(0, 4); // 分区 k=0
    try w4.appendBits(0, 16); // 70 个 0，无停止位（触发前缀上限 → Corrupt）
    try w4.appendBits(0, 16);
    try w4.appendBits(0, 16);
    try w4.appendBits(0, 16);
    try w4.appendBits(0, 6);
    const b4 = try w4.toOwnedSlice();
    defer testing.allocator.free(b4);
    try testing.expectError(error.Corrupt, decodeResidualsBytes(b4, 0, 8));
}
