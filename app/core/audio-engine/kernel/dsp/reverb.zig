// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核

//! 分区卷积混响（docs/audio-convolution-reverb.md §3.2 / §3.3 / §8）。
//!
//! 算法：分区 overlap-save + 频域延迟线（FDL）：
//!   - 统一 IR 预编译为多组分区频谱（`EraReverbIr`），SoA（re/im 分离）布局；
//!   - 输入按分区块做 RFFT 写入环形 FDL，输出 = Σ_p IFFT(X_{n-p}·H_p) 后半段；
//!   - 立体声（2 声道）把 L/R 打包进一次复 FFT（正/逆变换次数减半）；
//!   - 频域乘加走 `@Vector` 显式向量化（`era_complex_mac_soa`）；
//!   - 质量档位（运行时可选，见 `ReverbQuality`）：
//!       * `eco`：均匀 1024 帧分区（约 21 ms 延迟 @48k，CPU 最低）；
//!       * `balanced`（默认）：均匀 512 帧分区（约 11 ms）；
//!       * `low_latency`：非均匀分区——首 512 帧 IR 拆成 4 个 128 帧短分区，
//!         其后 512 帧长分区（延迟约 3 ms @48k，CPU 略高）。
//!   - 参数变更（wet / predelay）做短斜坡；IR 切换保持状态干净并淡入。
//!   - `process` / `flush` 热路径零分配、零加锁、旁路逐位不变。

const std = @import("std");
const fftmod = @import("fft.zig");
const ComplexF32 = fftmod.ComplexF32;
const EraRfft = fftmod.EraRfft;
const Stage = @import("stage.zig").Stage;

/// 质量档位（与 C 侧 `ZK_REVERB_QUALITY_*` 数值一致）。
pub const era_reverb_quality_eco: u8 = 0;
pub const era_reverb_quality_balanced: u8 = 1;
pub const era_reverb_quality_low_latency: u8 = 2;
const quality_invalid: u8 = 0xFF;

pub const era_reverb_default_partition_frames: usize = 512;
pub const era_reverb_min_partition_frames: usize = 64;
pub const era_reverb_max_partition_frames: usize = 2048;
pub const era_reverb_max_predelay_ms: f32 = 500.0;
pub const era_reverb_wet_ramp_ms: f32 = 15.0;

/// 低延迟档：首段短分区长度与尾部对齐偏移（必须为短分区的整数倍，
/// 同时是尾部分区长度的整数倍以对齐延迟）。
const low_latency_head_block: usize = 128;
const low_latency_head_span: usize = 512;
const low_latency_tail_block: usize = 512;

const zero_c = ComplexF32{ .re = 0.0, .im = 0.0 };

const Profile = struct {
    quality: u8,
    head_block: usize,
    tail_block: usize, // 0 = 无尾部分组（均匀分区）
    tail_offset: usize,
};

fn profileFor(quality: u8) ?Profile {
    return switch (quality) {
        era_reverb_quality_eco => .{
            .quality = quality,
            .head_block = 1024,
            .tail_block = 0,
            .tail_offset = 0,
        },
        era_reverb_quality_balanced => .{
            .quality = quality,
            .head_block = 512,
            .tail_block = 0,
            .tail_offset = 0,
        },
        era_reverb_quality_low_latency => .{
            .quality = quality,
            .head_block = low_latency_head_block,
            .tail_block = low_latency_tail_block,
            .tail_offset = low_latency_head_span,
        },
        else => null,
    };
}

/// IR 分区方案（创建时由质量档位 + 帧数决定；混响实例与 IR 必须一致）。
const IrPlan = struct {
    quality: u8,
    latency: usize,
    head_block: usize,
    head_parts: usize,
    tail_block: usize,
    tail_parts: usize,
    tail_offset: usize,
};

fn planForProfile(p: Profile, frames: usize) IrPlan {
    var head_parts: usize = 0;
    var tail_parts: usize = 0;
    if (p.tail_block == 0) {
        head_parts = (frames + p.head_block - 1) / p.head_block;
        if (head_parts == 0) head_parts = 1;
    } else {
        const head_frames = @min(frames, p.tail_offset);
        head_parts = (head_frames + p.head_block - 1) / p.head_block;
        if (head_parts == 0) head_parts = 1;
        if (frames > p.tail_offset) {
            tail_parts = (frames - p.tail_offset + p.tail_block - 1) / p.tail_block;
        }
    }
    return .{
        .quality = p.quality,
        .latency = p.head_block,
        .head_block = p.head_block,
        .head_parts = head_parts,
        .tail_block = p.tail_block,
        .tail_parts = tail_parts,
        .tail_offset = p.tail_offset,
    };
}

fn planLegacy(partition_frames: usize, frames: usize) IrPlan {
    const parts = @max(1, (frames + partition_frames - 1) / partition_frames);
    const q: u8 = switch (partition_frames) {
        1024 => era_reverb_quality_eco,
        512 => era_reverb_quality_balanced,
        else => quality_invalid,
    };
    return .{
        .quality = q,
        .latency = partition_frames,
        .head_block = partition_frames,
        .head_parts = parts,
        .tail_block = 0,
        .tail_parts = 0,
        .tail_offset = 0,
    };
}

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
    plan: IrPlan,
    head_spec_re: []f32,
    head_spec_im: []f32,
    tail_spec_re: []f32,
    tail_spec_im: []f32,
};

const Group = struct {
    block: usize = 0,
    bins: usize = 0,
    partitions: usize = 0,
    rfft: ?*EraRfft = null,
    fdl_re: []f32 = &.{},
    fdl_im: []f32 = &.{},
    fdl_cap: usize = 0,
    input_acc: []f32 = &.{},
    overlap: []f32 = &.{},
    wet_prev: []f32 = &.{},
    wet_next: []f32 = &.{},
    time_buf: []f32 = &.{},
    acc_re: []f32 = &.{},
    acc_im: []f32 = &.{},
    input_fill: usize = 0,
    block_index: usize = 0,
};

/// 混响实例状态。
pub const EraReverb = struct {
    allocator: std.mem.Allocator,
    sample_rate: u32,
    channels: u8,
    quality: u8,
    latency: usize,
    has_tail: bool,
    tail_offset: usize,
    partition_frames: usize,
    fft_len: usize,
    bins: usize,

    head: Group = .{},
    tail: Group = .{},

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

    flushing: bool = false,
    drained: bool = false,
    tail_remaining: usize = 0,
};

fn validPartition(b: usize) bool {
    return b >= era_reverb_min_partition_frames and
        b <= era_reverb_max_partition_frames and
        (b & (b - 1)) == 0;
}

fn freeGroup(a: std.mem.Allocator, g: *Group) void {
    if (g.rfft) |r| fftmod.era_rfft_destroy(r);
    g.rfft = null;
    if (g.fdl_re.len > 0) a.free(g.fdl_re);
    if (g.fdl_im.len > 0) a.free(g.fdl_im);
    if (g.input_acc.len > 0) a.free(g.input_acc);
    if (g.overlap.len > 0) a.free(g.overlap);
    if (g.wet_prev.len > 0) a.free(g.wet_prev);
    if (g.wet_next.len > 0) a.free(g.wet_next);
    if (g.time_buf.len > 0) a.free(g.time_buf);
    if (g.acc_re.len > 0) a.free(g.acc_re);
    if (g.acc_im.len > 0) a.free(g.acc_im);
    g.* = .{};
}

fn zeroGroup(g: *Group) void {
    if (g.fdl_re.len > 0) @memset(g.fdl_re, 0.0);
    if (g.fdl_im.len > 0) @memset(g.fdl_im, 0.0);
    if (g.input_acc.len > 0) @memset(g.input_acc, 0.0);
    if (g.overlap.len > 0) @memset(g.overlap, 0.0);
    if (g.wet_prev.len > 0) @memset(g.wet_prev, 0.0);
    if (g.wet_next.len > 0) @memset(g.wet_next, 0.0);
    if (g.acc_re.len > 0) @memset(g.acc_re, 0.0);
    if (g.acc_im.len > 0) @memset(g.acc_im, 0.0);
}

fn zeroTailWet(g: *Group) void {
    if (g.wet_prev.len > 0) @memset(g.wet_prev, 0.0);
    if (g.wet_next.len > 0) @memset(g.wet_next, 0.0);
}

fn initGroup(a: std.mem.Allocator, g: *Group, block: usize, chn: usize) !void {
    const fft_len = block * 2;
    const bins = block + 1;
    const pack: usize = if (chn == 2) 2 else 1;
    g.* = .{ .block = block, .bins = bins };
    errdefer freeGroup(a, g);
    g.rfft = try fftmod.era_rfft_create(a, fft_len);
    g.input_acc = try a.alloc(f32, block * chn);
    g.overlap = try a.alloc(f32, block * chn);
    g.wet_prev = try a.alloc(f32, block * chn);
    g.wet_next = try a.alloc(f32, block * chn);
    g.time_buf = try a.alloc(f32, fft_len * pack);
    g.acc_re = try a.alloc(f32, bins * chn);
    g.acc_im = try a.alloc(f32, bins * chn);
    zeroGroup(g);
}

fn ensureFdl(a: std.mem.Allocator, g: *Group, chn: usize, bins: usize, partitions: usize) !void {
    if (partitions == 0) return;
    const need = partitions * chn * bins;
    if (g.fdl_re.len >= need) return;
    const nr = try a.alloc(f32, need);
    errdefer a.free(nr);
    const ni = try a.alloc(f32, need);
    if (g.fdl_re.len > 0) a.free(g.fdl_re);
    if (g.fdl_im.len > 0) a.free(g.fdl_im);
    g.fdl_re = nr;
    g.fdl_im = ni;
    g.fdl_cap = need;
    @memset(g.fdl_re, 0.0);
    @memset(g.fdl_im, 0.0);
}

/// 编译器辅助：清理实例所有缓冲（不释放 struct 本身）。
fn freeBuffers(self: *EraReverb) void {
    const a = self.allocator;
    if (self.ring.len > 0) a.free(self.ring);
    freeGroup(a, &self.head);
    freeGroup(a, &self.tail);
}

fn zeroBuffers(self: *EraReverb) void {
    if (self.ring.len > 0) @memset(self.ring, 0.0);
    zeroGroup(&self.head);
    if (self.has_tail) zeroGroup(&self.tail);
}

fn resetBuffers(self: *EraReverb) void {
    zeroBuffers(self);
    self.ring_pos = 0;
    self.head.input_fill = 0;
    self.head.block_index = 0;
    if (self.has_tail) {
        self.tail.input_fill = 0;
        self.tail.block_index = 0;
    }
    self.flushing = false;
    self.drained = false;
    self.tail_remaining = 0;
}

// ── IR 创建 / 引用计数 ────────────────────────────────────────────────────

fn irCreateInternal(
    allocator: std.mem.Allocator,
    sample_rate: u32,
    channels: u8,
    plan: IrPlan,
    frames: usize,
    ir: []const f32,
) !*EraReverbIr {
    if (sample_rate == 0 or channels == 0 or channels > 64) return error.InvalidArgument;
    if (frames == 0) return error.InvalidArgument;
    if (plan.head_block < era_reverb_min_partition_frames or
        plan.head_block > era_reverb_max_partition_frames) return error.InvalidArgument;
    const chn: usize = channels;
    if (frames > std.math.maxInt(usize) / chn) return error.InvalidArgument;
    if (ir.len < frames * chn) return error.InvalidArgument;

    const head_bins = plan.head_block + 1;
    const head_fft = plan.head_block * 2;
    const tail_bins: usize = if (plan.tail_parts > 0) plan.tail_block + 1 else 0;

    const head_count = plan.head_parts * chn * head_bins;
    const tail_count = plan.tail_parts * chn * tail_bins;

    const self = try allocator.create(EraReverbIr);
    errdefer allocator.destroy(self);
    self.* = .{
        .allocator = allocator,
        .refs = std.atomic.Value(u32).init(1),
        .sample_rate = sample_rate,
        .channels = channels,
        .partition_frames = plan.head_block,
        .fft_len = head_fft,
        .bins = head_bins,
        .partitions = plan.head_parts + plan.tail_parts,
        .frames = frames,
        .plan = plan,
        .head_spec_re = &.{},
        .head_spec_im = &.{},
        .tail_spec_re = &.{},
        .tail_spec_im = &.{},
    };

    self.head_spec_re = try allocator.alloc(f32, head_count);
    errdefer allocator.free(self.head_spec_re);
    self.head_spec_im = try allocator.alloc(f32, head_count);
    errdefer allocator.free(self.head_spec_im);
    @memset(self.head_spec_re, 0.0);
    @memset(self.head_spec_im, 0.0);
    if (tail_count > 0) {
        self.tail_spec_re = try allocator.alloc(f32, tail_count);
        errdefer allocator.free(self.tail_spec_re);
        self.tail_spec_im = try allocator.alloc(f32, tail_count);
        errdefer allocator.free(self.tail_spec_im);
        @memset(self.tail_spec_re, 0.0);
        @memset(self.tail_spec_im, 0.0);
    }

    // 头部分组：偏移 0 起，块大小 head_block
    try buildGroupSpectra(allocator, sample_rate, chn, plan.head_block, plan.head_parts,
        0, frames, ir, self.head_spec_re, self.head_spec_im);
    // 尾部分组（仅非均匀）：偏移 tail_offset 起，块大小 tail_block
    if (plan.tail_parts > 0) {
        try buildGroupSpectra(allocator, sample_rate, chn, plan.tail_block, plan.tail_parts,
            plan.tail_offset, frames, ir, self.tail_spec_re, self.tail_spec_im);
    }
    return self;
}

fn buildGroupSpectra(
    allocator: std.mem.Allocator,
    sample_rate: u32,
    chn: usize,
    block: usize,
    partitions: usize,
    offset: usize,
    frames: usize,
    ir: []const f32,
    spec_re: []f32,
    spec_im: []f32,
) !void {
    _ = sample_rate;
    const fft_len = block * 2;
    const bins = block + 1;
    const rfft = try fftmod.era_rfft_create(allocator, fft_len);
    defer fftmod.era_rfft_destroy(rfft);
    const tmp_a = try allocator.alloc(f32, fft_len);
    defer allocator.free(tmp_a);
    var tmp_b_storage: ?[]f32 = null;
    defer if (tmp_b_storage) |b| allocator.free(b);
    if (chn == 2) tmp_b_storage = try allocator.alloc(f32, fft_len);
    const tmp_b: []f32 = tmp_b_storage orelse &.{};

    for (0..partitions) |p| {
        @memset(tmp_a, 0.0);
        if (chn == 2) @memset(tmp_b, 0.0);
        const base = offset + p * block;
        const avail = if (base >= frames) 0 else @min(block, frames - base);
        if (chn == 2) {
            for (0..avail) |t| {
                var vl = ir[(base + t) * 2];
                var vr = ir[(base + t) * 2 + 1];
                if (!std.math.isFinite(vl)) vl = 0.0;
                if (!std.math.isFinite(vr)) vr = 0.0;
                tmp_a[t] = vl;
                tmp_b[t] = vr;
            }
            const off_l = (p * 2) * bins;
            const off_r = (p * 2 + 1) * bins;
            fftmod.era_rfft_forward_pair_soa(
                rfft,
                tmp_a,
                tmp_b,
                spec_re[off_l .. off_l + bins],
                spec_im[off_l .. off_l + bins],
                spec_re[off_r .. off_r + bins],
                spec_im[off_r .. off_r + bins],
            );
        } else {
            for (0..chn) |ch| {
                @memset(tmp_a, 0.0);
                for (0..avail) |t| {
                    var v = ir[(base + t) * chn + ch];
                    if (!std.math.isFinite(v)) v = 0.0;
                    tmp_a[t] = v;
                }
                const dst = (p * chn + ch) * bins;
                fftmod.era_rfft_forward_soa(
                    rfft,
                    tmp_a,
                    spec_re[dst .. dst + bins],
                    spec_im[dst .. dst + bins],
                );
            }
        }
    }
}

/// 创建预编译 IR（旧接口：统一分区；仅 512/1024 可绑定到内置档位）。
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
    return irCreateInternal(allocator, sample_rate, channels,
        planLegacy(partition_frames, frames), frames, ir);
}

/// 创建指定质量档位（分区方案）的预编译 IR。
pub fn era_reverb_ir_create_quality(
    allocator: std.mem.Allocator,
    sample_rate: u32,
    channels: u8,
    quality: u8,
    frames: usize,
    ir: []const f32,
) !*EraReverbIr {
    const prof = profileFor(quality) orelse return error.InvalidArgument;
    if (frames == 0) return error.InvalidArgument;
    return irCreateInternal(allocator, sample_rate, channels,
        planForProfile(prof, frames), frames, ir);
}

pub fn era_reverb_ir_retain(ir: *EraReverbIr) void {
    _ = ir.refs.fetchAdd(1, .monotonic);
}

pub fn era_reverb_ir_release(ir: *EraReverbIr) void {
    if (ir.refs.fetchSub(1, .acq_rel) == 1) {
        const a = ir.allocator;
        if (ir.head_spec_re.len > 0) a.free(ir.head_spec_re);
        if (ir.head_spec_im.len > 0) a.free(ir.head_spec_im);
        if (ir.tail_spec_re.len > 0) a.free(ir.tail_spec_re);
        if (ir.tail_spec_im.len > 0) a.free(ir.tail_spec_im);
        a.destroy(ir);
    }
}

pub fn era_reverb_ir_partitions(ir: *const EraReverbIr) usize {
    return ir.partitions;
}

pub fn era_reverb_ir_quality(ir: *const EraReverbIr) u8 {
    return ir.plan.quality;
}

pub fn era_reverb_ir_latency(ir: *const EraReverbIr) usize {
    return ir.plan.latency;
}

// ── 混响实例 ──────────────────────────────────────────────────────────────

pub fn era_reverb_create_quality(
    allocator: std.mem.Allocator,
    sample_rate: u32,
    channels: u8,
    quality: u8,
) !*EraReverb {
    if (sample_rate == 0 or channels == 0 or channels > 64) return error.InvalidArgument;
    const prof = profileFor(quality) orelse return error.InvalidArgument;
    const chn: usize = channels;

    const self = try allocator.create(EraReverb);
    errdefer allocator.destroy(self);

    const max_predelay: usize = @intFromFloat(@floor(@as(f64, @floatFromInt(sample_rate)) *
        @as(f64, era_reverb_max_predelay_ms) / 1000.0));
    const ring_cap = max_predelay + 2;

    self.* = .{
        .allocator = allocator,
        .sample_rate = sample_rate,
        .channels = channels,
        .quality = quality,
        .latency = prof.head_block,
        .has_tail = prof.tail_block != 0,
        .tail_offset = prof.tail_offset,
        .partition_frames = prof.head_block,
        .fft_len = prof.head_block * 2,
        .bins = prof.head_block + 1,
        .max_predelay_frames = max_predelay,
        .ring_cap = ring_cap,
    };

    self.ring = try allocator.alloc(f32, ring_cap * chn);
    @memset(self.ring, 0.0);
    errdefer {
        if (self.ring.len > 0) allocator.free(self.ring);
        self.ring = &.{};
    }
    try initGroup(allocator, &self.head, prof.head_block, chn);
    errdefer freeGroup(allocator, &self.head);
    if (prof.tail_block != 0) {
        try initGroup(allocator, &self.tail, prof.tail_block, chn);
        errdefer freeGroup(allocator, &self.tail);
    }

    // 默认 wet=0.25 / predelay=20ms；默认禁用。
    self.wet_target = 0.25;
    self.wet_cur = 0.25;
    self.predelay_target_frames = @as(f32, @floatFromInt(sample_rate)) * 20.0 / 1000.0;
    self.predelay_cur_frames = self.predelay_target_frames;
    return self;
}

/// 默认（均衡档）创建。
pub fn era_reverb_create(
    allocator: std.mem.Allocator,
    sample_rate: u32,
    channels: u8,
) !*EraReverb {
    return era_reverb_create_quality(allocator, sample_rate, channels,
        era_reverb_quality_balanced);
}

pub fn era_reverb_destroy(rv: *EraReverb) void {
    if (rv.ir) |ir| {
        era_reverb_ir_release(ir);
        rv.ir = null;
    }
    freeBuffers(rv);
    const a = rv.allocator;
    a.destroy(rv);
}

pub fn era_reverb_quality(rv: *const EraReverb) u8 {
    return rv.quality;
}

pub fn era_reverb_latency(rv: *const EraReverb) usize {
    return rv.latency;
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
pub fn era_reverb_set_ir(rv: *EraReverb, ir: ?*EraReverbIr) !void {
    if (ir) |new_ir| {
        const pl = new_ir.plan;
        if (new_ir.sample_rate != rv.sample_rate or
            new_ir.channels != rv.channels or
            pl.quality != rv.quality or
            pl.head_block != rv.head.block or
            pl.tail_block != rv.tail.block or
            pl.tail_offset != rv.tail_offset) return error.InvalidArgument;
        const chn: usize = rv.channels;
        try ensureFdl(rv.allocator, &rv.head, chn, rv.head.bins, pl.head_parts);
        if (rv.has_tail) {
            try ensureFdl(rv.allocator, &rv.tail, chn, rv.tail.bins, pl.tail_parts);
        }
        rv.head.partitions = pl.head_parts;
        rv.tail.partitions = if (rv.has_tail) pl.tail_parts else 0;
        era_reverb_ir_retain(new_ir);
        const old = rv.ir;
        rv.ir = new_ir;
        if (old) |o| era_reverb_ir_release(o);
    } else {
        const old = rv.ir;
        rv.ir = null;
        if (old) |o| era_reverb_ir_release(o);
    }
    resetBuffers(rv);
    rv.wet_cur = 0.0;
    rv.wet_step = 0.0;
    rv.predelay_cur_frames = rv.predelay_target_frames;
    rv.predelay_step_frames = 0.0;
    if (rv.enabled) startWetRamp(rv);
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

fn computeGroup(self: *EraReverb, g: *Group, is_tail: bool, ir: *const EraReverbIr) void {
    const B = g.block;
    const N = B * 2;
    const bins = g.bins;
    const chn: usize = self.channels;
    const P = g.partitions;
    if (P == 0) return;
    if (g.fdl_re.len < P * chn * bins) return;
    const rfft = g.rfft orelse return;

    const spec_re = if (is_tail) ir.tail_spec_re else ir.head_spec_re;
    const spec_im = if (is_tail) ir.tail_spec_im else ir.head_spec_im;
    if (spec_re.len < P * chn * bins) return;

    const slot = g.block_index % P;

    // 静音块检测：(overlap + input_acc) 全零时跳过正向 FFT，仅将当前 FDL
    // 槽位清零，并在乘加阶段跳过 p=0（零输入贡献），尾音仍由旧槽位推进。
    var block_nonzero = false;
    for (0..B * chn) |idx| {
        if (g.overlap[idx] != 0.0 or g.input_acc[idx] != 0.0) {
            block_nonzero = true;
            break;
        }
    }

    // 1) 当前块（上一块 + 当前块）每声道/打包 RFFT → FDL 槽位
    if (!block_nonzero) {
        for (0..chn) |ch| {
            const dst = (slot * chn + ch) * bins;
            @memset(g.fdl_re[dst .. dst + bins], 0.0);
            @memset(g.fdl_im[dst .. dst + bins], 0.0);
        }
    } else if (chn == 2) {
        const buf_l = g.time_buf[0..N];
        const buf_r = g.time_buf[N .. 2 * N];
        for (0..B) |t| {
            buf_l[t] = g.overlap[t * 2];
            buf_l[B + t] = g.input_acc[t * 2];
            buf_r[t] = g.overlap[t * 2 + 1];
            buf_r[B + t] = g.input_acc[t * 2 + 1];
        }
        const off_l = (slot * 2) * bins;
        const off_r = (slot * 2 + 1) * bins;
        fftmod.era_rfft_forward_pair_soa(
            rfft,
            buf_l,
            buf_r,
            g.fdl_re[off_l .. off_l + bins],
            g.fdl_im[off_l .. off_l + bins],
            g.fdl_re[off_r .. off_r + bins],
            g.fdl_im[off_r .. off_r + bins],
        );
    } else {
        const buf = g.time_buf[0..N];
        for (0..chn) |ch| {
            for (0..B) |t| {
                buf[t] = g.overlap[t * chn + ch];
                buf[B + t] = g.input_acc[t * chn + ch];
            }
            const dst = (slot * chn + ch) * bins;
            fftmod.era_rfft_forward_soa(rfft, buf,
                g.fdl_re[dst .. dst + bins], g.fdl_im[dst .. dst + bins]);
        }
    }

    // 2) 频域延迟线乘加（SIMD SoA）
    const p_start: usize = if (block_nonzero) 0 else 1;
    for (0..chn) |ch| {
        const acc_r = g.acc_re[ch * bins .. (ch + 1) * bins];
        const acc_i = g.acc_im[ch * bins .. (ch + 1) * bins];
        @memset(acc_r, 0.0);
        @memset(acc_i, 0.0);
        for (p_start..P) |p| {
            const src_slot = (g.block_index + P - p) % P;
            const src_off = (src_slot * chn + ch) * bins;
            const h_off = (p * chn + ch) * bins;
            fftmod.era_complex_mac_soa(
                acc_r,
                acc_i,
                g.fdl_re[src_off .. src_off + bins],
                g.fdl_im[src_off .. src_off + bins],
                spec_re[h_off .. h_off + bins],
                spec_im[h_off .. h_off + bins],
            );
        }
    }

    // 3) 逆变换 → 后半段 B 帧为湿声块
    if (chn == 2) {
        const buf_l = g.time_buf[0..N];
        const buf_r = g.time_buf[N .. 2 * N];
        fftmod.era_rfft_inverse_pair_soa(
            rfft,
            g.acc_re[0..bins],
            g.acc_im[0..bins],
            g.acc_re[bins .. 2 * bins],
            g.acc_im[bins .. 2 * bins],
            buf_l,
            buf_r,
        );
        for (0..B) |t| {
            g.wet_next[t * 2] = buf_l[B + t];
            g.wet_next[t * 2 + 1] = buf_r[B + t];
        }
    } else {
        const buf = g.time_buf[0..N];
        for (0..chn) |ch| {
            fftmod.era_rfft_inverse_soa(
                rfft,
                g.acc_re[ch * bins .. (ch + 1) * bins],
                g.acc_im[ch * bins .. (ch + 1) * bins],
                buf,
            );
            for (0..B) |t| {
                g.wet_next[t * chn + ch] = buf[B + t];
            }
        }
    }

    // 4) 推进 overlap 与块号，交换上一块/待用块
    @memcpy(g.overlap, g.input_acc);
    g.block_index += 1;
    const tmp = g.wet_prev;
    g.wet_prev = g.wet_next;
    g.wet_next = tmp;
}

/// 低延迟档尾部湿声延迟对齐：尾部分组算法自身无额外延迟，需延后
/// `latency` 帧与头部分组（块延迟 = latency）对齐。
inline fn tailWetAt(self: *const EraReverb, pos: usize, ch: usize) f32 {
    if (!self.has_tail) return 0.0;
    const chn: usize = self.channels;
    const L = self.latency;
    const B = self.tail.block;
    if (L == 0 or L >= B) {
        return self.tail.wet_prev[pos * chn + ch];
    }
    if (pos >= L) {
        return self.tail.wet_prev[(pos - L) * chn + ch];
    }
    return self.tail.wet_next[(B - L + pos) * chn + ch];
}

inline fn wetAt(self: *const EraReverb, head_pos: usize, tail_pos: usize, ch: usize) f32 {
    const chn: usize = self.channels;
    return self.head.wet_prev[head_pos * chn + ch] + tailWetAt(self, tail_pos, ch);
}

/// 就地处理交错 float32 PCM（frames = 每声道帧数）。
/// 旁路（禁用 / 无 IR / wet 最终为 0 且无残余）逐位不改输入。
pub fn era_reverb_process(rv: *EraReverb, pcm: []f32, frames: usize) void {
    if (frames == 0) return;
    if (!isActive(rv)) return;
    const chn: usize = rv.channels;
    const total = frames * chn;
    if (pcm.len < total) return;

    rv.drained = false;

    for (0..frames) |i| {
        const head_pos = rv.head.input_fill;
        const tail_pos = if (rv.has_tail) rv.tail.input_fill else 0;
        const p = rv.ring_pos;
        const wet_cur = rv.wet_cur;
        const dry_gain = 1.0 - wet_cur;
        for (0..chn) |ch| {
            const dry = pcm[i * chn + ch];
            rv.ring[p * chn + ch] = dry;
            const conv_in = predelayRead(rv, ch, p);
            rv.head.input_acc[head_pos * chn + ch] = conv_in;
            if (rv.has_tail) {
                rv.tail.input_acc[tail_pos * chn + ch] = conv_in;
            }
            const wet_sig = wetAt(rv, head_pos, tail_pos, ch);
            pcm[i * chn + ch] = dry * dry_gain + wet_sig * wet_cur;
        }
        rv.ring_pos += 1;
        if (rv.ring_pos >= rv.ring_cap) rv.ring_pos = 0;
        advanceWet(rv);
        advancePredelay(rv);

        rv.head.input_fill += 1;
        if (rv.head.input_fill == rv.head.block) {
            if (rv.ir) |ir| computeGroup(rv, &rv.head, false, ir);
            rv.head.input_fill = 0;
        }
        if (rv.has_tail) {
            rv.tail.input_fill += 1;
            if (rv.tail.input_fill == rv.tail.block) {
                if (rv.ir) |ir| computeGroup(rv, &rv.tail, true, ir);
                rv.tail.input_fill = 0;
            }
        }
    }
}

/// 尾音总帧数上限（有效 IR 长度 + 预延迟 + 固定块延迟；旁通返回 0）。
pub fn era_reverb_tail_frames(rv: *const EraReverb) usize {
    if (!isActive(rv)) return 0;
    const ir = rv.ir orelse return 0;
    const pd: usize = @intFromFloat(@ceil(@max(rv.predelay_cur_frames, rv.predelay_target_frames)));
    return ir.frames + pd + rv.latency;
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
        rv.tail_remaining = ir.frames + pd + rv.latency;
        rv.flushing = true;
    }

    var written: usize = 0;
    while (written < max_frames and rv.tail_remaining > 0) {
        const head_pos = rv.head.input_fill;
        const tail_pos = if (rv.has_tail) rv.tail.input_fill else 0;
        const p = rv.ring_pos;
        const wet_cur = rv.wet_cur;
        for (0..chn) |ch| {
            rv.ring[p * chn + ch] = 0.0;
            const conv_in = predelayRead(rv, ch, p);
            rv.head.input_acc[head_pos * chn + ch] = conv_in;
            if (rv.has_tail) {
                rv.tail.input_acc[tail_pos * chn + ch] = conv_in;
            }
            out[written * chn + ch] = wetAt(rv, head_pos, tail_pos, ch) * wet_cur;
        }
        rv.ring_pos += 1;
        if (rv.ring_pos >= rv.ring_cap) rv.ring_pos = 0;
        advanceWet(rv);
        advancePredelay(rv);
        written += 1;
        rv.tail_remaining -= 1;

        rv.head.input_fill += 1;
        if (rv.head.input_fill == rv.head.block) {
            if (rv.ir) |ir| computeGroup(rv, &rv.head, false, ir);
            rv.head.input_fill = 0;
        }
        if (rv.has_tail) {
            rv.tail.input_fill += 1;
            if (rv.tail.input_fill == rv.tail.block) {
                if (rv.ir) |ir| computeGroup(rv, &rv.tail, true, ir);
                rv.tail.input_fill = 0;
            }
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

fn checkImpulseProfile(
    allocator: std.mem.Allocator,
    quality: u8,
    channels: u8,
) !void {
    const testing = std.testing;
    const sr: u32 = 48000;
    const ir_frames: usize = 700;
    const ir_pcm = try makeImpulseIr(allocator, ir_frames, channels);
    defer allocator.free(ir_pcm);
    const ir = try era_reverb_ir_create_quality(allocator, sr, channels, quality,
        ir_frames, ir_pcm);
    defer era_reverb_ir_release(ir);
    const rv = try era_reverb_create_quality(allocator, sr, channels, quality);
    defer era_reverb_destroy(rv);
    try testing.expectEqual(@as(usize, rv.latency), ir.plan.latency);
    try configureAndWarm(allocator, rv, ir, 1.0, 0.0);

    const latency = rv.latency;
    const total_frames = latency * 2 + ir_frames + 512;
    const pcm = try allocator.alloc(f32, total_frames * channels);
    defer allocator.free(pcm);
    @memset(pcm, 0.0);
    const impulse_at = latency + 37;
    for (0..channels) |ch| pcm[impulse_at * channels + ch] = 1.0;

    era_reverb_process(rv, pcm, total_frames);

    var max_err: f32 = 0.0;
    for (0..ir_frames) |t| {
        const out_t = impulse_at + latency + t;
        if (out_t >= total_frames) break;
        for (0..channels) |ch| {
            const expect = ir_pcm[t * channels + ch];
            const got = pcm[out_t * channels + ch];
            max_err = @max(max_err, @abs(expect - got));
        }
    }
    try testing.expect(max_err < 4e-4);
}

test "reverb: impulse response equals IR with block delay (balanced)" {
    try checkImpulseProfile(std.testing.allocator, era_reverb_quality_balanced, 2);
    try checkImpulseProfile(std.testing.allocator, era_reverb_quality_balanced, 1);
}

test "reverb: eco and non-uniform low-latency profiles align with IR" {
    try checkImpulseProfile(std.testing.allocator, era_reverb_quality_eco, 2);
    try checkImpulseProfile(std.testing.allocator, era_reverb_quality_low_latency, 2);
    try checkImpulseProfile(std.testing.allocator, era_reverb_quality_low_latency, 1);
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
    try testing.expect(max_diff < 1e-4);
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

test "reverb: low-latency chunking matches and flush drains non-uniform tail" {
    const testing = std.testing;
    const allocator = testing.allocator;
    const sr: u32 = 48000;
    const channels: u8 = 2;
    const ir_frames: usize = 700;
    const ir_pcm = try makeImpulseIr(allocator, ir_frames, channels);
    defer allocator.free(ir_pcm);
    const ir = try era_reverb_ir_create_quality(allocator, sr, channels,
        era_reverb_quality_low_latency, ir_frames, ir_pcm);
    defer era_reverb_ir_release(ir);

    const n: usize = 3000;
    const chn: usize = channels;
    const input = try allocator.alloc(f32, n * chn);
    defer allocator.free(input);
    var seed: u32 = 0xBEEF;
    for (input) |*v| {
        seed = seed *% 1664525 +% 1013904223;
        v.* = @as(f32, @floatFromInt(seed >> 8)) / 8388608.0 - 1.0;
    }

    const rv_a = try era_reverb_create_quality(allocator, sr, channels,
        era_reverb_quality_low_latency);
    defer era_reverb_destroy(rv_a);
    const rv_b = try era_reverb_create_quality(allocator, sr, channels,
        era_reverb_quality_low_latency);
    defer era_reverb_destroy(rv_b);
    try configureAndWarm(allocator, rv_a, ir, 0.8, 7.0);
    try configureAndWarm(allocator, rv_b, ir, 0.8, 7.0);

    const out_a = try allocator.dupe(f32, input);
    const out_b = try allocator.dupe(f32, input);
    defer allocator.free(out_a);
    defer allocator.free(out_b);
    var off: usize = 0;
    while (off < n) {
        const m = @min(@as(usize, 37), n - off);
        era_reverb_process(rv_a, out_a[off * chn .. (off + m) * chn], m);
        off += m;
    }
    era_reverb_process(rv_b, out_b, n);
    var max_diff: f32 = 0.0;
    for (out_a, out_b) |a, b| max_diff = @max(max_diff, @abs(a - b));
    try testing.expect(max_diff < 1e-4);

    const tail_cap = era_reverb_tail_frames(rv_a);
    try testing.expect(tail_cap >= ir_frames + rv_a.latency);
    const tail = try allocator.alloc(f32, tail_cap * chn + 128 * chn);
    defer allocator.free(tail);
    @memset(tail, 0.0);
    var total: usize = 0;
    while (total < tail_cap + 64) {
        const chunk = @min(@as(usize, 64), tail_cap + 64 - total);
        const w = era_reverb_flush(rv_a, tail[total * chn .. (total + chunk) * chn], chunk);
        if (w == 0) break;
        total += w;
    }
    try testing.expect(total > 0 and total <= tail_cap);
    var energy: f64 = 0.0;
    for (tail[0 .. total * chn]) |v| energy += @as(f64, v) * @as(f64, v);
    try testing.expect(energy > 1e-4);
    var scratch: [2 * channels]f32 = undefined;
    try testing.expectEqual(@as(usize, 0), era_reverb_flush(rv_a, scratch[0..], 2));
}

test "reverb: set_ir rejects mismatched sample rate/channels/partition/quality" {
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

    // 档位不匹配（eco IR 不能绑到 balanced 实例）
    const ir_eco = try era_reverb_ir_create_quality(allocator, 48000, 2,
        era_reverb_quality_eco, 100, ir_pcm);
    defer era_reverb_ir_release(ir_eco);
    try testing.expectError(error.InvalidArgument, era_reverb_set_ir(rv, ir_eco));
}
