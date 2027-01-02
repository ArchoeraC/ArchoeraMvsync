// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

const t = @import("tables.zig");
const Ctx = @import("ctx.zig").Ctx;

/// 指数解码。exp1 为起始指数值；exponent_strategy 1=D15 2=D25 3=D45；num_groups 组数；
/// dexps[0] 写起始指数，之后按策略解码。返回是否有误（false=成功，对应 C 返回 0）。
pub fn decodeExponents(s: *Ctx, exponent_strategy: u8, num_groups: i32, exp1: i32, dexps: []i8) bool {
    // 组大小判定提到最外层，按 1/2/4 各展开一趟
    const group_size: i32 = @as(i32, exponent_strategy) + @intFromBool(exponent_strategy == t.EXP_D45);

    // 解组与「绝对指数展开」合并成一趟：原实现先把组码解进 dexp[256]i32
    // 临时数组、再整趟回读做累加与展开，这里在解组处直接累加并写 dexps，
    // 省掉临时数组的 n_vals 次 store + n_vals 次 load 与一整趟循环开销。
    // 误差判定顺序由「先读完全部组码再判范围」变为「逐值判范围」：两者都表现为
    // 该帧返回 true 被丢弃，不改变任何输出字节（畸形码流才可能走到）。
    var prevexp: i32 = exp1;
    var j: usize = 0;
    var grp: i32 = 0;
    if (group_size == 4) {
        while (grp < num_groups) : (grp += 1) {
            const expacc = s.gb.readBits(7) catch return true;
            if (expacc >= 125) return true;
            const row = t.ungroup_3_in_7_bits_tab[@as(usize, expacc)];
            inline for (0..3) |k| {
                prevexp += @as(i32, row[k]) - 2;
                if (prevexp > 24 or prevexp < 0) return true;
                const e: i8 = @intCast(prevexp);
                dexps[j] = e;
                dexps[j + 1] = e;
                dexps[j + 2] = e;
                dexps[j + 3] = e;
                j += 4;
            }
        }
    } else if (group_size >= 2) {
        while (grp < num_groups) : (grp += 1) {
            const expacc = s.gb.readBits(7) catch return true;
            if (expacc >= 125) return true;
            const row = t.ungroup_3_in_7_bits_tab[@as(usize, expacc)];
            inline for (0..3) |k| {
                prevexp += @as(i32, row[k]) - 2;
                if (prevexp > 24 or prevexp < 0) return true;
                const e: i8 = @intCast(prevexp);
                dexps[j] = e;
                dexps[j + 1] = e;
                j += 2;
            }
        }
    } else {
        while (grp < num_groups) : (grp += 1) {
            const expacc = s.gb.readBits(7) catch return true;
            if (expacc >= 125) return true;
            const row = t.ungroup_3_in_7_bits_tab[@as(usize, expacc)];
            inline for (0..3) |k| {
                prevexp += @as(i32, row[k]) - 2;
                if (prevexp > 24 or prevexp < 0) return true;
                dexps[j] = @intCast(prevexp);
                j += 1;
            }
        }
    }
    return false;
}

// ---------------------------------------------------------------------------
// 测试（合成位流，与 /tmp/ac3exp_test.c 的 C 参考实现交叉校验）
// ---------------------------------------------------------------------------

const BitReader = @import("../aac/bitreader.zig").BitReader;
const std = @import("std");

test "ac3 exponents: D15 all-equal values" {
    t.initStatic();
    // 3 组 × 7 位 = 21 位组码 62（(2,2,2) → delta 0），exp1=5 → 全部 5
    const buf = [_]u8{ 0x7C, 0xF9, 0xF0 };
    var ctx: Ctx = .{};
    ctx.gb = BitReader.init(&buf);
    var dexps: [10]i8 = undefined;
    dexps[0] = 5;
    try std.testing.expect(!decodeExponents(&ctx, t.EXP_D15, 3, 5, dexps[1..]));
    try std.testing.expectEqualSlices(i8, &[_]i8{ 5, 5, 5, 5, 5, 5, 5, 5, 5, 5 }, &dexps);
    try std.testing.expectEqual(@as(usize, 21), ctx.gb.bit_pos);
}

test "ac3 exponents: D25 all-equal values (2 bins per codeword)" {
    t.initStatic();
    // 2 组 × 7 位组码 62（delta 0），group_size=2，exp1=7 → 1 + 3×2×2 = 13 个 7
    const buf = [_]u8{ 0x7C, 0xF8 };
    var ctx: Ctx = .{};
    ctx.gb = BitReader.init(&buf);
    var dexps: [13]i8 = undefined;
    dexps[0] = 7;
    try std.testing.expect(!decodeExponents(&ctx, t.EXP_D25, 2, 7, dexps[1..]));
    try std.testing.expectEqualSlices(i8, &[_]i8{ 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7 }, &dexps);
    try std.testing.expectEqual(@as(usize, 14), ctx.gb.bit_pos);
}

test "ac3 exponents: D45 all-equal values (4 bins per codeword)" {
    t.initStatic();
    // 1 组 × 7 位组码 62（delta 0），group_size=4，exp1=9 → 1 + 3×4 = 13 个 9
    const buf = [_]u8{ 0x7C };
    var ctx: Ctx = .{};
    ctx.gb = BitReader.init(&buf);
    var dexps: [13]i8 = undefined;
    dexps[0] = 9;
    try std.testing.expect(!decodeExponents(&ctx, t.EXP_D45, 1, 9, dexps[1..]));
    try std.testing.expectEqualSlices(i8, &[_]i8{ 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9 }, &dexps);
    try std.testing.expectEqual(@as(usize, 7), ctx.gb.bit_pos);
}

test "ac3 exponents: D15 accumulates delta increments" {
    t.initStatic();
    // 组码 22=(0,4,2) → delta(-2,+2,0)；组码 83=(3,1,3) → delta(+1,-1,+1)；exp1=8
    // 绝对指数：8 → 6 → 8 → 8 → 9 → 8 → 9
    const buf = [_]u8{ 0x2D, 0x4C };
    var ctx: Ctx = .{};
    ctx.gb = BitReader.init(&buf);
    var dexps: [7]i8 = undefined;
    dexps[0] = 8;
    try std.testing.expect(!decodeExponents(&ctx, t.EXP_D15, 2, 8, dexps[1..]));
    try std.testing.expectEqualSlices(i8, &[_]i8{ 8, 6, 8, 8, 9, 8, 9 }, &dexps);
    try std.testing.expectEqual(@as(usize, 14), ctx.gb.bit_pos);
}

test "ac3 exponents: group code out of range (>=125) -> error" {
    t.initStatic();
    // 组码 125 = 0b1111101，越界 → true
    const buf = [_]u8{ 0xFA };
    var ctx: Ctx = .{};
    ctx.gb = BitReader.init(&buf);
    var dexps: [4]i8 = undefined;
    try std.testing.expect(decodeExponents(&ctx, t.EXP_D15, 1, 5, &dexps));
}

test "ac3 exponents: absolute exponent over limit (>24) -> error" {
    t.initStatic();
    // 组码 100=(4,0,0) → delta +2；exp1=24 → 24+2=26 > 24 → true
    const buf = [_]u8{ 0xC8 };
    var ctx: Ctx = .{};
    ctx.gb = BitReader.init(&buf);
    var dexps: [4]i8 = undefined;
    try std.testing.expect(decodeExponents(&ctx, t.EXP_D15, 1, 24, &dexps));
}

test "ac3 exponents: bit read out of range -> error" {
    t.initStatic();
    // 声称 3 组但仅 2 字节（16 位），第 3 组 readBits(7) 越界 → true
    const buf = [_]u8{ 0x7C, 0xF3 };
    var ctx: Ctx = .{};
    ctx.gb = BitReader.init(&buf);
    var dexps: [10]i8 = undefined;
    try std.testing.expect(decodeExponents(&ctx, t.EXP_D15, 3, 5, &dexps));
}
