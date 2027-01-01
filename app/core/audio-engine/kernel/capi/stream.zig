// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核
//! C ABI：流式会话 FFI（zk_engine_open*/read/seek/close）与流缓冲预算 ABI。

const std = @import("std");
const err = @import("../error.zig");
const io = @import("../io.zig");
const session = @import("../session.zig");
const khost = @import("../khost.zig");
const net = @import("../net.zig");
const engine = @import("../engine.zig");
const streambuf = @import("../streambuf.zig");
const task = @import("../task.zig");
const convert = @import("../pcm/convert.zig");
const common = @import("common.zig");
const fillErrStatus = common.fillErrStatus;
const fillZkInfoMinimal = common.fillZkInfoMinimal;
const endianOfCodec = common.endianOfCodec;

// ---------------------------------------------------------------------------
// 流式会话 FFI（§6.3 朝播放迁池：句柄常驻、逐块拉取、池内执行、表面同步）
// ---------------------------------------------------------------------------

/// 流式会话句柄（host + 会话壳）
const Stream = struct {
    host: *khost.Host,
    s: *session.Session,
    /// 原生 URL 流的网络句柄（非 URL 源为 null）。仅供 [zk_engine_abort] 解阻塞；
    /// **不拥有生命周期**——所有权在会话 cb_owner，[zk_engine_close] 经
    /// `Session.destroy` 调用 `urlStreamDestroy` 关闭。
    http: ?*net.HttpStream = null,
    /// M4：独立有界暂存（不借用调用方栈缓冲）。Worker 写入这里，调用线程在
    /// 有效结果交付时转换拷出；流关闭时释放。首读时按需分配。
    read_stage: []u8 = &.{},
};

const read_stage_bytes: usize = 65536;

/// 打开流式会话（在池 worker 上 probe+open 一次）。失败返回 NULL 并写 errbuf。
/// F9：先经 `host.streamOpen()` 做 §6.3 max_streams 硬计数——已达上限直接返回 NULL
/// （不改 errbuf；语义等同 InstanceLimit）。此后任一失败路径都会 `streamClose()` 回补；
/// 成功返回的 Stream 持有一个计数，须由 `zk_engine_close` 归还。
/// worker 亲和（1 流 pinned 1 worker）与 ring 直推仍属 C 壳接线期（§6.3），此处为
/// 分块串行会话 + 硬计数簿记。
pub export fn zk_engine_open(
    h: ?*khost.Host,
    path: [*:0]const u8,
    info: ?*engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: usize,
) ?*Stream {
    return zkEngineOpenPrime(h, path, info, errbuf, errbuf_size, false, 0);
}

/// 方案 A：本地路径起播 open+prime（同一 Worker 任务体内完成 open 与首读）。
/// `prime_frames` = 首读请求帧数（0 等价 [zk_engine_open]）。
pub export fn zk_engine_open_prime(
    h: ?*khost.Host,
    path: [*:0]const u8,
    info: ?*engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: usize,
    prime_frames: usize,
) ?*Stream {
    return zkEngineOpenPrime(h, path, info, errbuf, errbuf_size, false, prime_frames);
}

fn zkEngineOpenPrime(
    h: ?*khost.Host,
    path: [*:0]const u8,
    info: ?*engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: usize,
    pinned: bool,
    prime_frames: usize,
) ?*Stream {
    const host = h orelse return null;
    if (!host.streamOpen()) return null; // max_streams 满 → InstanceLimit（errbuf 语义不变）
    const sess = session.Session.create(std.heap.c_allocator, std.mem.span(path)) catch {
        host.streamClose();
        return null;
    };
    sess.prime_request_frames = prime_frames;
    return streamAdopt(host, sess, info, errbuf, errbuf_size, pinned, null);
}

/// AS2：打开**专属 worker（pinned 1:1）**流式会话（契约同 [zk_engine_open]）。
/// 会话所有步骤在该 worker 上串行执行、不进全局队列、不参与回收；无空闲 worker 时
/// 自动回退全局队列模式（行为/可用性不变）。`zk_engine_stream_pinned` 可查询是否命中。
pub export fn zk_engine_open_pinned(
    h: ?*khost.Host,
    path: [*:0]const u8,
    info: ?*engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: usize,
) ?*Stream {
    return zkEngineOpenPrime(h, path, info, errbuf, errbuf_size, true, 0);
}

/// AS2 + 方案 A：pinned 起播 open+prime（无空闲 worker 自动回退全局队列）。
pub export fn zk_engine_open_pinned_prime(
    h: ?*khost.Host,
    path: [*:0]const u8,
    info: ?*engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: usize,
    prime_frames: usize,
) ?*Stream {
    return zkEngineOpenPrime(h, path, info, errbuf, errbuf_size, true, prime_frames);
}

/// 打开**内存源**流式会话（契约同 [zk_engine_open]）；`data` 所有权归调用方，
/// 须覆盖会话生命周期。内存在池 worker 上经 `decoder.openMem` 解码。
pub export fn zk_engine_open_mem(
    h: ?*khost.Host,
    data: [*]const u8,
    len: usize,
    info: ?*engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: usize,
) ?*Stream {
    return zkEngineOpenMemPrime(h, data, len, info, errbuf, errbuf_size, 0);
}

/// 方案 A：驻留内存源起播 open+prime（`prime_frames` = 首读请求帧数；0 等价 [_mem]）。
pub export fn zk_engine_open_mem_prime(
    h: ?*khost.Host,
    data: [*]const u8,
    len: usize,
    info: ?*engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: usize,
    prime_frames: usize,
) ?*Stream {
    return zkEngineOpenMemPrime(h, data, len, info, errbuf, errbuf_size, prime_frames);
}

fn zkEngineOpenMemPrime(
    h: ?*khost.Host,
    data: [*]const u8,
    len: usize,
    info: ?*engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: usize,
    prime_frames: usize,
) ?*Stream {
    const host = h orelse return null;
    if (!host.streamOpen()) return null;
    const sess = session.Session.createMem(std.heap.c_allocator, data[0..len]) catch {
        host.streamClose();
        return null;
    };
    sess.prime_request_frames = prime_frames;
    return streamAdopt(host, sess, info, errbuf, errbuf_size, false, null);
}

/// 打开**宿主回调流**流式会话（契约同 [zk_engine_open]）。`ctx`/回调生命周期归
/// 调用方；内核自持 peek 缓冲，close 时释放（不触碰 ctx）。
pub export fn zk_engine_open_cb(
    h: ?*khost.Host,
    ctx: ?*anyopaque,
    on_read: ?engine.CReadFn,
    on_seek: ?engine.CSeekFn,
    size_hint: c_ulonglong,
    info: ?*engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: usize,
) ?*Stream {
    const host = h orelse return null;
    const c = ctx orelse return null;
    const rd = on_read orelse return null;
    const sk = on_seek orelse return null;
    if (!host.streamOpen()) return null;
    const adapter = std.heap.c_allocator.create(engine.CbAdapter) catch {
        host.streamClose();
        return null;
    };
    adapter.* = .{ .ctx = c, .c_read = rd, .c_seek = sk };
    const sess = session.Session.createCallback(
        std.heap.c_allocator,
        engine.cReaderCallback(adapter, @intCast(size_hint)),
        .{ .ctx = @ptrCast(adapter), .destroy = engine.cAdapterDestroy },
    ) catch {
        std.heap.c_allocator.destroy(adapter);
        host.streamClose();
        return null;
    };
    return streamAdopt(host, sess, info, errbuf, errbuf_size, false, null);
}

/// URL 流源上下文的析构（会话销毁时经 `Session.destroy` 调用；关闭网络连接并释放）。
/// allocator 由会话传入，但 HttpStream 自持 gpa（c_allocator），此处忽略。
fn urlStreamDestroy(ctx: *anyopaque, allocator: std.mem.Allocator) void {
    _ = allocator;
    (@as(*net.HttpStream, @ptrCast(@alignCast(ctx)))).close();
}

/// 打开**EraAudio 原生 HTTP(S)** 流式会话（契约同 [zk_engine_open]）。内核自研
/// 请求/响应解析（net.zig）；URL 仅在本调用内被读取。会话复用回调 seam：ctx 即
/// HttpStream，on_read/on_seek 指向其回调，cb_owner 在会话销毁时关闭网络流。
/// 失败（非 http(s)/连接/TLS/状态码/重定向/格式未接管/OOM）返回 NULL，
/// 调用方可回退 [zk_decoder_open_url]（再回退宿主 验收基准/AVIO）。
pub export fn zk_engine_open_url(
    h: ?*khost.Host,
    url: [*:0]const u8,
    info: ?*engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: usize,
) ?*Stream {
    return engineOpenUrl(h, std.mem.span(url), null, info, errbuf, errbuf_size);
}

/// 同 [zk_engine_open_url]，但附带自定义请求头（`\n`/`\r\n` 分行；空指针 = 无）。
/// 供宿主按源注入 `User-Agent` 等客户端标识。
pub export fn zk_engine_open_url_headers(
    h: ?*khost.Host,
    url: [*:0]const u8,
    headers: ?[*:0]const u8,
    info: ?*engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: usize,
) ?*Stream {
    const hs: ?[]const u8 = if (headers) |p| std.mem.span(p) else null;
    return engineOpenUrl(h, std.mem.span(url), hs, info, errbuf, errbuf_size);
}

fn engineOpenUrl(
    h: ?*khost.Host,
    url: []const u8,
    headers: ?[]const u8,
    info: ?*engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: usize,
) ?*Stream {
    const host = h orelse return null;
    if (!host.streamOpen()) return null; // max_streams 满 → InstanceLimit（errbuf 语义不变）
    const hs = net.HttpStream.openWith(std.heap.c_allocator, url, .{ .headers = headers }) catch |e| {
        host.streamClose();
        engine.fillErrBuf(errbuf, @intCast(errbuf_size), e);
        return null;
    };
    const cb = io.Reader.Callback{
        .ctx = @ptrCast(hs),
        .on_read = net.HttpStream.readCb,
        .on_seek = net.HttpStream.seekCb,
        .size_hint = hs.sizeHint(),
    };
    const sess = session.Session.createCallback(
        std.heap.c_allocator,
        cb,
        .{ .ctx = @ptrCast(hs), .destroy = urlStreamDestroy },
    ) catch {
        hs.close();
        host.streamClose();
        engine.fillErrBuf(errbuf, @intCast(errbuf_size), error.OutOfMemory);
        return null;
    };
    return streamAdopt(host, sess, info, errbuf, errbuf_size, false, hs);
}

/// 中断流式会话（供 stop/SIGTERM 路径）：原生 URL 源置位中断标志并尽力
/// `shutdown` 连接以解除阻塞网络读（best-effort），同时标记会话取消；其它源为
/// 空操作。线程安全：可与池 worker 的解码并发调用；st 为 NULL 时空操作。
pub export fn zk_engine_abort(st: ?*Stream) void {
    const s = st orelse return;
    if (s.http) |h| h.abort(); // 解阻塞网络读（HttpStream 自持连接锁）
    s.s.cancel(); // 标记会话：后续拉块步首观察到 → failed(error.Aborted)
}

/// 会话建成后的公共收尾：挂 Stream 壳 → 池内 start → 等完工 → info/errbuf。
/// `pinned=true`（AS2）先尝试专属 worker 1:1；无空闲 worker 自动回退全局队列模式，
/// 故默认路径/可用性不受影响。失败统一回补 stream 计数并释放会话壳。
fn streamAdopt(
    host: *khost.Host,
    sess: *session.Session,
    info: ?*engine.ZkInfo,
    errbuf: [*]u8,
    errbuf_size: usize,
    pinned: bool,
    http: ?*net.HttpStream,
) ?*Stream {
    const st = std.heap.c_allocator.create(Stream) catch {
        sess.destroy();
        host.streamClose();
        return null;
    };
    st.* = .{ .host = host, .s = sess, .http = http };
    var started = false;
    if (pinned) started = sess.startPinnedPrime(host.rt, sess.prime_request_frames);
    if (!started) started = sess.startPrime(host.rt, sess.prime_request_frames);
    if (!started) {
        sess.destroy();
        std.heap.c_allocator.destroy(st);
        host.streamClose();
        return null;
    }
    task.wait(sess.step);
    if (sess.state != session.SessState.playing) {
        sess.releasePin(host.rt); // AS2：pinned 启动失败时归还专属 worker
        if (info) |zi| {
            zi.* = std.mem.zeroes(engine.ZkInfo);
        }
        fillErrStatus(errbuf, errbuf_size, @backingInt(err.statusOf(sess.step.err orelse error.DecodeFailed)));
        sess.destroy();
        std.heap.c_allocator.destroy(st);
        host.streamClose();
        return null;
    }
    if (info) |zi| fillZkInfoMinimal(zi, sess.info);
    return st;
}

/// 逐步拉块解码到 out（float32 交错，最多 max_frames 帧）。返回 >=0 帧数（0=EOF）；
/// <0 = -ZkStatus。
pub export fn zk_engine_read(
    h: ?*Stream,
    out: [*]f32,
    max_frames: usize,
    out_channels: *c_int,
) isize {
    const st = h orelse return -@as(isize, @backingInt(err.Status.io_error));
    if (st.host.isStopping()) return -@as(isize, @backingInt(err.Status.io_error));
    const sess = st.s;
    if (sess.state != session.SessState.playing or sess.dec == null) {
        return -@as(isize, @backingInt(err.statusOf(sess.step.err orelse error.DecodeFailed)));
    }
    const ch = sess.info.channels;
    out_channels.* = @intCast(ch);
    const bytes_per = @as(usize, sess.info.bits_per_sample) / 8;
    if (ch == 0 or bytes_per == 0) return -@as(isize, @backingInt(err.Status.corrupt));
    const frame_bytes: usize = @as(usize, ch) * bytes_per;

    if (st.read_stage.len == 0) {
        st.read_stage = std.heap.c_allocator.alloc(u8, read_stage_bytes) catch {
            return -@as(isize, @backingInt(err.Status.out_of_memory));
        };
    }
    const raw = st.read_stage;
    // 独立有界暂存：Worker 写入 read_stage；即使任务被撤销/迟到，也不写调用方栈。
    var produced: usize = 0;

    // 方案 A：先消费起播 Prime（已由 open 任务在 Worker 内读好的原始样本）。
    // 取消/失败会话不走 Prime，保持原派发语义（步首 fail-fast → Aborted）。
    // 契约顺序：同一回调内若 Prime 有剩余就保留游标；不足时按原契约补读；
    // 部分成功后的错误按原接口顺序传播（已产出帧 > 0 时优先返回帧数，
    // 终态在后续调用传播——与原实现 n>0 即 break 的顺序一致）。
    var prime_terminal: ?session.PrimeStep = null;
    if (!sess.isCancelled()) {
        while (produced < max_frames and sess.hasPrime()) {
            const room_frames = @min(max_frames - produced, @as(usize, 1 << 20));
            const step = sess.consumePrime(
                out[produced * @as(usize, ch) .. (produced + room_frames) * @as(usize, ch)],
                room_frames,
            );
            if (step.produced > 0) {
                produced += step.produced;
                continue;
            }
            if (step.err != null or step.eof or step.exhausted) {
                prime_terminal = step;
                break;
            }
            break;
        }
    } else {
        sess.dropPrime();
    }
    if (produced >= max_frames) return @intCast(produced);
    if (prime_terminal) |term| {
        if (term.err) |e| {
            sess.state = session.SessState.failed;
            return -@as(isize, @backingInt(err.statusOf(e)));
        }
        if (term.eof) return @intCast(produced);
        // exhausted：继续按原契约派发普通 read 补读
    }

    while (produced < max_frames) {
        const room = raw.len / frame_bytes;
        const chunk = @min(@min(room, max_frames - produced), @as(usize, 4096));
        if (chunk == 0) break;
        if (!sess.read(st.host.rt, raw[0 .. chunk * frame_bytes], chunk)) {
            return -@as(isize, @backingInt(err.Status.io_error));
        }
        task.wait(sess.step);
        if (sess.state != session.SessState.playing) {
            const code = @backingInt(err.statusOf(sess.step.err orelse error.DecodeFailed));
            return -@as(isize, code);
        }
        const n = sess.got_frames;
        if (n == 0) break;
        const samples = n * @as(usize, ch);
        _ = convert.toFloat(
            out[produced * @as(usize, ch) ..][0..samples],
            raw[0 .. n * frame_bytes],
            sess.info.bits_per_sample,
            sess.info.is_float,
            endianOfCodec(sess.info.codec_name),
        );
        produced += n;
        if (n < chunk) break; // EOF
    }
    return @intCast(produced);
}

/// 跳到毫秒位置；0 = 成功，非 0 = ZkStatus。
pub export fn zk_engine_seek_ms(st: ?*Stream, ms: i64) c_int {
    const s = (st orelse return @backingInt(err.Status.io_error));
    if (s.host.isStopping()) return @backingInt(err.Status.io_error);
    const sess = s.s;
    if (sess.state != session.SessState.playing or sess.dec == null) {
        return @backingInt(err.statusOf(sess.step.err orelse error.DecodeFailed));
    }
    if (!sess.seekMs(s.host.rt, ms)) return @backingInt(err.Status.io_error);
    task.wait(sess.step);
    if (sess.state != session.SessState.playing) {
        return @backingInt(err.statusOf(sess.step.err orelse error.DecodeFailed));
    }
    return 0;
}

/// 当前播放位置（毫秒）。
pub export fn zk_engine_position_ms(st: ?*Stream) i64 {
    const s = st orelse return 0;
    if (s.s.hasPrime() and s.s.info.sample_rate > 0) {
        // Prime 未消费完：对外位置 = 下一个待输出样本（decoder 已读 Prime 帧）
        const ps = primeAdjustedSamples(s.s);
        if (ps >= 0) return @intCast(@divTrunc(ps * 1000, @as(i64, s.s.info.sample_rate)));
    }
    if (s.s.dec) |*d| return d.positionMs();
    return 0;
}

/// 当前解码位置（样本，自文件开头计）；-1 = 未提供（调用方不应裁剪）。
pub export fn zk_engine_position_samples(st: ?*Stream) i64 {
    const s = st orelse return -1;
    if (s.s.hasPrime()) return primeAdjustedSamples(s.s);
    if (s.s.dec) |*d| return d.positionSamples();
    return -1;
}

/// 含 Prime 时的样本位置：decoder 已推进到 Prime 尾，对外应回报下一个待输出
/// 样本 = decoder位置 - 尚未消费的 Prime 帧数。
fn primeAdjustedSamples(sess: *session.Session) i64 {
    const d = &(sess.dec orelse return -1);
    const pos = d.positionSamples();
    if (pos < 0) return -1;
    const remaining: i64 = @intCast(sess.prime.frames -| sess.prime.cursor);
    return @max(@as(i64, 0), pos - remaining);
}

/// 本流式会话已提交到池的步骤任务数（open/read/seek/close；open+prime 合并 = 1）。
pub export fn zk_engine_stream_tasks(st: ?*Stream) c_ulonglong {
    const s = st orelse return 0;
    return @intCast(s.s.taskCount());
}

/// AS2：该流式会话是否命中专属 worker（pinned 1:1）；1 = 是，0 = 否/NULL。
/// 供接线层/测试观测「无空闲 worker 时自动回退全局队列」的命中情况。
pub export fn zk_engine_stream_pinned(st: ?*Stream) c_int {
    const s = st orelse return 0;
    return if (s.s.isPinned()) 1 else 0;
}

/// 关闭会话（池内释放实例并 join 收尾）；st 为 NULL 时空操作。
/// F9：归还打开时占用的流计数（`host.streamClose()`），须在销毁 Stream 前调用。
pub export fn zk_engine_close(st: ?*Stream) void {
    const s = st orelse return;
    if (s.host.isStopping()) {
        // 停机后 rt 已不可提交任务：直接释放解码器与会话壳（不再走池任务）
        s.s.dropPrime();
        s.s.releasePin(s.host.rt); // AS2：归还专属 worker（幂等）
        if (s.s.dec) |*d| d.deinit();
        s.s.dec = null;
        s.s.state = .closed;
    } else if (s.s.state == session.SessState.playing or s.s.state == session.SessState.new) {
        if (!s.s.close(s.host.rt)) {
            // 提交失败（队列满/竞态停机）：会话无在途步骤，就地把资源收尾，
            // 不等待一个永远不会 set 的完工事件。
            s.s.dropPrime();
            s.s.releasePin(s.host.rt);
            if (s.s.dec) |*d| d.deinit();
            s.s.dec = null;
            s.s.state = .closed;
        } else {
            task.wait(s.s.step);
            if (s.s.state != .closed) {
                // 关闭步骤已接收但未运行（无执行者/取消/停机）：就地收尾。
                s.s.dropPrime();
                s.s.releasePin(s.host.rt);
                if (s.s.dec) |*d| d.deinit();
                s.s.dec = null;
                s.s.state = .closed;
            }
        }
    } else if (s.s.state == session.SessState.failed or s.s.state == session.SessState.fatal) {
        // 失败/致命会话（如原生 URL 流被 abort）：state 已非 playing，不再派发
        // close 步骤，就地释放解码器与会话壳（否则 deinit 断言 state==closed 会崩）。
        s.s.dropPrime();
        s.s.releasePin(s.host.rt); // AS2：归还专属 worker（幂等）
        if (s.s.dec) |*d| d.deinit();
        s.s.dec = null;
        s.s.state = .closed;
    }
    if (s.read_stage.len > 0) std.heap.c_allocator.free(s.read_stage);
    s.s.deinit(); // Session.deinit 自释放会话壳
    s.host.streamClose(); // 最后一个流关闭时若停机待收尾 → 释放 host/rt
    std.heap.c_allocator.destroy(s);
}

// ---- N4 流式 Reader 缓冲预算 ABI（__KERNEL_STREAM_BUDGET__）----
/// 当前所有 callback Reader peek 缓冲已用字节（N4 预算记账）。
pub export fn zk_stream_mem_used() c_ulonglong {
    return @intCast(streambuf.usedBytes());
}

/// 设置流式缓冲目标预算；0 = 不限（默认）。仅影响之后新分配的缓冲。
pub export fn zk_stream_mem_set_budget(bytes: c_ulonglong) void {
    streambuf.setBudget(@intCast(bytes));
}

/// 设置每路 callback Reader 缓冲目标大小（夹取到 [16 KiB, 64 KiB]）。
pub export fn zk_stream_peek_set_bytes(bytes: c_uint) void {
    streambuf.setPeekBytes(bytes);
}

/// 当前每路 callback Reader 缓冲目标大小（默认 16 KiB）。
pub export fn zk_stream_peek_bytes() c_uint {
    return @intCast(streambuf.peek());
}
