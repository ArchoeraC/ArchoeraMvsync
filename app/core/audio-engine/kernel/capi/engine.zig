// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核
//! C ABI：常驻内核初始化/停机、池内一次性解码、引擎统计。

const std = @import("std");
const err = @import("../error.zig");
const khost = @import("../khost.zig");
const task = @import("../task.zig");
const engine = @import("../engine.zig");
const decode = @import("decode.zig");
const DecOnce = decode.DecOnce;

/// 初始化常驻内核（Host：池 + 定容任务槽）。返回不透明句柄；失败返回 null。
pub export fn zk_engine_init(min_workers: c_int, max_workers: c_int, cap_tasks: c_int) ?*khost.Host {
    return zkEngineInit(max_streams_default, min_workers, max_workers, cap_tasks);
}

/// 同 zk_engine_init，另指定流式会话并发上限 max_streams（§6.3 硬计数；缺省
/// zk_engine_init 用 khost.Cfg 默认 = 8）。测试/宿主显式约束流并发时用。
pub export fn zk_engine_init_streams(
    min_workers: c_int,
    max_workers: c_int,
    cap_tasks: c_int,
    max_streams: c_int,
) ?*khost.Host {
    return zkEngineInit(@intCast(@max(max_streams, 1)), min_workers, max_workers, cap_tasks);
}

const max_streams_default: u16 = 8;

fn zkEngineInit(max_streams: u16, min_workers: c_int, max_workers: c_int, cap_tasks: c_int) ?*khost.Host {
    if (min_workers < 0 or max_workers < 0 or cap_tasks < 0) return null;
    const cfg = khost.Cfg{
        .min_workers = @intCast(@max(min_workers, 1)),
        .max_workers = @intCast(@max(max_workers, 1)),
        .cap_tasks = @intCast(@max(cap_tasks, 1)),
        .max_streams = max_streams,
    };
    return khost.Host.init(std.heap.c_allocator, cfg) catch null;
}

/// 停机并释放常驻内核；h 为 NULL 时空操作。
pub export fn zk_engine_shutdown(h: ?*khost.Host) void {
    if (h) |x| {
        x.shutdown();
        x.deinit();
    }
}

/// 池内一次性解码到 out（float32 交错，最多 max_frames 帧）。
/// 表面同步：本调用阻塞至完工（内核池并行内部）。返回 >=0 实际帧数（0=EOF）；
/// <0 = -ZkStatus；out_channels 输出实际声道数。调用方保证 out 可容纳
/// max_frames × 最大声道（内核契约 ≤8）。
pub export fn zk_engine_decode_once(
    h: ?*khost.Host,
    path: [*:0]const u8,
    out: [*]f32,
    max_frames: usize,
    out_channels: *c_int,
    info: ?*engine.ZkInfo,
) isize {
    const host = h orelse return -@as(isize, @backingInt(err.Status.io_error));
    const holder = std.heap.c_allocator.create(DecOnce) catch
        return -@as(isize, @backingInt(err.Status.out_of_memory));
    holder.* = .{
        .path = std.mem.span(path),
        .out = out,
        .cap_frames = max_frames,
        .info_out = info,
    };
    if (host.submit(&holder.task) == null) {
        std.heap.c_allocator.destroy(holder);
        return -@as(isize, @backingInt(err.Status.io_error));
    }
    task.wait(&holder.task);
    const frames = holder.frames;
    const outcome = holder.task.outcome;
    const terr = holder.task.err;
    out_channels.* = @intCast(holder.ch);
    std.heap.c_allocator.destroy(holder);
    if (frames == 0 and (outcome == .failed or outcome == .fatal)) {
        return -@as(isize, @backingInt(err.statusOf(terr orelse error.DecodeFailed)));
    }
    return frames;
}

// ---- AS6 可观测聚合 + AS5 取消 ABI（__KERNEL_ENGINE_STATS__）----
/// 与 include/kernel_bridge.h `ZkEngineStats` 逐字段对齐（extern struct 保证 C ABI）。
const CEngineStats = extern struct {
    active: c_ulonglong,
    running: c_ulonglong,
    idle: c_ulonglong,
    pinned: c_ulonglong,
    inflight: c_ulonglong,
    stall_count: c_ulonglong,
    spawn_count: c_ulonglong,
    spawn_failed_count: c_ulonglong,
    stream_count: c_ulonglong,
};

/// M7 试验 A：池是否处于可安全温存（空闲保留）状态；1=可保留，0=不可/NULL。
/// 仅复核内核状态（未停机、无待交付任务/隔离/创建中、无流会话），不改动池。
pub export fn zk_engine_idle_retainable(h: ?*khost.Host) c_int {
    const host = h orelse return 0;
    return if (host.idleRetainable()) 1 else 0;
}

/// M7 试验 A：等待 worker 尾部簿记收敛后判定可温存（无流/无占用槽时在既有
/// idle_cv 上等待 inflight/delivering 归零；否则立即返回 0）。调用方须保证
/// 等待期间无新提交（C 侧持池锁）。
pub export fn zk_engine_wait_idle_retainable(h: ?*khost.Host) c_int {
    const host = h orelse return 0;
    return if (host.waitIdleRetainable()) 1 else 0;
}

/// AS6：聚合内核池计数（runtime.Stats）+ 流式会话数写入 out；h/out 为空时空操作。
pub export fn zk_engine_stats(h: ?*khost.Host, out: ?*CEngineStats) void {
    const host = h orelse return;
    const o = out orelse return;
    const st = host.stats();
    o.* = .{
        .active = @intCast(st.rt.active),
        .running = @intCast(st.rt.running),
        .idle = @intCast(st.rt.idle),
        .pinned = @intCast(st.rt.pinned),
        .inflight = @intCast(st.rt.inflight),
        .stall_count = @intCast(st.rt.stall_count),
        .spawn_count = @intCast(st.rt.spawn_count),
        .spawn_failed_count = @intCast(st.rt.spawn_failed_count),
        .stream_count = @intCast(st.stream_count),
    };
}
