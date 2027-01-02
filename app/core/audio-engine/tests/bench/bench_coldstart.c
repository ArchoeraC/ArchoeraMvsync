// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// bench_coldstart.c — 引擎「冷/热启动 → 首块 PCM / 等量交付」基准（headless，无声卡）。
//
// 计时口径（docs/eraaudio-startup-and-scheduling.md §1「新的计时契约」）：
//   - 同一单调时钟；每次试验一条记录，先逐次求差再取分位数；
//   - T0：headless 在 pool_begin 前（冷组）/ 创建前（热组/Stable）；
//   - T1：pool_begin 返回（热组/Stable 记为不适用）；
//   - T7：pcm_out 回调首次收到正帧数 → 首块延迟 = T7 − T0；
//   - T8：同一回调累计达到约定输出时长（20 ms，按实际输出采样率向上取整）
//         → 等量交付 = T8 − T0；
//   - 事件可重叠，不把各段相加当墙钟；失败/无输出/超时逐项计数，不把 -1 混入分位数。
// 记录每次实际后端（pipeline_backend）、池命中、回调次数、输出帧数；到 EOF 时按
// 生产语义 pipeline_run 刷新尾部；不足 20 ms 的文件单列（short）。销毁与停池另记。
//
// 场景：
//   - EraAudio 冷：每次重新建池（begin 含 init）+ create + PCM 回调打点；
//   - EraAudio 热：池已就绪，create + PCM 回调打点；
//   - Stable(FFmpeg)：create + PCM 回调打点（无池，冷=热）。
// 交错测量（每轮 era/stable 交换先后）以消顺序/热漂移。用法: bench_coldstart FILE [N]
#define _POSIX_C_SOURCE 199309L
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "audio_engine.h"
#include "native_decoder.h"

static long long now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}
static int dummy_output(const uint8_t *d, size_t s, void *u) {
    (void)d; (void)s; (void)u;
    return 0;
}
static int cmp_ll(const void *a, const void *b) {
    long long x = *(const long long *)a, y = *(const long long *)b;
    return (x > y) - (x < y);
}
static long long pct(const long long *v, int n, double p) {
    int i = (int)(p * (n - 1) + 0.5);
    if (i < 0) i = 0;
    if (i >= n) i = n - 1;
    return v[i];
}
static void stats(const char *tag, long long *v, int n) {
    if (n <= 0) {
        printf("%s n=0\n", tag);
        return;
    }
    qsort(v, (size_t)n, sizeof(long long), cmp_ll);
    long long sum = 0;
    for (int i = 0; i < n; i++) sum += v[i];
    printf("%s p50=%lld p90=%lld p95=%lld mean=%lld n=%d\n", tag,
           pct(v, n, 0.50), pct(v, n, 0.90), pct(v, n, 0.95), sum / n, n);
}

/* 回调内打点上下文：T7 = 首次正帧数；T8 = 累计达到 20 ms 输出 */
typedef struct {
    long long t7_ns;
    long long t8_ns;
    long long cum_frames;
    long long need_frames;
    int callbacks;
    AudioPipeline *pipeline;
    long long tasks7, reads7, tasks8, reads8;
} PcmProbe;

static void pcm_probe_cb(const float *pcm, int samples, int channels,
                         double position_ms, void *user_data) {
    (void)pcm; (void)channels; (void)position_ms;
    PcmProbe *pr = (PcmProbe *)user_data;
    if (samples <= 0) return;
    long long t = now_ns();
    pr->callbacks++;
    if (pr->t7_ns == 0) {
        pr->t7_ns = t;
        pr->tasks7 = pipeline_native_task_count(pr->pipeline);
        pr->reads7 = pipeline_native_read_count(pr->pipeline);
    }
    pr->cum_frames += samples;
    if (pr->t8_ns == 0 && pr->cum_frames >= pr->need_frames) {
        pr->t8_ns = t;
        pr->tasks8 = pipeline_native_task_count(pr->pipeline);
        pr->reads8 = pipeline_native_read_count(pr->pipeline);
    }
}

/* 一次试验记录（每轮一条；可核对） */
typedef struct {
    long long create_us;      /* T5 - T0：pipeline_create 返回 */
    long long first_proc_us;  /* 首次 pipeline_process 返回 >0 - T0（仅参考，非交付口径） */
    long long t7_us;          /* T7 - T0：回调首次正帧数 */
    long long t8_us;          /* T8 - T0：回调累计 20 ms */
    long long destroy_us;     /* 销毁耗时（另记） */
    long long init_us, stop_us;
    long long tasks7, reads7, tasks8, reads8;
    int status;               /* 0=ok, 1=open_failed, 2=no_output, 3=timeout, 4=decode_err, 5=short_file */
    int backend_zig;
    int is_stream;
    int callbacks;
    long long frames;
    long long tasks;          /* 会话已提交池任务数（stream seam；直连为 0） */
    long long reads;          /* native_decoder_read 调用次数 */
} Trial;

/* 单次试验（headless）：结果写入 tr（逐轮记录） */
static void run_trial(int mode, const char *path,
                      int is_cold_group,
                      Trial *tr)
{
    memset(tr, 0, sizeof(*tr));
    tr->create_us = -1;
    tr->first_proc_us = -1;
    tr->t7_us = -1;
    tr->t8_us = -1;
    tr->destroy_us = -1;
    tr->init_us = tr->stop_us = -1;

    EngineConfig cfg = ENGINE_CONFIG_DEFAULT;
    cfg.engine_mode = mode;
    cfg.skip_encoder = true;
    cfg.output_sample_rate = 0; /* 跟随源；两端同口径，由回调实测采样率决定 20 ms 帧数 */
    cfg.output_channels = 2;

    long long t0 = now_ns();
    if (is_cold_group) {
        /* 冷组 T0 = 重建池前（含 begin 同步建池成本） */
        if (native_decoder_pool_begin(1, 2, 16) != 0) {
            tr->status = 1;
            return;
        }
        tr->init_us = (now_ns() - t0) / 1000;
    }

    /* 内部播放入口（方案 A 的起播意图入口；ARCHOERA_ERA_PRIME=0 可对照普通派发）。 */
    AudioPipeline *p = pipeline_create_playback_status(path, NULL, &cfg, dummy_output, NULL, NULL);
    if (!p) {
        tr->status = 1;
        goto stop_pool;
    }
    tr->create_us = (now_ns() - t0) / 1000;
    int out_rate = pipeline_get_output_sample_rate(p);
    if (out_rate <= 0) out_rate = pipeline_get_source_sample_rate(p);
    if (out_rate <= 0) out_rate = 48000;
    PcmProbe probe;
    memset(&probe, 0, sizeof(probe));
    probe.pipeline = p;
    probe.tasks7 = probe.reads7 = probe.tasks8 = probe.reads8 = -1;
    probe.need_frames = (long long)((20LL * out_rate + 999) / 1000); /* 20 ms 向上取整 */
    pipeline_set_pcm_out_cb(p, pcm_probe_cb, &probe);
    pipeline_set_playback_streaming(p, true);

    tr->backend_zig = strcmp(pipeline_backend(p), "zig") == 0;
    tr->status = 0;

    long long deadline = now_ns() + 5LL * 1000000000LL; /* 单次试验 5s 上限 */
    int eof = 0;
    int decode_err = 0;
    for (int i = 0; i < 2000000; i++) {
        ssize_t n = pipeline_process(p);
        if (n < 0) {
            decode_err = (int)n;
            break;
        }
        if (n == 0) {
            eof = 1;
            break;
        }
        if (tr->first_proc_us < 0) tr->first_proc_us = (now_ns() - t0) / 1000;
        if (probe.t8_ns != 0) break; /* 已见 20 ms 等量交付，无需继续解 */
        if (now_ns() >= deadline) {
            tr->status = 3; /* timeout */
            break;
        }
    }
    /* 尾部重采样或变速输出仍可能触发首次交付或跨过 20 ms。 */
    if (eof) decode_err = pipeline_run(p);
    if (tr->status == 0 && decode_err != 0) tr->status = 4;
    if (tr->status == 0 && probe.t7_ns == 0) {
        tr->status = 2; /* 刷新后仍无输出 */
    } else if (tr->status == 0) {
        tr->t7_us = (probe.t7_ns - t0) / 1000;
        if (probe.t8_ns != 0) {
            tr->t8_us = (probe.t8_ns - t0) / 1000;
        } else if (eof) {
            /* 文件不足 20 ms：按 EOF 时已交付的累计量单列为 short */
            tr->status = 5;
        } else {
            tr->t8_us = -1; /* 未达 20ms 且未 EOF（超时） */
            tr->status = 3;
        }
    }
    tr->callbacks = probe.callbacks;
    tr->frames = probe.cum_frames;
    tr->tasks7 = probe.tasks7;
    tr->reads7 = probe.reads7;
    tr->tasks8 = probe.tasks8;
    tr->reads8 = probe.reads8;
    /* 观测计数（在 destroy 前；需访问 pipeline 内部 native 句柄 → 经诊断接口） */
    tr->is_stream = pipeline_native_is_stream(p);
    tr->tasks = pipeline_native_task_count(p);
    tr->reads = pipeline_native_read_count(p);
    long long td = now_ns();
    pipeline_destroy(p);
    tr->destroy_us = (now_ns() - td) / 1000;
stop_pool:
    if (is_cold_group) {
        long long ts = now_ns();
        native_decoder_pool_end();
        tr->stop_us = (now_ns() - ts) / 1000;
    }
}

/* 汇总一组试验：状态计数 + 有效 T7/T8 数组（p50/p90/p95）。 */
typedef struct {
    int ok, fail_open, fail_noout, fail_timeout, fail_decode, short_n, zig_n, stream_n;
    long long frames_sum;
    long long tasks_sum, reads_sum;
} GroupCounts;

static void collect_group(const Trial *tr, int n, long long *t7, int *k7,
                          long long *t8, int *k8, GroupCounts *gc)
{
    memset(gc, 0, sizeof(*gc));
    *k7 = 0;
    *k8 = 0;
    for (int i = 0; i < n; i++) {
        if (tr[i].t7_us >= 0) t7[(*k7)++] = tr[i].t7_us;
        if (tr[i].t8_us >= 0) t8[(*k8)++] = tr[i].t8_us;
        switch (tr[i].status) {
        case 0: gc->ok++; break;
        case 1: gc->fail_open++; break;
        case 2: gc->fail_noout++; break;
        case 3: gc->fail_timeout++; break;
        case 4: gc->fail_decode++; break;
        case 5: gc->short_n++; break;
        default: break;
        }
        if (tr[i].backend_zig) gc->zig_n++;
        if (tr[i].is_stream) gc->stream_n++;
        if (tr[i].t7_us >= 0) gc->frames_sum += tr[i].frames;
        gc->tasks_sum += tr[i].tasks;
        gc->reads_sum += tr[i].reads;
    }
}

static void print_trial(const char *label, int idx, const Trial *t)
{
    printf("TRIAL %s i=%d status=%d create_us=%lld first_proc_us=%lld t7_us=%lld "
           "t8_us=%lld destroy_us=%lld backend=%s stream=%d callbacks=%d frames=%lld "
           "tasks=%lld reads=%lld init_us=%lld stop_us=%lld "
           "tasks7=%lld reads7=%lld tasks8=%lld reads8=%lld\n",
           label, idx, t->status, t->create_us, t->first_proc_us, t->t7_us,
           t->t8_us, t->destroy_us, t->backend_zig ? "zig" : "ffmpeg",
           t->is_stream, t->callbacks, t->frames, t->tasks, t->reads,
           t->init_us, t->stop_us, t->tasks7, t->reads7, t->tasks8, t->reads8);
}

static void report_counts(const char *label, const GroupCounts *gc, int n)
{
    printf("RESULT counts %s ok=%d fail_open=%d fail_no_output=%d timeout=%d "
           "decode_err=%d short=%d backend_zig=%d stream=%d total=%d out_frames=%lld "
           "tasks=%lld reads=%lld\n",
           label, gc->ok, gc->fail_open, gc->fail_noout, gc->fail_timeout,
           gc->fail_decode, gc->short_n, gc->zig_n, gc->stream_n, n, gc->frames_sum,
           gc->tasks_sum, gc->reads_sum);
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s FILE [N] [verbose]\n", argv[0]); return 2; }
    const char *path = argv[1];
    int N = (argc > 2) ? atoi(argv[2]) : 30;
    if (N < 1) N = 1;
    int verbose = (argc > 3 && strcmp(argv[3], "verbose") == 0);

    Trial *eh = calloc((size_t)N, sizeof(Trial));
    Trial *ec = calloc((size_t)N, sizeof(Trial));
    Trial *sh = calloc((size_t)N, sizeof(Trial));
    Trial *sc = calloc((size_t)N, sizeof(Trial));
    long long *t7_h = malloc(sizeof(long long) * (size_t)N);
    long long *t8_h = malloc(sizeof(long long) * (size_t)N);
    long long *t7_c = malloc(sizeof(long long) * (size_t)N);
    long long *t8_c = malloc(sizeof(long long) * (size_t)N);
    long long *t7_s = malloc(sizeof(long long) * (size_t)N);
    long long *t8_s = malloc(sizeof(long long) * (size_t)N);
    long long *t7_s2 = malloc(sizeof(long long) * (size_t)N);
    long long *t8_s2 = malloc(sizeof(long long) * (size_t)N);
    long long inits[64];
    if (!eh || !ec || !sh || !sc || !t7_h || !t8_h || !t7_c || !t8_c ||
        !t7_s || !t8_s || !t7_s2 || !t8_s2) {
        fprintf(stderr, "out of memory\n");
        return 2;
    }

    /* 预热：池已启动下各 3 次热路径（不计入统计；含池内 worker 启动）。 */
    native_decoder_pool_begin(1, 2, 16);
    { Trial tmp; for (int i = 0; i < 3; i++) {
        run_trial(1, path, 0, &tmp);
        run_trial(0, path, 0, &tmp);
    } }
    native_decoder_pool_end();

    /* 池 init 单独测（begin→end→begin，与冷组 T1 分段同口径）。 */
    int M = N < 64 ? N : 64;
    for (int i = 0; i < M; i++) {
        native_decoder_pool_end();
        long long t = now_ns();
        native_decoder_pool_begin(1, 2, 16);
        inits[i] = (now_ns() - t) / 1000;
    }
    native_decoder_pool_end();

    /* 热组：池已就绪（冷启动后持续持有），交错 era/stable（交替先后）。 */
    native_decoder_pool_begin(1, 2, 16);
    for (int i = 0; i < N; i++) {
        if (i & 1) {
            run_trial(0, path, 0, &sh[i]);
            run_trial(1, path, 0, &eh[i]);
        } else {
            run_trial(1, path, 0, &eh[i]);
            run_trial(0, path, 0, &sh[i]);
        }
    }
    native_decoder_pool_end();

    /* 冷组：每次重新建池（begin 含 init）+ create + 首块；Stable 同轮交错（冷=热）。 */
    for (int i = 0; i < N; i++) {
        if (i & 1) {
            run_trial(0, path, 0, &sc[i]);
            run_trial(1, path, 1, &ec[i]);
        } else {
            run_trial(1, path, 1, &ec[i]);
            run_trial(0, path, 0, &sc[i]);
        }
    }
    printf("RESULT file=%s N=%d\n", path, N);
    printf("RESULT timing=T7-T0(first callback positive frames) T8-T0(20ms output) "
           "T0=cold:before pool_begin/hot:before create; create_us=T5-T0; "
           "first_proc_us=first pipeline_process>0 - T0 (reference only)\n");
    stats("RESULT pool_init", inits, M);

    {
        int k7 = 0, k8 = 0;
        GroupCounts gc;
        collect_group(eh, N, t7_h, &k7, t8_h, &k8, &gc);
        report_counts("era-hot", &gc, N);
        stats("RESULT era hot first-block", t7_h, k7);
        stats("RESULT era hot equal-20ms", t8_h, k8);
        stats("RESULT era hot first-frame", t7_h, k7); /* guard_release.py 标签 */
        {
            long long cr[64]; int kc = 0;
            for (int i = 0; i < N && kc < 64; i++) if (eh[i].create_us >= 0) cr[kc++] = eh[i].create_us;
            stats("RESULT era hot create", cr, kc);
        }
    }
    {
        int k7 = 0, k8 = 0;
        GroupCounts gc;
        collect_group(sh, N, t7_s, &k7, t8_s, &k8, &gc);
        report_counts("stable-hot", &gc, N);
        stats("RESULT stable first-frame", t7_s, k7);
        stats("RESULT stable equal-20ms", t8_s, k8);
    }
    {
        int k7 = 0, k8 = 0;
        GroupCounts gc;
        collect_group(ec, N, t7_c, &k7, t8_c, &k8, &gc);
        report_counts("era-cold", &gc, N);
        stats("RESULT era cold first-block", t7_c, k7);
        stats("RESULT era cold equal-20ms", t8_c, k8);
        stats("RESULT era cold first-frame", t7_c, k7);
        {
            long long cr[64]; int kc = 0;
            for (int i = 0; i < N && kc < 64; i++) if (ec[i].create_us >= 0) cr[kc++] = ec[i].create_us;
            stats("RESULT era cold create", cr, kc);
        }
    }
    {
        int k7 = 0, k8 = 0;
        GroupCounts gc;
        collect_group(sc, N, t7_s2, &k7, t8_s2, &k8, &gc);
        report_counts("stable-cold", &gc, N);
        stats("RESULT stable cold first-block", t7_s2, k7);
        stats("RESULT stable cold equal-20ms", t8_s2, k8);
    }
    if (verbose) {
        for (int i = 0; i < N; i++) print_trial("era-hot", i, &eh[i]);
        for (int i = 0; i < N; i++) print_trial("stable-hot", i, &sh[i]);
        for (int i = 0; i < N; i++) print_trial("era-cold", i, &ec[i]);
        for (int i = 0; i < N; i++) print_trial("stable-cold", i, &sc[i]);
    }
    free(eh); free(ec); free(sh); free(sc);
    free(t7_h); free(t8_h); free(t7_c); free(t8_c);
    free(t7_s); free(t8_s); free(t7_s2); free(t8_s2);
    return 0;
}
