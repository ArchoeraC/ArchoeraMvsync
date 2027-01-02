// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/**
 * lowfreq.c — 次声 / 低频管理（方向① D2）
 *
 * 高通（一阶/二阶，Butterworth Q=0.7071）+ 低架 bass shelf；系数公式与状态推进
 * 走 `dsp_biquad.h` 共享原语（与内核 `kernel/dsp/biquad.zig` 同式，`w0` 以
 * double 计算后落回 float），本文件只保留路由 / 参数管理。
 *
 * 内核路由（对齐 equalizer.c）：HAS_ARCHOERA_KERNEL 时优先经
 * zk_dsp_lowfreq_*，create 失败回退下方纯 C 实现；内核库缺失则纯 C。
 */
#include "lowfreq.h"
#include "dsp_biquad.h"
#include "era_log.h"
#include <stdlib.h>
#include <string.h>
#include <math.h>

#if defined(HAS_ARCHOERA_KERNEL)
#include "../include/kernel_bridge.h"
#endif

#define LOG_TAG "[audio-engine:lowfreq]"
#include <stdio.h>

/* Butterworth 品质因数（阶数 2 高通 / 低架斜率 S=1） */
#define LOWFREQ_BUTTER_Q 0.7071f
#define LOWFREQ_DEFAULT_HPF_FREQ 20.0f
#define LOWFREQ_DEFAULT_BASS_FREQ 100.0f

struct LowFreq {
    int sample_rate;
    int channels;
    bool enabled;
    bool hpf_enabled;
    float hpf_freq;
    int hpf_order;
    float bass_gain_db;
    float bass_freq;
    EraBiquadState *hpf1; /* 一阶高通每声道；内核路径下为 NULL */
    EraBiquadState *hpf2; /* 二阶高通每声道 */
    EraBiquadState *bass; /* bass shelf 每声道 */
#if defined(HAS_ARCHOERA_KERNEL)
    ZkDspLowFreq *zk; /* 非 NULL → 内核实现（优先） */
#endif
};

LowFreq* lowfreq_create(int sample_rate, int channels)
{
    if (sample_rate <= 0 || channels <= 0) return NULL;

    LowFreq *lf = calloc(1, sizeof(*lf));
    if (!lf) return NULL;

    lf->sample_rate = sample_rate;
    lf->channels = channels;
    lf->enabled = false;
    lf->hpf_enabled = false;
    lf->hpf_freq = LOWFREQ_DEFAULT_HPF_FREQ;
    lf->hpf_order = 2;
    lf->bass_gain_db = 0.0f;
    lf->bass_freq = LOWFREQ_DEFAULT_BASS_FREQ;

#if defined(HAS_ARCHOERA_KERNEL)
    lf->zk = zk_dsp_lowfreq_create(sample_rate, channels);
    if (!lf->zk) {
        lf->hpf1 = calloc((size_t)channels, sizeof(EraBiquadState));
        lf->hpf2 = calloc((size_t)channels, sizeof(EraBiquadState));
        lf->bass = calloc((size_t)channels, sizeof(EraBiquadState));
        if (!lf->hpf1 || !lf->hpf2 || !lf->bass) {
            free(lf->hpf1); free(lf->hpf2); free(lf->bass);
            free(lf);
            return NULL;
        }
    }
#else
    lf->hpf1 = calloc((size_t)channels, sizeof(EraBiquadState));
    lf->hpf2 = calloc((size_t)channels, sizeof(EraBiquadState));
    lf->bass = calloc((size_t)channels, sizeof(EraBiquadState));
    if (!lf->hpf1 || !lf->hpf2 || !lf->bass) {
        free(lf->hpf1); free(lf->hpf2); free(lf->bass);
        free(lf);
        return NULL;
    }
#endif

    ERA_LOGI(NULL, "%s created: %d Hz / %d ch\n", LOG_TAG, sample_rate, channels);
    return lf;
}

void lowfreq_set_enabled(LowFreq *lf, bool enabled)
{
    if (!lf) return;
    lf->enabled = enabled;
#if defined(HAS_ARCHOERA_KERNEL)
    if (lf->zk) {
        zk_dsp_lowfreq_set_enabled(lf->zk, enabled ? 1 : 0);
        return;
    }
#endif
}

void lowfreq_set_hpf(LowFreq *lf, float freq, int order)
{
    if (!lf) return;
    if (!(freq > 0.0f) || !isfinite(freq)) {
        lf->hpf_enabled = false;
#if defined(HAS_ARCHOERA_KERNEL)
        if (lf->zk) zk_dsp_lowfreq_set_hpf(lf->zk, freq, order);
#endif
        return;
    }
    lf->hpf_enabled = true;
    lf->hpf_order = (order <= 1) ? 1 : 2;
    lf->hpf_freq = era_dsp_clamp_freq(freq, lf->sample_rate, 1.0f);

#if defined(HAS_ARCHOERA_KERNEL)
    if (lf->zk) {
        zk_dsp_lowfreq_set_hpf(lf->zk, freq, order);
        return;
    }
#endif

    for (int ch = 0; ch < lf->channels; ch++) {
        if (lf->hpf_order == 1) {
            era_biquad_first_order_high_pass(&lf->hpf1[ch], lf->hpf_freq, lf->sample_rate);
            era_biquad_reset(&lf->hpf1[ch]);
        } else {
            era_biquad_high_pass(&lf->hpf2[ch], lf->hpf_freq, LOWFREQ_BUTTER_Q, lf->sample_rate);
            era_biquad_reset(&lf->hpf2[ch]);
        }
    }
}

void lowfreq_set_bass(LowFreq *lf, float gain_db, float freq)
{
    if (!lf) return;
    lf->bass_gain_db = era_dsp_sanitize_gain(gain_db);
    lf->bass_freq = era_dsp_clamp_freq(freq, lf->sample_rate, 1.0f);

#if defined(HAS_ARCHOERA_KERNEL)
    if (lf->zk) {
        zk_dsp_lowfreq_set_bass(lf->zk, gain_db, freq);
        return;
    }
#endif

    for (int ch = 0; ch < lf->channels; ch++) {
        era_biquad_low_shelf(&lf->bass[ch], lf->bass_freq, LOWFREQ_BUTTER_Q,
                             lf->bass_gain_db, lf->sample_rate);
    }
}

void lowfreq_process(LowFreq *lf, float *pcm, int samples)
{
    if (!lf || !pcm || samples <= 0) return;

    /* C 侧镜像门控（与内核 era_lowfreq_process 的首两行判定一致）：默认禁用
     * 或 HPF/bass 均未启用时直接返回，免去每块内核 FFI 调用。 */
    if (!lf->enabled) return;
    bool hpf_active = lf->hpf_enabled;
    bool bass_active = lf->bass_gain_db != 0.0f;
    if (!hpf_active && !bass_active) return;

#if defined(HAS_ARCHOERA_KERNEL)
    if (lf->zk) {
        zk_dsp_lowfreq_process(lf->zk, pcm, samples);
        return;
    }
#endif

    for (int ch = 0; ch < lf->channels; ch++) {
        EraBiquadState *hf = (lf->hpf_order == 1) ? &lf->hpf1[ch] : &lf->hpf2[ch];
        EraBiquadState *bf = &lf->bass[ch];
        for (int i = 0; i < samples; i++) {
            float x = pcm[i * lf->channels + ch];
            if (hpf_active) x = era_biquad_tick(hf, x);
            if (bass_active) x = era_biquad_tick(bf, x);
            pcm[i * lf->channels + ch] = x;
        }
    }
}

void lowfreq_destroy(LowFreq *lf)
{
    if (!lf) return;
#if defined(HAS_ARCHOERA_KERNEL)
    if (lf->zk) zk_dsp_lowfreq_destroy(lf->zk);
#endif
    if (lf->hpf1) free(lf->hpf1);
    if (lf->hpf2) free(lf->hpf2);
    if (lf->bass) free(lf->bass);
    free(lf);
}
