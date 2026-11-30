// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核
//! C ABI：元数据快路径 FFI（zk_metadata_*；probe+open，不触发 PCM 解码）。

const std = @import("std");
const err = @import("../error.zig");
const decoder = @import("../decoder.zig");
const engine = @import("../engine.zig");
const common = @import("common.zig");
const fillErrStatus = common.fillErrStatus;
const fillMetaInfo = common.fillMetaInfo;

// ---------------------------------------------------------------------------
// 元数据快路径 FFI（docs/audio-kernel-zig.md §8.4.2①；结构化 C ABI，无 JSON）
// 直接桥接 scanner：probe+open（不触发 PCM 解码），一次性取标量/标签/封面。
// ---------------------------------------------------------------------------

/// metadata 句柄：probe-only 会话或回退解码器（§8.4.2①）+ tags 数组
const MetaHandle = struct {
    opened: decoder.OpenedMeta,
    tags: []engine.ZkTag,
};

/// scanner 依据自身指标（AdaptiveConcurrency/内存）协商的并发提示；
/// 供内核后续 metadata 池/限流使用（当前仅存储与回读，不改变单调用语义）。
var g_meta_concurrency: std.atomic.Value(u32) = std.atomic.Value(u32).init(0);

/// 打开元数据句柄（probe+open，不解码 PCM）。失败返回 null 并写 errbuf 状态码。
pub export fn zk_metadata_open(
    path: [*:0]const u8,
    out: *engine.ZkMetaInfo,
    errbuf: [*]u8,
    errbuf_size: c_int,
) ?*MetaHandle {
    const gpa = std.heap.c_allocator;
    var info: decoder.Info = undefined;
    var opened = engine.openMetadata(std.mem.span(path), &info) catch |e| {
        engine.fillErrBuf(errbuf, errbuf_size, e);
        return null;
    };
    // 本函数返回 ?*MetaHandle（非 error union），errdefer 不会触发；
    // 两条 OOM 失败路径必须显式收尾，否则 probe-only 会话/回退解码器泄漏。
    const src = info.metadata.tags;
    const tags = gpa.alloc(engine.ZkTag, src.len) catch {
        opened.deinit();
        fillErrStatus(errbuf, if (errbuf_size > 0) @intCast(errbuf_size) else 0, @intFromEnum(err.Status.out_of_memory));
        return null;
    };
    for (tags, src) |*zt, t| {
        zt.* = .{
            .key = if (t.key.len > 0) t.key.ptr else null,
            .key_len = @intCast(t.key.len),
            .value = if (t.value.len > 0) t.value.ptr else null,
            .value_len = @intCast(t.value.len),
        };
    }

    const h = gpa.create(MetaHandle) catch {
        gpa.free(tags);
        opened.deinit();
        return null;
    };
    h.* = .{ .opened = opened, .tags = tags };
    out.* = fillMetaInfo(info, tags);
    return h;
}

/// 释放元数据句柄（含 probe-only 会话/回退解码器与 tags 数组）。
pub export fn zk_metadata_close(h: ?*MetaHandle) void {
    const x = h orelse return;
    if (x.tags.len > 0) std.heap.c_allocator.free(x.tags);
    x.opened.deinit();
    std.heap.c_allocator.destroy(x);
}

/// scanner 按自身指标协商并发提示（0 = 未设/自动）。
pub export fn zk_metadata_set_concurrency(n: c_int) void {
    g_meta_concurrency.store(if (n < 0) 0 else @intCast(n), .release);
}

/// 回读当前并发提示（scanner 校验/内核调试用）。
pub export fn zk_metadata_get_concurrency() c_int {
    return @intCast(g_meta_concurrency.load(.acquire));
}
