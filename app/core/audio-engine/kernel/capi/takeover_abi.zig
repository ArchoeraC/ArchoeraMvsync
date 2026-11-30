// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核
//! C ABI：接管门控（静态位图 + 格式/扩展名判定）。

const std = @import("std");
const probe = @import("../probe.zig");

// ==== 方向③ F5：接管门控（静态位图 + 格式/扩展名判定）====
const takeover = @import("../takeover.zig");

/// 静态接管位图：bit i（i = probe.Format 枚举序）= 该格式是否已接管。
/// C 壳据此在 native open 前跳过「明确未接管」格式的无效尝试。
pub export fn zk_takeover_bitmap() c_ulonglong {
    return @intCast(takeover.bitmap);
}

/// 给定 probe.Format 枚举序 → 1（已接管）/ 0（未接管或越界）。
pub export fn zk_takeover_of_format(fmt: c_int) c_int {
    // 0.17：std.meta.fields 已移除 → @typeInfo 的 SoA 字段
    if (fmt < 0 or fmt >= @as(c_int, @intCast(@typeInfo(probe.Format).@"enum".field_names.len))) return 0;
    const f: probe.Format = @enumFromInt(@as(u8, @intCast(fmt)));
    return if (takeover.ofFormat(f)) 1 else 0;
}

/// 给定扩展名（可带/不带 '.'，大小写不敏感）→ 1/0/-1（见 takeover.Verdict）。
/// 空/未知扩展名返回 -1，让 C 壳保留 try-then-fallback。
pub export fn zk_takeover_of_ext(ext: [*:0]const u8) c_int {
    return @intFromEnum(takeover.ofExt(std.mem.span(ext)));
}
