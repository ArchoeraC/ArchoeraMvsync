// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later
// EraSync — ArchoeraMvsync 自研音频内核
//! C ABI：DSP 下沉 FFI（均衡/限幅/响度/频谱/参数化 EQ/低频/声道合并）。

const std = @import("std");
const dsp = @import("../dsp/lib.zig");

// ---------------------------------------------------------------------------
// DSP 下沉 FFI（docs/audio-kernel-zig.md §14；扩张计划方向① 地基）
//
// C 壳 equalizer.c / limiter.c / loudness.c 优先路由本内核实现；内核库缺失
// （C 侧 HAS_ARCHOERA_KERNEL 未定义）或 create 失败时回退 C 实现。
// 对外 C 头契约见 include/kernel_bridge.h；resampler/tempo 本轮仅内核侧
// 接口占位，未导出任何符号。
// ---------------------------------------------------------------------------

/// 均衡器句柄（C 侧 `ZkDspEq`）；非法参数 / OOM 返回 NULL（C 壳回退）。
pub export fn zk_dsp_eq_create(sample_rate: c_int, channels: c_int) ?*dsp.eq.EraEq {
    if (sample_rate <= 0 or channels <= 0 or channels > 64) return null;
    return dsp.eq.era_eq_create(
        std.heap.c_allocator,
        @intCast(sample_rate),
        @intCast(channels),
    ) catch null;
}

/// 设置 10 段增益（dB）；eq/gains 为 NULL 时空操作。
pub export fn zk_dsp_eq_set_gains(eq: ?*dsp.eq.EraEq, gains: ?[*]const f32) void {
    const e = eq orelse return;
    const g = gains orelse return;
    var arr: [dsp.eq.era_eq_band_count]f32 = undefined;
    for (&arr, 0..) |*v, i| v.* = g[i];
    dsp.eq.era_eq_set_gains(e, arr);
}

/// 设置前级增益（dB）。
pub export fn zk_dsp_eq_set_preamp(eq: ?*dsp.eq.EraEq, preamp_db: f32) void {
    const e = eq orelse return;
    dsp.eq.era_eq_set_preamp(e, preamp_db);
}

/// 就地处理交错 float32 PCM，samples = 每声道帧数（总样本 = samples×channels）。
pub export fn zk_dsp_eq_process(eq: ?*dsp.eq.EraEq, pcm: ?[*]f32, samples: c_int) void {
    const e = eq orelse return;
    const p = pcm orelse return;
    if (samples <= 0) return;
    const frames: usize = @intCast(samples);
    dsp.eq.era_eq_process(e, p[0 .. frames * @as(usize, e.channels)], frames);
}

/// 释放均衡器；eq 为 NULL 时空操作。
pub export fn zk_dsp_eq_destroy(eq: ?*dsp.eq.EraEq) void {
    const e = eq orelse return;
    dsp.eq.era_eq_destroy(e);
}

/// 限幅器句柄（C 侧 `ZkDspLimiter`）；非法参数 / OOM 返回 NULL。
pub export fn zk_dsp_limiter_create(sample_rate: c_int, channels: c_int) ?*dsp.limiter.EraLimiter {
    if (sample_rate <= 0 or channels <= 0 or channels > 64) return null;
    return dsp.limiter.era_limiter_create(
        std.heap.c_allocator,
        @intCast(sample_rate),
        @intCast(channels),
    ) catch null;
}

/// 启用（enabled != 0）/ 禁用。
pub export fn zk_dsp_limiter_set_enabled(lim: ?*dsp.limiter.EraLimiter, enabled: c_int) void {
    const l = lim orelse return;
    dsp.limiter.era_limiter_set_enabled(l, enabled != 0);
}

/// 设置阈值（dB）。
pub export fn zk_dsp_limiter_set_threshold(lim: ?*dsp.limiter.EraLimiter, threshold_db: f32) void {
    const l = lim orelse return;
    dsp.limiter.era_limiter_set_threshold(l, threshold_db);
}

/// 当前阈值（dB）；lim 为 NULL 时返回默认 −1dB。
pub export fn zk_dsp_limiter_get_threshold(lim: ?*const dsp.limiter.EraLimiter) f32 {
    const l = lim orelse return dsp.limiter.era_limiter_default_threshold_db;
    return dsp.limiter.era_limiter_get_threshold(l);
}

/// 就地处理交错 float32 PCM（samples = 每声道帧数）。
pub export fn zk_dsp_limiter_process(lim: ?*dsp.limiter.EraLimiter, pcm: ?[*]f32, samples: c_int) void {
    const l = lim orelse return;
    const p = pcm orelse return;
    if (samples <= 0) return;
    const frames: usize = @intCast(samples);
    dsp.limiter.era_limiter_process(l, p[0 .. frames * @as(usize, l.channels)], frames);
}

/// 释放限幅器；lim 为 NULL 时空操作。
pub export fn zk_dsp_limiter_destroy(lim: ?*dsp.limiter.EraLimiter) void {
    const l = lim orelse return;
    dsp.limiter.era_limiter_destroy(l);
}

/// 响度归一化句柄（C 侧 `ZkDspLoudness`）；非法参数 / OOM 返回 NULL。
pub export fn zk_dsp_loudness_create(sample_rate: c_int, channels: c_int) ?*dsp.loudness.EraLoudness {
    if (sample_rate <= 0 or channels <= 0 or channels > 64) return null;
    return dsp.loudness.era_loudness_create(
        std.heap.c_allocator,
        @intCast(sample_rate),
        @intCast(channels),
    ) catch null;
}

/// 启用（enabled != 0）/ 禁用。
pub export fn zk_dsp_loudness_set_enabled(l: ?*dsp.loudness.EraLoudness, enabled: c_int) void {
    const x = l orelse return;
    dsp.loudness.era_loudness_set_enabled(x, enabled != 0);
}

/// 设置目标响度（LUFS）。
pub export fn zk_dsp_loudness_set_target(l: ?*dsp.loudness.EraLoudness, target_lufs: f32) void {
    const x = l orelse return;
    dsp.loudness.era_loudness_set_target(x, target_lufs);
}

/// 设置预计算增益（dB）。
pub export fn zk_dsp_loudness_set_gain(l: ?*dsp.loudness.EraLoudness, gain_db: f32) void {
    const x = l orelse return;
    dsp.loudness.era_loudness_set_gain(x, gain_db);
}

/// 就地处理交错 float32 PCM（samples = 每声道帧数）。
pub export fn zk_dsp_loudness_process(l: ?*dsp.loudness.EraLoudness, pcm: ?[*]f32, samples: c_int) void {
    const x = l orelse return;
    const p = pcm orelse return;
    if (samples <= 0) return;
    const frames: usize = @intCast(samples);
    dsp.loudness.era_loudness_process(x, p[0 .. frames * @as(usize, x.channels)], frames);
}

/// 释放响度实例；l 为 NULL 时空操作。
pub export fn zk_dsp_loudness_destroy(l: ?*dsp.loudness.EraLoudness) void {
    const x = l orelse return;
    dsp.loudness.era_loudness_destroy(x);
}

// ---------------------------------------------------------------------------
// 频谱 v2（多分辨率 FFT；include/kernel_bridge.h 契约）
//
// 纯计算核心：kernel/dsp/spectrum.zig。内核不建线程、不做 I/O；C 壳在独立
// 频谱线程按播放位置取窗后调用，结果经引擎事件推送。
// ---------------------------------------------------------------------------

/// 频谱句柄（C 侧 `ZkSpectrum`）；非法参数 / OOM 返回 NULL。
pub export fn zk_dsp_spectrum_create(
    sample_rate: c_int,
    bins: c_int,
    min_hz: f32,
    max_hz: f32,
) ?*dsp.spectrum.EraSpectrum {
    if (sample_rate <= 0 or bins <= 0 or bins > 1024) return null;
    if (min_hz <= 0.0 or max_hz <= min_hz) return null;
    const nyquist = @as(f32, @floatFromInt(sample_rate)) * 0.5;
    if (max_hz >= nyquist) return null;
    return dsp.spectrum.era_spectrum_create(
        std.heap.c_allocator,
        .{
            .sample_rate = @intCast(sample_rate),
            .bins = @intCast(bins),
            .min_hz = min_hz,
            .max_hz = max_hz,
        },
    ) catch null;
}

/// 释放频谱句柄；s 为 NULL 时空操作。
pub export fn zk_dsp_spectrum_destroy(s: ?*dsp.spectrum.EraSpectrum) void {
    const sp = s orelse return;
    dsp.spectrum.era_spectrum_destroy(sp);
}

/// 清空帧间状态（seek / 切歌 / 会话重建）；s 为 NULL 时空操作。
pub export fn zk_dsp_spectrum_reset(s: ?*dsp.spectrum.EraSpectrum) void {
    const sp = s orelse return;
    dsp.spectrum.era_spectrum_reset(sp);
}

/// 处理一帧（因果窗口）：l/r 最近 frames 个每声道样本 → out_l/out_r。
/// 每个 VQT 带只取自己最近的 len 个样本（不足前端补零），frames 上限
/// 约 max_window（默认 12288）。返回本帧节拍强度 0..1；参数非法时返回 0
/// 且不写输出。
pub export fn zk_dsp_spectrum_process(
    s: ?*dsp.spectrum.EraSpectrum,
    l: ?[*]const f32,
    r: ?[*]const f32,
    frames: c_int,
    out_l: ?[*]f32,
    out_r: ?[*]f32,
) f32 {
    return zk_dsp_spectrum_process_centered(s, l, r, frames, 0, out_l, out_r);
}

/// 处理一帧（窗口居中）：l/r 的最后一个样本对应 `当前播放位置 +
/// future_samples`；每个带把窗口中心对准当前播放位置，消除长窗群延迟。
/// future_samples=0 等价于因果窗口。
pub export fn zk_dsp_spectrum_process_centered(
    s: ?*dsp.spectrum.EraSpectrum,
    l: ?[*]const f32,
    r: ?[*]const f32,
    frames: c_int,
    future_samples: c_int,
    out_l: ?[*]f32,
    out_r: ?[*]f32,
) f32 {
    const sp = s orelse return 0.0;
    const lp = l orelse return 0.0;
    const rp = r orelse return 0.0;
    const ol = out_l orelse return 0.0;
    const orr = out_r orelse return 0.0;
    if (frames <= 0) return 0.0;
    const n: usize = @intCast(frames);
    const future: usize = if (future_samples > 0) @intCast(future_samples) else 0;
    const bins = dsp.spectrum.era_spectrum_bins(sp);
    if (bins == 0) return 0.0;
    return dsp.spectrum.era_spectrum_process_centered(
        sp,
        lp[0..n],
        rp[0..n],
        future,
        ol[0..bins],
        orr[0..bins],
    );
}

/// 设置峰值保持开关；关闭时清空峰值线。
pub export fn zk_dsp_spectrum_set_peak_hold(s: ?*dsp.spectrum.EraSpectrum, enabled: c_int) void {
    const sp = s orelse return;
    dsp.spectrum.era_spectrum_set_peak_hold(sp, enabled != 0);
}

/// 运行时开关 AGC；s 为 NULL 时空操作。
pub export fn zk_dsp_spectrum_set_agc(s: ?*dsp.spectrum.EraSpectrum, enabled: c_int) void {
    const sp = s orelse return;
    dsp.spectrum.era_spectrum_set_agc(sp, enabled != 0);
}

/// 运行时设置 γ（<=0/NaN/Inf 忽略）；s 为 NULL 时空操作。
pub export fn zk_dsp_spectrum_set_gamma(s: ?*dsp.spectrum.EraSpectrum, gamma: f32) void {
    const sp = s orelse return;
    dsp.spectrum.era_spectrum_set_gamma(sp, gamma);
}

/// 运行时设置高频倾斜（dB/oct，NaN/Inf 忽略）；s 为 NULL 时空操作。
pub export fn zk_dsp_spectrum_set_tilt(s: ?*dsp.spectrum.EraSpectrum, db_per_oct: f32) void {
    const sp = s orelse return;
    dsp.spectrum.era_spectrum_set_tilt(sp, db_per_oct);
}

/// 取当前峰值保持线（bins 个 [0,1]）；s/out 为空时空操作。
pub export fn zk_dsp_spectrum_peaks(
    s: ?*const dsp.spectrum.EraSpectrum,
    out_l: ?[*]f32,
    out_r: ?[*]f32,
) void {
    const sp = s orelse return;
    const ol = out_l orelse return;
    const orr = out_r orelse return;
    const bins = dsp.spectrum.era_spectrum_bins(sp);
    dsp.spectrum.era_spectrum_peaks(sp, ol[0..bins], orr[0..bins]);
}

/// 输出频段数；s 为 NULL 时返回 0。
pub export fn zk_dsp_spectrum_bins(s: ?*const dsp.spectrum.EraSpectrum) c_int {
    const sp = s orelse return 0;
    return @intCast(dsp.spectrum.era_spectrum_bins(sp));
}

// ---------------------------------------------------------------------------
// 能力扩张 export 扩展锚点（并行开发占位；各方向实现时替换属于自己的锚点）
// 说明：以下四行互不重叠，避免同一文件合并冲突；只替换自己那一个。
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// 能力扩张 export 扩展：方向① D1/D2（参数化 EQ + 次声低频管理）
//
// 契约见 include/kernel_bridge.h（enum ZkBandKind / ZkDspPeq / ZkDspLowFreq）。
// 非法参数返回 NULL / 空操作，与既有 zk_dsp_eq_* 风格一致。
// ---------------------------------------------------------------------------

/// 参数化 EQ 句柄（C 侧 `ZkDspPeq`）；非法参数 / OOM 返回 NULL（C 壳回退）。
pub export fn zk_dsp_peq_create(
    sample_rate: c_int,
    channels: c_int,
    max_bands: c_int,
) ?*dsp.parametric.EraParamEq {
    if (sample_rate <= 0 or channels <= 0 or channels > 64) return null;
    const cap: usize = if (max_bands <= 0) 1 else @intCast(max_bands);
    return dsp.parametric.era_peq_create(
        std.heap.c_allocator,
        @intCast(sample_rate),
        @intCast(channels),
        cap,
    ) catch null;
}

/// 设置单段（index < max_bands；kind 见 enum ZkBandKind，越界 kind 置为禁用）。
pub export fn zk_dsp_peq_set_band(
    eq: ?*dsp.parametric.EraParamEq,
    index: c_int,
    kind: c_int,
    freq: f32,
    q: f32,
    gain_db: f32,
) void {
    const e = eq orelse return;
    if (index < 0) return;
    const k: u8 = if (kind >= 0 and kind <= 2) @intCast(kind) else 0xFF;
    dsp.parametric.era_peq_set_band(e, @intCast(index), k, freq, q, gain_db);
}

/// 启用（enabled != 0）/ 禁用整链。
pub export fn zk_dsp_peq_set_enabled(eq: ?*dsp.parametric.EraParamEq, enabled: c_int) void {
    const e = eq orelse return;
    dsp.parametric.era_peq_set_enabled(e, enabled != 0);
}

/// 设置前级增益（dB）。
pub export fn zk_dsp_peq_set_preamp(eq: ?*dsp.parametric.EraParamEq, preamp_db: f32) void {
    const e = eq orelse return;
    dsp.parametric.era_peq_set_preamp(e, preamp_db);
}

/// 复位段表与滤波器状态（preamp 保留）。
pub export fn zk_dsp_peq_clear(eq: ?*dsp.parametric.EraParamEq) void {
    const e = eq orelse return;
    dsp.parametric.era_peq_clear(e);
}

/// 就地处理交错 float32 PCM（samples = 每声道帧数）。
pub export fn zk_dsp_peq_process(eq: ?*dsp.parametric.EraParamEq, pcm: ?[*]f32, samples: c_int) void {
    const e = eq orelse return;
    const p = pcm orelse return;
    if (samples <= 0) return;
    const frames: usize = @intCast(samples);
    dsp.parametric.era_peq_process(e, p[0 .. frames * @as(usize, e.channels)], frames);
}

/// 释放参数化 EQ；NULL 空操作。
pub export fn zk_dsp_peq_destroy(eq: ?*dsp.parametric.EraParamEq) void {
    const e = eq orelse return;
    dsp.parametric.era_peq_destroy(e);
}

/// 次声低频管理句柄（C 侧 `ZkDspLowFreq`）；非法参数 / OOM 返回 NULL。
pub export fn zk_dsp_lowfreq_create(
    sample_rate: c_int,
    channels: c_int,
) ?*dsp.lowfreq.EraLowFreq {
    if (sample_rate <= 0 or channels <= 0 or channels > 64) return null;
    return dsp.lowfreq.era_lowfreq_create(
        std.heap.c_allocator,
        @intCast(sample_rate),
        @intCast(channels),
    ) catch null;
}

/// 整块启用（enabled != 0）/ 禁用（默认禁用 = 逐位旁通）。
pub export fn zk_dsp_lowfreq_set_enabled(lf: ?*dsp.lowfreq.EraLowFreq, enabled: c_int) void {
    const x = lf orelse return;
    dsp.lowfreq.era_lowfreq_set_enabled(x, enabled != 0);
}

/// 设置 HPF（freq<=0 / 非有限 → 关闭）；order 夹取到 1 / 2。
pub export fn zk_dsp_lowfreq_set_hpf(
    lf: ?*dsp.lowfreq.EraLowFreq,
    freq: f32,
    order: c_int,
) void {
    const x = lf orelse return;
    dsp.lowfreq.era_lowfreq_set_hpf(x, freq, order);
}

/// 设置 bass shelf（gain_db / freq）。
pub export fn zk_dsp_lowfreq_set_bass(
    lf: ?*dsp.lowfreq.EraLowFreq,
    gain_db: f32,
    freq: f32,
) void {
    const x = lf orelse return;
    dsp.lowfreq.era_lowfreq_set_bass(x, gain_db, freq);
}

/// 就地处理交错 float32 PCM（samples = 每声道帧数）。
pub export fn zk_dsp_lowfreq_process(lf: ?*dsp.lowfreq.EraLowFreq, pcm: ?[*]f32, samples: c_int) void {
    const x = lf orelse return;
    const p = pcm orelse return;
    if (samples <= 0) return;
    const frames: usize = @intCast(samples);
    dsp.lowfreq.era_lowfreq_process(x, p[0 .. frames * @as(usize, x.channels)], frames);
}

/// 释放次声低频管理块；NULL 空操作。
pub export fn zk_dsp_lowfreq_destroy(lf: ?*dsp.lowfreq.EraLowFreq) void {
    const x = lf orelse return;
    dsp.lowfreq.era_lowfreq_destroy(x);
}

/// 多声道合并句柄（C 侧 `ZkDspChannelMerge`）；非法参数 / OOM 返回 NULL。
pub export fn zk_dsp_channel_merge_create(channels: c_int) ?*dsp.channel_merge.EraChannelMerge {
    if (channels <= 0 or channels > 64) return null;
    return dsp.channel_merge.era_channel_merge_create(
        std.heap.c_allocator,
        @intCast(channels),
    ) catch null;
}

/// 整块启用（enabled != 0）/ 禁用（默认禁用 = 逐位旁通）。
pub export fn zk_dsp_channel_merge_set_enabled(
    cm: ?*dsp.channel_merge.EraChannelMerge,
    enabled: c_int,
) void {
    const x = cm orelse return;
    dsp.channel_merge.era_channel_merge_set_enabled(x, enabled != 0);
}

/// 就地合并交错 float32 PCM（samples = 每声道帧数）。
pub export fn zk_dsp_channel_merge_process(
    cm: ?*dsp.channel_merge.EraChannelMerge,
    pcm: ?[*]f32,
    samples: c_int,
) void {
    const x = cm orelse return;
    const p = pcm orelse return;
    if (samples <= 0) return;
    const frames: usize = @intCast(samples);
    dsp.channel_merge.era_channel_merge_process(
        x,
        p[0 .. frames * @as(usize, x.channels)],
        frames,
    );
}

/// 释放多声道合并块；NULL 空操作。
pub export fn zk_dsp_channel_merge_destroy(cm: ?*dsp.channel_merge.EraChannelMerge) void {
    const x = cm orelse return;
    dsp.channel_merge.era_channel_merge_destroy(x);
}

// ---------------------------------------------------------------------------
// 卷积混响（kernel/dsp/fft.zig / reverb.zig；docs/audio-convolution-reverb.md §5.1）
//
// 均匀分区 FDL 卷积混响 + 引用计数预编译 IR；C 壳 `reverb.c` 负责 IR 预处理/预设/
// 缓存并在内核缺失时旁通。非法参数返回 NULL / 空操作。
// ---------------------------------------------------------------------------

/// 混响实例句柄（C 侧 `ZkDspReverb`）；sample_rate>0、channels 1..64。
pub export fn zk_dsp_reverb_create(
    sample_rate: c_int,
    channels: c_int,
) ?*dsp.reverb.EraReverb {
    if (sample_rate <= 0 or channels <= 0 or channels > 64) return null;
    return dsp.reverb.era_reverb_create(
        std.heap.c_allocator,
        @intCast(sample_rate),
        @intCast(channels),
    ) catch null;
}

/// 指定质量档位（0=eco 1=balanced 2=low_latency）创建混响实例。
pub export fn zk_dsp_reverb_create_ex(
    sample_rate: c_int,
    channels: c_int,
    quality: c_int,
) ?*dsp.reverb.EraReverb {
    if (sample_rate <= 0 or channels <= 0 or channels > 64) return null;
    if (quality < 0 or quality > 2) return null;
    return dsp.reverb.era_reverb_create_quality(
        std.heap.c_allocator,
        @intCast(sample_rate),
        @intCast(channels),
        @intCast(quality),
    ) catch null;
}

/// 按质量档位预编译 IR（分区方案随档位变化；必须绑定同档位混响实例）。
pub export fn zk_dsp_reverb_ir_create_ex(
    sample_rate: c_int,
    channels: c_int,
    quality: c_int,
    frames: c_int,
    ir_interleaved: ?[*]const f32,
) ?*dsp.reverb.EraReverbIr {
    if (sample_rate <= 0 or channels <= 0 or channels > 64) return null;
    if (quality < 0 or quality > 2 or frames <= 0) return null;
    const p = ir_interleaved orelse return null;
    const chn: usize = @intCast(channels);
    const fr: usize = @intCast(frames);
    return dsp.reverb.era_reverb_ir_create_quality(
        std.heap.c_allocator,
        @intCast(sample_rate),
        @intCast(channels),
        @intCast(quality),
        fr,
        p[0 .. fr * chn],
    ) catch null;
}

/// 混响实例固定块延迟（帧；质量档位决定）。
pub export fn zk_dsp_reverb_latency(rv: ?*const dsp.reverb.EraReverb) c_int {
    const x = rv orelse return 0;
    const n = dsp.reverb.era_reverb_latency(x);
    return std.math.cast(c_int, n) orelse 0;
}

/// 预编译 IR：frames 帧 × channels 声道交错 float32；创建时完成分区 FFT。
pub export fn zk_dsp_reverb_ir_create(
    sample_rate: c_int,
    channels: c_int,
    partition_frames: c_int,
    frames: c_int,
    ir_interleaved: ?[*]const f32,
) ?*dsp.reverb.EraReverbIr {
    if (sample_rate <= 0 or channels <= 0 or channels > 64) return null;
    if (partition_frames <= 0 or frames <= 0) return null;
    const p = ir_interleaved orelse return null;
    const chn: usize = @intCast(channels);
    const fr: usize = @intCast(frames);
    const total = fr * chn;
    return dsp.reverb.era_reverb_ir_create(
        std.heap.c_allocator,
        @intCast(sample_rate),
        @intCast(channels),
        @intCast(partition_frames),
        fr,
        p[0..total],
    ) catch null;
}

pub export fn zk_dsp_reverb_ir_retain(ir: ?*const dsp.reverb.EraReverbIr) void {
    const x = ir orelse return;
    dsp.reverb.era_reverb_ir_retain(@constCast(x));
}

pub export fn zk_dsp_reverb_ir_release(ir: ?*const dsp.reverb.EraReverbIr) void {
    const x = ir orelse return;
    dsp.reverb.era_reverb_ir_release(@constCast(x));
}

/// 绑定 IR（内部 retain；采样率/声道/分区长度不匹配返回 -1）。
pub export fn zk_dsp_reverb_set_ir(
    rv: ?*dsp.reverb.EraReverb,
    ir: ?*const dsp.reverb.EraReverbIr,
) c_int {
    const x = rv orelse return -1;
    const target: ?*dsp.reverb.EraReverbIr = if (ir) |p| @constCast(p) else null;
    dsp.reverb.era_reverb_set_ir(x, target) catch return -1;
    return 0;
}

pub export fn zk_dsp_reverb_set_enabled(rv: ?*dsp.reverb.EraReverb, enabled: c_int) void {
    const x = rv orelse return;
    dsp.reverb.era_reverb_set_enabled(x, enabled != 0);
}

pub export fn zk_dsp_reverb_set_wet(rv: ?*dsp.reverb.EraReverb, wet: f32) void {
    const x = rv orelse return;
    dsp.reverb.era_reverb_set_wet(x, wet);
}

pub export fn zk_dsp_reverb_set_predelay(rv: ?*dsp.reverb.EraReverb, predelay_ms: f32) void {
    const x = rv orelse return;
    dsp.reverb.era_reverb_set_predelay_ms(x, predelay_ms);
}

pub export fn zk_dsp_reverb_reset(rv: ?*dsp.reverb.EraReverb) void {
    const x = rv orelse return;
    dsp.reverb.era_reverb_reset(x);
}

pub export fn zk_dsp_reverb_process(
    rv: ?*dsp.reverb.EraReverb,
    pcm: ?[*]f32,
    samples: c_int,
) void {
    const x = rv orelse return;
    const p = pcm orelse return;
    if (samples <= 0) return;
    const frames: usize = @intCast(samples);
    dsp.reverb.era_reverb_process(x, p[0 .. frames * @as(usize, x.channels)], frames);
}

pub export fn zk_dsp_reverb_flush(
    rv: ?*dsp.reverb.EraReverb,
    out: ?[*]f32,
    max_frames: c_int,
) c_int {
    const x = rv orelse return 0;
    const p = out orelse return 0;
    if (max_frames <= 0) return 0;
    const cap: usize = @intCast(max_frames);
    const n = dsp.reverb.era_reverb_flush(x, p[0 .. cap * @as(usize, x.channels)], cap);
    return std.math.cast(c_int, n) orelse 0;
}

pub export fn zk_dsp_reverb_tail_frames(rv: ?*const dsp.reverb.EraReverb) c_int {
    const x = rv orelse return 0;
    const n = dsp.reverb.era_reverb_tail_frames(x);
    return std.math.cast(c_int, n) orelse std.math.maxInt(c_int);
}

pub export fn zk_dsp_reverb_destroy(rv: ?*dsp.reverb.EraReverb) void {
    const x = rv orelse return;
    dsp.reverb.era_reverb_destroy(x);
}
