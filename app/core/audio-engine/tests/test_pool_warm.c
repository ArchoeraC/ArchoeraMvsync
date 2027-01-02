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
        CHECK(native_decoder_pool_active() == 0, "[env] no pool initially");
        CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "[env] begin ok");
        CHECK(native_decoder_pool_end_ex(1) == 0, "[env] end_ex(1)");
        armed = native_decoder_pool_warm_info(&gen, &epoch, &deadline, &now, &state);
        CHECK(armed == 1 && state == 2 && deadline > now,
              "[env] ARCHOERA_ERA_WARM_MS enables warm by default (armed/state=2/deadline)");
        CHECK(native_decoder_pool_set_warm_ms(0) == 0, "[env] setter overrides to 0");
        CHECK(native_decoder_pool_active() == 0, "[env] setter override detaches and stops immediately");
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
    CHECK(native_decoder_pool_active() == 0, "initial pool_active==0");
    gen = epoch = deadline = now = 123;
    state = 77;
    armed = native_decoder_pool_warm_info(&gen, &epoch, &deadline, &now, &state);
    CHECK(armed == 0 && gen == 0 && epoch == 0 && deadline == 0 && state == 0,
          "warm_info without pool returns not armed and zeroed fields");
    CHECK(native_decoder_pool_active() == 0, "warm_info query does not create a pool");

    /* ── 1) 默认 warm=0：最后业务引用归还立即停池（行为不变） ── */
    CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "default warm=0 begin ok");
    CHECK(native_decoder_pool_active() == 1, "default warm=0 pool active");
    CHECK(native_decoder_pool_end_ex(1) == 0, "default warm=0 end_ex(1)");
    CHECK(native_decoder_pool_active() == 0, "default warm=0 stops pool on last release");
    armed = native_decoder_pool_warm_info(&gen, &epoch, &deadline, &now, &state);
    CHECK(armed == 0 && state == 0 && gen == 0, "default warm=0 has no warm round");

    /* ── 2) warm>0：最后归还保留、截止前 begin 复用、取消回收、到期摘除 ── */
    CHECK(native_decoder_pool_set_warm_ms(60000) == 0, "set_warm_ms(60000)");
    NativeDecoderWarmStats s0 = warm_stats();
    uint64_t misses0 = s0.warm_misses;

    CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "warm begin ok");
    CHECK(native_decoder_pool_active() == 1, "warm pool active");
    uint64_t gen1 = 0, epoch1 = 0, deadline1 = 0, now1 = 0;
    armed = native_decoder_pool_warm_info(&gen1, &epoch1, &deadline1, &now1, &state);
    CHECK(armed == 0 && state == 1 && gen1 != 0, "state=1 active while a business ref is held, not armed");
    CHECK(native_decoder_pool_end_ex(1) == 0, "warm last release end_ex(1)");
    armed = native_decoder_pool_warm_info(&gen1, &epoch1, &deadline1, &now1, &state);
    CHECK(armed == 1 && state == 2, "warm>0 kept after last release (state=2 warm)");
    CHECK(gen1 != 0 && epoch1 != 0 && deadline1 > 0, "warm has gen/epoch/deadline");
    CHECK(native_decoder_pool_active() == 1, "pool_active==1 during warm");
    CHECK(warm_stats().warm_misses == misses0 + 1, "new pool while warm is on counts as warm_misses");

    /* 查询不续期：deadline/epoch 不变、不建池、不改变状态 */
    {
        uint64_t g2 = 0, e2 = 0, d2 = 0, n2 = 0;
        int st2 = -1;
        int a2 = native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2);
        CHECK(a2 == 1 && g2 == gen1 && e2 == epoch1 && d2 == deadline1 && st2 == 2,
              "warm_info query does not extend (deadline/epoch unchanged)");
        CHECK(native_decoder_pool_active() == 1, "pool still active during query");
        CHECK(native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2) == 1 &&
                  d2 == deadline1 && e2 == epoch1,
              "pool_active query does not extend or change epoch");
    }

    /* 截止前 begin：复用原池、取消本次回收（gen 不变、warm_hits+1） */
    uint64_t hits0 = warm_stats().warm_hits;
    CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "begin before deadline ok");
    {
        uint64_t g2 = 0, e2 = 0, d2 = 0, n2 = 0;
        int st2 = -1;
        armed = native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2);
        CHECK(armed == 0 && st2 == 1, "state=1 active after warm hit");
        CHECK(g2 == gen1, "warm hit reuses the same pool (gen unchanged)");
        CHECK(d2 == 0, "hit cancels this reap (deadline cleared)");
        CHECK(e2 != epoch1, "hit bumps round generation (old timer invalidated)");
    }
    CHECK(warm_stats().warm_hits == hits0 + 1, "warm hit increments warm_hits");

    /* 再次归还 → 进入新一轮温存（同 gen、新 epoch/deadline） */
    CHECK(native_decoder_pool_end_ex(1) == 0, "second end_ex(1) arms a new warm round");
    {
        uint64_t g2 = 0, e2 = 0, d2 = 0, n2 = 0;
        int st2 = -1;
        armed = native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2);
        CHECK(armed == 1 && st2 == 2 && g2 == gen1 && e2 != epoch1 && d2 > 0,
              "new warm round: gen unchanged, epoch/deadline updated");
        /* 旧通知（旧 epoch/deadline）迟到：不得清退新一轮 */
        uint64_t stale0 = warm_stats().stale;
        CHECK(native_decoder_pool_reap_due(gen1, epoch1, deadline1, deadline1 + 1000000ULL) == 0,
              "late reap with old epoch/deadline does nothing");
        CHECK(warm_stats().stale == stale0 + 1, "old notification counted as stale");
        {
            int a3 = native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2);
            CHECK(a3 == 1 && st2 == 2 && g2 == gen1, "late old notification does not tear down the new warm round");
        }
        /* 未到期 reap_due：不动作、不计数 */
        uint64_t stale1 = warm_stats().stale;
        CHECK(native_decoder_pool_reap_due(g2, e2, d2, d2 - 1) == 0,
              "reap_due before deadline returns 0");
        CHECK(warm_stats().stale == stale1, "not yet due is not counted as stale");
        /* 到期 reap_due：摘除并停机 */
        uint64_t reaps0 = warm_stats().reaps;
        uint64_t exp0 = warm_stats().expired;
        CHECK(native_decoder_pool_reap_due(g2, e2, d2, d2) == 1, "reap_due at deadline returns 1");
        CHECK(native_decoder_pool_active() == 0, "pool_active==0 after expiry detach");
        CHECK(warm_stats().reaps == reaps0 + 1, "expiry detach counted as reaps");
        CHECK(warm_stats().expired == exp0 + 1, "expiry counted as expired");
        {
            int a4 = native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2);
            CHECK(a4 == 0 && st2 == 0 && g2 == 0, "no leftover warm state after expiry detach");
        }
    }

    /* ── 3) 旧 gen 的迟到 reap 不影响新池（stale 计数） ── */
    {
        uint64_t gen2 = 0, epoch2 = 0, deadline2 = 0;
        CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "new pool begin ok");
        uint64_t g = 0, e = 0, d = 0, n = 0;
        int st = -1;
        armed = native_decoder_pool_warm_info(&g, &e, &d, &n, &st);
        CHECK(armed == 0 && st == 1 && g != 0 && g != gen1, "new pool gen differs from old pool");
        gen2 = g;
        CHECK(native_decoder_pool_end_ex(1) == 0, "new pool arms warm");
        armed = native_decoder_pool_warm_info(&gen2, &epoch2, &deadline2, &n, &st);
        CHECK(armed == 1 && st == 2 && gen2 != gen1 && deadline2 > 0, "new pool warm armed");
        uint64_t stale0 = warm_stats().stale;
        CHECK(native_decoder_pool_reap_due(gen1, epoch1, deadline1, deadline2 + 1000000ULL) == 0,
              "late reap with old gen/epoch/deadline returns 0");
        CHECK(warm_stats().stale == stale0 + 1, "late old-gen notification counted as stale");
        {
            uint64_t g = 0, e = 0, d = 0, n = 0;
            int st = -1;
            int a = native_decoder_pool_warm_info(&g, &e, &d, &n, &st);
            CHECK(a == 1 && st == 2 && g == gen2 && e == epoch2 && d == deadline2,
                  "late old-gen notification does not affect new pool warm");
        }
        /* 清理：显式禁用温存立即回收 */
        uint64_t reaps0 = warm_stats().reaps;
        uint64_t exp0 = warm_stats().expired;
        CHECK(native_decoder_pool_set_warm_ms(0) == 0, "set_warm_ms(0) disables warm");
        CHECK(native_decoder_pool_active() == 0, "after disable the idle warm pool detaches and stops");
        CHECK(warm_stats().reaps == reaps0 + 1, "immediate reap on disable counted as reaps");
        CHECK(warm_stats().expired == exp0 + 1, "cancelled warm round on disable counted as expired");
        {
            uint64_t g = 0, e = 0, d = 0, n = 0;
            int st = -1;
            CHECK(native_decoder_pool_warm_info(&g, &e, &d, &n, &st) == 0 && st == 0 && g == 0,
                  "no warm state after disable");
        }
    }

    /* ── 4) 到期时仍有临时借用：先标过期、不释放池；归还后立即摘除且不重新计时 ── */
    CHECK(native_decoder_pool_set_warm_ms(60000) == 0, "restore set_warm_ms(60000)");
    {
        uint64_t g = 0, e = 0, d = 0, n = 0;
        int st = -1;
        CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "borrow case begin");
        CHECK(native_decoder_pool_end_ex(1) == 0, "borrow case arms warm");
        armed = native_decoder_pool_warm_info(&g, &e, &d, &n, &st);
        CHECK(armed == 1 && st == 2 && d > 0, "borrow case warm armed");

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
                  "temporary borrow does not extend or change the warm round");
        }
        uint64_t exp0 = warm_stats().expired;
        CHECK(native_decoder_pool_reap_due(gen_w, epoch_w, deadline_w, deadline_w + 1000) == 0,
              "due but a temporary borrow is alive: reap_due does not detach (returns 0)");
        CHECK(warm_stats().expired == exp0 + 1, "expiry counted as expired");
        CHECK(native_decoder_pool_active() == 1, "pool not released before the borrow returns (still active)");
        {
            uint64_t g2 = 0, e2 = 0, d2 = 0, n2 = 0;
            int st2 = -1;
            int a2 = native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2);
            CHECK(a2 == 0 && st2 == 3 && d2 == 0, "marked expired_pending after expiry (state=3, no new deadline)");
        }

        /* 放行阻塞 open → 失败返回 → 临时借用归还 → 立即摘除停机 */
        uint64_t reaps0 = warm_stats().reaps;
        ctx_release(&b);
        pthread_join(th, NULL);
        ctx_destroy(&b);
        CHECK(ot.dec == NULL, "blocked open returns failure after release (no cross-pool handle left)");
        CHECK(native_decoder_pool_active() == 0, "detach and stop right after the last temporary borrow returns");
        CHECK(warm_stats().reaps == reaps0 + 1, "stop triggered by borrow return counted as reaps");
        {
            uint64_t g2 = 0, e2 = 0, d2 = 0, n2 = 0;
            int st2 = -1;
            CHECK(native_decoder_pool_warm_info(&g2, &e2, &d2, &n2, &st2) == 0 &&
                      st2 == 0 && g2 == 0 && d2 == 0,
                  "no timing restart after borrow-return detach (no leftover warm state)");
        }
        uint64_t stale0 = warm_stats().stale;
        CHECK(native_decoder_pool_reap_due(gen_w, epoch_w, deadline_w, deadline_w + 2000) == 0,
              "late reap on the detached old pool returns 0");
        CHECK(warm_stats().stale == stale0 + 1, "late reap on the detached old pool counted as stale");
    }

    /* ── 5) 失败路径/兼容 pool_end()：即使 warm>0 也不温存 ── */
    {
        CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "failure path begin");
        native_decoder_pool_end(); /* 兼容语义 = allow_warm=0 */
        CHECK(native_decoder_pool_active() == 0, "pool_end() (failure path) keeps no warm, stops pool immediately");
        uint64_t g = 0, e = 0, d = 0, n = 0;
        int st = -1;
        CHECK(native_decoder_pool_warm_info(&g, &e, &d, &n, &st) == 0 && st == 0,
              "no warm round after pool_end()");

        CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "end_ex(0) begin");
        CHECK(native_decoder_pool_end_ex(0) == 0, "end_ex(0) explicitly disables warm");
        CHECK(native_decoder_pool_active() == 0, "end_ex(0) stops pool immediately");
    }

    /* ── 6) 归还最后业务引用时仍有临时借用：不温存、不释放，借用归还不重新计时 ── */
    {
        CHECK(native_decoder_pool_begin(1, 2, 8) == 0, "borrow + end case begin");
        BlockCtx b;
        OpenThread ot;
        pthread_t th = start_blocked_open(&b, &ot);
        CHECK(native_decoder_pool_end_ex(1) == 0, "last business ref released (temporary borrow outstanding)");
        CHECK(native_decoder_pool_active() == 1, "pool must not be released before the temporary borrow returns");
        {
            uint64_t g = 0, e = 0, d = 0, n = 0;
            int st = -1;
            int a = native_decoder_pool_warm_info(&g, &e, &d, &n, &st);
            CHECK(a == 0 && st == 3 && d == 0, "with a temporary borrow no warm, mark expired_pending");
        }
        uint64_t reaps0 = warm_stats().reaps;
        ctx_release(&b);
        pthread_join(th, NULL);
        ctx_destroy(&b);
        CHECK(ot.dec == NULL, "borrow case open returns failure");
        CHECK(native_decoder_pool_active() == 0, "detach and stop once the last temporary borrow returns");
        CHECK(warm_stats().reaps == reaps0 + 1, "stop on borrow return counted as reaps");
        {
            uint64_t g = 0, e = 0, d = 0, n = 0;
            int st = -1;
            CHECK(native_decoder_pool_warm_info(&g, &e, &d, &n, &st) == 0 && st == 0,
                  "borrow return does not restart timing");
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
        CHECK(native_decoder_pool_set_warm_ms(60000) == 0, "real path set_warm_ms(60000)");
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
        CHECK(open_ok == rounds, "real path: all 100 opens ok");
        CHECK(read_ok == rounds, "real path: all 100 reads produced frames");
        CHECK(armed_ok == rounds, "real path: 100/100 teardowns arm warm deterministically");
    }

    /* 收尾：恢复默认配置并确认无遗留池/状态 */
    native_decoder_pool_set_warm_ms(0);
    CHECK(native_decoder_pool_active() == 0, "no leftover pool at test end");

    if (g_failures != 0) {
        fprintf(stderr, "%d check(s) failed\n", g_failures);
        return 1;
    }
    printf("ALL PASS\n");
    return 0;
}
