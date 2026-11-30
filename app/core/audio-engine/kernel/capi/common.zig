// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核
//! C ABI 分文件共享底座：跨区块复用的判定/填充辅助（无导出符号）。

const std = @import("std");
const decoder = @import("../decoder.zig");
const engine = @import("../engine.zig");

/// 由 codec_name（如 "pcm_s16be"）推断原生字节序（与 engine.endianOf 同语义）
pub fn endianOfCodec(codec_name: []const u8) std.builtin.Endian {
    if (codec_name.len >= 2 and std.mem.eql(u8, codec_name[codec_name.len - 2 ..], "be")) return .big;
    return .little;
}

/// 最小 ZkInfo 填充（decode_once 用；codec/format 为静态字面量，metadata 置空）
pub fn fillZkInfoMinimal(zi: *engine.ZkInfo, zinfo: decoder.Info) void {
    zi.* = .{
        .sample_rate = @intCast(zinfo.sample_rate),
        .channels = @intCast(zinfo.channels),
        .bits_per_sample = @intCast(zinfo.bits_per_sample),
        .duration_us = zinfo.duration_us,
        .duration_known = switch (zinfo.duration_known) {
            .exact => 0,
            .estimate => 1,
            .unknown => 2,
        },
        .codec_name = zinfo.codec_name.ptr,
        .format_name = zinfo.format_name.ptr,
        .title = null,
        .artist = null,
        .album = null,
        .date = null,
        .genre = null,
        .comment = null,
    };
}

/// 由 decoder.Info 填充 ZkMetaInfo（tags/封面指针指向句柄生命周期内存）
pub fn fillMetaInfo(info: decoder.Info, tags: []engine.ZkTag) engine.ZkMetaInfo {
    const m = info.metadata;
    const cover = if (info.pictures.len > 0) info.pictures[0] else null;
    return .{
        .sample_rate = @intCast(info.sample_rate),
        .channels = @intCast(info.channels),
        .bits_per_sample = @intCast(info.bits_per_sample),
        .duration_us = info.duration_us,
        .duration_known = switch (info.duration_known) {
            .exact => 0,
            .estimate => 1,
            .unknown => 2,
        },
        .codec_name = info.codec_name.ptr,
        .format_name = info.format_name.ptr,
        .profile = if (info.profile) |p| p.ptr else null,
        .title = if (m.title) |s| s.ptr else null,
        .artist = if (m.artist) |s| s.ptr else null,
        .album = if (m.album) |s| s.ptr else null,
        .date = if (m.date) |s| s.ptr else null,
        .genre = if (m.genre) |s| s.ptr else null,
        .comment = if (m.comment) |s| s.ptr else null,
        .tags = if (tags.len > 0) tags.ptr else null,
        .tags_count = @intCast(tags.len),
        .cover_mime = if (cover) |c| (if (c.mime.len > 0) c.mime.ptr else null) else null,
        .cover_mime_len = if (cover) |c| @intCast(c.mime.len) else 0,
        .cover_data = if (cover) |c| (if (c.data.len > 0) c.data.ptr else null) else null,
        .cover_size = if (cover) |c| @intCast(c.data.len) else 0,
    };
}

pub fn fillErrStatus(buf: [*]u8, buf_size: usize, status: c_int) void {
    if (buf_size < 4) return;
    std.mem.writeInt(c_int, @ptrCast(buf[0..4]), status, .little);
}
