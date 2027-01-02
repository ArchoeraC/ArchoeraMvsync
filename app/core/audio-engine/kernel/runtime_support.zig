// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

//! runtime 纯工具 / 裁决原语（自 runtime.zig 拆出）：
//!   - `reclaimBudget`：排空回落裁决（纯函数）；
//!   - `node_pool_cap`：任务节点自由表容量上限（P3 实例内存池）；
//!   - `waitEventTimeout` / `ioSleep`：Master 带超时兜底原语。
//! 本文件不含 Runtime 状态，运行期行为与拆分前逐字节一致。

const std = @import("std");
const Io = std.Io;

/// §5.5 排空回落裁决（纯函数，确定性可测）：给定 `serving`（在役数）、`target`（本波
/// 目标容量）、`keep`（滞后死区上水位）与 `shrink_step`（收步长），返回本事件应回收的
/// worker 数。`serving <= target + keep` → 0（死区内不动作，防「建一个收一个」抖振）；
/// 否则回收 `serving - target` 的盈余，受 `shrink_step` 封顶（0 = 不限）。不做任何簿记，
/// 仅裁决数量——实际标记由 `markOldestIdleLocked` 在锁内完成。
pub fn reclaimBudget(serving: usize, target: usize, keep: usize, shrink_step: usize) usize {
    if (serving <= target + keep) return 0; // 滞后死区
    var over = serving - target;
    if (shrink_step > 0) over = @min(over, shrink_step);
    return over;
}

/// 任务节点自由表容量上限（P3 实例内存池，§8.4.2 #4）。节点仅 ~24B，128 并发下
/// 每路至多 1 个在途节点，512 已含 4× 余量；突发超出者回退 malloc，自由表**不无限驻留**
/// （上限 512×24B ≈ 12KB，进程生命周期内只读复用）。
pub const node_pool_cap: usize = 512;

/// 可注入单调时钟（§6）：默认关闭时使用 `Io.Timestamp.now(.awake)`；
/// 测试可注入虚拟时钟以确定性推进截止时间，不依赖 sleep/重试。
pub const Clock = struct {
    ctx: ?*anyopaque = null,
    now_ns: *const fn (ctx: ?*anyopaque) u64,
};

/// 截止时间饱和加法（§6）：`delta == 0` 表示预算关闭（返回 null）。
pub fn deadlineFrom(now_ns: u64, delta_ns: u64) ?u64 {
    if (delta_ns == 0) return null;
    return now_ns +| delta_ns;
}

/// 取更早期限（null = 无期限）。
pub fn earlierDeadline(a: ?u64, b: ?u64) ?u64 {
    if (a == null) return b;
    if (b == null) return a;
    return @min(a.?, b.?);
}

/// 绝对期限是否到期（§6：`now >= deadline`；null 永不到期）。
pub fn deadlineDue(now_ns: u64, deadline: ?u64) bool {
    const d = deadline orelse return false;
    return now_ns >= d;
}

// ---------------------------------------------------------------------------
// Master 带超时兜底原语（§5.1/§5.2 层2；与 kernel/task.zig `waitEventTimeout` 同型）
// ---------------------------------------------------------------------------

/// 保证可用的带超时等待（Master 空闲兜底 / 低频扫描用；热路径不用）。
/// 事件在超时内被 set → true；超时/虚假唤醒 → false。
pub fn waitEventTimeout(event: *Io.Event, io: Io, timeout_ns: u64) bool {
    const dur = std.Io.Clock.Duration{
        .raw = .{ .nanoseconds = timeout_ns },
        .clock = .awake, // Linux CLOCK_MONOTONIC（单调，不含挂起）
    };
    Io.Event.waitTimeout(event, io, .{ .duration = dur }) catch |e| switch (e) {
        error.Timeout => return false,
        error.Canceled => return false,
    };
    return true;
}

/// 单调时长睡眠（shutdown 有界等待停滞 worker 自退用）。
pub fn ioSleep(io: Io, ns: u64) void {
    const dur = std.Io.Clock.Duration{
        .raw = .{ .nanoseconds = ns },
        .clock = .awake,
    };
    Io.Timeout.sleep(.{ .duration = dur }, io) catch {};
}
