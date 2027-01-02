// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/**
 * reverb.c — 卷积混响 C 薄封装（docs/audio-convolution-reverb.md §4 / §5.2）
 *
 * 内核 `zk_dsp_reverb_*` 路由 + IR 预处理（声道映射、8s 截断、尾音截断、
 * 能量归一化、有限值清理）+ 内置程序化预设（room/hall/plate，固定种子）+
 * 用户文件导入（FFmpeg 解码/重采样）+ 进程级 IR 分区缓存（LRU 32 MiB）。
 */
#include "reverb.h"
#include "decoder.h"
#include "resampler.h"
#include "era_log.h"
#include "compat/pthread.h"

#include <libavutil/samplefmt.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(HAS_ARCHOERA_KERNEL)
#include "../include/kernel_bridge.h"
#endif

#define LOG_TAG "[audio-engine:reverb]"

#define REVERB_DEFAULT_PARTITION 512
#define REVERB_MAX_SECONDS        8.0
#define REVERB_MIN_FRAMES         32
#define REVERB_TRIM_DB           -60.0f
#define REVERB_KEEP_ENERGY_RATIO  0.999
#define REVERB_IR_CACHE_BUDGET    (32ULL * 1024ULL * 1024ULL)

struct ReverbIr {
    int sample_rate;
    int channels;
    int frames;
    int partition_frames;
    int quality;
    int refs;
#if defined(HAS_ARCHOERA_KERNEL)
    ZkReverbIr *zk;
#endif
};

struct Reverb {
    int sample_rate;
    int channels;
    int quality;
    bool enabled;
    float wet;
    float predelay_ms;
    ReverbIr *ir; /* 持有的 wrapper 引用（kernel 内部另有引用） */
#if defined(HAS_ARCHOERA_KERNEL)
    ZkDspReverb *zk;
#endif
};

static int clamp_quality(int quality)
{
    if (quality < REVERB_QUALITY_ECO || quality > REVERB_QUALITY_LOW_LATENCY)
        return REVERB_QUALITY_BALANCED;
    return quality;
}

static const char *quality_name(int quality)
{
    switch (quality) {
    case REVERB_QUALITY_ECO: return "eco";
    case REVERB_QUALITY_LOW_LATENCY: return "low_latency";
    default: return "balanced";
    }
}

/* ── 进程级 IR 缓存（LRU，32 MiB） ─────────────────────────────────── */

typedef struct IrCacheEntry {
    struct IrCacheEntry *prev;
    struct IrCacheEntry *next;
    char key[192];
    ReverbIr *ir;
    size_t bytes;
} IrCacheEntry;

static pthread_once_t g_reverb_once = PTHREAD_ONCE_INIT;
static pthread_mutex_t g_reverb_mu;
static IrCacheEntry *g_cache_head; /* 最近使用 */
static IrCacheEntry *g_cache_tail; /* 最久未用 */
static size_t g_cache_bytes;

static void reverb_once_init(void)
{
    pthread_mutex_init(&g_reverb_mu, NULL);
}

static void reverb_lock(void)
{
    pthread_once(&g_reverb_once, reverb_once_init);
    pthread_mutex_lock(&g_reverb_mu);
}

static void reverb_unlock(void)
{
    pthread_mutex_unlock(&g_reverb_mu);
}

/* 调用方须持锁；仅改 wrapper refs，不释放。 */
static void ir_refs_inc_locked(ReverbIr *ir) { ir->refs++; }

static size_t ir_estimate_bytes(int frames, int channels, int partition)
{
    if (frames <= 0 || channels <= 0 || partition <= 0) return 0;
    size_t pcm = (size_t)frames * (size_t)channels * sizeof(float);
    int parts = (frames + partition - 1) / partition;
    int bins = partition + 1; /* N/2 + 1 = partition + 1 */
    size_t spec = (size_t)parts * (size_t)channels * (size_t)bins * 8U;
    return pcm + spec + 64U;
}

static void cache_unlink_locked(IrCacheEntry *e)
{
    if (e->prev) e->prev->next = e->next;
    else g_cache_head = e->next;
    if (e->next) e->next->prev = e->prev;
    else g_cache_tail = e->prev;
    e->prev = e->next = NULL;
}

static void cache_push_front_locked(IrCacheEntry *e)
{
    e->prev = NULL;
    e->next = g_cache_head;
    if (g_cache_head) g_cache_head->prev = e;
    else g_cache_tail = e;
    g_cache_head = e;
}

/* 须持锁：查找命中时移到队首并增加 wrapper 引用。 */
static ReverbIr *cache_lookup_locked(const char *key)
{
    for (IrCacheEntry *e = g_cache_head; e; e = e->next) {
        if (strcmp(e->key, key) == 0) {
            if (e != g_cache_head) {
                cache_unlink_locked(e);
                cache_push_front_locked(e);
            }
            ir_refs_inc_locked(e->ir);
            return e->ir;
        }
    }
    return NULL;
}

static void ir_free_wrapper(ReverbIr *ir);

/* 须持锁：淘汰尾部直到预算满足（受引用保护的 IR 释放缓存引用后仍活）。 */
static void cache_evict_locked(void)
{
    while (g_cache_bytes > REVERB_IR_CACHE_BUDGET && g_cache_tail) {
        IrCacheEntry *e = g_cache_tail;
        cache_unlink_locked(e);
        g_cache_bytes -= e->bytes;
        ReverbIr *ir = e->ir;
        free(e);
        ir->refs--;
        if (ir->refs == 0) {
            ReverbIr *dead = ir;
            /* 缓存条目唯一引用：释放内核 IR；不重入锁。 */
#if defined(HAS_ARCHOERA_KERNEL)
            if (dead->zk) zk_dsp_reverb_ir_release(dead->zk);
#endif
            free(dead);
        }
    }
}

/* 须持锁：插入缓存并持有 1 个 wrapper 引用。 */
static void cache_insert_locked(const char *key, ReverbIr *ir, size_t bytes)
{
    IrCacheEntry *e = (IrCacheEntry *)calloc(1, sizeof(*e));
    if (!e) return; /* 缓存失败不影响功能（调用方保有引用） */
    snprintf(e->key, sizeof(e->key), "%s", key);
    e->ir = ir;
    e->bytes = bytes;
    ir->refs++;
    cache_push_front_locked(e);
    g_cache_bytes += bytes;
    cache_evict_locked();
}

unsigned long long reverb_ir_cache_bytes(void)
{
    unsigned long long v;
    reverb_lock();
    v = (unsigned long long)g_cache_bytes;
    reverb_unlock();
    return v;
}

/* 调用方须持锁释放 wrapper refs；返回 1 表示归零可释放。 */
static int ir_drop_ref_locked(ReverbIr *ir)
{
    if (!ir) return 0;
    if (ir->refs > 0) ir->refs--;
    return ir->refs == 0;
}

static void ir_free_wrapper(ReverbIr *ir)
{
    if (!ir) return;
#if defined(HAS_ARCHOERA_KERNEL)
    if (ir->zk) zk_dsp_reverb_ir_release(ir->zk);
#endif
    free(ir);
}

void reverb_ir_retain(ReverbIr *ir)
{
    if (!ir) return;
    reverb_lock();
    ir_refs_inc_locked(ir);
    reverb_unlock();
}

void reverb_ir_release(ReverbIr *ir)
{
    if (!ir) return;
    int dead;
    reverb_lock();
    dead = ir_drop_ref_locked(ir);
    reverb_unlock();
    if (dead) ir_free_wrapper(ir);
}

int reverb_ir_frames(const ReverbIr *ir) { return ir ? ir->frames : 0; }
int reverb_ir_channels(const ReverbIr *ir) { return ir ? ir->channels : 0; }
int reverb_ir_sample_rate(const ReverbIr *ir) { return ir ? ir->sample_rate : 0; }
int reverb_ir_quality(const ReverbIr *ir) { return ir ? ir->quality : -1; }

/* ── IR 预处理 ─────────────────────────────────────────────────────── */

static void set_err(char *errbuf, int errcap, const char *msg)
{
    if (errbuf && errcap > 0) snprintf(errbuf, (size_t)errcap, "%s", msg);
}

/* 预处理：非有限清理 → 尾音截断（-60 dB 且 99.9% 能量）→ 能量归一化。
 * 成功返回 0 并更新 *frames_io；失败 -1。 */
static int ir_preprocess(float *pcm, int *frames_io, int channels)
{
    int frames = *frames_io;
    if (!pcm || frames <= 0 || channels <= 0) return -1;

    size_t total = (size_t)frames * (size_t)channels;
    for (size_t i = 0; i < total; i++) {
        if (!isfinite(pcm[i])) pcm[i] = 0.0f;
    }

    float peak = 0.0f;
    double total_energy = 0.0;
    for (size_t i = 0; i < total; i++) {
        float a = fabsf(pcm[i]);
        if (a > peak) peak = a;
        total_energy += (double)pcm[i] * (double)pcm[i];
    }
    if (!(peak > 0.0f) || !(total_energy > 0.0)) return -1;

    /* 阈值截断：保留最后一个高于 -60 dB 峰值的帧 */
    float thresh = peak * 1.0e-3f; /* -60 dB */
    int keep_thresh = frames;
    while (keep_thresh > 1) {
        int t = keep_thresh - 1;
        bool loud = false;
        for (int ch = 0; ch < channels; ch++) {
            if (fabsf(pcm[(size_t)t * channels + ch]) >= thresh) { loud = true; break; }
        }
        if (loud) break;
        keep_thresh--;
    }

    /* 能量截断：保留累计能量达到 99.9% 的位置 */
    double target = total_energy * REVERB_KEEP_ENERGY_RATIO;
    double acc = 0.0;
    int keep_energy = frames;
    for (int t = 0; t < frames; t++) {
        for (int ch = 0; ch < channels; ch++) {
            double v = pcm[(size_t)t * channels + ch];
            acc += v * v;
        }
        if (acc >= target) { keep_energy = t + 1; break; }
    }

    int keep = keep_thresh > keep_energy ? keep_thresh : keep_energy;
    if (keep > frames) keep = frames;
    if (keep < REVERB_MIN_FRAMES) keep = frames < REVERB_MIN_FRAMES ? frames : REVERB_MIN_FRAMES;

    /* 归一化（按保留段能量；能量统一保证不同预设有可比湿声电平） */
    double energy = 0.0;
    size_t kept = (size_t)keep * (size_t)channels;
    for (size_t i = 0; i < kept; i++) energy += (double)pcm[i] * (double)pcm[i];
    if (!(energy > 0.0)) return -1;
    float scale = (float)(1.0 / sqrt(energy));
    for (size_t i = 0; i < kept; i++) pcm[i] *= scale;

    *frames_io = keep;
    return 0;
}

static uint64_t fnv1a64(const void *data, size_t len)
{
    const unsigned char *p = (const unsigned char *)data;
    uint64_t h = 1469598103934665603ULL;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint64_t)p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

/* 由已预处理 PCM 构建（或命中缓存）IR；返回给调用方的 wrapper 引用（refs>=1）。
 * pcm 所有权仍归调用方。 */
static ReverbIr *ir_build_from_pcm(int sample_rate, int channels,
                                   int frames, const float *pcm,
                                   const char *prefix, uint64_t content_hash,
                                   int quality, char *errbuf, int errcap)
{
#if !defined(HAS_ARCHOERA_KERNEL)
    (void)sample_rate; (void)channels; (void)frames; (void)pcm;
    (void)prefix; (void)content_hash; (void)quality;
    set_err(errbuf, errcap, "EraAudio kernel not linked, reverb unavailable");
    return NULL;
#else
    quality = clamp_quality(quality);
    if (frames <= 0 || channels <= 0) {
        set_err(errbuf, errcap, "IR empty or invalid channels");
        return NULL;
    }
    uint64_t h = content_hash;
    if (h == 0) h = fnv1a64(pcm, (size_t)frames * (size_t)channels * sizeof(float));
    char key[192];
    if (prefix && prefix[0]) {
        snprintf(key, sizeof(key), "%s:%d:%d:%s:%016llx",
                 prefix, sample_rate, channels, quality_name(quality),
                 (unsigned long long)h);
    } else {
        snprintf(key, sizeof(key), "ir:%d:%d:%s:%016llx",
                 sample_rate, channels, quality_name(quality),
                 (unsigned long long)h);
    }

    reverb_lock();
    ReverbIr *hit = cache_lookup_locked(key);
    reverb_unlock();
    if (hit) return hit;

    ZkReverbIr *zk = zk_dsp_reverb_ir_create_ex(sample_rate, channels, quality,
                                                frames, pcm);
    if (!zk) {
        set_err(errbuf, errcap, "IR precompile failed (invalid params or out of memory)");
        return NULL;
    }

    ReverbIr *ir = (ReverbIr *)calloc(1, sizeof(*ir));
    if (!ir) {
        zk_dsp_reverb_ir_release(zk);
        set_err(errbuf, errcap, "internal IR alloc failed");
        return NULL;
    }
    ir->sample_rate = sample_rate;
    ir->channels = channels;
    ir->frames = frames;
    ir->partition_frames = REVERB_DEFAULT_PARTITION;
    ir->quality = quality;
    ir->refs = 1; /* 调用方持有 */
    ir->zk = zk;

    size_t bytes = ir_estimate_bytes(frames, channels, REVERB_DEFAULT_PARTITION);
    reverb_lock();
    /* 并发竞态：另一线程可能已插入同一键 → 复用缓存条目 */
    ReverbIr *existing = NULL;
    for (IrCacheEntry *e = g_cache_head; e; e = e->next) {
        if (strcmp(e->key, key) == 0) { existing = e->ir; break; }
    }
    if (existing) {
        ir_refs_inc_locked(existing);
        reverb_unlock();
        ir_free_wrapper(ir);
        return existing;
    }
    /* cache_insert_locked 会再 +1 作为缓存持有，调用方仍持原始 1 引用 */
    cache_insert_locked(key, ir, bytes);
    reverb_unlock();
    return ir;
#endif
}

/* ── 内置程序化预设（固定种子；仅生成阶段用确定性 PRNG） ───────────
 *
 * 生成模型（借鉴公开的混响合成实践，见 docs/audio-convolution-reverb.md §4.2）：
 *   - 早期反射：每声道独立的稀疏脉冲簇（时间分布 + 符号/幅度随机 + 声道 ITD），
 *     过 6 kHz 一阶低通避免刺耳单样本尖峰；
 *   - 晚期尾音：高质量 64 位 PRNG 白噪声 → 4 频带一阶低通分解（低频→高频），
 *     各频带按各自的 T60 独立指数衰减（模拟高频空气吸收更快衰减）；
 *   - 扩散淡入：尾音按扩散时间常数从 0 平滑升起，避免起点突兀；
 *   - 立体声：独立声道噪声 + 公共噪声按 width 混合，控制相关性与声场宽度。
 * 随机数只在生成阶段使用；运行时仍是固定 IR 的确定性卷积。
 */

#define REVERB_EARLY_MAX_TAPS 24
#define REVERB_MODAL_MAX 10

typedef struct {
    const char *id;
    double duration_s;
    double t60_s;        /* 中频 RT60 */
    double t60_mult[4];  /* 低 / 中 / 中高 / 高 4 频带 T60 相对倍数 */
    double diff_ms;      /* 尾音扩散淡入时间常数 */
    double early_ms;     /* 早期反射窗口 */
    int early_taps;      /* 稀疏早期反射个数（每声道） */
    double early_gain;
    double tail_gain;
    double width;        /* 0..1：1 = 左右完全去相关 */
    double band_cut[3];  /* 4 频带分解的 3 个低通截止 (Hz) */
    double band_w[4];    /* 频带权重 */
    double early_cut_hz; /* 早期反射整形低通截止 */
    double low_cut_hz;   /* 输出一阶高通截止（去次声/直流） */
    double modal_gain;   /* 小空间低频模态层增益（0 = 关闭） */
    int modal_count;     /* 模态个数（<= REVERB_MODAL_MAX） */
    double modal_hz_max; /* 模态最高频率 */
    uint64_t seed;       /* 固定种子（π 十进制/十六进制展开的 64 位分块） */
} PresetDef;

/* RT60 参考：vocal booth 0.1–0.2 s、control room 0.2–0.3 s、
   living room 0.4–0.5 s、concert hall 1.4–2.0 s、cathedral 4 s+；
   plate 为硬件板式混响（0.5–2 s，高频衰减慢、扩散快）。 */
static const PresetDef g_presets[] = {
    { "booth", 0.55, 0.14,
      { 1.05, 1.00, 0.85, 0.60 },
      1.2, 16.0, 6, 0.95, 0.55, 0.35,
      { 350.0, 1300.0, 4800.0 }, { 0.80, 1.00, 0.95, 0.60 },
      7000.0, 55.0, 0.50, 8, 320.0,
      0x243F6A8885A308D3ULL },
    { "studio", 0.85, 0.28,
      { 1.00, 1.00, 0.85, 0.62 },
      3.5, 32.0, 10, 1.05, 0.75, 0.48,
      { 320.0, 1250.0, 5000.0 }, { 0.62, 1.00, 1.02, 0.82 },
      8000.0, 45.0, 0.35, 6, 400.0,
      0x13198A2E03707344ULL },
    { "room", 0.90, 0.34,
      { 1.15, 1.00, 0.72, 0.42 },
      7.0, 55.0, 10, 1.25, 0.72, 0.72,
      { 300.0, 1200.0, 4500.0 }, { 0.75, 0.95, 1.00, 0.78 },
      6000.0, 40.0, 0.30, 6, 420.0,
      0xA4093822299F31D0ULL },
    { "chamber", 1.70, 0.85,
      { 1.18, 1.00, 0.80, 0.55 },
      12.0, 55.0, 16, 0.95, 0.90, 0.88,
      { 260.0, 1000.0, 4200.0 }, { 0.78, 1.00, 0.98, 0.75 },
      6000.0, 32.0, 0.15, 4, 260.0,
      0x082EFA98EC4E6C89ULL },
    { "club", 2.00, 1.15,
      { 1.25, 1.00, 0.78, 0.48 },
      14.0, 60.0, 16, 1.15, 0.95, 0.82,
      { 280.0, 1100.0, 3800.0 }, { 0.90, 1.00, 0.90, 0.65 },
      5800.0, 30.0, 0.10, 4, 240.0,
      0x452821E638D01377ULL },
    { "stage", 2.50, 1.40,
      { 1.15, 1.00, 0.78, 0.50 },
      18.0, 75.0, 18, 1.20, 0.92, 0.92,
      { 260.0, 1050.0, 4200.0 }, { 0.80, 1.00, 0.98, 0.72 },
      6200.0, 28.0, 0.00, 0, 0.0,
      0xBE5466CF34E90C6CULL },
    { "hall", 3.20, 1.75,
      { 1.18, 1.00, 0.72, 0.38 },
      32.0, 85.0, 14, 0.70, 1.00, 0.95,
      { 250.0, 1000.0, 4000.0 }, { 0.80, 1.00, 0.95, 0.68 },
      4800.0, 25.0, 0.00, 0, 0.0,
      0xC0AC29B7C97C50DDULL },
    { "cathedral", 4.40, 3.60,
      { 1.25, 1.00, 0.65, 0.32 },
      55.0, 110.0, 12, 0.55, 1.00, 0.98,
      { 220.0, 900.0, 3600.0 }, { 0.95, 1.00, 0.90, 0.58 },
      4200.0, 22.0, 0.00, 0, 0.0,
      0x3F84D5B5B5470917ULL },
    { "cave", 4.00, 3.00,
      { 1.45, 1.00, 0.55, 0.22 },
      45.0, 120.0, 8, 0.45, 1.00, 0.90,
      { 200.0, 800.0, 3000.0 }, { 1.05, 1.00, 0.80, 0.45 },
      3200.0, 20.0, 0.00, 0, 0.0,
      0x9216D5D98979FB1BULL },
    { "plate", 2.40, 1.05,
      { 0.80, 1.00, 0.92, 0.78 },
      2.5, 26.0, 18, 0.85, 1.00, 0.97,
      { 420.0, 1600.0, 6000.0 }, { 0.52, 1.00, 1.12, 1.00 },
      9000.0, 35.0, 0.00, 0, 0.0,
      0xD1310BA698DFB5ACULL },
    { "plate_bright", 1.80, 0.75,
      { 0.65, 1.00, 1.02, 0.90 },
      1.8, 20.0, 20, 0.80, 1.00, 0.98,
      { 500.0, 2000.0, 7000.0 }, { 0.42, 0.95, 1.15, 1.08 },
      10000.0, 45.0, 0.00, 0, 0.0,
      0x2FFD72DBD01ADFB7ULL },
    { "arena", 3.80, 2.60,
      { 1.30, 1.00, 0.75, 0.45 },
      40.0, 95.0, 16, 1.05, 1.00, 0.97,
      { 240.0, 950.0, 3800.0 }, { 0.88, 1.00, 0.92, 0.64 },
      5200.0, 24.0, 0.00, 0, 0.0,
      0xB8E1AFED6A267E96ULL },
};

int reverb_is_builtin_preset(const char *id)
{
    if (!id) return 0;
    for (size_t i = 0; i < sizeof(g_presets) / sizeof(g_presets[0]); i++) {
        if (strcmp(id, g_presets[i].id) == 0) return 1;
    }
    return 0;
}

typedef struct { uint64_t s[4]; } IrRng;

static inline uint64_t rotl64(uint64_t x, int k)
{
    return (x << k) | (x >> (64 - k));
}

/* SplitMix64 混合步 + xoshiro256** 生成器（64 位高质量 PRNG，仅生成阶段用；
   算法出自 Blackman/Vigna 的公共领域参考实现，此处使用自有命名）。 */
static uint64_t mix64(uint64_t z)
{
    z += 0x9E3779B97F4A7C15ULL;
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
    return z ^ (z >> 31);
}

static void ir_rng_init(IrRng *r, uint64_t seed)
{
    uint64_t x = seed;
    for (int i = 0; i < 4; i++) x = mix64(x);
    r->s[0] = mix64(x + 1ULL);
    r->s[1] = mix64(x + 2ULL);
    r->s[2] = mix64(x + 3ULL);
    r->s[3] = mix64(x + 4ULL);
    if ((r->s[0] | r->s[1] | r->s[2] | r->s[3]) == 0) r->s[0] = 1ULL;
}

static uint64_t ir_rng_next(IrRng *r)
{
    const uint64_t result = rotl64(r->s[1] * 5ULL, 7) * 9ULL;
    const uint64_t t = r->s[1] << 17;
    r->s[2] ^= r->s[0];
    r->s[3] ^= r->s[1];
    r->s[1] ^= r->s[2];
    r->s[0] ^= r->s[3];
    r->s[2] ^= t;
    r->s[3] = rotl64(r->s[3], 45);
    return result;
}

static double ir_rng_unit(IrRng *r)
{
    return (double)(ir_rng_next(r) >> 11) * (1.0 / 9007199254740992.0);
}

static double ir_rng_bipolar(IrRng *r)
{
    return ir_rng_unit(r) * 2.0 - 1.0;
}

typedef struct { int idx; double amp; } EarlyTap;

/* 低模态振荡器（阻尼正弦）：给小房间/隔音间增加箱体共振与模态密度。 */
typedef struct {
    double re;
    double im;
    double rot_c;
    double rot_s;
    double env;
    double env_mul;
    double amp;
} ModalOsc;

typedef struct {
    IrRng rng;
    double lp[3];
    double lp_a[3];
    double env[4];
    double env_mul[4];
    double diff;
    double diff_a;
    double early_lp;
    EarlyTap taps[REVERB_EARLY_MAX_TAPS];
    int ntaps;
    int next_tap;
    ModalOsc modal[REVERB_MODAL_MAX];
    int nmodals;
    double body_fade;
    double body_fade_a;
    double hp_lp;
    double hp_a;
} ChSynth;

static void build_early_taps(const PresetDef *def, int sample_rate, int frames,
                             int ch, ChSynth *st)
{
    IrRng erng;
    uint64_t ch_salt = mix64(def->seed ^ (0x9E3779B97F4A7C15ULL * (uint64_t)(ch + 1)));
    ir_rng_init(&erng, ch_salt ^ 0xE7E1A5C3B2D49F11ULL);
    int want = def->early_taps;
    if (want > REVERB_EARLY_MAX_TAPS) want = REVERB_EARLY_MAX_TAPS;
    int count = 0;
    for (int k = 0; k < want; k++) {
        double u = ir_rng_unit(&erng);
        double u2 = ir_rng_unit(&erng);
        double sign = ir_rng_unit(&erng) < 0.5 ? -1.0 : 1.0;
        double t_ms = def->early_ms * pow(u, 1.35);
        if (ch > 0) t_ms += (double)ch * 0.40 * (0.35 + 0.65 * u2);
        int idx = (int)(t_ms * (double)sample_rate / 1000.0 + 0.5);
        if (idx < 0 || idx >= frames) continue;
        double norm = t_ms / (def->early_ms + 1e-9);
        double env = 1.0 - 0.85 * norm;
        if (env < 0.0) env = 0.0;
        env = pow(env, 1.6);
        double amp = sign * (0.35 + 0.55 * u2) * (0.30 + 0.70 * env);
        /* 按下标升序插入，保证采样循环线性推进 */
        int pos = count;
        while (pos > 0 && st->taps[pos - 1].idx > idx) {
            st->taps[pos] = st->taps[pos - 1];
            pos--;
        }
        st->taps[pos].idx = idx;
        st->taps[pos].amp = amp;
        count++;
    }
    st->ntaps = count;
    st->next_tap = 0;
}

static void build_modals(const PresetDef *def, int sample_rate, int ch, ChSynth *st)
{
    int want = def->modal_count;
    if (want < 0) want = 0;
    if (want > REVERB_MODAL_MAX) want = REVERB_MODAL_MAX;
    if (def->modal_gain <= 0.0 || def->modal_hz_max <= 80.0) want = 0;
    st->nmodals = want;
    if (want == 0) return;

    const double pi2 = 6.283185307179586;
    IrRng mrng;
    uint64_t salt = mix64(def->seed ^ (0x9E3779B97F4A7C15ULL * (uint64_t)(ch + 3)));
    ir_rng_init(&mrng, salt ^ 0x5D7A3C1F9E2B4861ULL);
    const double f_lo = 75.0;
    const double f_hi = def->modal_hz_max;
    const double log_lo = log(f_lo);
    const double log_hi = log(f_hi);
    for (int k = 0; k < want; k++) {
        double u = ir_rng_unit(&mrng);
        double u_amp = ir_rng_unit(&mrng);
        double u_phase = ir_rng_unit(&mrng);
        double u_t60 = ir_rng_unit(&mrng);
        double f = exp(log_lo + (log_hi - log_lo) * u);
        f *= 0.97 + 0.06 * u_phase; /* 轻微去整数倍，避免过于规则 */
        double w = pi2 * f / (double)sample_rate;
        double phase = pi2 * u_phase;
        double t60 = def->t60_s * (0.78 + 0.44 * u_t60);
        if (t60 < 0.05) t60 = 0.05;
        ModalOsc *m = &st->modal[k];
        m->re = cos(phase);
        m->im = sin(phase);
        m->rot_c = cos(w);
        m->rot_s = sin(w);
        m->env = 1.0;
        m->env_mul = exp(-6.907755278982137 / (t60 * (double)sample_rate));
        m->amp = def->modal_gain * (0.30 + 0.70 * u_amp) / sqrt((double)want);
    }
}

static float *synth_preset_pcm(const PresetDef *def, int sample_rate, int channels,
                               int *frames_out)
{
    if (!def || sample_rate <= 0 || channels <= 0 || channels > 2) return NULL;
    int frames = (int)(def->duration_s * (double)sample_rate);
    if (frames < 64) frames = 64;
    float *pcm = (float *)calloc((size_t)frames * (size_t)channels, sizeof(float));
    if (!pcm) return NULL;

    const double pi2 = 6.283185307179586;
    double width = def->width;
    if (width < 0.0) width = 0.0;
    if (width > 1.0) width = 1.0;
    double a_ch = channels == 2 ? sqrt(width) : 1.0;
    double a_cm = channels == 2 ? sqrt(1.0 - width) : 0.0;

    double early_cut = def->early_cut_hz > 0.0 ? def->early_cut_hz : 6000.0;
    if (early_cut > 0.40 * (double)sample_rate) early_cut = 0.40 * (double)sample_rate;
    double e_a = 1.0 - exp(-pi2 * early_cut / (double)sample_rate);
    double low_cut = def->low_cut_hz > 0.0 ? def->low_cut_hz : 20.0;
    if (low_cut > 0.20 * (double)sample_rate) low_cut = 0.20 * (double)sample_rate;
    double hp_a = 1.0 - exp(-pi2 * low_cut / (double)sample_rate);
    double body_a = 1.0 - exp(-1.0 / (0.0015 * (double)sample_rate));
    double e_comp = 1.0;
    if (e_a > 1e-6 && e_a < 1.0) {
        double e_energy = e_a / (2.0 - e_a);
        if (e_energy > 1e-9) e_comp = 1.0 / sqrt(e_energy);
    }

    ChSynth st[2];
    memset(st, 0, sizeof(st));
    for (int ch = 0; ch < channels; ch++) {
        uint64_t salt = mix64(def->seed ^ (0x9E3779B97F4A7C15ULL * (uint64_t)(ch + 1)));
        ir_rng_init(&st[ch].rng, salt ^ 0xA0761D6478BD642FULL);
        for (int b = 0; b < 3; b++) {
            double fc = def->band_cut[b];
            if (fc > 0.45 * (double)sample_rate) fc = 0.45 * (double)sample_rate;
            if (fc < 10.0) fc = 10.0;
            st[ch].lp_a[b] = 1.0 - exp(-pi2 * fc / (double)sample_rate);
        }
        for (int b = 0; b < 4; b++) {
            double mult = def->t60_mult[b];
            if (mult < 0.02) mult = 0.02;
            double t60 = def->t60_s * mult;
            if (t60 < 0.02) t60 = 0.02;
            st[ch].env[b] = 1.0;
            st[ch].env_mul[b] = exp(-6.907755278982137 / (t60 * (double)sample_rate));
        }
        double diff_s = def->diff_ms / 1000.0;
        if (diff_s < 0.0002) diff_s = 0.0002;
        st[ch].diff = 0.0;
        st[ch].diff_a = 1.0 - exp(-1.0 / (diff_s * (double)sample_rate));
        st[ch].body_fade = 0.0;
        st[ch].body_fade_a = body_a;
        st[ch].hp_lp = 0.0;
        st[ch].hp_a = hp_a;
        build_early_taps(def, sample_rate, frames, ch, &st[ch]);
        build_modals(def, sample_rate, ch, &st[ch]);
    }

    IrRng common_rng;
    ir_rng_init(&common_rng, mix64(def->seed ^ 0xD6E8FEB86659FD93ULL));

    for (int t = 0; t < frames; t++) {
        double common = ir_rng_bipolar(&common_rng);
        for (int ch = 0; ch < channels; ch++) {
            ChSynth *c = &st[ch];

            /* 稀疏早期反射激励 + 一阶低通整形 */
            double exc = 0.0;
            while (c->next_tap < c->ntaps && c->taps[c->next_tap].idx == t) {
                exc += c->taps[c->next_tap].amp;
                c->next_tap++;
            }
            c->early_lp += e_a * (exc - c->early_lp);
            double early = c->early_lp * e_comp * def->early_gain;

            /* 晚期扩散尾音：4 频带分解 + 频带独立指数衰减 */
            double noise = a_ch * ir_rng_bipolar(&c->rng) + a_cm * common;
            double tail = 0.0;
            for (int b = 0; b < 3; b++) {
                c->lp[b] += c->lp_a[b] * (noise - c->lp[b]);
            }
            double bands[4];
            bands[0] = c->lp[0];
            bands[1] = c->lp[1] - c->lp[0];
            bands[2] = c->lp[2] - c->lp[1];
            bands[3] = noise - c->lp[2];
            for (int b = 0; b < 4; b++) {
                c->env[b] *= c->env_mul[b];
                tail += def->band_w[b] * bands[b] * c->env[b];
            }
            c->diff += c->diff_a * (1.0 - c->diff);
            tail *= c->diff * def->tail_gain;

            /* 小空间低模态层（阻尼正弦，短淡入避免起点跳变） */
            double body = 0.0;
            for (int k = 0; k < c->nmodals; k++) {
                ModalOsc *m = &c->modal[k];
                double nr = m->re * m->rot_c - m->im * m->rot_s;
                double ni = m->re * m->rot_s + m->im * m->rot_c;
                m->re = nr;
                m->im = ni;
                m->env *= m->env_mul;
                body += m->im * m->env * m->amp;
            }
            c->body_fade += c->body_fade_a * (1.0 - c->body_fade);
            body *= c->body_fade;

            /* 一阶高通：去除次声与直流漂移，避免白占动态余量 */
            double mixed = tail + early + body;
            c->hp_lp += c->hp_a * (mixed - c->hp_lp);
            pcm[(size_t)t * channels + ch] = (float)(mixed - c->hp_lp);
        }
    }

    /* 去除直流分量（低通随机游走残余），避免直流偏置进入卷积 */
    for (int ch = 0; ch < channels; ch++) {
        double sum = 0.0;
        for (int t = 0; t < frames; t++) sum += (double)pcm[(size_t)t * channels + ch];
        double mean = sum / (double)frames;
        for (int t = 0; t < frames; t++) {
            pcm[(size_t)t * channels + ch] =
                (float)((double)pcm[(size_t)t * channels + ch] - mean);
        }
    }

    *frames_out = frames;
    return pcm;
}

static const PresetDef *find_preset(const char *id)
{
    if (!id) return NULL;
    for (size_t i = 0; i < sizeof(g_presets) / sizeof(g_presets[0]); i++) {
        if (strcmp(id, g_presets[i].id) == 0) return &g_presets[i];
    }
    return NULL;
}

ReverbIr *reverb_ir_get_preset_ex(const char *preset_id, int sample_rate,
                                  int channels, int quality)
{
    const PresetDef *def = find_preset(preset_id);
    if (!def || sample_rate <= 0 || channels <= 0 || channels > 2) return NULL;
    quality = clamp_quality(quality);
#if !defined(HAS_ARCHOERA_KERNEL)
    return NULL;
#else
    char key[192];
    snprintf(key, sizeof(key), "preset:%s:%d:%d:%s",
             def->id, sample_rate, channels, quality_name(quality));
    reverb_lock();
    ReverbIr *hit = cache_lookup_locked(key);
    reverb_unlock();
    if (hit) return hit;

    int frames = 0;
    float *pcm = synth_preset_pcm(def, sample_rate, channels, &frames);
    if (!pcm) return NULL;
    if (ir_preprocess(pcm, &frames, channels) != 0) {
        free(pcm);
        return NULL;
    }
    char prefix[64];
    snprintf(prefix, sizeof(prefix), "preset:%s", def->id);
    uint64_t h = fnv1a64(pcm, (size_t)frames * (size_t)channels * sizeof(float));
    ReverbIr *ir = ir_build_from_pcm(sample_rate, channels, frames, pcm,
                                     prefix, h, quality, NULL, 0);
    free(pcm);
    return ir;
#endif
}

ReverbIr *reverb_ir_get_preset(const char *preset_id, int sample_rate, int channels)
{
    return reverb_ir_get_preset_ex(preset_id, sample_rate, channels,
                                   REVERB_QUALITY_BALANCED);
}

/* ── 用户 IR 文件导入（FFmpeg 解码 + 重采样） ───────────────────────── */

ReverbIr *reverb_ir_import_file_ex(const char *path, int sample_rate, int channels,
                                   int quality, char *errbuf, int errcap)
{
    if (!path || !path[0]) {
        set_err(errbuf, errcap, "IR path is empty");
        return NULL;
    }
    if (sample_rate <= 0 || channels <= 0 || channels > 2) {
        set_err(errbuf, errcap, "invalid IR target sample rate/channels");
        return NULL;
    }
    quality = clamp_quality(quality);
#if !defined(HAS_ARCHOERA_KERNEL)
    (void)quality;
    set_err(errbuf, errcap, "EraAudio kernel not linked, reverb unavailable");
    return NULL;
#else
    decoder_install_log_callback();
    Decoder *dec = decoder_open(path);
    if (!dec) {
        set_err(errbuf, errcap, "cannot open IR file");
        return NULL;
    }
    int src_sr = decoder_sample_rate(dec);
    int src_ch = decoder_channels(dec);
    if (src_sr <= 0 || src_ch <= 0) {
        decoder_close(dec);
        set_err(errbuf, errcap, "invalid audio params in IR file");
        return NULL;
    }
    if (src_ch > 2) {
        decoder_close(dec);
        set_err(errbuf, errcap, "IR supports mono or stereo only");
        return NULL;
    }

    int max_frames = (int)((double)sample_rate * REVERB_MAX_SECONDS);
    if (max_frames < REVERB_MIN_FRAMES) max_frames = REVERB_MIN_FRAMES;
    float *raw = (float *)malloc((size_t)max_frames * (size_t)src_ch * sizeof(float));
    if (!raw) {
        decoder_close(dec);
        set_err(errbuf, errcap, "IR decode buffer alloc failed");
        return NULL;
    }
    int raw_frames = 0;
    bool truncated = false;

    Resampler *rs = resampler_create(src_sr, src_ch, AV_SAMPLE_FMT_NONE,
                                     sample_rate, src_ch);
    if (!rs) {
        free(raw);
        decoder_close(dec);
        set_err(errbuf, errcap, "IR resampler create failed");
        return NULL;
    }

    float *conv = NULL;
    int conv_cap = 0;
    int ret = 0;
    for (;;) {
        AVFrame *frame = NULL;
        ret = decoder_read_frame(dec, &frame);
        if (ret == 0) break;
        if (ret < 0) {
            set_err(errbuf, errcap, "IR decode failed");
            raw_frames = -1;
            break;
        }
        if (raw_frames >= max_frames) {
            truncated = true;
            av_frame_unref(frame);
            break;
        }
        if (!resampler_is_initialized(rs)) {
            int fr = frame->sample_rate > 0 ? frame->sample_rate : src_sr;
            int fch = frame->ch_layout.nb_channels > 0 ? frame->ch_layout.nb_channels : src_ch;
            if (fch <= 0 || fch > 2) {
                av_frame_unref(frame);
                set_err(errbuf, errcap, "invalid IR channel count");
                raw_frames = -1;
                break;
            }
            if (resampler_set_input_format(rs, fr, fch, frame->format) != 0) {
                av_frame_unref(frame);
                set_err(errbuf, errcap, "IR resample format unsupported");
                raw_frames = -1;
                break;
            }
        }
        int in_rate = frame->sample_rate > 0 ? frame->sample_rate : src_sr;
        int64_t max_out64 = (int64_t)frame->nb_samples * sample_rate / in_rate + 512;
        if (max_out64 <= 0 || max_out64 > 1000000) {
            av_frame_unref(frame);
            set_err(errbuf, errcap, "invalid IR frame size");
            raw_frames = -1;
            break;
        }
        int max_out = (int)max_out64;
        if (max_out > conv_cap) {
            float *nb = (float *)realloc(conv, (size_t)max_out * (size_t)src_ch * sizeof(float));
            if (!nb) {
                av_frame_unref(frame);
                set_err(errbuf, errcap, "IR parse buffer alloc failed");
                raw_frames = -1;
                break;
            }
            conv = nb;
            conv_cap = max_out;
        }
        int got = resampler_process(rs, (const uint8_t **)frame->extended_data,
                                    frame->nb_samples, conv, conv_cap);
        av_frame_unref(frame);
        if (got < 0) {
            set_err(errbuf, errcap, "IR resample failed");
            raw_frames = -1;
            break;
        }
        if (got > 0) {
            int room = max_frames - raw_frames;
            int take = got > room ? room : got;
            if (take > 0) {
                memcpy(raw + (size_t)raw_frames * (size_t)src_ch, conv,
                       (size_t)take * (size_t)src_ch * sizeof(float));
                raw_frames += take;
            }
            if (take < got || raw_frames >= max_frames) {
                truncated = true;
                break;
            }
        }
    }
    if (raw_frames >= 0 && !truncated) {
        /* flush 重采样残余 */
        int remain = max_frames - raw_frames;
        if (remain > 0) {
            if (conv_cap < remain) {
                float *nb = (float *)realloc(conv, (size_t)remain * (size_t)src_ch * sizeof(float));
                if (nb) { conv = nb; conv_cap = remain; }
            }
            if (conv && conv_cap >= remain) {
                int got = resampler_flush(rs, conv, remain);
                if (got > 0) {
                    int take = got > remain ? remain : got;
                    memcpy(raw + (size_t)raw_frames * (size_t)src_ch, conv,
                           (size_t)take * (size_t)src_ch * sizeof(float));
                    raw_frames += take;
                    if (take == remain) truncated = true;
                }
            }
        }
    }
    free(conv);
    resampler_destroy(rs);
    decoder_close(dec);

    if (raw_frames <= 0) {
        free(raw);
        if (raw_frames == 0) set_err(errbuf, errcap, "IR file has no valid audio frames");
        return NULL;
    }
    if (truncated) {
        ERA_LOGW(NULL, "%s user IR longer than %.1f s, truncated\n", LOG_TAG, REVERB_MAX_SECONDS);
    }

    /* 声道映射：单声道复制到左右（不衰减）；立体声目标单声道取平均 */
    int frames = raw_frames < REVERB_MIN_FRAMES ? REVERB_MIN_FRAMES : raw_frames;
    float *pcm = (float *)calloc((size_t)frames * (size_t)channels, sizeof(float));
    if (!pcm) {
        free(raw);
        set_err(errbuf, errcap, "IR buffer alloc failed");
        return NULL;
    }
    for (int t = 0; t < raw_frames; t++) {
        if (src_ch == channels) {
            for (int ch = 0; ch < channels; ch++)
                pcm[(size_t)t * channels + ch] = raw[(size_t)t * src_ch + ch];
        } else if (src_ch == 1 && channels == 2) {
            float v = raw[t];
            pcm[(size_t)t * 2] = v;
            pcm[(size_t)t * 2 + 1] = v;
        } else { /* src_ch == 2 && channels == 1 */
            float l = raw[(size_t)t * 2];
            float r = raw[(size_t)t * 2 + 1];
            pcm[t] = 0.5f * (l + r);
        }
    }
    free(raw);

    if (ir_preprocess(pcm, &frames, channels) != 0) {
        free(pcm);
        set_err(errbuf, errcap, "IR energy empty or invalid");
        return NULL;
    }
    uint64_t h = fnv1a64(pcm, (size_t)frames * (size_t)channels * sizeof(float));
    ReverbIr *ir = ir_build_from_pcm(sample_rate, channels, frames, pcm,
                                     NULL, h, quality, errbuf, errcap);
    free(pcm);
    return ir;
#endif
}

ReverbIr *reverb_ir_import_file(const char *path, int sample_rate, int channels,
                                char *errbuf, int errcap)
{
    return reverb_ir_import_file_ex(path, sample_rate, channels,
                                    REVERB_QUALITY_BALANCED, errbuf, errcap);
}

/* ── Reverb 实例 ────────────────────────────────────────────────────── */

Reverb *reverb_create(int sample_rate, int channels)
{
    if (sample_rate <= 0 || channels <= 0 || channels > 64) return NULL;
    Reverb *rv = (Reverb *)calloc(1, sizeof(*rv));
    if (!rv) return NULL;
    rv->sample_rate = sample_rate;
    rv->channels = channels;
    rv->quality = REVERB_QUALITY_BALANCED;
    rv->enabled = false;
    rv->wet = 0.25f;
    rv->predelay_ms = 20.0f;
    rv->ir = NULL;
#if defined(HAS_ARCHOERA_KERNEL)
    rv->zk = zk_dsp_reverb_create_ex(sample_rate, channels, rv->quality);
    if (rv->zk) {
        zk_dsp_reverb_set_wet(rv->zk, rv->wet);
        zk_dsp_reverb_set_predelay(rv->zk, rv->predelay_ms);
        zk_dsp_reverb_set_enabled(rv->zk, 0);
        ERA_LOGI(NULL, "%s created (kernel): %d Hz / %d ch / %s\n",
                 LOG_TAG, sample_rate, channels, quality_name(rv->quality));
    } else {
        ERA_LOGW(NULL, "%s kernel reverb create failed -> bypass fallback\n", LOG_TAG);
    }
#else
    ERA_LOGI(NULL, "%s created (no kernel, bypass fallback)\n", LOG_TAG);
#endif
    return rv;
}

void reverb_destroy(Reverb *rv)
{
    if (!rv) return;
#if defined(HAS_ARCHOERA_KERNEL)
    if (rv->zk) zk_dsp_reverb_destroy(rv->zk);
#endif
    if (rv->ir) reverb_ir_release(rv->ir);
    free(rv);
}

bool reverb_available(const Reverb *rv)
{
    if (!rv) return false;
#if defined(HAS_ARCHOERA_KERNEL)
    return rv->zk != NULL;
#else
    return false;
#endif
}

int reverb_get_quality(const Reverb *rv)
{
    return rv ? rv->quality : REVERB_QUALITY_BALANCED;
}

int reverb_set_quality(Reverb *rv, int quality)
{
    if (!rv) return -1;
    int q = clamp_quality(quality);
    if (q == rv->quality) return 0;
#if !defined(HAS_ARCHOERA_KERNEL)
    rv->quality = q;
    return 0;
#else
    if (!rv->zk) {
        rv->quality = q;
        return 0;
    }
    ZkDspReverb *nk = zk_dsp_reverb_create_ex(rv->sample_rate, rv->channels, q);
    if (!nk) return -1;
    zk_dsp_reverb_destroy(rv->zk);
    rv->zk = nk;
    rv->quality = q;
    zk_dsp_reverb_set_wet(rv->zk, rv->wet);
    zk_dsp_reverb_set_predelay(rv->zk, rv->predelay_ms);
    zk_dsp_reverb_set_enabled(rv->zk, rv->enabled ? 1 : 0);
    /* IR 分区频谱按档位预编译：旧 IR 不再兼容，丢弃引用，等待调用方重新绑定 */
    if (rv->ir) {
        reverb_ir_release(rv->ir);
        rv->ir = NULL;
    }
    return 0;
#endif
}

void reverb_set_enabled(Reverb *rv, bool enabled)
{
    if (!rv) return;
    rv->enabled = enabled;
#if defined(HAS_ARCHOERA_KERNEL)
    if (rv->zk) zk_dsp_reverb_set_enabled(rv->zk, enabled ? 1 : 0);
#endif
}

void reverb_set_wet(Reverb *rv, float wet)
{
    if (!rv || !isfinite(wet)) return;
    if (wet < 0.0f) wet = 0.0f;
    if (wet > 1.0f) wet = 1.0f;
    rv->wet = wet;
#if defined(HAS_ARCHOERA_KERNEL)
    if (rv->zk) zk_dsp_reverb_set_wet(rv->zk, wet);
#endif
}

void reverb_set_predelay_ms(Reverb *rv, float predelay_ms)
{
    if (!rv || !isfinite(predelay_ms)) return;
    if (predelay_ms < 0.0f) predelay_ms = 0.0f;
    if (predelay_ms > 500.0f) predelay_ms = 500.0f;
    rv->predelay_ms = predelay_ms;
#if defined(HAS_ARCHOERA_KERNEL)
    if (rv->zk) zk_dsp_reverb_set_predelay(rv->zk, predelay_ms);
#endif
}

int reverb_set_ir(Reverb *rv, const ReverbIr *ir)
{
    if (!rv) return -1;
#if !defined(HAS_ARCHOERA_KERNEL)
    (void)ir;
    return -1;
#else
    if (!rv->zk) return -1;
    if (!ir) {
        zk_dsp_reverb_set_ir(rv->zk, NULL);
        if (rv->ir) {
            ReverbIr *old = rv->ir;
            rv->ir = NULL;
            reverb_ir_release(old);
        }
        return 0;
    }
    if (ir->sample_rate != rv->sample_rate || ir->channels != rv->channels ||
        ir->quality != rv->quality) {
        return -1;
    }
    if (rv->ir == (ReverbIr *)ir) return 0; /* 同 IR 重绑定：不重置状态/淡入 */
    if (zk_dsp_reverb_set_ir(rv->zk, ir->zk) != 0) return -1;
    reverb_ir_retain((ReverbIr *)ir);
    ReverbIr *old = rv->ir;
    rv->ir = (ReverbIr *)ir;
    if (old) reverb_ir_release(old);
    return 0;
#endif
}

void reverb_reset(Reverb *rv)
{
    if (!rv) return;
#if defined(HAS_ARCHOERA_KERNEL)
    if (rv->zk) zk_dsp_reverb_reset(rv->zk);
#endif
}

void reverb_process(Reverb *rv, float *pcm, int samples)
{
    if (!rv || !pcm || samples <= 0) return;
    /* 默认旁通 / 未绑定 IR：与内核 isActive 判定一致（enabled && ir != NULL），
     * 直接返回，免去每块内核 FFI 调用。 */
    if (!rv->enabled || !rv->ir) return;
#if defined(HAS_ARCHOERA_KERNEL)
    if (rv->zk) zk_dsp_reverb_process(rv->zk, pcm, samples);
#endif
}

int reverb_flush(Reverb *rv, float *out, int max_frames)
{
    if (!rv || !out || max_frames <= 0) return 0;
#if defined(HAS_ARCHOERA_KERNEL)
    if (rv->zk) return zk_dsp_reverb_flush(rv->zk, out, max_frames);
#endif
    return 0;
}

int reverb_tail_frames(const Reverb *rv)
{
    if (!rv) return 0;
#if defined(HAS_ARCHOERA_KERNEL)
    if (rv->zk) return zk_dsp_reverb_tail_frames(rv->zk);
#endif
    return 0;
}

int reverb_apply_preset(Reverb *rv, const char *preset_id, char *errbuf, int errcap)
{
    if (!rv) return -1;
    if (!reverb_available(rv)) {
        set_err(errbuf, errcap, "reverb kernel not enabled in this build");
        return -1;
    }
    if (!reverb_is_builtin_preset(preset_id)) {
        set_err(errbuf, errcap, "unknown reverb preset");
        return -1;
    }
    ReverbIr *ir = reverb_ir_get_preset_ex(preset_id, rv->sample_rate, rv->channels,
                                           rv->quality);
    if (!ir) {
        set_err(errbuf, errcap, "reverb preset generation failed");
        return -1;
    }
    int ret = reverb_set_ir(rv, ir);
    reverb_ir_release(ir);
    if (ret != 0) {
        set_err(errbuf, errcap, "reverb preset bind failed (sample rate/channels/quality mismatch)");
        return -1;
    }
    return 0;
}

int reverb_apply_ir_file(Reverb *rv, const char *path, char *errbuf, int errcap)
{
    if (!rv) return -1;
    if (!reverb_available(rv)) {
        set_err(errbuf, errcap, "reverb kernel not enabled in this build");
        return -1;
    }
    ReverbIr *ir = reverb_ir_import_file_ex(path, rv->sample_rate, rv->channels,
                                            rv->quality, errbuf, errcap);
    if (!ir) return -1;
    int ret = reverb_set_ir(rv, ir);
    reverb_ir_release(ir);
    if (ret != 0) {
        set_err(errbuf, errcap, "IR bind failed");
        return -1;
    }
    return 0;
}
