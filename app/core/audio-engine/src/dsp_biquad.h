// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/**
 * dsp_biquad.h — Direct Form I Biquad 共享原语（C 回退路径）
 *
 * `parametric_eq.c` / `lowfreq.c` 的纯 C 回退共用：状态机、系数归一化、
 * Audio EQ Cookbook 系数公式（与内核 `kernel/dsp/biquad.zig` 同式同名，
 * `w0` 以 double 计算后落回 float），以及滤波器入参防护（频率夹取 / 增益清洗）。
 *
 * 全部 `static inline`：只在本 TU 内联展开，不产生跨 TU 符号
 * （`tests/dsp_ref` 下的参考实现会把同一份源文件重命名符号再编译一遍作纯 C
 * 参考，不能引入外部链接依赖）。浮点运算顺序与原实现逐字一致——golden 与内核
 * 逐块对拍依赖该顺序，改动公式请同步 `kernel/dsp/biquad.zig`。
 */
#ifndef ARCH_OERA_DSP_BIQUAD_H
#define ARCH_OERA_DSP_BIQUAD_H

#include <math.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

/* Direct Form I Biquad（归一化系数 + 4 状态；逐声道独立使用） */
typedef struct {
    float b0, b1, b2, a1, a2;
    float x1, x2, y1, y2;
} EraBiquadState;

/* ── 状态机 / 系数写入 ─────────────────────────────────────────── */

/* 清空历史状态（系数保留）。 */
static inline void era_biquad_reset(EraBiquadState *f)
{
    f->x1 = f->x2 = f->y1 = f->y2 = 0.0f;
}

/* 处理一个样本并推进状态，返回滤波输出。 */
static inline float era_biquad_tick(EraBiquadState *f, float x)
{
    float y = f->b0 * x + f->b1 * f->x1 + f->b2 * f->x2
            - f->a1 * f->y1 - f->a2 * f->y2;
    f->x2 = f->x1;
    f->x1 = x;
    f->y2 = f->y1;
    f->y1 = y;
    return y;
}

/* 以 a0 归一化后写入系数（a0 恒为 1）。 */
static inline void era_biquad_store_normalized(EraBiquadState *f,
                                               float b0, float b1, float b2,
                                               float a0, float a1, float a2)
{
    f->b0 = b0 / a0;
    f->b1 = b1 / a0;
    f->b2 = b2 / a0;
    f->a1 = a1 / a0;
    f->a2 = a2 / a0;
}

/* ── 系数公式（Audio EQ Cookbook；与 kernel/dsp/biquad.zig 同式）──── */

/* 归一化角频率 w0 = 2π·freq/sr（double 计算后落回 float）。 */
static inline float era_biquad_omega0(float freq, int sample_rate)
{
    return (float)(2.0 * M_PI * freq / sample_rate);
}

/* 峰值（peaking）EQ。 */
static inline void era_biquad_peaking(EraBiquadState *f, float freq, float q,
                                      float gain_db, int sample_rate)
{
    float A = powf(10.0f, gain_db / 40.0f);
    float w0 = era_biquad_omega0(freq, sample_rate);
    float alpha = sinf(w0) / (2.0f * q);
    float cos_w0 = cosf(w0);

    float b0 = 1.0f + alpha * A;
    float b1 = -2.0f * cos_w0;
    float b2 = 1.0f - alpha * A;
    float a0 = 1.0f + alpha / A;
    float a1 = -2.0f * cos_w0;
    float a2 = 1.0f - alpha / A;

    era_biquad_store_normalized(f, b0, b1, b2, a0, a1, a2);
}

/* 低架（low-shelf）EQ（alpha = sin(w0)/(2Q)，Q=1/√2 即 S=1 斜率）。 */
static inline void era_biquad_low_shelf(EraBiquadState *f, float freq, float q,
                                        float gain_db, int sample_rate)
{
    float A = powf(10.0f, gain_db / 40.0f);
    float w0 = era_biquad_omega0(freq, sample_rate);
    float alpha = sinf(w0) / (2.0f * q);
    float cos_w0 = cosf(w0);
    float sqrtA = sqrtf(A);
    float tsa = 2.0f * sqrtA * alpha;
    float ap1 = A + 1.0f;
    float am1 = A - 1.0f;

    float b0 = A * (ap1 - am1 * cos_w0 + tsa);
    float b1 = 2.0f * A * (am1 - ap1 * cos_w0);
    float b2 = A * (ap1 - am1 * cos_w0 - tsa);
    float a0 = ap1 + am1 * cos_w0 + tsa;
    float a1 = -2.0f * (am1 + ap1 * cos_w0);
    float a2 = ap1 + am1 * cos_w0 - tsa;

    era_biquad_store_normalized(f, b0, b1, b2, a0, a1, a2);
}

/* 高架（high-shelf）EQ。 */
static inline void era_biquad_high_shelf(EraBiquadState *f, float freq, float q,
                                         float gain_db, int sample_rate)
{
    float A = powf(10.0f, gain_db / 40.0f);
    float w0 = era_biquad_omega0(freq, sample_rate);
    float alpha = sinf(w0) / (2.0f * q);
    float cos_w0 = cosf(w0);
    float sqrtA = sqrtf(A);
    float tsa = 2.0f * sqrtA * alpha;
    float ap1 = A + 1.0f;
    float am1 = A - 1.0f;

    float b0 = A * (ap1 + am1 * cos_w0 + tsa);
    float b1 = -2.0f * A * (am1 + ap1 * cos_w0);
    float b2 = A * (ap1 + am1 * cos_w0 - tsa);
    float a0 = ap1 - am1 * cos_w0 + tsa;
    float a1 = 2.0f * (am1 - ap1 * cos_w0);
    float a2 = ap1 - am1 * cos_w0 - tsa;

    era_biquad_store_normalized(f, b0, b1, b2, a0, a1, a2);
}

/* 二阶高通（RBJ HPF；Q=1/√2 为 Butterworth）。 */
static inline void era_biquad_high_pass(EraBiquadState *f, float freq, float q,
                                        int sample_rate)
{
    float w0 = era_biquad_omega0(freq, sample_rate);
    float alpha = sinf(w0) / (2.0f * q);
    float cos_w0 = cosf(w0);

    float b0 = (1.0f + cos_w0) / 2.0f;
    float b1 = -(1.0f + cos_w0);
    float b2 = (1.0f + cos_w0) / 2.0f;
    float a0 = 1.0f + alpha;
    float a1 = -2.0f * cos_w0;
    float a2 = 1.0f - alpha;

    era_biquad_store_normalized(f, b0, b1, b2, a0, a1, a2);
}

/* 一阶高通（双线性变换 K = tan(w0/2) = sin(w0/2)/cos(w0/2)；
 * 用 sinf/cosf 相除代替 tanf，与内核同式同库）。 */
static inline void era_biquad_first_order_high_pass(EraBiquadState *f, float freq,
                                                    int sample_rate)
{
    float w0 = era_biquad_omega0(freq, sample_rate);
    float half = w0 / 2.0f;
    float k = sinf(half) / cosf(half);
    float norm = 1.0f / (1.0f + k);

    f->b0 = norm;
    f->b1 = -norm;
    f->b2 = 0.0f;
    f->a1 = (k - 1.0f) * norm;
    f->a2 = 0.0f;
}

/* ── 入参防护 ──────────────────────────────────────────────────── */

/* 频率夹取到 [min_freq, 0.4995·sr]；NaN / 非正 → min_freq。 */
static inline float era_dsp_clamp_freq(float freq, int sample_rate, float min_freq)
{
    float sr = (float)sample_rate;
    float hi = sr * 0.5f * 0.999f;
    if (!(freq > 0.0f)) return min_freq; /* 含 NaN */
    if (freq < min_freq) return min_freq;
    if (freq > hi) return hi;
    return freq;
}

/* 非有限增益（NaN / ±Inf）→ 0 dB。 */
static inline float era_dsp_sanitize_gain(float gain_db)
{
    if (!isfinite(gain_db)) return 0.0f;
    return gain_db;
}

#endif /* ARCH_OERA_DSP_BIQUAD_H */
