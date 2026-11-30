// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核
//! C ABI：一次性解码会话（zk_decoder_*）与日志 sink 注入。

const std = @import("std");
const engine = @import("../engine.zig");
const log = @import("../log.zig");

// ---------------------------------------------------------------------------
// C ABI 桥接（docs/audio-kernel-zig.md §16.1，头契约：include/kernel_bridge.h）
// ---------------------------------------------------------------------------

/// 打开解码器。成功返回 `*engine.Engine`（C 侧 `ZkDecoder`）；
/// 失败返回 null 并写 errbuf（errbuf[0..4] = LE 状态码，其后 NUL 终止诊断消息）。
pub export fn zk_decoder_open(
    path: [*:0]const u8,
    info: *engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: c_int,
) ?*engine.Engine {
    return engine.zkOpen(path, info, errbuf, errbuf_size);
}

/// 从内存字节切片打开解码器（纯内存源，docs/audio-memory-source.md §7）。
/// 契约同 [zk_decoder_open]；`data` 所有权归调用方，须覆盖解码会话生命周期。
pub export fn zk_decoder_open_mem(
    data: [*]const u8,
    len: usize,
    info: *engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: c_int,
) ?*engine.Engine {
    return engine.zkOpenMem(data, len, info, errbuf, errbuf_size);
}

/// 从 C 回调流打开解码器（在线流式源；宿主注入 read/seek，内核零网络栈）。
/// 契约同 [zk_decoder_open]；ctx 与回调生命周期归调用方，须覆盖解码会话。
pub export fn zk_decoder_open_cb(
    ctx: ?*anyopaque,
    on_read: ?engine.CReadFn,
    on_seek: ?engine.CSeekFn,
    size_hint: c_ulonglong,
    info: *engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: c_int,
) ?*engine.Engine {
    const read_fn = on_read orelse {
        engine.fillErrBuf(errbuf, errbuf_size, error.OpenFailed);
        return null;
    };
    const seek_fn = on_seek orelse {
        engine.fillErrBuf(errbuf, errbuf_size, error.OpenFailed);
        return null;
    };
    return engine.zkOpenCallback(ctx, read_fn, seek_fn, @intCast(size_hint), info, errbuf, errbuf_size);
}

/// 从 **EraAudio 原生 HTTP(S)** 打开解码器（在线直链；内核自研请求/响应解析，
/// 不经宿主 验收基准 AVIO）。契约同 [zk_decoder_open]；失败（非 http(s)/连接/
/// TLS/状态码/未接管格式）返回 null 并写 errbuf，C 壳据此回退 AVIO/验收基准。
/// URL 仅在本调用内存活；成功后网络流归 Engine，[zk_decoder_close] 自动关闭。
pub export fn zk_decoder_open_url(
    url: [*:0]const u8,
    info: *engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: c_int,
) ?*engine.Engine {
    return engine.zkOpenUrl(std.mem.span(url), null, info, errbuf, errbuf_size);
}

/// 同 [zk_decoder_open_url]，但附带自定义请求头（`\n`/`\r\n` 分行；空指针 = 无）。
/// 供宿主按源注入 `User-Agent` 等客户端标识。
pub export fn zk_decoder_open_url_headers(
    url: [*:0]const u8,
    headers: ?[*:0]const u8,
    info: *engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: c_int,
) ?*engine.Engine {
    const h: ?[]const u8 = if (headers) |p| std.mem.span(p) else null;
    return engine.zkOpenUrl(std.mem.span(url), h, info, errbuf, errbuf_size);
}

/// 解码最多 max_frames 帧 float32 交错到 out。
/// 返回 >=0 帧数（0 = EOF）；错误返回负值（-err.Status，见 include/kernel_bridge.h）。
pub export fn zk_decoder_read(
    d: *engine.Engine,
    out: [*]f32,
    max_frames: usize,
    out_channels: *c_int,
) isize {
    return engine.zkRead(d, out, max_frames, out_channels);
}

/// 跳转毫秒位置；0 = 成功，非 0 = 稳定状态码。
pub export fn zk_decoder_seek_ms(d: *engine.Engine, ms: i64) c_int {
    return engine.zkSeekMs(d, ms);
}

/// 当前播放位置（毫秒，自文件开头计）。
pub export fn zk_decoder_position_ms(d: *engine.Engine) i64 {
    return engine.zkPositionMs(d);
}

/// 当前解码位置（样本，自文件开头计）；-1 = 未提供（调用方不应裁剪）。
pub export fn zk_decoder_position_samples(d: *engine.Engine) i64 {
    return engine.zkPositionSamples(d);
}

/// 释放解码会话（含底层文件句柄与全部缓冲）；d 为 NULL 时为空操作（头契约）。
pub export fn zk_decoder_close(d: ?*engine.Engine) void {
    if (d) |e| engine.zkClose(e);
}

/// 中断解码：仅对 EraAudio 原生 HTTP(S) 源有效（置位 + 尽力 shutdown 连接以
/// 解除阻塞读）；其它源为空操作。d 为 NULL 时为空操作。
pub export fn zk_decoder_abort(d: ?*engine.Engine) void {
    if (d) |e| engine.zkAbort(e);
}

/// 注入统一日志 sink（宿主 C 壳把 libarchoera_log 的 archoera_log_write 指针传来；
/// fn=NULL 注销回退 std.debug.print）。头契约见 include/kernel_bridge.h。
pub export fn zk_set_log_sink(fn_ptr: ?log.Sink, min_level: c_int) void {
    log.setSink(fn_ptr, min_level);
}
