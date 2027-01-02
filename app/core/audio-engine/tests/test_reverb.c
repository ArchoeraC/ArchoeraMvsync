// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/**
 * test_reverb.c — 卷积混响 C 封装 / 管线集成验收
 * （docs/audio-convolution-reverb.md §12.1）
 *
 * 覆盖：
 *   - 默认旁通逐位不变 / 无内核或 create 失败降级；
 *   - 内置预设生成 + 进程级 IR 缓存（同键命中同一 IR，引用释放安全）；
 *   - 用户 IR 导入（WAV 解码/单声道复制/尾音截断/8s 上限路径）；
 *   - 采样率/声道不匹配拒绝绑定且保留原 IR；
 *   - 管线插入：混响启用后尾音经 pcm_out 输出且不被截断；pipeline_flush_step
 *     分步排空与 pipeline_in_reverb_tail 语义；进度位置钳制在曲末。
 */

#include "../include/audio_engine.h"
#include "../src/reverb.h"

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static int fails = 0;
#define CHECK(cond, fmt, ...)                                          \
    do {                                                               \
        if (!(cond)) {                                                 \
            fprintf(stderr, "FAIL %s:%d: " fmt "\n", __FILE__, __LINE__, \
                    ##__VA_ARGS__);                                    \
            fails++;                                                   \
        }                                                              \
    } while (0)

static void fill_signal(float *buf, int n, unsigned seed)
{
    unsigned s = seed ? seed : 1u;
    for (int i = 0; i < n; i++) {
        s = s * 1664525u + 1013904223u;
        buf[i] = (float)((double)(s >> 8) / 8388608.0 - 1.0);
    }
}

/* ── 最小 WAV（s16 LE）写出，供 FFmpeg 解码导入/管线测试 ───────── */

static int write_wav_s16(const char *path, int sample_rate, int channels,
                         const float *pcm, int frames)
{
    FILE *f = fopen(path, "wb");
    if (!f) return -1;
    uint32_t data_bytes = (uint32_t)frames * (uint32_t)channels * 2u;
    uint32_t riff = 36u + data_bytes;
    uint32_t fmt_size = 16u;
    uint16_t audio_fmt = 1;
    uint16_t ch = (uint16_t)channels;
    uint32_t sr = (uint32_t)sample_rate;
    uint32_t byte_rate = sr * (uint32_t)channels * 2u;
    uint16_t block_align = (uint16_t)(channels * 2);
    uint16_t bits = 16;
    fwrite("RIFF", 1, 4, f);
    fwrite(&riff, 4, 1, f);
    fwrite("WAVEfmt ", 1, 8, f);
    fwrite(&fmt_size, 4, 1, f);
    fwrite(&audio_fmt, 2, 1, f);
    fwrite(&ch, 2, 1, f);
    fwrite(&sr, 4, 1, f);
    fwrite(&byte_rate, 4, 1, f);
    fwrite(&block_align, 2, 1, f);
    fwrite(&bits, 2, 1, f);
    fwrite("data", 1, 4, f);
    fwrite(&data_bytes, 4, 1, f);
    for (int i = 0; i < frames * channels; i++) {
        float v = pcm[i];
        if (v > 1.0f) v = 1.0f;
        if (v < -1.0f) v = -1.0f;
        int16_t s = (int16_t)lrintf(v * 32767.0f);
        fwrite(&s, 2, 1, f);
    }
    fclose(f);
    return 0;
}

static void make_path(char *buf, size_t cap, const char *tag)
{
    const char *tmp = getenv("TMPDIR");
    if (!tmp || !tmp[0]) tmp = "/tmp";
    snprintf(buf, cap, "%s/archoera_reverb_%s_%lu_%p.wav", tmp, tag,
             (unsigned long)time(NULL), (void *)buf);
}

static void remove_file(const char *path) { remove(path); }

/* ── 封装基础：默认旁通 / 预设 / 缓存 / 不匹配拒绝 ─────────────── */

static void test_wrapper_passthrough_and_presets(void)
{
    Reverb *rv = reverb_create(48000, 2);
    CHECK(rv != NULL, "reverb_create failed");
    if (!rv) return;

    float a[2048 * 2], b[2048 * 2];
    fill_signal(a, 2048 * 2, 0xA1u);
    memcpy(b, a, sizeof(a));
    /* 默认禁用 = 逐位旁通 */
    reverb_process(rv, a, 2048);
    CHECK(memcmp(a, b, sizeof(a)) == 0, "disabled by default is not a bit-exact bypass");
    int fl = reverb_flush(rv, a, 16);
    CHECK(fl == 0, "bypass flush should return 0 (got %d)", fl);
    CHECK(reverb_tail_frames(rv) == 0, "bypass tail_frames should be 0");

    if (!reverb_available(rv)) {
        /* 无内核构建：对象仍返回但不可用、旁通、IR 获取失败 */
        CHECK(reverb_ir_get_preset("hall", 48000, 2) == NULL,
              "preset should return NULL without kernel");
        reverb_set_enabled(rv, true);
        reverb_process(rv, a, 2048);
        CHECK(memcmp(a, b, sizeof(a)) == 0, "still bit-exact bypass when enabled without kernel");
        reverb_destroy(rv);
        printf("  wrapper kernel-less fallback path passed\n");
        return;
    }

    ReverbIr *h1 = reverb_ir_get_preset("hall", 48000, 2);
    ReverbIr *h2 = reverb_ir_get_preset("hall", 48000, 2);
    ReverbIr *r1 = reverb_ir_get_preset("room", 48000, 2);
    ReverbIr *p1 = reverb_ir_get_preset("plate", 48000, 2);
    CHECK(h1 && h2 && r1 && p1, "built-in preset generation failed");
    if (h1 && h2) CHECK(h1 == h2, "same-key preset hits IR cache (same pointer)");
    if (h1) {
        CHECK(reverb_ir_frames(h1) > 0, "preset IR frame count invalid");
        CHECK(reverb_ir_channels(h1) == 2, "preset IR should have 2 channels");
        CHECK(reverb_ir_sample_rate(h1) == 48000, "preset IR sample rate should be 48000");
    }
    CHECK(reverb_is_builtin_preset("room") == 1, "room should be a built-in preset");
    CHECK(reverb_is_builtin_preset("hall") == 1, "hall should be a built-in preset");
    CHECK(reverb_is_builtin_preset("plate") == 1, "plate should be a built-in preset");
    CHECK(reverb_is_builtin_preset("nope") == 0, "unknown preset should not be recognized");
    CHECK(reverb_ir_cache_bytes() > 0, "IR cache usage should be > 0");

    /* 绑定 + 采样率/声道不匹配拒绝 */
    CHECK(reverb_set_ir(rv, h1) == 0, "binding matching IR failed");
    Reverb *rv44 = reverb_create(44100, 2);
    CHECK(rv44 != NULL, "create at 44100 failed");
    if (rv44) {
        CHECK(reverb_set_ir(rv44, h1) < 0, "sample rate mismatch should reject binding");
        reverb_destroy(rv44);
    }
    Reverb *rv1 = reverb_create(48000, 1);
    CHECK(rv1 != NULL, "create mono failed");
    if (rv1) {
        CHECK(reverb_set_ir(rv1, h1) < 0, "channel mismatch should reject binding");
        reverb_destroy(rv1);
    }

    /* 缓存跨实例复用：释放部分引用后重新获取仍命中 */
    reverb_ir_release(h2);
    reverb_ir_release(h1);
    ReverbIr *h3 = reverb_ir_get_preset("hall", 48000, 2);
    CHECK(h3 == h1, "cache hit returns the same IR object");
    if (h3) reverb_ir_release(h3);
    if (r1) reverb_ir_release(r1);
    if (p1) reverb_ir_release(p1);

    reverb_destroy(rv);
}

/* ── 用户 IR 导入：解码 / 单声道复制 / 尾音截断 / 缓存 ────────── */

static void test_ir_import_and_tail_trim(void)
{
    char path[512];
    make_path(path, sizeof(path), "ir");
    const int sr = 48000;
    const int frames = 4000;
    const int trailing = 20000;
    float *mono = (float *)calloc((size_t)(frames + trailing), sizeof(float));
    if (!mono) return;
    /* 前 4000 帧有衰减脉冲响应，后 20000 帧静音（应被尾音截断删掉） */
    for (int i = 0; i < frames; i++) {
        double t = (double)i / sr;
        mono[i] = (float)(sin(2.0 * 3.141592653589793 * 880.0 * t) *
                          exp(-t / 0.02));
    }
    CHECK(write_wav_s16(path, sr, 1, mono, frames + trailing) == 0,
          "writing test IR WAV failed");
    free(mono);

    ReverbIr *ir = reverb_ir_import_file(path, sr, 2, NULL, 0);
    if (!ir) {
        /* 无内核构建：允许失败 */
        remove_file(path);
        return;
    }
    CHECK(reverb_ir_channels(ir) == 2, "mono IR should map to stereo");
    CHECK(reverb_ir_frames(ir) > 0 && reverb_ir_frames(ir) < frames + trailing,
          "tail trim should leave far fewer frames than the padded length (got %d)",
          reverb_ir_frames(ir));
    CHECK(reverb_ir_frames(ir) <= frames + 64,
          "tail trim should drop the long silent tail (got %d)", reverb_ir_frames(ir));

    ReverbIr *ir2 = reverb_ir_import_file(path, sr, 2, NULL, 0);
    CHECK(ir2 == ir, "re-importing identical IR hits cache (same object)");
    if (ir2) reverb_ir_release(ir2);

    /* 绑定到匹配混响 */
    Reverb *rv = reverb_create(sr, 2);
    CHECK(rv && reverb_set_ir(rv, ir) == 0, "binding imported IR failed");
    if (rv) {
        reverb_set_wet(rv, 1.0f);
        reverb_set_predelay_ms(rv, 0.0f);
        reverb_set_enabled(rv, true);
        /* 走完湿比淡入斜坡 */
        const int warm = 1024;
        float *z = (float *)calloc((size_t)warm * 2, sizeof(float));
        if (z) { reverb_process(rv, z, warm); free(z); }
        /* 单脉冲：输出应出现湿声能量（延迟 B=512 后） */
        const int total = 4096;
        float *buf = (float *)calloc((size_t)total * 2, sizeof(float));
        if (buf) {
            buf[0] = 1.0f;
            buf[1] = 1.0f;
            reverb_process(rv, buf, total);
            double e = 0.0;
            for (int i = 0; i < total * 2; i++) e += (double)buf[i] * buf[i];
            CHECK(e > 1e-5, "impulse through reverb should leave wet energy > 0 (got %.3e)", e);
            free(buf);
        }
        reverb_destroy(rv);
    }

    reverb_ir_release(ir);
    remove_file(path);
}

/* ── 管线：插入混响 + 尾音经 pcm_out 排空 + 进度钳制 ─────────── */

typedef struct {
    long long frames;
    double max_pos_ms;
    double last_pos_ms;
    int calls;
    double energy;
} Capture;

static void capture_cb(const float *pcm, int samples, int channels,
                       double position_ms, void *user)
{
    Capture *c = (Capture *)user;
    if (samples <= 0 || channels <= 0) return;
    c->calls++;
    c->frames += samples;
    c->last_pos_ms = position_ms;
    if (position_ms > c->max_pos_ms) c->max_pos_ms = position_ms;
    for (int i = 0; i < samples * channels; i++)
        c->energy += (double)pcm[i] * (double)pcm[i];
}

static int dummy_out(const uint8_t *d, size_t n, void *u)
{
    (void)d; (void)n; (void)u;
    return 0;
}

static void test_pipeline_tail_flush(void)
{
    char path[512];
    make_path(path, sizeof(path), "src");
    const int sr = 48000;
    const int frames = 12000; /* 0.25s */
    float *src = (float *)calloc((size_t)frames * 2, sizeof(float));
    if (!src) return;
    for (int i = 0; i < frames; i++) {
        double t = (double)i / sr;
        float v = (float)(0.4 * sin(2.0 * 3.141592653589793 * 440.0 * t));
        src[i * 2] = v;
        src[i * 2 + 1] = v;
        if (i == 1000 || i == 5000) { src[i * 2] = 0.9f; src[i * 2 + 1] = -0.9f; }
    }
    CHECK(write_wav_s16(path, sr, 2, src, frames) == 0, "writing source WAV failed");
    free(src);

    EngineConfig cfg = ENGINE_CONFIG_DEFAULT;
    cfg.output_sample_rate = sr;
    cfg.output_channels = 2;
    cfg.skip_encoder = true;
    cfg.tempo_enabled = false;

    /* 基准：混响关闭 */
    AudioPipeline *p_ref = pipeline_create(path, &cfg, dummy_out, NULL);
    CHECK(p_ref != NULL, "reference pipeline create failed");
    Capture ref = {0};
    if (p_ref) {
        pipeline_set_pcm_out_cb(p_ref, capture_cb, &ref);
        for (;;) {
            ssize_t n = pipeline_process(p_ref);
            if (n <= 0) break;
        }
        CHECK(pipeline_run(p_ref) == 0, "reference pipeline_run failed");
        pipeline_destroy(p_ref);
    }
    CHECK(ref.frames > 0, "reference pipeline produced no PCM");

    /* 启用混响（room 预设，湿比 1） */
    AudioPipeline *p = pipeline_create(path, &cfg, dummy_out, NULL);
    CHECK(p != NULL, "reverb pipeline create failed");
    if (!p) { remove_file(path); return; }
    bool avail = pipeline_reverb_available(p);
    if (avail) {
        ReverbIr *ir = reverb_ir_get_preset("room", sr, 2);
        CHECK(ir != NULL, "room preset fetch failed");
        if (ir) {
            CHECK(pipeline_set_reverb_ir(p, ir) == 0, "pipeline_set_reverb_ir failed");
            reverb_ir_release(ir);
        }
        pipeline_set_reverb_wet(p, 1.0f);
        pipeline_set_reverb_predelay_ms(p, 5.0f);
        pipeline_set_reverb_enabled(p, true);
    }
    Capture cap = {0};
    pipeline_set_pcm_out_cb(p, capture_cb, &cap);
    for (;;) {
        ssize_t n = pipeline_process(p);
        if (n <= 0) break;
    }
    /* 分步 flush：第一次产生尾音后 in_reverb_tail 为 true，排空后转 false */
    int steps = 0, saw_tail = 0;
    for (;;) {
        int r = pipeline_flush_step(p, 512);
        if (r > 0) {
            steps++;
            if (pipeline_in_reverb_tail(p)) saw_tail = 1;
            if (steps > 100000) break;
        } else {
            break;
        }
    }
    CHECK(pipeline_in_reverb_tail(p) == false, "in_reverb_tail should be false after drain");
    pipeline_destroy(p);

    double dur_ms = (double)frames / (double)sr * 1000.0;
    CHECK(cap.max_pos_ms <= dur_ms + 1.0,
          "tail position should clamp to track end (max_pos=%.1f dur=%.1f)",
          cap.max_pos_ms, dur_ms);
    if (avail) {
        CHECK(saw_tail == 1, "reverb tail stage should be observed");
        CHECK(cap.frames > ref.frames + 4000,
              "tail output should be complete and untruncated (cap=%lld ref=%lld)",
              cap.frames, ref.frames);
    } else {
        CHECK(cap.frames == ref.frames, "behavior without kernel should match the disabled case");
    }

    remove_file(path);
}

static void test_reverb_quality_tiers(void)
{
    const int sr = 48000;
    const int qualities[3] = {
        REVERB_QUALITY_ECO, REVERB_QUALITY_BALANCED, REVERB_QUALITY_LOW_LATENCY
    };
    const char *presets[] = {
        "booth", "studio", "room", "chamber", "club", "stage",
        "hall", "cathedral", "cave", "plate", "plate_bright", "arena"
    };
    const int npresets = (int)(sizeof(presets) / sizeof(presets[0]));

    Reverb *rv = reverb_create(sr, 2);
    CHECK(rv != NULL, "reverb create failed");
    if (!rv) return;

    for (int pi = 0; pi < npresets; pi++) {
        for (int qi = 0; qi < 3; qi++) {
            int q = qualities[qi];
            ReverbIr *ir = reverb_ir_get_preset_ex(presets[pi], sr, 2, q);
            CHECK(ir != NULL, "preset %s tier %d generation failed", presets[pi], q);
            if (!ir) continue;
            CHECK(reverb_ir_quality(ir) == q, "IR quality tier record mismatch");
            int frames = reverb_ir_frames(ir);
            CHECK(frames > sr / 20, "preset %s effective length too short (%d frames)", presets[pi], frames);
            CHECK(frames < sr * 6, "preset %s effective length too long (%d frames)", presets[pi], frames);
            CHECK(reverb_set_quality(rv, q) == 0, "switching quality tier %d failed", q);
            CHECK(reverb_get_quality(rv) == q, "quality tier state not updated");
            CHECK(reverb_set_ir(rv, ir) == 0, "binding same-tier IR failed");
            reverb_ir_release(ir);

            /* 不同档位 IR 不可互绑 */
            int other = qualities[(qi + 1) % 3];
            ReverbIr *o = reverb_ir_get_preset_ex(presets[pi], sr, 2, other);
            CHECK(o != NULL, "control tier IR generation failed");
            if (o) {
                CHECK(reverb_set_ir(rv, o) < 0, "cross-tier IR binding should be rejected");
                reverb_ir_release(o);
            }
        }
    }

    /* 非法档位归一为 balanced，不崩溃 */
    CHECK(reverb_set_quality(rv, 99) == 0, "invalid tier should fall back");
    CHECK(reverb_get_quality(rv) == REVERB_QUALITY_BALANCED, "invalid tier should fall back to balanced");
    reverb_destroy(rv);
}

int main(void)
{
    printf("test_reverb: wrapper passthrough/presets\n");
    test_wrapper_passthrough_and_presets();
    printf("test_reverb: quality tiers / non-uniform presets\n");
    test_reverb_quality_tiers();
    printf("test_reverb: IR import/preprocess\n");
    test_ir_import_and_tail_trim();
    printf("test_reverb: pipeline tail flush\n");
    test_pipeline_tail_flush();
    if (fails) {
        fprintf(stderr, "test_reverb: %d FAILURES\n", fails);
        return 1;
    }
    printf("ALL PASS\n");
    return 0;
}
