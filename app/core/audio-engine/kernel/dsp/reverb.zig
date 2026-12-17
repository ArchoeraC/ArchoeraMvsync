// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

//! 均匀分区卷积混响（docs/audio-convolution-reverb.md §3.2 / §3.3）。
//!
//! 算法：均匀分区 overlap-save + 频域延迟线（FDL）：
//!   - IR 按 B 帧分区，每块补零到 N=2B 预计算 RFFT 频谱（`EraReverbIr`）；
//!   - 输入按 B 帧攒块，每块做一次 RFFT 写入环形 FDL；
//!   - 输出块 = Σ_p IFFT(X_{n-p}·H_p) 的后半段；
//!   - 湿声经 B 帧块延迟输出，干声保持当前帧（旁路逐位不变）。
//!
//! 参数变更（wet / predelay）做短斜坡；IR 切换保持状态干净并淡入。
//! `process` / `flush` 热路径零分配、零加锁。

const std = @import("std");
const fftmod = @import("fft.zig");
const ComplexF32 = fftmod.ComplexF32;
const EraRfft = fftmod.EraRfft;
const Stage = @import("stage.zig").Stage;

pub const era_reverb_default_partition_frames: usize = 512;
pub const era_reverb_min_partition_frames: usize = 64;
pub const era_reverb_max_partition_frames: usize = 2048;
pub const era_reverb_max_predelay_ms: f32 = 500.0;
pub const era_reverb_wet_ramp_ms: f32 = 15.0;

const zero_c = ComplexF32{ .re = 0.0, .im = 0.0 };

/// 预编译不可变 IR（引用计数；跨混响实例/管线共享）。
pub const EraReverbIr = struct {
    allocator: std.mem.Allocator,
    refs: std.atomic.Value(u32),
    sample_rate: u32,
    channels: u8,
    partition_frames: usize,
    fft_len: usize,
    bins: usize,
    partitions: usize,
    frames: usize,
    spectra: []ComplexF32,
};

/// 混响实例状态。
pub const EraReverb = struct {
    allocator: std.mem.Allocator,
    sample_rate: u32,
    channels: u8,
    partition_frames: usize,
    fft_len: usize,
    bins: usize,
    rfft: *EraRfft,

    enabled: bool = false,
    wet_target: f32 = 0.25,
    wet_cur: f32 = 0.0,
    wet_step: f32 = 0.0,

    /// 预延迟（帧，可为小数用于平滑过渡）
    predelay_target_frames: f32 = 0.0,
    predelay_cur_frames: f32 = 0.0,
    predelay_step_frames: f32 = 0.0,
    max_predelay_frames: usize = 0,

    /// 预延迟输入环形缓冲（per-channel interleaved）
    ring: []f32 = &.{},
    ring_cap: usize = 0,
    ring_pos: usize = 0,

    /// 当前绑定 IR（持有引用）
    ir: ?*EraReverbIr = null,

    /// 频域延迟线：容量 fdl_cap × channels × bins
    fdl: []ComplexF32 = &.{},
    fdl_cap: usize = 0,
    acc: []ComplexF32 = &.{},

    time_buf: []f32 = &.{},
    input_acc: []f32 = &.{},
    overlap: []f32 = &.{},
    wet_prev: []f32 = &.{},
    wet_next: []f32 = &.{},

    input_fill: usize = 0,
    block_index: usize = 0,
    flushing: bool = false,
    drained: bool = false,
    tail_remaining: usize = 0,
};

fn validPartition(b: usize) bool {
    return b >= era_reverb_min_partition_frames and
        b <= era_reverb_max_partition_frames and
        (b & (b - 1)) == 0;
}

/// 编译器辅助：清理实例所有缓冲（不释放 struct 本身）。
fn freeBuffers(self: *EraReverb) void {
    const a = self.allocator;
    if (self.ring.len > 0) a.free(self.ring);
    if (self.fdl.len > 0) a.free(self.fdl);
    if (self.acc.len > 0) a.free(self.acc);
    if (self.time_buf.len > 0) a.free(self.time_buf);
    if (self.input_acc.len > 0) a.free(self.input_acc);
    if (self.overlap.len > 0) a.free(self.overlap);
    if (self.wet_prev.len > 0) a.free(self.wet_prev);
    if (self.wet_next.len > 0) a.free(self.wet_next);
}

fn zeroBuffers(self: *EraReverb) void {
    if (self.ring.len > 0) @memset(self.ring, 0.0);
    if (self.fdl.len > 0) @memset(self.fdl, zero_c);
    if (self.acc.len > 0) @memset(self.acc, zero_c);
    if (self.input_acc.len > 0) @memset(self.input_acc, 0.0);
    if (self.overlap.len > 0) @memset(self.overlap, 0.0);
    if (self.wet_prev.len > 0) @memset(self.wet_prev, 0.0);
    if (self.wet_next.len > 0) @memset(self.wet_next, 0.0);
}

fn resetBuffers(self: *EraReverb) void {
    zeroBuffers(self);
    self.ring_pos = 0;
    self.input_fill = 0;
    self.block_index = 0;
    self.flushing = false;
    self.drained = false;
    self.tail_remaining = 0;
}

// ── IR 创建 / 引用计数 ────────────────────────────────────────────────────

/// 创建预编译 IR。`ir` 为 frames×channels 交错 float32；非有限值按 0 清理。
pub fn era_reverb_ir_create(
    allocator: std.mem.Allocator,
    sample_rate: u32,
    channels: u8,
    partition_frames: usize,
    frames: usize,
    ir: []const f32,
) !*EraReverbIr {
    if (sample_rate == 0 or channels == 0 or channels > 64) return error.InvalidArgument;
    if (!validPartition(partition_frames)) return error.InvalidArgument;
    if (frames == 0) return error.InvalidArgument;
    const chn: usize = channels;
    if (frames > std.math.maxInt(usize) / chn) return error.InvalidArgument;
    const need_samples = frames * chn;
    if (ir.len < need_samples) return error.InvalidArgument;

    const fft_len = partition_frames * 2;
    const partitions = (frames + partition_frames - 1) / partition_frames;
    const bins = fft_len / 2 + 1;
    if (partitions > std.math.maxInt(usize) / (chn * bins)) return error.OutOfMemory;

    const self = try allocator.create(EraReverbIr);
    errdefer allocator.destroy(self);
    self.* = .{
        .allocator = allocator,
        .refs = std.atomic.Value(u32).init(1),
        .sample_rate = sample_rate,
        .channels = channels,
        .partition_frames = partition_frames,
        .fft_len = fft_len,
        .bins = bins,
        .partitions = partitions,
        .frames = frames,
        .spectra = &.{},
    };

    self.spectra = try allocator.alloc(ComplexF32, partitions * chn * bins);
    errdefer allocator.free(self.spectra);
    @memset(self.spectra, zero_c);

    const rfft = try fftmod.era_rfft_create(allocator, fft_len);
    defer fftmod.era_rfft_destroy(rfft);
    const time_in = try allocator.alloc(f32, fft_len);
    defer allocator.free(time_in);

    for (0..partitions) |p| {
        for (0..chn) |ch| {
            @memset(time_in, 0.0);
            const base = p * partition_frames;
            const avail = @min(partition_frames, frames - base);
            for (0..avail) |t| {
                var v = ir[((base + t) * chn + ch)];
                if (!std.math.isFinite(v)) v = 0.0;
                time_in[t] = v;
            }
            const dst = ((p * chn + ch) * bins);
            fftmod.era_rfft_forward(rfft, time_in, self.spectra[dst .. dst + bins]);
        }
    }
    return self;
}

pub fn era_reverb_ir_retain(ir: *EraReverbIr) void {
    _ = ir.refs.fetchAdd(1, .monotonic);
}

pub fn era_reverb_ir_release(ir: *EraReverbIr) void {
    if (ir.refs.fetchSub(1, .acq_rel) == 1) {
        const a = ir.allocator;
        if (ir.spectra.len > 0) a.free(ir.spectra);
        a.destroy(ir);
    }
}

pub fn era_reverb_ir_partitions(ir: *const EraReverbIr) usize {
    return ir.partitions;
}

// ── 混响实例 ──────────────────────────────────────────────────────────────

pub fn era_reverb_create(
    allocator: std.mem.Allocator,
    sample_rate: u32,
    channels: u8,
) !*EraReverb {
    if (sample_rate == 0 or channels == 0 or channels > 64) return error.InvalidArgument;

    const B = era_reverb_default_partition_frames;
    const N = B * 2;
    const bins = N / 2 + 1;
    const chn: usize = channels;

    const self = try allocator.create(EraReverb);
    errdefer allocator.destroy(self);

    const rfft = try fftmod.era_rfft_create(allocator, N);
    errdefer fftmod.era_rfft_destroy(rfft);

    const max_predelay: usize = @intFromFloat(@floor(@as(f64, @floatFromInt(sample_rate)) *
        @as(f64, era_reverb_max_predelay_ms) / 1000.0));
    const ring_cap = max_predelay + 2;

    const state = EraReverb{
        .allocator = allocator,
        .sample_rate = sample_rate,
        .channels = channels,
        .partition_frames = B,
        .fft_len = N,
        .bins = bins,
        .rfft = rfft,
        .max_predelay_frames = max_predelay,
        .ring_cap = ring_cap,
    };
    self.* = state;

    self.ring = allocator.alloc(f32, ring_cap * chn) catch |e| {
        freeBuffers(self);
        allocator.destroy(self);
        return e;
    };
    self.acc = allocator.alloc(ComplexF32, chn * bins) catch |e| {
        freeBuffers(self);
        allocator.destroy(self);
        return e;
    };
    self.time_buf = allocator.alloc(f32, N) catch |e| {
        freeBuffers(self);
        allocator.destroy(self);
        return e;
    };
    self.input_acc = allocator.alloc(f32, B * chn) catch |e| {
        freeBuffers(self);
        allocator.destroy(self);
        return e;
    };
    self.overlap = allocator.alloc(f32, B * chn) catch |e| {
        freeBuffers(self);
        allocator.destroy(self);
        return e;
    };
    self.wet_prev = allocator.alloc(f32, B * chn) catch |e| {
        freeBuffers(self);
        allocator.destroy(self);
        return e;
    };
    self.wet_next = allocator.alloc(f32, B * chn) catch |e| {
        freeBuffers(self);
        allocator.destroy(self);
        return e;
    };

    zeroBuffers(self);
    // 默认 wet=0.25 / predelay=20ms；默认禁用。
    self.wet_target = 0.25;
    self.wet_cur = 0.25;
    self.predelay_target_frames = @as(f32, @floatFromInt(sample_rate)) * 20.0 / 1000.0;
    self.predelay_cur_frames = self.predelay_target_frames;
    return self;
}

pub fn era_reverb_destroy(rv: *EraReverb) void {
    if (rv.ir) |ir| {
        era_reverb_ir_release(ir);
        rv.ir = null;
    }
    freeBuffers(rv);
    fftmod.era_rfft_destroy(rv.rfft);
    const a = rv.allocator;
    a.destroy(rv);
}

fn rampSamples(self: *const EraReverb) f32 {
    const n: usize = @max(1, @as(usize, @intFromFloat(@floor(
        @as(f64, @floatFromInt(self.sample_rate)) * @as(f64, era_reverb_wet_ramp_ms) / 1000.0,
    ))));
    return @floatFromInt(n);
}

fn startWetRamp(self: *EraReverb) void {
    const diff = self.wet_target - self.wet_cur;
    if (diff == 0.0) {
        self.wet_step = 0.0;
    } else {
        self.wet_step = diff / rampSamples(self);
    }
}

fn startPredelayRamp(self: *EraReverb) void {
    const diff = self.predelay_target_frames - self.predelay_cur_frames;
    if (diff == 0.0) {
        self.predelay_step_frames = 0.0;
    } else {
        self.predelay_step_frames = diff / rampSamples(self);
    }
}

fn advanceWet(self: *EraReverb) void {
    if (self.wet_step == 0.0) return;
    const next = self.wet_cur + self.wet_step;
    if ((self.wet_step > 0.0 and next >= self.wet_target) or
        (self.wet_step < 0.0 and next <= self.wet_target))
    {
        self.wet_cur = self.wet_target;
        self.wet_step = 0.0;
    } else {
        self.wet_cur = next;
    }
}

fn advancePredelay(self: *EraReverb) void {
    if (self.predelay_step_frames == 0.0) return;
    const next = self.predelay_cur_frames + self.predelay_step_frames;
    if ((self.predelay_step_frames > 0.0 and next >= self.predelay_target_frames) or
        (self.predelay_step_frames < 0.0 and next <= self.predelay_target_frames))
    {
        self.predelay_cur_frames = self.predelay_target_frames;
        self.predelay_step_frames = 0.0;
    } else {
        self.predelay_cur_frames = next;
    }
}

fn isActive(self: *const EraReverb) bool {
    if (!self.enabled or self.ir == null) return false;
    return self.wet_target > 0.0 or self.wet_cur > 0.0;
}

/// 绑定 IR（内部 retain 一份；失败保留原 IR 并返回错误）。
pub fn era_reverb_set_ir(self: *EraReverb, ir: ?*EraReverbIr) !void {
    if (ir) |new_ir| {
        if (new_ir.sample_rate != self.sample_rate or
            new_ir.channels != self.channels or
            new_ir.partition_frames != self.partition_frames) return error.InvalidArgument;
        const chn: usize = self.channels;
        const need = new_ir.partitions * chn * self.bins;
        if (self.fdl.len < need) {
            const new_fdl = try self.allocator.alloc(ComplexF32, need);
            if (self.fdl.len > 0) self.allocator.free(self.fdl);
            self.fdl = new_fdl;
            self.fdl_cap = new_ir.partitions;
        } else {
            self.fdl_cap = @min(self.fdl.len / (chn * self.bins), new_ir.partitions);
        }
        era_reverb_ir_retain(new_ir);
        const old = self.ir;
        self.ir = new_ir;
        if (old) |o| era_reverb_ir_release(o);
    } else {
        const old = self.ir;
        self.ir = null;
        if (old) |o| era_reverb_ir_release(o);
    }
    resetBuffers(self);
    self.wet_cur = 0.0;
    self.wet_step = 0.0;
    self.predelay_cur_frames = self.predelay_target_frames;
    self.predelay_step_frames = 0.0;
    if (self.enabled) startWetRamp(self);
}

pub fn era_reverb_set_enabled(rv: *EraReverb, enabled: bool) void {
    if (enabled == rv.enabled) return;
    rv.enabled = enabled;
    resetBuffers(rv);
    if (enabled) {
        rv.wet_cur = 0.0;
        rv.wet_step = 0.0;
        startWetRamp(rv);
    } else {
        rv.wet_cur = 0.0;
        rv.wet_step = 0.0;
    }
    rv.predelay_cur_frames = rv.predelay_target_frames;
    rv.predelay_step_frames = 0.0;
}

pub fn era_reverb_set_wet(rv: *EraReverb, wet: f32) void {
    if (!std.math.isFinite(wet)) return;
    const v = std.math.clamp(wet, 0.0, 1.0);
    if (rv.enabled) {
        if (v == rv.wet_target) return;
        rv.wet_target = v;
        startWetRamp(rv);
    } else {
        rv.wet_target = v;
        rv.wet_cur = v;
        rv.wet_step = 0.0;
    }
}

pub fn era_reverb_set_predelay_ms(rv: *EraReverb, ms: f32) void {
    if (!std.math.isFinite(ms)) return;
    const clamped = std.math.clamp(ms, 0.0, era_reverb_max_predelay_ms);
    const target = @as(f32, @floatFromInt(rv.sample_rate)) * clamped / 1000.0;
    if (rv.enabled) {
        if (target == rv.predelay_target_frames) return;
        rv.predelay_target_frames = target;
        startPredelayRamp(rv);
    } else {
        rv.predelay_target_frames = target;
        rv.predelay_cur_frames = target;
        rv.predelay_step_frames = 0.0;
    }
}

/// 清空所有延迟线/状态；IR 与参数保留。
pub fn era_reverb_reset(rv: *EraReverb) void {
    resetBuffers(rv);
    rv.wet_cur = 0.0;
    rv.wet_step = 0.0;
    rv.predelay_cur_frames = rv.predelay_target_frames;
    rv.predelay_step_frames = 0.0;
    if (rv.enabled) startWetRamp(rv);
}

fn predelayRead(self: *const EraReverb, ch: usize, pos: usize) f32 {
    const chn: usize = self.channels;
    const d = self.predelay_cur_frames;
    if (d <= 0.0) return self.ring[pos * chn + ch];
    const capf: f32 = @floatFromInt(self.ring_cap);
    var idxf: f32 = @as(f32, @floatFromInt(pos)) - d;
    if (idxf < 0.0) idxf += capf;
    // d < ring_cap 保证单次修正已足够；防御夹取
    if (idxf < 0.0) idxf = 0.0;
    if (idxf >= capf) idxf -= capf;
    const a0: usize = @intFromFloat(@floor(idxf));
    const a1: usize = if (a0 + 1 >= self.ring_cap) 0 else a0 + 1;
    const frac: f32 = idxf - @as(f32, @floatFromInt(a0));
    const a = self.ring[a0 * chn + ch];
    const b = self.ring[a1 * chn + ch];
    return a + (b - a) * frac;
}

fn computeBlock(self: *EraReverb) void {
    const ir = self.ir orelse return;
    const B = self.partition_frames;
    const N = self.fft_len;
    const bins = self.bins;
    const chn: usize = self.channels;
    const P = ir.partitions;
    if (self.fdl.len < P * chn * bins) return;

    const slot = self.block_index % P;

    // 1) 当前块（上一块 + 当前块）每声道 RFFT → FDL 槽位
    for (0..chn) |ch| {
        for (0..B) |t| {
            self.time_buf[t] = self.overlap[t * chn + ch];
            self.time_buf[B + t] = self.input_acc[t * chn + ch];
        }
        const dst = (slot * chn + ch) * bins;
        fftmod.era_rfft_forward(self.rfft, self.time_buf[0..N], self.fdl[dst .. dst + bins]);
    }

    // 2) 频域延迟线乘加 + 每声道一次 IFFT → 后半段 B 帧为湿声块
    for (0..chn) |ch| {
        const acc = self.acc[ch * bins .. (ch + 1) * bins];
        @memset(acc, zero_c);
        for (0..P) |p| {
            const src_slot = (self.block_index + P - p) % P;
            const src_off = (src_slot * chn + ch) * bins;
            const h_off = (p * chn + ch) * bins;
            fftmod.era_complex_mac(
                acc,
                self.fdl[src_off .. src_off + bins],
                ir.spectra[h_off .. h_off + bins],
            );
        }
        fftmod.era_rfft_inverse(self.rfft, acc, self.time_buf[0..N]);
        for (0..B) |t| {
            self.wet_next[t * chn + ch] = self.time_buf[B + t];
        }
    }

    // 3) 推进 overlap 与块号，交换上一块/待用块
    @memcpy(self.overlap, self.input_acc);
    self.block_index += 1;
    const tmp = self.wet_prev;
    self.wet_prev = self.wet_next;
    self.wet_next = tmp;
}

/// 就地处理交错 float32 PCM（frames = 每声道帧数）。
/// 旁路（禁用 / 无 IR / wet 最终为 0 且无残余）逐位不改输入。
pub fn era_reverb_process(rv: *EraReverb, pcm: []f32, frames: usize) void {
    if (frames == 0) return;
    if (!isActive(rv)) return;
    const chn: usize = rv.channels;
    const B = rv.partition_frames;
    const total = frames * chn;
    if (pcm.len < total) return;

    rv.drained = false;

    for (0..frames) |i| {
        const pos = rv.input_fill;
        const p = rv.ring_pos;
        const wet_cur = rv.wet_cur;
        const dry_gain = 1.0 - wet_cur;
        for (0..chn) |ch| {
            const dry = pcm[i * chn + ch];
            rv.ring[p * chn + ch] = dry;
            const conv_in = predelayRead(rv, ch, p);
            rv.input_acc[pos * chn + ch] = conv_in;
            const wet_sig = rv.wet_prev[pos * chn + ch];
            pcm[i * chn + ch] = dry * dry_gain + wet_sig * wet_cur;
        }
        rv.ring_pos += 1;
        if (rv.ring_pos >= rv.ring_cap) rv.ring_pos = 0;
        advanceWet(rv);
        advancePredelay(rv);
        rv.input_fill += 1;
        if (rv.input_fill == B) {
            computeBlock(rv);
            rv.input_fill = 0;
        }
    }
}

/// 尾音总帧数上限（有效 IR 长度 + 预延迟 + 固定块延迟；旁通返回 0）。
pub fn era_reverb_tail_frames(rv: *const EraReverb) usize {
    if (!isActive(rv)) return 0;
    const ir = rv.ir orelse return 0;
    const pd: usize = @intFromFloat(@ceil(@max(rv.predelay_cur_frames, rv.predelay_target_frames)));
    return ir.frames + pd + rv.partition_frames;
}

/// 排空尾音：向 out 写入纯湿声（最多 max_frames 帧/声道），返回实际帧数。
pub fn era_reverb_flush(rv: *EraReverb, out: []f32, max_frames: usize) usize {
    if (max_frames == 0) return 0;
    if (!isActive(rv)) return 0;
    if (rv.drained) return 0;
    const chn: usize = rv.channels;
    if (out.len < max_frames * chn) return 0;

    if (!rv.flushing) {
        const ir = rv.ir orelse return 0;
        const pd: usize = @intFromFloat(@ceil(@max(rv.predelay_cur_frames, rv.predelay_target_frames)));
        rv.tail_remaining = ir.frames + pd + rv.partition_frames;
        rv.flushing = true;
    }

    var written: usize = 0;
    const B = rv.partition_frames;
    while (written < max_frames and rv.tail_remaining > 0) {
        const pos = rv.input_fill;
        const p = rv.ring_pos;
        const wet_cur = rv.wet_cur;
        for (0..chn) |ch| {
            rv.ring[p * chn + ch] = 0.0;
            const conv_in = predelayRead(rv, ch, p);
            rv.input_acc[pos * chn + ch] = conv_in;
            out[written * chn + ch] = rv.wet_prev[pos * chn + ch] * wet_cur;
        }
        rv.ring_pos += 1;
        if (rv.ring_pos >= rv.ring_cap) rv.ring_pos = 0;
        advanceWet(rv);
        advancePredelay(rv);
        rv.input_fill += 1;
        written += 1;
        rv.tail_remaining -= 1;
        if (rv.input_fill == B) {
            computeBlock(rv);
            rv.input_fill = 0;
        }
    }
    if (rv.tail_remaining == 0) {
        rv.flushing = false;
        rv.drained = true;
    }
    return written;
}

// ── Stage 统一接口适配 ────────────────────────────────────────────────────

fn processThunk(ctx: *anyopaque, pcm: []f32, frames: usize) void {
    const rv: *EraReverb = @ptrCast(@alignCast(ctx));
    era_reverb_process(rv, pcm, frames);
}

const vtable = Stage.VTable{ .process = processThunk };

pub fn era_reverb_stage(rv: *EraReverb) Stage {
    return .{ .ctx = @ptrCast(rv), .vtable = &vtable, .channels = rv.channels };
}

// ── 单元测试 ──────────────────────────────────────────────────────────────

fn makeImpulseIr(allocator: std.mem.Allocator, n: usize, channels: u8) ![]f32 {
    const ir = try allocator.alloc(f32, n * channels);
    for (ir, 0..) |*v, i| {
        const t = i / channels;
        const x = @as(f32, @floatFromInt(t));
        // 指数衰减 + 每声道不同频率内容
        const decay = @exp(-x / @as(f32, @floatFromInt(n)) * 4.0);
        const ch: f32 = @floatFromInt(i % channels);
        v.* = decay * @sin(x * (0.13 + 0.07 * ch));
    }
    return ir;
}

fn configureAndWarm(allocator: std.mem.Allocator, rv: *EraReverb, ir: *EraReverbIr, wet: f32, predelay_ms: f32) !void {
    era_reverb_set_wet(rv, wet);
    era_reverb_set_predelay_ms(rv, predelay_ms);
    try era_reverb_set_ir(rv, ir);
    era_reverb_set_enabled(rv, true);
    // 走完 wet 淡入斜坡
    const ramp = @as(usize, @intFromFloat(@floor(
        @as(f64, @floatFromInt(rv.sample_rate)) * @as(f64, era_reverb_wet_ramp_ms) / 1000.0,
    ))) + 4;
    const silence = try allocator.alloc(f32, ramp * @as(usize, rv.channels));
    defer allocator.free(silence);
    @memset(silence, 0.0);
    era_reverb_process(rv, silence, ramp);
}

test "reverb: impulse response equals IR with block delay" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const sr: u32 = 48000;
    const channels: u8 = 2;
    const B = era_reverb_default_partition_frames;
    const ir_frames = 700;
    const ir_pcm = try makeImpulseIr(allocator, ir_frames, channels);
    defer allocator.free(ir_pcm);
    const ir = try era_reverb_ir_create(allocator, sr, channels, B, ir_frames, ir_pcm);
    defer era_reverb_ir_release(ir);

    const rv = try era_reverb_create(allocator, sr, channels);
    defer era_reverb_destroy(rv);
    try configureAndWarm(allocator, rv, ir, 1.0, 0.0);

    const total_frames = B * 4;
    const pcm = try allocator.alloc(f32, total_frames * channels);
    defer allocator.free(pcm);
    @memset(pcm, 0.0);
    // 在第 1 块中间放一个脉冲，位置在斜坡之后
    const impulse_at = B + 37;
    for (0..channels) |ch| pcm[impulse_at * channels + ch] = 1.0;

    era_reverb_process(rv, pcm, total_frames);

    // wet=1, 干声应为 0；脉冲湿声延迟 B 帧后应等于各自声道 IR
    var max_err: f32 = 0.0;
    for (0..ir_frames) |t| {
        const out_t = impulse_at + B + t;
        if (out_t >= total_frames) break;
        for (0..channels) |ch| {
            const expect = ir_pcm[t * channels + ch];
            const got = pcm[out_t * channels + ch];
            max_err = @max(max_err, @abs(expect - got));
        }
    }
    try testing.expect(max_err < 2e-4);
}

test "reverb: arbitrary process chunking matches" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const sr: u32 = 48000;
    const channels: u8 = 2;
    const B = era_reverb_default_partition_frames;
    const ir_frames = 900;
    const ir_pcm = try makeImpulseIr(allocator, ir_frames, channels);
    defer allocator.free(ir_pcm);
    const ir = try era_reverb_ir_create(allocator, sr, channels, B, ir_frames, ir_pcm);
    defer era_reverb_ir_release(ir);

    const total_frames: usize = 5000;
    const chn: usize = channels;
    const input = try allocator.alloc(f32, total_frames * chn);
    defer allocator.free(input);
    var seed: u32 = 0x9E3779B9;
    for (input) |*v| {
        seed = seed *% 1664525 +% 1013904223;
        v.* = @as(f32, @floatFromInt(seed >> 8)) / 8388608.0 - 1.0;
    }

    const chunk_sizes = [_]usize{ 1, 7, 64, 512, 1000 };
    var ref_out: ?[]f32 = null;
    defer if (ref_out) |r| allocator.free(r);

    for (chunk_sizes) |cs| {
        const rv = try era_reverb_create(allocator, sr, channels);
        defer era_reverb_destroy(rv);
        try configureAndWarm(allocator, rv, ir, 0.7, 12.0);

        const out = try allocator.alloc(f32, input.len);
        // 注意 configureAndWarm 消耗了确认斜坡输入但输出长度不参与比较；
        // 这里重新处理整段输入，输出应只取决于输入内容与 chunk 边界无关。
        @memcpy(out, input);
        var off: usize = 0;
        while (off < total_frames) {
            const n = @min(cs, total_frames - off);
            era_reverb_process(rv, out[off * chn .. (off + n) * chn], n);
            off += n;
        }
        if (ref_out == null) {
            ref_out = out;
        } else {
            defer allocator.free(out);
            const r = ref_out.?;
            var max_diff: f32 = 0.0;
            for (r, out) |a, b| max_diff = @max(max_diff, @abs(a - b));
            try testing.expect(max_diff < 1e-4);
        }
    }
}

test "reverb: bypass bitwise and reset matches fresh" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const sr: u32 = 48000;
    const channels: u8 = 2;
    const B = era_reverb_default_partition_frames;
    const ir_pcm = try makeImpulseIr(allocator, 600, channels);
    defer allocator.free(ir_pcm);
    const ir = try era_reverb_ir_create(allocator, sr, channels, B, 600, ir_pcm);
    defer era_reverb_ir_release(ir);

    const n: usize = 3000;
    const chn: usize = channels;
    const a = try allocator.alloc(f32, n * chn);
    const b = try allocator.alloc(f32, n * chn);
    defer allocator.free(a);
    defer allocator.free(b);
    var seed: u32 = 7;
    for (a) |*v| {
        seed = seed *% 1664525 +% 1013904223;
        v.* = @as(f32, @floatFromInt(seed >> 8)) / 8388608.0 - 1.0;
    }
    @memcpy(b, a);

    const rv = try era_reverb_create(allocator, sr, channels);
    defer era_reverb_destroy(rv);
    try era_reverb_set_ir(rv, ir);
    // 未启用
    era_reverb_process(rv, b, n);
    try testing.expectEqualSlices(f32, a, b);

    // 启用但 wet=0
    era_reverb_set_wet(rv, 0.0);
    era_reverb_set_enabled(rv, true);
    era_reverb_process(rv, b, n);
    try testing.expectEqualSlices(f32, a, b);

    // 无 IR 的启用实例旁通
    const rv2 = try era_reverb_create(allocator, sr, channels);
    defer era_reverb_destroy(rv2);
    era_reverb_set_enabled(rv2, true);
    const c = try allocator.dupe(f32, a);
    defer allocator.free(c);
    era_reverb_process(rv2, c, n);
    try testing.expectEqualSlices(f32, a, c);

    // reset 后与新建实例一致
    try configureAndWarm(allocator, rv, ir, 0.8, 5.0);
    const junk = try allocator.alloc(f32, 2000 * chn);
    defer allocator.free(junk);
    @memset(junk, 0.25);
    era_reverb_process(rv, junk, 2000);
    era_reverb_reset(rv);

    // 新建实例按同样参数配置（从干净状态淡入），应与 reset 后输出一致
    const rv_fresh = try era_reverb_create(allocator, sr, channels);
    defer era_reverb_destroy(rv_fresh);
    era_reverb_set_wet(rv_fresh, 0.8);
    era_reverb_set_predelay_ms(rv_fresh, 5.0);
    try era_reverb_set_ir(rv_fresh, ir);
    era_reverb_set_enabled(rv_fresh, true);

    const x1 = try allocator.dupe(f32, a);
    const x2 = try allocator.dupe(f32, a);
    defer allocator.free(x1);
    defer allocator.free(x2);
    era_reverb_process(rv, x1, n);
    era_reverb_process(rv_fresh, x2, n);
    var max_diff: f32 = 0.0;
    for (x1, x2) |u, v| max_diff = @max(max_diff, @abs(u - v));
    try testing.expect(max_diff < 1e-5);
}

test "reverb: flush produces tail and drains" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const sr: u32 = 48000;
    const channels: u8 = 2;
    const B = era_reverb_default_partition_frames;
    const ir_frames = 400;
    const ir_pcm = try makeImpulseIr(allocator, ir_frames, channels);
    defer allocator.free(ir_pcm);
    const ir = try era_reverb_ir_create(allocator, sr, channels, B, ir_frames, ir_pcm);
    defer era_reverb_ir_release(ir);
    const rv = try era_reverb_create(allocator, sr, channels);
    defer era_reverb_destroy(rv);
    try configureAndWarm(allocator, rv, ir, 1.0, 10.0);

    const n = B;
    const pcm = try allocator.alloc(f32, n * channels);
    defer allocator.free(pcm);
    @memset(pcm, 0.0);
    for (0..channels) |ch| pcm[ch] = 1.0;
    era_reverb_process(rv, pcm, n);

    const tail_cap = era_reverb_tail_frames(rv);
    try testing.expect(tail_cap > ir_frames);
    const chn: usize = channels;
    const out = try allocator.alloc(f32, tail_cap * chn + 64 * chn);
    defer allocator.free(out);
    @memset(out, 0.0);
    var total: usize = 0;
    while (true) {
        const chunk: usize = @min(128, tail_cap + 64 - total);
        if (chunk == 0) break;
        const w = era_reverb_flush(rv, out[total * chn .. (total + chunk) * chn], chunk);
        if (w == 0) break;
        total += w;
        if (total > tail_cap + 32) break;
    }
    try testing.expect(total > 0);
    try testing.expect(total <= tail_cap);
    var energy: f64 = 0.0;
    for (out[0 .. total * chn]) |v| energy += @as(f64, v) * @as(f64, v);
    try testing.expect(energy > 1e-4);
    // 已排空
    var scratch: [2 * channels]f32 = undefined;
    try testing.expectEqual(@as(usize, 0), era_reverb_flush(rv, scratch[0..], 2));

    // 旁通 flush 立即 0
    const rv_off = try era_reverb_create(allocator, sr, channels);
    defer era_reverb_destroy(rv_off);
    var out2: [16]f32 = undefined;
    try testing.expectEqual(@as(usize, 0), era_reverb_flush(rv_off, out2[0..], 8));
}

test "reverb: set_ir rejects mismatched sample rate/channels/B" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const ir_pcm = try makeImpulseIr(allocator, 100, 2);
    defer allocator.free(ir_pcm);
    const rv = try era_reverb_create(allocator, 48000, 2);
    defer era_reverb_destroy(rv);

    const ir_rate = try era_reverb_ir_create(allocator, 44100, 2, 512, 100, ir_pcm);
    defer era_reverb_ir_release(ir_rate);
    try testing.expectError(error.InvalidArgument, era_reverb_set_ir(rv, ir_rate));

    const ir_ch = try era_reverb_ir_create(allocator, 48000, 1, 512, 50, ir_pcm[0..50]);
    defer era_reverb_ir_release(ir_ch);
    try testing.expectError(error.InvalidArgument, era_reverb_set_ir(rv, ir_ch));

    const ir_b = try era_reverb_ir_create(allocator, 48000, 2, 256, 100, ir_pcm);
    defer era_reverb_ir_release(ir_b);
    try testing.expectError(error.InvalidArgument, era_reverb_set_ir(rv, ir_b));
}
