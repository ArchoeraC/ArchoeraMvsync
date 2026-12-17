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
    int refs;
#if defined(HAS_ARCHOERA_KERNEL)
    ZkReverbIr *zk;
#endif
};

struct Reverb {
    int sample_rate;
    int channels;
    bool enabled;
    float wet;
    float predelay_ms;
    ReverbIr *ir; /* 持有的 wrapper 引用（kernel 内部另有引用） */
#if defined(HAS_ARCHOERA_KERNEL)
    ZkDspReverb *zk;
#endif
};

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
                                   char *errbuf, int errcap)
{
#if !defined(HAS_ARCHOERA_KERNEL)
    (void)sample_rate; (void)channels; (void)frames; (void)pcm;
    (void)prefix; (void)content_hash;
    set_err(errbuf, errcap, "未链接 EraAudio 内核，混响不可用");
    return NULL;
#else
    if (frames <= 0 || channels <= 0) {
        set_err(errbuf, errcap, "IR 为空或声道非法");
        return NULL;
    }
    uint64_t h = content_hash;
    if (h == 0) h = fnv1a64(pcm, (size_t)frames * (size_t)channels * sizeof(float));
    char key[192];
    if (prefix && prefix[0]) {
        snprintf(key, sizeof(key), "%s:%d:%d:%d:%016llx",
                 prefix, sample_rate, channels, REVERB_DEFAULT_PARTITION,
                 (unsigned long long)h);
    } else {
        snprintf(key, sizeof(key), "ir:%d:%d:%d:%016llx",
                 sample_rate, channels, REVERB_DEFAULT_PARTITION,
                 (unsigned long long)h);
    }

    reverb_lock();
    ReverbIr *hit = cache_lookup_locked(key);
    reverb_unlock();
    if (hit) return hit;

    ZkReverbIr *zk = zk_dsp_reverb_ir_create(sample_rate, channels,
                                             REVERB_DEFAULT_PARTITION,
                                             frames, pcm);
    if (!zk) {
        set_err(errbuf, errcap, "IR 预编译失败（参数非法或内存不足）");
        return NULL;
    }

    ReverbIr *ir = (ReverbIr *)calloc(1, sizeof(*ir));
    if (!ir) {
        zk_dsp_reverb_ir_release(zk);
        set_err(errbuf, errcap, "内部 IR 分配失败");
        return NULL;
    }
    ir->sample_rate = sample_rate;
    ir->channels = channels;
    ir->frames = frames;
    ir->partition_frames = REVERB_DEFAULT_PARTITION;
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

/* ── 内置程序化预设（固定种子；仅生成阶段用确定性 PRNG） ─────────── */

typedef struct {
    const char *id;
    double duration_s;
    double decay_s;
    double alpha;   /* 一阶低通系数：越大越亮 */
    uint32_t seed;
} PresetDef;

static const PresetDef g_presets[] = {
    { "room",  0.65, 0.16, 0.55, 0x1A2B3C4Du },
    { "hall",  2.80, 1.05, 0.34, 0x89ABCDEFu },
    { "plate", 1.70, 0.62, 0.78, 0x5A5A1234u },
};

int reverb_is_builtin_preset(const char *id)
{
    if (!id) return 0;
    for (size_t i = 0; i < sizeof(g_presets) / sizeof(g_presets[0]); i++) {
        if (strcmp(id, g_presets[i].id) == 0) return 1;
    }
    return 0;
}

static uint32_t xorshift32(uint32_t *s)
{
    uint32_t x = *s ? *s : 0x9E3779B9u;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    *s = x;
    return x;
}

static float prng_bipolar(uint32_t *s)
{
    uint32_t v = xorshift32(s) >> 8;
    return (float)((double)v / 8388608.0 - 1.0);
}

static float *synth_preset_pcm(const PresetDef *def, int sample_rate, int channels,
                               int *frames_out)
{
    if (!def || sample_rate <= 0 || channels <= 0) return NULL;
    int frames = (int)(def->duration_s * (double)sample_rate);
    if (frames < 64) frames = 64;
    float *pcm = (float *)calloc((size_t)frames * (size_t)channels, sizeof(float));
    if (!pcm) return NULL;

    /* 稀疏早期反射（毫秒点与幅度固定，双声道微错位以保留立体感） */
    static const double early_ms[] = { 6.1, 11.7, 17.3, 23.9, 31.1, 41.7, 53.3, 67.9 };
    static const float early_amp[] = { 0.90f, 0.72f, 0.55f, 0.42f, 0.30f, 0.22f, 0.15f, 0.10f };
    const int n_early = (int)(sizeof(early_ms) / sizeof(early_ms[0]));

    for (int ch = 0; ch < channels; ch++) {
        uint32_t s = def->seed ^ (uint32_t)(0x9E3779B9u * (uint32_t)(ch + 1));
        double lp = 0.0;
        const double decay = def->decay_s > 0.01 ? def->decay_s : 0.01;
        for (int t = 0; t < frames; t++) {
            double time = (double)t / (double)sample_rate;
            double noise = (double)prng_bipolar(&s);
            lp += def->alpha * (noise - lp);
            double env = exp(-time / decay);
            pcm[(size_t)t * channels + ch] = (float)(lp * env);
        }
        /* 早期反射叠加（带预设相关衰减与声道微错位） */
        for (int k = 0; k < n_early; k++) {
            double t_ms = early_ms[k] + (double)ch * 0.37;
            int idx = (int)(t_ms * (double)sample_rate / 1000.0);
            if (idx >= 0 && idx < frames) {
                float amp = early_amp[k] * (0.65f + 0.35f * (def->decay_s > 0.5 ? 1.0f : 0.7f));
                float sign = ((k + ch) & 1) ? -1.0f : 1.0f;
                pcm[(size_t)idx * channels + ch] += amp * sign;
            }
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

ReverbIr *reverb_ir_get_preset(const char *preset_id, int sample_rate, int channels)
{
    const PresetDef *def = find_preset(preset_id);
    if (!def || sample_rate <= 0 || channels <= 0 || channels > 2) return NULL;
#if !defined(HAS_ARCHOERA_KERNEL)
    return NULL;
#else
    char key[192];
    snprintf(key, sizeof(key), "preset:%s:%d:%d:%d",
             def->id, sample_rate, channels, REVERB_DEFAULT_PARTITION);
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
                                     prefix, h, NULL, 0);
    free(pcm);
    return ir;
#endif
}

/* ── 用户 IR 文件导入（FFmpeg 解码 + 重采样） ───────────────────────── */

ReverbIr *reverb_ir_import_file(const char *path, int sample_rate, int channels,
                                char *errbuf, int errcap)
{
    if (!path || !path[0]) {
        set_err(errbuf, errcap, "IR 路径为空");
        return NULL;
    }
    if (sample_rate <= 0 || channels <= 0 || channels > 2) {
        set_err(errbuf, errcap, "IR 目标采样率/声道非法");
        return NULL;
    }
#if !defined(HAS_ARCHOERA_KERNEL)
    set_err(errbuf, errcap, "未链接 EraAudio 内核，混响不可用");
    return NULL;
#else
    decoder_install_log_callback();
    Decoder *dec = decoder_open(path);
    if (!dec) {
        set_err(errbuf, errcap, "无法打开 IR 文件");
        return NULL;
    }
    int src_sr = decoder_sample_rate(dec);
    int src_ch = decoder_channels(dec);
    if (src_sr <= 0 || src_ch <= 0) {
        decoder_close(dec);
        set_err(errbuf, errcap, "IR 文件音频参数无效");
        return NULL;
    }
    if (src_ch > 2) {
        decoder_close(dec);
        set_err(errbuf, errcap, "IR 仅支持单声道或双声道");
        return NULL;
    }

    int max_frames = (int)((double)sample_rate * REVERB_MAX_SECONDS);
    if (max_frames < REVERB_MIN_FRAMES) max_frames = REVERB_MIN_FRAMES;
    float *raw = (float *)malloc((size_t)max_frames * (size_t)src_ch * sizeof(float));
    if (!raw) {
        decoder_close(dec);
        set_err(errbuf, errcap, "IR 解码缓冲分配失败");
        return NULL;
    }
    int raw_frames = 0;
    bool truncated = false;

    Resampler *rs = resampler_create(src_sr, src_ch, AV_SAMPLE_FMT_NONE,
                                     sample_rate, src_ch);
    if (!rs) {
        free(raw);
        decoder_close(dec);
        set_err(errbuf, errcap, "IR 重采样器创建失败");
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
            set_err(errbuf, errcap, "IR 解码失败");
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
                set_err(errbuf, errcap, "IR 声道数非法");
                raw_frames = -1;
                break;
            }
            if (resampler_set_input_format(rs, fr, fch, frame->format) != 0) {
                av_frame_unref(frame);
                set_err(errbuf, errcap, "IR 重采样格式不支持");
                raw_frames = -1;
                break;
            }
        }
        int in_rate = frame->sample_rate > 0 ? frame->sample_rate : src_sr;
        int64_t max_out64 = (int64_t)frame->nb_samples * sample_rate / in_rate + 512;
        if (max_out64 <= 0 || max_out64 > 1000000) {
            av_frame_unref(frame);
            set_err(errbuf, errcap, "IR 帧尺寸异常");
            raw_frames = -1;
            break;
        }
        int max_out = (int)max_out64;
        if (max_out > conv_cap) {
            float *nb = (float *)realloc(conv, (size_t)max_out * (size_t)src_ch * sizeof(float));
            if (!nb) {
                av_frame_unref(frame);
                set_err(errbuf, errcap, "IR 解析缓冲分配失败");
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
            set_err(errbuf, errcap, "IR 重采样失败");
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
        if (raw_frames == 0) set_err(errbuf, errcap, "IR 文件无有效音频帧");
        return NULL;
    }
    if (truncated) {
        ERA_LOGW(NULL, "%s 用户 IR 超过 %.1fs，已截断\n", LOG_TAG, REVERB_MAX_SECONDS);
    }

    /* 声道映射：单声道复制到左右（不衰减）；立体声目标单声道取平均 */
    int frames = raw_frames < REVERB_MIN_FRAMES ? REVERB_MIN_FRAMES : raw_frames;
    float *pcm = (float *)calloc((size_t)frames * (size_t)channels, sizeof(float));
    if (!pcm) {
        free(raw);
        set_err(errbuf, errcap, "IR 缓冲分配失败");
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
        set_err(errbuf, errcap, "IR 能量为空或无效");
        return NULL;
    }
    uint64_t h = fnv1a64(pcm, (size_t)frames * (size_t)channels * sizeof(float));
    ReverbIr *ir = ir_build_from_pcm(sample_rate, channels, frames, pcm,
                                     NULL, h, errbuf, errcap);
    free(pcm);
    return ir;
#endif
}

/* ── Reverb 实例 ────────────────────────────────────────────────────── */

Reverb *reverb_create(int sample_rate, int channels)
{
    if (sample_rate <= 0 || channels <= 0 || channels > 64) return NULL;
    Reverb *rv = (Reverb *)calloc(1, sizeof(*rv));
    if (!rv) return NULL;
    rv->sample_rate = sample_rate;
    rv->channels = channels;
    rv->enabled = false;
    rv->wet = 0.25f;
    rv->predelay_ms = 20.0f;
    rv->ir = NULL;
#if defined(HAS_ARCHOERA_KERNEL)
    rv->zk = zk_dsp_reverb_create(sample_rate, channels);
    if (rv->zk) {
        zk_dsp_reverb_set_wet(rv->zk, rv->wet);
        zk_dsp_reverb_set_predelay(rv->zk, rv->predelay_ms);
        zk_dsp_reverb_set_enabled(rv->zk, 0);
        ERA_LOGI(NULL, "%s 创建（内核）: %dHz / %dch\n",
                 LOG_TAG, sample_rate, channels);
    } else {
        ERA_LOGW(NULL, "%s 内核混响创建失败 → 旁通降级\n", LOG_TAG);
    }
#else
    ERA_LOGI(NULL, "%s 创建（无内核，旁通降级）\n", LOG_TAG);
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
    if (ir->sample_rate != rv->sample_rate || ir->channels != rv->channels) {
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
        set_err(errbuf, errcap, "当前构建未启用混响内核");
        return -1;
    }
    if (!reverb_is_builtin_preset(preset_id)) {
        set_err(errbuf, errcap, "未知混响预设");
        return -1;
    }
    ReverbIr *ir = reverb_ir_get_preset(preset_id, rv->sample_rate, rv->channels);
    if (!ir) {
        set_err(errbuf, errcap, "混响预设生成失败");
        return -1;
    }
    int ret = reverb_set_ir(rv, ir);
    reverb_ir_release(ir);
    if (ret != 0) {
        set_err(errbuf, errcap, "混响预设绑定失败（采样率/声道不匹配）");
        return -1;
    }
    return 0;
}

int reverb_apply_ir_file(Reverb *rv, const char *path, char *errbuf, int errcap)
{
    if (!rv) return -1;
    if (!reverb_available(rv)) {
        set_err(errbuf, errcap, "当前构建未启用混响内核");
        return -1;
    }
    ReverbIr *ir = reverb_ir_import_file(path, rv->sample_rate, rv->channels,
                                         errbuf, errcap);
    if (!ir) return -1;
    int ret = reverb_set_ir(rv, ir);
    reverb_ir_release(ir);
    if (ret != 0) {
        set_err(errbuf, errcap, "IR 绑定失败");
        return -1;
    }
    return 0;
}
