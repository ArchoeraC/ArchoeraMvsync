// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/*
 * test_pool_warm.c — M7 试验 A：常驻内核池「温存（warm idle retention）」C API 回归
 *
 * 纯确定性：用显式 now_ns（reap_due 参数）与条件变量/事件屏障控制交错，
 * 不靠 sleep 推断。覆盖：
 *   - 默认 warm=0 不停留（最后业务引用归还立即停池）；
 *   - warm>0 最后归还后保留并给出 deadline / gen / epoch；
 *   - 截止前 begin 复用原池（gen 不变、warm_hits+1）并取消本次回收；
 *   - 到期 reap_due 返回 1 且 pool_active==0；未到期不动作；
 *   - 旧 epoch/deadline、旧 gen 的迟到 reap 不影响新池（stale 计数）；
 *   - 查询（warm_info / pool_active）不建池、不续期；
 *   - 临时借用未归还不释放池；到期只标过期待归还后立即摘除，且不重新计时；
 *   - set_warm_ms(0) 立即回收空闲温存；
 *   - 失败路径/兼容 pool_end() 不温存。
 * 结束打印 ALL PASS。
 */

#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L /* unsetenv（-std=c11 严格模式下的 glibc） */
#endif

#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "native_decoder.h"

static int g_failures = 0;

#define CHECK(cond, msg)                                                       \
    do {                                                                       \
        if (cond) {                                                            \
            printf("ok: %s\n", msg);                                           \
        } else {                                                               \
            fprintf(stderr, "FAIL(%s:%d): %s\n", __FILE__, __LINE__, msg);     \
            g_failures++;                                                      \
        }                                                                      \
    } while (0)

static NativeDecoderWarmStats warm_stats(void)
{
    NativeDecoderWarmStats s;
    memset(&s, 0, sizeof(s));
    native_decoder_pool_warm_get_stats(&s);
    return s;
}

/* —— 阻塞 open 回调：在 Worker 首次 on_read 处等待主线程放行 —— */
typedef struct BlockCtx {
    pthread_mutex_t mu;
    pthread_cond_t cv;
    int entered;
    int release;
} BlockCtx;

static size_t block_read(void *arg, unsigned char *buf, size_t len)
{
    BlockCtx *b = (BlockCtx *)arg;
    (void)buf;
    (void)len;
    pthread_mutex_lock(&b->mu);
    b->entered = 1;
    pthread_cond_broadcast(&b->cv);
    while (!b->release) pthread_cond_wait(&b->cv, &b->mu);
    pthread_mutex_unlock(&b->mu);
    return 0; /* 放行后返回 EOF → open 失败（不留下跨池生命周期的流句柄） */
}

static int block_seek(void *arg, long long off, int whence, size_t buffered)
{
    BlockCtx *b = (BlockCtx *)arg;
    (void)off;
    (void)whence;
    (void)buffered;
    pthread_mutex_lock(&b->mu);
    int ok = 0;
    pthread_mutex_unlock(&b->mu);
    return ok;
}

static void ctx_init(BlockCtx *b)
{
    pthread_mutex_init(&b->mu, NULL);
    pthread_cond_init(&b->cv, NULL);
    b->entered = 0;
    b->release = 0;
}

static void ctx_destroy(BlockCtx *b)
{
    pthread_cond_destroy(&b->cv);
    pthread_mutex_destroy(&b->mu);
}

static void ctx_wait_entered(BlockCtx *b)
{
    pthread_mutex_lock(&b->mu);
    while (!b->entered) pthread_cond_wait(&b->cv, &b->mu);
    pthread_mutex_unlock(&b->mu);
}

static void ctx_release(BlockCtx *b)
{
    pthread_mutex_lock(&b->mu);
    b->release = 1;
    pthread_cond_broadcast(&b->cv);
    pthread_mutex_unlock(&b->mu);
}

typedef struct OpenThread {
    BlockCtx *ctx;
    NativeDecoder *dec;
    int status;
} OpenThread;

static void *open_cb_thread(void *arg)
{
    OpenThread *t = (OpenThread *)arg;
    NativeInfo info;
    char eb[128];
    memset(&info, 0, sizeof(info));
    memset(eb, 0, sizeof(eb));
    t->status = -1;
    t->dec = native_decoder_open_cb(t->ctx, block_read, block_seek, 4096,
                                    &info, &t->status, eb, sizeof(eb));
    if (t->dec) {
        native_decoder_close(t->dec);
        t->dec = NULL;
    }
    return NULL;
}

/* 在持有业务引用时启动阻塞 open（临时借用未归还） */
static pthread_t start_blocked_open(BlockCtx *b, OpenThread *t)
{
    pthread_t th;
    ctx_init(b);
    memset(t, 0, sizeof(*t));
    t->ctx = b;
    if (pthread_create(&th, NULL, open_cb_thread, t) != 0) {
        fprintf(stderr, "pthread_create failed\n");
        exit(2);
    }
    ctx_wait_entered(b);
    return th;
}

int main(int argc, char **argv)
{
    uint64_t gen = 0, epoch = 0, deadline = 0, now = 0;
    int state = 0;
    int armed = 0;

    /* 环境变量默认值模式（CMake 以 ARCHOERA_ERA_WARM_MS=60000 单独跑一次）：
     * 首次 begin 读取 env 为默认温存超时；setter 仍可覆盖并立即回收。 */
    if (argc > 1 && strcmp(argv[1], "env") == 0) {
        CHECK(native_decoder_pool_active() == 0, "[env] 初始无池");
        CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "[env] begin 成功");
        CHECK(native_decoder_pool_end_ex(1) == 0, "[env] end_ex(1)");
        armed = native_decoder_pool_warm_info(&gen, &epoch, &deadline, &now, &state);
        CHECK(armed == 1 && state == 2 && deadline > now,
              "[env] ARCHOERA_ERA_WARM_MS 默认开启温存（armed/state=2/deadline）");
        CHECK(native_decoder_pool_set_warm_ms(0) == 0, "[env] setter 覆盖为 0");
        CHECK(native_decoder_pool_active() == 0, "[env] setter 覆盖后立即摘除停机");
        if (g_failures != 0) {
            fprintf(stderr, "%d check(s) failed\n", g_failures);
            return 1;
        }
        printf("ALL PASS\n");
        return 0;
    }

#if defined(_WIN32)
    _putenv_s("ARCHOERA_ERA_WARM_MS", "");
#else
    unsetenv("ARCHOERA_ERA_WARM_MS");
#endif

    /* ── 0) 从未建池：查询不建池 / 不触发任何状态 ── */
    CHECK(native_decoder_pool_active() == 0, "初始 pool_active==0");
    gen = epoch = deadline = now = 123;
    state = 77;
    armed = native_decoder_pool_warm_info(&gen, &epoch, &deadline, &now, &state);
    CHECK(armed == 0 && gen == 0 && epoch == 0 && deadline == 0 && state == 0,
          "无池时 warm_info 返回未武装且字段清零");
    CHECK(native_decoder_pool_active() == 0, "warm_info 查询不建池");

    /* ── 1) 默认 warm=0：最后业务引用归还立即停池（行为不变） ── */
    CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "默认 warm=0 begin 成功");
    CHECK(native_decoder_pool_active() == 1, "默认 warm=0 池已启用");
    CHECK(native_decoder_pool_end_ex(1) == 0, "默认 warm=0 end_ex(1)");
    CHECK(native_decoder_pool_active() == 0, "默认 warm=0 最后归还立即停池");
    armed = native_decoder_pool_warm_info(&gen, &epoch, &deadline, &now, &state);
    CHECK(armed == 0 && state == 0 && gen == 0, "默认 warm=0 无温存轮次");

    /* ── 2) warm>0：最后归还保留、截止前 begin 复用、取消回收、到期摘除 ── */
    CHECK(native_decoder_pool_set_warm_ms(60000) == 0, "set_warm_ms(60000)");
    NativeDecoderWarmStats s0 = warm_stats();
    uint64_t misses0 = s0.warm_misses;

    CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "warm begin 成功");
    CHECK(native_decoder_pool_active() == 1, "warm 池活跃");
    uint64_t gen1 = 0, epoch1 = 0, deadline1 = 0, now1 = 0;
    armed = native_decoder_pool_warm_info(&gen1, &epoch1, &deadline1, &now1, &state);
    CHECK(armed == 0 && state == 1 && gen1 != 0, "业务引用持有期 state=1 active，未武装");
    CHECK(native_decoder_pool_end_ex(1) == 0, "warm 最后归还 end_ex(1)");
    armed = native_decoder_pool_warm_info(&gen1, &epoch1, &deadline1, &now1, &state);
    CHECK(armed == 1 && state == 2, "warm>0 最后归还后保留（state=2 warm）");
    CHECK(gen1 != 0 && epoch1 != 0 && deadline1 > 0, "warm 具有 gen/epoch/deadline");
    CHECK(native_decoder_pool_active() == 1, "温存期间 pool_active==1");
    CHECK(warm_stats().warm_misses == misses0 + 1, "开启温存后新建池计入 warm_misses");

    /* 查询不续期：deadline/epoch 不变、不建池、不改变状态 */
    {
        uint64_t g2 = 0, e2 = 0, d2 = 0, n2 = 0;
        int st2 = -1;
        int a2 = native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2);
        CHECK(a2 == 1 && g2 == gen1 && e2 == epoch1 && d2 == deadline1 && st2 == 2,
              "warm_info 查询不续期（deadline/epoch 不变）");
        CHECK(native_decoder_pool_active() == 1, "查询期间池仍启用");
        CHECK(native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2) == 1 &&
                  d2 == deadline1 && e2 == epoch1,
              "pool_active 查询不续期、不改 epoch");
    }

    /* 截止前 begin：复用原池、取消本次回收（gen 不变、warm_hits+1） */
    uint64_t hits0 = warm_stats().warm_hits;
    CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "截止前 begin 成功");
    {
        uint64_t g2 = 0, e2 = 0, d2 = 0, n2 = 0;
        int st2 = -1;
        armed = native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2);
        CHECK(armed == 0 && st2 == 1, "温存命中后 state=1 active");
        CHECK(g2 == gen1, "温存命中复用原池（gen 不变）");
        CHECK(d2 == 0, "命中取消本次回收（deadline 清零）");
        CHECK(e2 != epoch1, "命中递增轮次代际（旧 timer 失效）");
    }
    CHECK(warm_stats().warm_hits == hits0 + 1, "温存命中 warm_hits 递增");

    /* 再次归还 → 进入新一轮温存（同 gen、新 epoch/deadline） */
    CHECK(native_decoder_pool_end_ex(1) == 0, "再次 end_ex(1) 武装新一轮温存");
    {
        uint64_t g2 = 0, e2 = 0, d2 = 0, n2 = 0;
        int st2 = -1;
        armed = native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2);
        CHECK(armed == 1 && st2 == 2 && g2 == gen1 && e2 != epoch1 && d2 > 0,
              "新一轮温存：gen 不变、epoch/deadline 更新");
        /* 旧通知（旧 epoch/deadline）迟到：不得清退新一轮 */
        uint64_t stale0 = warm_stats().stale;
        CHECK(native_decoder_pool_reap_due(gen1, epoch1, deadline1, deadline1 + 1000000ULL) == 0,
              "旧 epoch/deadline 的迟到 reap 不做动作");
        CHECK(warm_stats().stale == stale0 + 1, "旧通知计入 stale");
        {
            int a3 = native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2);
            CHECK(a3 == 1 && st2 == 2 && g2 == gen1, "迟到旧通知未清退新温存轮次");
        }
        /* 未到期 reap_due：不动作、不计数 */
        uint64_t stale1 = warm_stats().stale;
        CHECK(native_decoder_pool_reap_due(g2, e2, d2, d2 - 1) == 0,
              "未到期 reap_due 返回 0");
        CHECK(warm_stats().stale == stale1, "未到期不计入 stale");
        /* 到期 reap_due：摘除并停机 */
        uint64_t reaps0 = warm_stats().reaps;
        uint64_t exp0 = warm_stats().expired;
        CHECK(native_decoder_pool_reap_due(g2, e2, d2, d2) == 1, "到期 reap_due 返回 1");
        CHECK(native_decoder_pool_active() == 0, "到期摘除后 pool_active==0");
        CHECK(warm_stats().reaps == reaps0 + 1, "到期摘除计入 reaps");
        CHECK(warm_stats().expired == exp0 + 1, "到期计入 expired");
        {
            int a4 = native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2);
            CHECK(a4 == 0 && st2 == 0 && g2 == 0, "到期摘除后无遗留温存状态");
        }
    }

    /* ── 3) 旧 gen 的迟到 reap 不影响新池（stale 计数） ── */
    {
        uint64_t gen2 = 0, epoch2 = 0, deadline2 = 0;
        CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "新池 begin 成功");
        uint64_t g = 0, e = 0, d = 0, n = 0;
        int st = -1;
        armed = native_decoder_pool_warm_info(&g, &e, &d, &n, &st);
        CHECK(armed == 0 && st == 1 && g != 0 && g != gen1, "新池 gen 与旧池不同");
        gen2 = g;
        CHECK(native_decoder_pool_end_ex(1) == 0, "新池武装温存");
        armed = native_decoder_pool_warm_info(&gen2, &epoch2, &deadline2, &n, &st);
        CHECK(armed == 1 && st == 2 && gen2 != gen1 && deadline2 > 0, "新池温存已武装");
        uint64_t stale0 = warm_stats().stale;
        CHECK(native_decoder_pool_reap_due(gen1, epoch1, deadline1, deadline2 + 1000000ULL) == 0,
              "旧 gen/epoch/deadline 的迟到 reap 返回 0");
        CHECK(warm_stats().stale == stale0 + 1, "旧 gen 迟到通知计入 stale");
        {
            uint64_t g = 0, e = 0, d = 0, n = 0;
            int st = -1;
            int a = native_decoder_pool_warm_info(&g, &e, &d, &n, &st);
            CHECK(a == 1 && st == 2 && g == gen2 && e == epoch2 && d == deadline2,
                  "旧 gen 迟到通知不影响新池温存");
        }
        /* 清理：显式禁用温存立即回收 */
        uint64_t reaps0 = warm_stats().reaps;
        uint64_t exp0 = warm_stats().expired;
        CHECK(native_decoder_pool_set_warm_ms(0) == 0, "set_warm_ms(0) 禁用温存");
        CHECK(native_decoder_pool_active() == 0, "禁用后空闲温存立即摘除停机");
        CHECK(warm_stats().reaps == reaps0 + 1, "禁用立即回收计入 reaps");
        CHECK(warm_stats().expired == exp0 + 1, "禁用撤销温存轮次计入 expired");
        {
            uint64_t g = 0, e = 0, d = 0, n = 0;
            int st = -1;
            CHECK(native_decoder_pool_warm_info(&g, &e, &d, &n, &st) == 0 && st == 0 && g == 0,
                  "禁用后无温存状态");
        }
    }

    /* ── 4) 到期时仍有临时借用：先标过期、不释放池；归还后立即摘除且不重新计时 ── */
    CHECK(native_decoder_pool_set_warm_ms(60000) == 0, "恢复 set_warm_ms(60000)");
    {
        uint64_t g = 0, e = 0, d = 0, n = 0;
        int st = -1;
        CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "借用场景 begin");
        CHECK(native_decoder_pool_end_ex(1) == 0, "借用场景武装温存");
        armed = native_decoder_pool_warm_info(&g, &e, &d, &n, &st);
        CHECK(armed == 1 && st == 2 && d > 0, "借用场景温存已武装");

        uint64_t gen_w = g, epoch_w = e, deadline_w = d;
        BlockCtx b;
        OpenThread ot;
        pthread_t th = start_blocked_open(&b, &ot); /* 临时借用未归还（open 阻塞在 Worker） */

        /* 临时借用不续期/不改变温存身份 */
        {
            uint64_t g2 = 0, e2 = 0, d2 = 0, n2 = 0;
            int st2 = -1;
            int a2 = native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2);
            CHECK(a2 == 1 && st2 == 2 && g2 == gen_w && e2 == epoch_w && d2 == deadline_w,
                  "临时借用不续期、不改温存轮次");
        }
        uint64_t exp0 = warm_stats().expired;
        CHECK(native_decoder_pool_reap_due(gen_w, epoch_w, deadline_w, deadline_w + 1000) == 0,
              "到期但仍有临时借用：reap_due 不摘除（返回 0）");
        CHECK(warm_stats().expired == exp0 + 1, "到期计入 expired");
        CHECK(native_decoder_pool_active() == 1, "借用未归还前池不释放（仍 active）");
        {
            uint64_t g2 = 0, e2 = 0, d2 = 0, n2 = 0;
            int st2 = -1;
            int a2 = native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2);
            CHECK(a2 == 0 && st2 == 3 && d2 == 0, "到期后标记 expired_pending（state=3, 无新期限）");
        }

        /* 放行阻塞 open → 失败返回 → 临时借用归还 → 立即摘除停机 */
        uint64_t reaps0 = warm_stats().reaps;
        ctx_release(&b);
        pthread_join(th, NULL);
        ctx_destroy(&b);
        CHECK(ot.dec == NULL, "阻塞 open 放行后失败返回（不留下跨池句柄）");
        CHECK(native_decoder_pool_active() == 0, "最后一个临时借用归还后立即摘除停机");
        CHECK(warm_stats().reaps == reaps0 + 1, "借用归还触发的停机计入 reaps");
        {
            uint64_t g2 = 0, e2 = 0, d2 = 0, n2 = 0;
            int st2 = -1;
            CHECK(native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2) == 0 &&
                      st2 == 0 && g2 == 0 && d2 == 0,
                  "借用归还摘除后不重新开始计时（无遗留温存状态）");
        }
        uint64_t stale0 = warm_stats().stale;
        CHECK(native_decoder_pool_reap_due(gen_w, epoch_w, deadline_w, deadline_w + 2000) == 0,
              "已摘除旧池的迟到 reap 返回 0");
        CHECK(warm_stats().stale == stale0 + 1, "已摘除旧池的迟到 reap 计入 stale");
    }

    /* ── 5) 失败路径/兼容 pool_end()：即使 warm>0 也不温存 ── */
    {
        CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "失败路径 begin");
        native_decoder_pool_end(); /* 兼容语义 = allow_warm=0 */
        CHECK(native_decoder_pool_active() == 0, "pool_end()（失败路径）不温存，立即停池");
        uint64_t g = 0, e = 0, d = 0, n = 0;
        int st = -1;
        CHECK(native_decoder_pool_warm_info(&g, &e, &d, &n, &st) == 0 && st == 0,
              "pool_end() 后无温存轮次");

        CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "end_ex(0) begin");
        CHECK(native_decoder_pool_end_ex(0) == 0, "end_ex(0) 显式禁止温存");
        CHECK(native_decoder_pool_active() == 0, "end_ex(0) 立即停池");
    }

    /* ── 6) 归还最后业务引用时仍有临时借用：不温存、不释放，借用归还不重新计时 ── */
    {
        CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "借用+end 场景 begin");
        BlockCtx b;
        OpenThread ot;
        pthread_t th = start_blocked_open(&b, &ot);
        CHECK(native_decoder_pool_end_ex(1) == 0, "最后业务引用归还（临时借用未归）");
        CHECK(native_decoder_pool_active() == 1, "临时借用未归还前不得释放池");
        {
            uint64_t g = 0, e = 0, d = 0, n = 0;
            int st = -1;
            int a = native_decoder_pool_warm_info(&g, &e, &d, &n, &st);
            CHECK(a == 0 && st == 3 && d == 0, "有临时借用时不温存，标 expired_pending");
        }
        uint64_t reaps0 = warm_stats().reaps;
        ctx_release(&b);
        pthread_join(th, NULL);
        ctx_destroy(&b);
        CHECK(ot.dec == NULL, "借用场景 open 失败返回");
        CHECK(native_decoder_pool_active() == 0, "最后临时借用归还后立即摘除停机");
        CHECK(warm_stats().reaps == reaps0 + 1, "借用归还停机计入 reaps");
        {
            uint64_t g = 0, e = 0, d = 0, n = 0;
            int st = -1;
            CHECK(native_decoder_pool_warm_info(&g, &e, &d, &n, &st) == 0 && st == 0,
                  "借用归还不重新开始计时");
        }
    }

    /* ── 7) 真实播放收尾路径循环：open → read → close → end_ex(1) 必须确定性武装 ──
     * 复现 zk_engine_close 返回后 worker 尾部簿记竞态；断言 100/100 命中温存。 */
    if (argc > 1 && argv[1][0] != '\0') {
        const char *fixture = argv[1];
        const int rounds = 100;
        int armed_ok = 0;
        int open_ok = 0;
        int read_ok = 0;
        int warm_hits_before = (int)warm_stats().warm_hits;
        CHECK(native_decoder_pool_set_warm_ms(60000) == 0, "真实路径 set_warm_ms(60000)");
        for (int i = 0; i < rounds; i++) {
            NativeInfo info;
            char eb[128];
            int status = -1;
            float buf[512];
            int ch = 0;
            memset(&info, 0, sizeof(info));
            memset(eb, 0, sizeof(eb));
            if (native_decoder_pool_begin(1, 2, 16) != 0) {
                fprintf(stderr, "round %d: pool_begin failed\n", i);
                break;
            }
            NativeDecoder *d = native_decoder_open(fixture, &info, &status, eb, sizeof(eb));
            if (!d) {
                fprintf(stderr, "round %d: open failed status=%d err=%s\n", i, status, eb);
                native_decoder_pool_end_ex(1);
                break;
            }
            open_ok++;
            int n = native_decoder_read(d, buf, 256, &ch);
            if (n > 0) read_ok++;
            native_decoder_close(d);
            native_decoder_pool_end_ex(1);
            uint64_t g = 0, e = 0, dl = 0, nw = 0;
            int st = -1;
            if (native_decoder_pool_warm_info(&g, &e, &dl, &nw, &st) == 1 && st == 2) {
                armed_ok++;
            } else if (i < 5 || armed_ok == i) {
                fprintf(stderr, "round %d: warm not armed (state=%d armed=%llu)\n",
                        i, st, warm_stats().warm_hits);
            }
        }
        printf("real-path rounds: open=%d read=%d warm_armed=%d/%d warm_hits_delta=%d\n",
               open_ok, read_ok, armed_ok, rounds,
               (int)warm_stats().warm_hits - warm_hits_before);
        CHECK(open_ok == rounds, "真实路径 100 次 open 全部成功");
        CHECK(read_ok == rounds, "真实路径 100 次 read 全部出帧");
        CHECK(armed_ok == rounds, "真实路径 100/100 收尾确定性武装温存");
    }

    /* 收尾：恢复默认配置并确认无遗留池/状态 */
    native_decoder_pool_set_warm_ms(0);
    CHECK(native_decoder_pool_active() == 0, "测试结束无遗留池");

    if (g_failures != 0) {
        fprintf(stderr, "%d check(s) failed\n", g_failures);
        return 1;
    }
    printf("ALL PASS\n");
    return 0;
}
