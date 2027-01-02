// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/**
 * native_decoder.c — 自研 Zig 解码内核（archoera_kernel）的 C 壳封装
 *
 * 经 include/kernel_bridge.h 的 zk_* C ABI 调用静态库 libarchoera_kernel.a
 * （zig-out/lib，由 CMake 在 HAS_ARCHOERA_KERNEL 定义时构建/链接）。
 *
 * 约定（docs/audio-kernel-zig.md §16.1）：
 *   - 未接管格式 → zk_decoder_open 返回 NULL 且 errbuf 状态码为
 *     ZK_UNSUPPORTED(1)，C 壳据此回退 FFmpeg 主后端；
 *   - Zig 侧统一用宿主 CRT malloc/free（c_allocator），与 C 壳同 CRT，
 *     无跨 CRT 所有权问题；C 侧只读 info 字符串、不释放。
 *
 * 已知限制：多数有损/压缩格式解码器当前为「整文件读入内存」实现
 * （decoder.zig 的 read() 对 mp3/wv/ape/m4a 等整读），大文件存在 OOM 风险；
 * 本阶段仅打通功能链路，streaming 分块解码由后续内核侧改造另行跟进。
 */
#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L /* clock_gettime（-std=c11 严格模式下的 glibc） */
#endif

#include "native_decoder.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>

#include "compat/qatomic.h"
#include "era_log.h"

#if defined(_WIN32)
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h> /* QueryPerformanceCounter（单调时钟，无 POSIX 依赖） */
#else
#include <time.h>
#endif

#define LOG_TAG "[audio-engine:native-decoder]"

#if defined(HAS_ARCHOERA_KERNEL)

#include "../include/kernel_bridge.h"

/* S1 常驻内核池（opt-in）：mediaengine_lib 引擎线程在 ARCHOERA_ERA_POOL 时经
 * native_decoder_pool_begin/end 托管；g_pool 非 NULL 时 native_decoder_open 改走
 * zk_engine_open 流式 seam（同一 ZkInfo/errbuf 契约），否则沿用 zk_decoder_*。 */
static ZkEngine *g_pool;
/* M7 试验 A：已过期但仍有临时借用未归还的旧池（最多一个；借用归还后立即停机）。
 * 新池可先建立，但旧池不再开放给新业务/临时借用。 */
static ZkEngine *g_pool_retired;
/* 进程级池可被多个 mediaengine 实例共享（同一 .so 内全局）。业务引用
 * （pool_begin/end）与临时借用（pool_acquire/release：open/查询）分开计数：
 * 任一实例 pool_end 不得在其它实例仍持有时 shutdown，否则其流读会因 rt 停机失败
 * （概率性「自研内核解码错误」/崩溃）。 */
static int g_biz_refs;
static int g_temp_refs;
static int g_retired_temp_refs;
/* 已打开的池 stream 句柄数，覆盖 open 返回后的 read/seek 生命周期。 */
static int g_stream_refs;
/* M7 温存（空闲保留）状态（全部受 g_pool_mu 保护）：
 *   g_pool_gen        当前池代际（每次新建递增，零保留；无池时对外报 0）
 *   g_warm_epoch      温存轮次代际（每次武装/撤销/命中递增，零保留）
 *   g_warm_deadline   本轮 idle deadline（单调时钟纳秒；仅 state==2 有效）
 *   g_warm_state      0=none 1=active 2=warm 3=expired_pending
 *   g_warm_ms         运行时温存超时（毫秒；<=0 禁用）；默认 0 = 行为不变
 *   g_warm_ms_inited  环境变量 ARCHOERA_ERA_WARM_MS 仅首次 begin 读取一次 */
static uint64_t g_pool_gen;
static uint64_t g_warm_epoch;
static uint64_t g_warm_deadline_ns;
static uint64_t g_warm_started_ns;
static int g_warm_state;
static int g_warm_ms;
static int g_warm_ms_inited;
/* 观测计数：只在锁内累计次数/时长，不记录路径/音频。 */
static unsigned long long g_warm_hits;
static unsigned long long g_warm_misses;
static unsigned long long g_warm_reaps;
static unsigned long long g_warm_stale;
static unsigned long long g_warm_expired;
static unsigned long long g_warm_retained_ns;

/* 进程池锁惰性初始化：CRITICAL_SECTION(MSVC compat) 不支持静态初始化，
 * POSIX 亦经 pthread_once 统一一次 init（见 segstore.c 同法）。 */
static pthread_mutex_t g_pool_mu;
static pthread_once_t g_pool_once = PTHREAD_ONCE_INIT;
static void pool_mu_init(void) { pthread_mutex_init(&g_pool_mu, NULL); }
static void pool_lock(void) {
    pthread_once(&g_pool_once, pool_mu_init);
    pthread_mutex_lock(&g_pool_mu);
}
static void pool_unlock(void) { pthread_mutex_unlock(&g_pool_mu); }

/* 单调时钟（纳秒）：C 温存截止判定/观测用；Windows 走 QPC，其余走 monotonic。 */
static uint64_t pool_now_ns(void)
{
#if defined(_WIN32)
    LARGE_INTEGER freq;
    LARGE_INTEGER cnt;
    QueryPerformanceFrequency(&freq);
    QueryPerformanceCounter(&cnt);
    uint64_t f = (uint64_t)freq.QuadPart;
    if (f == 0) return 0;
    uint64_t t = (uint64_t)cnt.QuadPart;
    uint64_t sec = t / f;
    uint64_t rem = t % f;
    return sec * 1000000000ULL + (rem * 1000000000ULL) / f;
#else
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
#endif
}

/* 温存轮次代际递增（零保留）。调用方持 g_pool_mu。 */
static void warm_bump_epoch(void)
{
    g_warm_epoch++;
    if (g_warm_epoch == 0) g_warm_epoch = 1;
}

/* 结束当前温存计时并累计保留时长（调用方持 g_pool_mu；非温存态为空操作）。 */
static void warm_note_retained(uint64_t now)
{
    if (g_warm_state == 2 && g_warm_started_ns != 0 && now >= g_warm_started_ns) {
        g_warm_retained_ns += (unsigned long long)(now - g_warm_started_ns);
    }
    g_warm_started_ns = 0;
}

/* 新建并安装当前池（调用方持 g_pool_mu；旧池须已摘除/迁移）。 */
static int pool_create_locked(int min_w, int max_w, int cap)
{
    ZkEngine *p = zk_engine_init(min_w, max_w, cap);
    if (!p) return -1;
    g_pool = p;
    g_pool_gen++;
    if (g_pool_gen == 0) g_pool_gen = 1;
    g_biz_refs = 1;
    g_temp_refs = 0;
    g_warm_state = 1;
    g_warm_deadline_ns = 0;
    g_warm_started_ns = 0;
    warm_bump_epoch();
    if (g_warm_ms > 0) g_warm_misses++;
    return 0;
}

/* 加锁读取 g_pool 并临时增加一份借用（返回非 NULL 时调用方必须 pool_release）。
 * 在持锁期间完成 +1，使并发的 pool_end 不会在本次 open/查询期间把最后一份引用
 * 归零并 shutdown；旧实现只读指针存在 TOCTOU。
 * M7：临时借用不续期；到期/已撤销资格的池不再开放（返回 NULL）。 */
static ZkEngine *pool_acquire(void)
{
    ZkEngine *p = NULL;
    ZkEngine *old = NULL;
    pool_lock();
    if (g_pool && g_warm_state == 2) {
        uint64_t now = pool_now_ns();
        if (now >= g_warm_deadline_ns) {
            /* 截止后不再开放：撤销保留资格；无借用才锁外停机，否则待归还 */
            g_warm_expired++;
            warm_note_retained(now);
            warm_bump_epoch();
            g_warm_deadline_ns = 0;
            if (g_temp_refs == 0 && g_stream_refs == 0) {
                old = g_pool;
                g_pool = NULL;
                g_warm_state = 0;
                g_warm_reaps++;
            } else {
                g_warm_state = 3;
            }
        }
    }
    if (g_pool && (g_warm_state == 1 || g_warm_state == 2)) {
        g_temp_refs++;
        p = g_pool;
    }
    pool_unlock();
    if (old) zk_engine_shutdown(old);
    return p;
}

/* 归还 pool_acquire 的临时借用；若恰为最后一份引用，按状态锁外停池（锁不跨等待）。
 * 温存期内（未到期）归还借用不续期、不重新计时。 */
static void pool_release(ZkEngine *p)
{
    ZkEngine *old = NULL;
    if (!p) return;
    pool_lock();
    if (g_pool == p) {
        if (g_temp_refs > 0) g_temp_refs--;
        if (g_biz_refs == 0 && g_temp_refs == 0 && g_stream_refs == 0) {
            if (g_warm_state == 2) {
                uint64_t now = pool_now_ns();
                if (now >= g_warm_deadline_ns) {
                    g_warm_expired++;
                    warm_note_retained(now);
                    warm_bump_epoch();
                    g_warm_deadline_ns = 0;
                    g_warm_state = 0;
                    old = g_pool;
                    g_pool = NULL;
                    g_warm_reaps++;
                }
            } else if (g_warm_state == 3 || g_warm_state == 0) {
                if (g_warm_state == 3) {
                    warm_bump_epoch();
                    g_warm_reaps++;
                }
                g_warm_deadline_ns = 0;
                g_warm_state = 0;
                old = g_pool;
                g_pool = NULL;
            }
        }
    } else if (g_pool_retired == p) {
        if (g_retired_temp_refs > 0) g_retired_temp_refs--;
        if (g_retired_temp_refs == 0) {
            old = g_pool_retired;
            g_pool_retired = NULL;
            g_warm_reaps++;
        }
    }
    pool_unlock();
    if (old) zk_engine_shutdown(old);
}

static qa_size g_stream_opens; /* 池路径 open 累计（测试访问器，单调递增） */
/* F5 接管门控统计：attempts = native_decoder_open 调用次数；hits = 成功接管
 * （status==0）；misses = 明确未接管（status==ZK_UNSUPPORTED）。进程级、单调；
 * 可被多个引擎线程并发递增 → 原子（relaxed 递增 / 原子读回）。 */
static qa_size g_takeover_attempts;
static qa_size g_takeover_hits;
static qa_size g_takeover_misses;

int native_decoder_taken_over_by_ext(const char *path)
{
    if (!path) return -1;
    const char *dot = strrchr(path, '.');
    if (!dot) return -1;
    /* 点号后若含路径分隔符/查询串/片段，则不是扩展名（如 URL 目录点、?v=1.2）→ 未知 */
    for (const char *c = dot; *c; c++) {
        if (*c == '/' || *c == '\\' || *c == '?' || *c == '#') return -1;
    }
    return zk_takeover_of_ext(dot);
}

void native_decoder_stats(long long *attempts, long long *hits, long long *unsupported)
{
    if (attempts) *attempts = (long long)QA_LOAD_RELAXED(&g_takeover_attempts);
    if (hits) *hits = (long long)QA_LOAD_RELAXED(&g_takeover_hits);
    if (unsupported) *unsupported = (long long)QA_LOAD_RELAXED(&g_takeover_misses);
}

struct NativeDecoder {
    ZkDecoder *zk;
    ZkInfo info;
    ZkEngineStream *stream; /* 池 stream seam 句柄（is_stream 时使用） */
    int is_stream;
    int is_http; /* 原生 HTTP(S) 源（zk_decoder_open_url；abort 需 shutdown 连接） */
    /* seek 样本级对齐：seek 后待丢弃的前导样本数（自内核报告的首个输出样本到
     * 请求目标之间）。仅当内核提供样本级位置（zk_*_position_samples >= 0）时
     * 非零；read 路径按交错声道丢弃，跨块保持。 */
    int64_t trim_samples;
    /* 基准/诊断计数：native_decoder_read 调用次数（每次 = 管线一次拉块）。 */
    long long read_calls;
};

/* 首次 begin 读取温存环境变量默认值（未设/非法/<=0 = 关闭；只读一次）。
 * setter 会先置 g_warm_ms_inited，因此 setter 优先且可覆盖 env。调用方持 g_pool_mu。 */
static void warm_env_init_locked(void)
{
    if (g_warm_ms_inited) return;
    const char *v = getenv("ARCHOERA_ERA_WARM_MS");
    g_warm_ms = 0;
    if (v && v[0]) {
        char *end = NULL;
        long ms = strtol(v, &end, 10);
        if (end != v && ms > 0 && ms <= 2147483647L) g_warm_ms = (int)ms;
    }
    g_warm_ms_inited = 1;
}

int native_decoder_pool_begin(int min_w, int max_w, int cap)
{
    ZkEngine *old = NULL;
    int rc = 0;
    pool_lock();
    warm_env_init_locked();
    if (g_pool && g_warm_state == 1) { /* 已存在且活跃：共享，仅增业务引用 */
        g_biz_refs++;
        pool_unlock();
        return 0;
    }
    if (g_pool && g_warm_state == 2) {
        uint64_t now = pool_now_ns();
        if (now < g_warm_deadline_ns) {
            /* 截止前新业务请求：同锁取消本次回收并复用原池（温存命中） */
            g_warm_hits++;
            warm_note_retained(now);
            warm_bump_epoch();
            g_warm_state = 1;
            g_warm_deadline_ns = 0;
            g_biz_refs = 1;
            pool_unlock();
            return 0;
        }
        /* 已到期：撤销资格、不再开放旧池 */
        g_warm_expired++;
        warm_note_retained(now);
        warm_bump_epoch();
        g_warm_state = 0;
        g_warm_deadline_ns = 0;
        if (g_temp_refs == 0 && g_stream_refs == 0) {
            old = g_pool;
            g_pool = NULL;
            g_warm_reaps++;
        } else if (!g_pool_retired) {
            g_pool_retired = g_pool;
            g_retired_temp_refs = g_temp_refs;
            g_temp_refs = 0;
            g_pool = NULL;
        } else {
            pool_unlock();
            return -1; /* 已有更早的待收尾旧池：本次回退非池路径 */
        }
    } else if (g_pool && g_warm_state == 3) {
        /* 已过期待收尾：不重新开放，迁移旧池后新建 */
        if (g_temp_refs == 0 && g_stream_refs == 0) {
            old = g_pool;
            g_pool = NULL;
            g_warm_state = 0;
            g_warm_deadline_ns = 0;
            g_warm_reaps++;
        } else if (!g_pool_retired) {
            g_pool_retired = g_pool;
            g_retired_temp_refs = g_temp_refs;
            g_temp_refs = 0;
            g_pool = NULL;
            g_warm_state = 0;
            g_warm_deadline_ns = 0;
        } else {
            pool_unlock();
            return -1;
        }
    } else if (g_pool && g_warm_state == 0) {
        g_biz_refs++;
        pool_unlock();
        return 0;
    }
    if (!g_pool) {
        /* N4：进程级流缓冲策略经宿主 env 注入（与既有 ARCHOERA_* 读取同法；失败不影响打开）。
         * 0/未设 = 默认（预算不限、每路 16 KiB），行为与既往逐字节一致。 */
        const char *sb = getenv("ARCHOERA_STREAM_BUDGET");
        if (sb && sb[0]) zk_stream_mem_set_budget(strtoull(sb, NULL, 10));
        const char *sp = getenv("ARCHOERA_STREAM_PEEK_BYTES");
        if (sp && sp[0]) zk_stream_peek_set_bytes((unsigned)strtoul(sp, NULL, 10));
        rc = pool_create_locked(min_w, max_w, cap);
    }
    pool_unlock();
    if (old) zk_engine_shutdown(old);
    return rc;
}

int native_decoder_pool_end_ex(int allow_warm)
{
    ZkEngine *old = NULL;
    pool_lock();
    if (!g_pool || g_biz_refs <= 0) {
        pool_unlock();
        return 0;
    }
    g_biz_refs--;
    if (g_biz_refs == 0) {
        if (allow_warm && g_warm_ms > 0 && g_temp_refs == 0 && g_stream_refs == 0 && g_warm_state == 1 &&
            zk_engine_wait_idle_retainable(g_pool)) {
            uint64_t now = pool_now_ns();
            uint64_t delta = (uint64_t)g_warm_ms * 1000000ULL;
            g_warm_state = 2;
            warm_bump_epoch();
            g_warm_started_ns = now;
            g_warm_deadline_ns = (now > UINT64_MAX - delta) ? UINT64_MAX : now + delta;
        } else {
            warm_bump_epoch();
            g_warm_deadline_ns = 0;
            if (g_temp_refs == 0 && g_stream_refs == 0) {
                g_warm_state = 0;
                old = g_pool;
                g_pool = NULL;
            } else {
                /* 有临时借用：不温存、不续期；标过期待借用归还后立即摘除 */
                g_warm_state = 3;
            }
        }
    }
    pool_unlock();
    if (old) zk_engine_shutdown(old); /* 锁外停池：pool 锁不跨等待/回调/旧代回收 */
    return 0;
}

void native_decoder_pool_end(void)
{
    (void)native_decoder_pool_end_ex(0); /* 兼容既有语义：不允许温存 */
}

int native_decoder_pool_active(void)
{
    int active;
    pool_lock();
    active = (g_pool != NULL);
    pool_unlock();
    return active;
}

int native_decoder_pool_set_warm_ms(int ms)
{
    ZkEngine *old = NULL;
    pool_lock();
    g_warm_ms_inited = 1; /* setter 优先于 env */
    g_warm_ms = (ms > 0) ? ms : 0;
    if (g_pool && g_warm_state == 2 && g_warm_ms == 0) {
        /* 禁用：当前空闲温存立即撤销；有临时借用则标过期，归还后立即停机 */
        uint64_t now = pool_now_ns();
        g_warm_expired++;
        warm_note_retained(now);
        warm_bump_epoch();
        g_warm_deadline_ns = 0;
        if (g_temp_refs == 0 && g_stream_refs == 0) {
            g_warm_state = 0;
            old = g_pool;
            g_pool = NULL;
            g_warm_reaps++;
        } else {
            g_warm_state = 3;
        }
    }
    pool_unlock();
    if (old) zk_engine_shutdown(old);
    return 0;
}

int native_decoder_pool_warm_info(uint64_t *gen, uint64_t *epoch,
                                  uint64_t *deadline_ns, uint64_t *now_ns,
                                  int *state)
{
    int armed;
    pool_lock();
    uint64_t now = pool_now_ns();
    uint64_t g = g_pool ? g_pool_gen : 0;
    uint64_t e = g_pool ? g_warm_epoch : 0;
    uint64_t d = g_pool ? g_warm_deadline_ns : 0;
    int st = g_pool ? g_warm_state : 0;
    armed = (g_pool != NULL && g_warm_state == 2) ? 1 : 0;
    pool_unlock();
    if (gen) *gen = g;
    if (epoch) *epoch = e;
    if (deadline_ns) *deadline_ns = d;
    if (now_ns) *now_ns = now;
    if (state) *state = st;
    return armed;
}

int native_decoder_pool_reap_due(uint64_t gen, uint64_t epoch,
                                 uint64_t deadline_ns, uint64_t now_ns)
{
    ZkEngine *old = NULL;
    int removed = 0;
    uint64_t now = now_ns ? now_ns : pool_now_ns();
    pool_lock();
    if (!g_pool || gen == 0 || gen != g_pool_gen || g_warm_state != 2 ||
        epoch != g_warm_epoch || deadline_ns != g_warm_deadline_ns) {
        /* 旧代际/旧轮次/已摘除/已取消的迟到通知：不得清退新池 */
        if (gen != 0 || epoch != 0 || deadline_ns != 0) g_warm_stale++;
        pool_unlock();
        return 0;
    }
    if (now < g_warm_deadline_ns) {
        pool_unlock();
        return 0; /* 未到期：不做动作 */
    }
    g_warm_expired++;
    warm_note_retained(now);
    warm_bump_epoch();
    g_warm_deadline_ns = 0;
    if (g_temp_refs == 0 && g_stream_refs == 0 && g_biz_refs == 0) {
        g_warm_state = 0;
        old = g_pool;
        g_pool = NULL;
        g_warm_reaps++;
        removed = 1;
    } else {
        /* 仍有临时借用：只撤销开放资格，借用归还后立即摘除 */
        g_warm_state = 3;
    }
    pool_unlock();
    if (old) zk_engine_shutdown(old);
    return removed;
}

void native_decoder_pool_warm_get_stats(NativeDecoderWarmStats *out)
{
    if (!out) return;
    pool_lock();
    out->warm_hits = g_warm_hits;
    out->warm_misses = g_warm_misses;
    out->reaps = g_warm_reaps;
    out->stale = g_warm_stale;
    out->expired = g_warm_expired;
    out->retained_ns = g_warm_retained_ns;
    pool_unlock();
}

long long native_decoder_stream_opens(void)
{
    return (long long)QA_LOAD_RELAXED(&g_stream_opens);
}

/* AS2：门控的 worker 亲和（pinned 1:1）。默认关（未设 / != "1"），保持既有全局队列
 * 行为；开启后路径源流式会话优先取专属 worker（无空闲自动回退全局队列）。 */
static int pool_pinned_enabled(void)
{
    const char *v = getenv("ARCHOERA_ERA_POOL_PINNED");
    return v && v[0] == '1' && v[1] == '\0';
}

/* 方案 A：open+prime 合并派发策略。默认关（首轮实测三种格式冷池 T7 p50
 * 仅改善 0–5%，未达 10% 门槛，按设计稿保留普通派发）；`ARCHOERA_ERA_PRIME=1`
 * 显式开启（用于基准对照 / 后续复测；旧 open+read 路径始终保留）。 */
static int pool_prime_enabled(void)
{
    const char *v = getenv("ARCHOERA_ERA_PRIME");
    return v && v[0] == '1' && v[1] == '\0';
}

bool native_decoder_available(void)
{
    return true;
}

/* errbuf[0..4] 为 LE int32 状态码（kernel_bridge.h 契约），读回主机字节序 */
static int read_le32_status(const char *eb)
{
    const unsigned char *b = (const unsigned char *)eb;
    return (int)b[0] | ((int)b[1] << 8) | ((int)b[2] << 16) | ((int)b[3] << 24);
}

/* 统一 open 失败上报：status_out 回填 errbuf 状态码，errbuf 输出其后的文本。
 * 四个 open 入口（path/mem/cb/url）共用，保持错误码/文本契约单点维护。 */
static void report_open_failure(const char *eb, int *status_out,
                                char *errbuf, int errbuf_size)
{
    if (status_out) *status_out = read_le32_status(eb);
    if (errbuf && errbuf_size > 0) {
        snprintf(errbuf, errbuf_size, "%s", eb + 4);
    }
}

/* 统一 OOM 上报（ZK_OUT_OF_MEMORY = 7）。 */
static void report_out_of_memory(int *status_out, char *errbuf, int errbuf_size)
{
    if (status_out) *status_out = 7;
    if (errbuf && errbuf_size > 0) {
        snprintf(errbuf, errbuf_size, "out of memory");
    }
}

/* 统一封装 open 成功句柄：分配 NativeDecoder；OOM 时回收内核句柄并上报，
 * 成功时回填 info / status。is_http 仅 URL 源置 1（abort 需 shutdown 连接）。 */
static NativeDecoder *decoder_wrap_open(ZkDecoder *zk, ZkEngineStream *st,
                                        const ZkInfo *zinfo, int is_http,
                                        NativeInfo *info, int *status_out,
                                        char *errbuf, int errbuf_size)
{
    NativeDecoder *d = (NativeDecoder *)calloc(1, sizeof(*d));
    if (!d) {
        if (zk) zk_decoder_close(zk);
        if (st) zk_engine_close(st);
        report_out_of_memory(status_out, errbuf, errbuf_size);
        return NULL;
    }
    d->zk = zk;
    d->stream = st;
    d->is_stream = (st != NULL);
    d->is_http = is_http;
    d->info = *zinfo;

    if (status_out) *status_out = 0;
    if (info) {
        info->sample_rate = zinfo->sample_rate;
        info->channels = zinfo->channels;
        info->bits_per_sample = zinfo->bits_per_sample;
        info->duration_us = zinfo->duration_us;
        info->duration_known = zinfo->duration_known;
        info->codec_name = zinfo->codec_name;
        info->format_name = zinfo->format_name;
    }
    return d;
}

static NativeDecoder *native_decoder_open_impl(const char *path, int prime_frames,
                                               NativeInfo *info, int *status_out,
                                               char *errbuf, int errbuf_size)
{
    if (!path) return NULL;
    QA_FETCH_ADD_RELAXED(&g_takeover_attempts, 1);

    ZkInfo zinfo;
    char eb[512];
    ZkDecoder *zk = NULL;
    ZkEngineStream *st = NULL;
    ZkEngine *pool;
    memset(&zinfo, 0, sizeof(zinfo));
    memset(eb, 0, sizeof(eb));

    pool = pool_acquire();
    if (pool) {
        /* S1 池路径：流式 seam（同一 errbuf 契约：errbuf[0..4] LE int32 状态码）。
         * AS2：ARCHOERA_ERA_POOL_PINNED=1 时优先专属 worker（pinned 1:1）。
         * 方案 A：内部播放入口且策略开启时合并 open+prime 为一次派发。 */
        const int use_prime = (prime_frames > 0 && pool_prime_enabled());
        if (pool_pinned_enabled()) {
            st = use_prime
                     ? zk_engine_open_pinned_prime(pool, path, &zinfo, eb, sizeof(eb),
                                                   (size_t)prime_frames)
                     : zk_engine_open_pinned(pool, path, &zinfo, eb, sizeof(eb));
        } else {
            st = use_prime
                     ? zk_engine_open_prime(pool, path, &zinfo, eb, sizeof(eb),
                                            (size_t)prime_frames)
                     : zk_engine_open(pool, path, &zinfo, eb, sizeof(eb));
        }
        if (!st) {
            if (read_le32_status(eb) == 1) QA_FETCH_ADD_RELAXED(&g_takeover_misses, 1);
            report_open_failure(eb, status_out, errbuf, errbuf_size);
            pool_release(pool);
            return NULL;
        }
        QA_FETCH_ADD_RELAXED(&g_stream_opens, 1);
    } else {
        zk = zk_decoder_open(path, &zinfo, eb, (int)sizeof(eb));
        if (!zk) {
            if (read_le32_status(eb) == 1) QA_FETCH_ADD_RELAXED(&g_takeover_misses, 1);
            report_open_failure(eb, status_out, errbuf, errbuf_size);
            return NULL;
        }
    }
    QA_FETCH_ADD_RELAXED(&g_takeover_hits, 1); /* 打开成功 = 接管命中 */
    if (st) { pool_lock(); g_stream_refs++; pool_unlock(); }
    pool_release(pool);

    NativeDecoder *opened = decoder_wrap_open(zk, st, &zinfo, 0, info, status_out, errbuf, errbuf_size);
    if (!opened && st) {
        pool_lock();
        if (g_stream_refs > 0) g_stream_refs--;
        pool_unlock();
    }
    return opened;
}

NativeDecoder *native_decoder_open(const char *path, NativeInfo *info,
                                   int *status_out,
                                   char *errbuf, int errbuf_size)
{
    return native_decoder_open_impl(path, 0, info, status_out, errbuf, errbuf_size);
}

NativeDecoder *native_decoder_open_playback(const char *path, int prime_frames,
                                            NativeInfo *info, int *status_out,
                                            char *errbuf, int errbuf_size)
{
    return native_decoder_open_impl(path, prime_frames, info, status_out, errbuf, errbuf_size);
}

static NativeDecoder *native_decoder_open_mem_impl(const void *data, size_t len,
                                                   int prime_frames,
                                                   NativeInfo *info, int *status_out,
                                                   char *errbuf, int errbuf_size)
{
    if (!data || len == 0) return NULL;

    ZkInfo zinfo;
    char eb[512];
    ZkDecoder *zk = NULL;
    ZkEngineStream *st = NULL;
    ZkEngine *pool;
    memset(&zinfo, 0, sizeof(zinfo));
    memset(eb, 0, sizeof(eb));

    /* 池启用时走 zk_engine 流式 seam（与路径打开同法）；否则直连 decoder。 */
    pool = pool_acquire();
    if (pool) {
        const int use_prime = (prime_frames > 0 && pool_prime_enabled());
        st = use_prime
                 ? zk_engine_open_mem_prime(pool, (const unsigned char *)data, len,
                                            &zinfo, eb, sizeof(eb), (size_t)prime_frames)
                 : zk_engine_open_mem(pool, (const unsigned char *)data, len,
                                      &zinfo, eb, sizeof(eb));
        if (!st) {
            report_open_failure(eb, status_out, errbuf, errbuf_size);
            pool_release(pool);
            return NULL;
        }
        QA_FETCH_ADD_RELAXED(&g_stream_opens, 1);
    } else {
        zk = zk_decoder_open_mem((const unsigned char *)data, len,
                                 &zinfo, eb, (int)sizeof(eb));
        if (!zk) {
            report_open_failure(eb, status_out, errbuf, errbuf_size);
            return NULL;
        }
    }
    NativeDecoder *opened = decoder_wrap_open(zk, st, &zinfo, 0, info, status_out, errbuf, errbuf_size);
    if (opened && st) { pool_lock(); g_stream_refs++; pool_unlock(); }
    pool_release(pool);
    return opened;
}

NativeDecoder *native_decoder_open_mem(const void *data, size_t len, NativeInfo *info,
                                       int *status_out,
                                       char *errbuf, int errbuf_size)
{
    return native_decoder_open_mem_impl(data, len, 0, info, status_out, errbuf, errbuf_size);
}

NativeDecoder *native_decoder_open_mem_playback(const void *data, size_t len, int prime_frames,
                                                NativeInfo *info, int *status_out,
                                                char *errbuf, int errbuf_size)
{
    return native_decoder_open_mem_impl(data, len, prime_frames, info, status_out,
                                       errbuf, errbuf_size);
}

NativeDecoder *native_decoder_open_cb(void *ctx,
                                      size_t (*on_read)(void *, unsigned char *, size_t),
                                      int (*on_seek)(void *, long long, int, size_t),
                                      unsigned long long size_hint,
                                      NativeInfo *info, int *status_out,
                                      char *errbuf, int errbuf_size)
{
    if (!ctx || !on_read || !on_seek) return NULL;

    ZkInfo zinfo;
    char eb[512];
    ZkDecoder *zk = NULL;
    ZkEngineStream *st = NULL;
    ZkEngine *pool;
    memset(&zinfo, 0, sizeof(zinfo));
    memset(eb, 0, sizeof(eb));

    /* 池启用时走 zk_engine 流式 seam；否则直连 decoder（ctx 归调用方）。 */
    pool = pool_acquire();
    if (pool) {
        st = zk_engine_open_cb(pool, ctx, on_read, on_seek, size_hint,
                               &zinfo, eb, sizeof(eb));
        if (!st) {
            report_open_failure(eb, status_out, errbuf, errbuf_size);
            pool_release(pool);
            return NULL;
        }
        QA_FETCH_ADD_RELAXED(&g_stream_opens, 1);
    } else {
        zk = zk_decoder_open_cb(ctx, on_read, on_seek, size_hint,
                                &zinfo, eb, (int)sizeof(eb));
        if (!zk) {
            report_open_failure(eb, status_out, errbuf, errbuf_size);
            return NULL;
        }
    }
    NativeDecoder *opened = decoder_wrap_open(zk, st, &zinfo, 0, info, status_out, errbuf, errbuf_size);
    if (opened && st) { pool_lock(); g_stream_refs++; pool_unlock(); }
    pool_release(pool);
    return opened;
}

/* 从 EraAudio 原生 HTTP(S) 打开（内核自研请求/响应解析，不经宿主 FFmpeg AVIO）。
 * 池启用时走 zk_engine_open_url 流式 seam（与 path/mem/cb 一致）；否则直连
 * decoder（zk_decoder_open_url）。失败返回 NULL 并由 status_out 写稳定状态码，
 * 调用方据此回退宿主 AVIO 路径 / FFmpeg 主后端。 */
NativeDecoder *native_decoder_open_url(const char *url, const char *headers, NativeInfo *info,
                                       int *status_out,
                                       char *errbuf, int errbuf_size)
{
    if (!url) return NULL;

    ZkInfo zinfo;
    char eb[512];
    ZkDecoder *zk = NULL;
    ZkEngineStream *st = NULL;
    ZkEngine *pool;
    memset(&zinfo, 0, sizeof(zinfo));
    memset(eb, 0, sizeof(eb));

    /* 池启用时走 zk_engine 流式 seam；否则直连 decoder。 */
    pool = pool_acquire();
    if (pool) {
        st = (headers && headers[0])
                 ? zk_engine_open_url_headers(pool, url, headers, &zinfo, eb, sizeof(eb))
                 : zk_engine_open_url(pool, url, &zinfo, eb, sizeof(eb));
        if (!st) {
            report_open_failure(eb, status_out, errbuf, errbuf_size);
            pool_release(pool);
            return NULL;
        }
        QA_FETCH_ADD_RELAXED(&g_stream_opens, 1);
        ERA_LOGD(NULL, "%s native url opened via resident pool seam: %s\n", LOG_TAG, url);
    } else {
        zk = (headers && headers[0])
                 ? zk_decoder_open_url_headers(url, headers, &zinfo, eb, (int)sizeof(eb))
                 : zk_decoder_open_url(url, &zinfo, eb, (int)sizeof(eb));
        if (!zk) {
            report_open_failure(eb, status_out, errbuf, errbuf_size);
            return NULL;
        }
        ERA_LOGD(NULL, "%s native url opened via direct decoder: %s\n", LOG_TAG, url);
    }
    pool_release(pool);

    return decoder_wrap_open(zk, st, &zinfo, 1, info, status_out, errbuf, errbuf_size);
}

/* 内核单次读取（>=0 帧数 / <0 错误码），不做前导裁剪。 */
static long long native_read_raw(NativeDecoder *d, float *out, int max_frames,
                                 int *out_channels)
{
    int oc = 0;
    long long frames;
    if (d->is_stream) {
        frames = zk_engine_read(d->stream, out, (size_t)max_frames, &oc);
    } else {
        frames = zk_decoder_read(d->zk, out, (size_t)max_frames, &oc);
    }
    *out_channels = oc;
    return frames;
}

int native_decoder_read(NativeDecoder *d, float *out, int max_frames,
                        int *out_channels)
{
    if (!d || !out || !out_channels || max_frames <= 0) return -1;
    int ch = d->info.channels > 0 ? d->info.channels : 1;
    int total = 0;
    /* zk_*_read：>=0 为帧数（0=EOF），<0 为错误（负 ZkStatus 状态码）。
     * 错误经负值上报（zk 不再把解码错误吞成 0），C 壳据此让 pipeline 报错，
     * 而非把坏帧静默当 EOF 截断。
     *
     * seek 样本级对齐：seek 后可能出现内核落点 < 请求目标（目标落在解码帧内），
     * 此时按 trim_samples 丢弃前导样本（跨块保持），使首帧严格从目标样本起
     * （跨档无缝切换拼接不产生一帧内的内容前移）。整块被裁剪时继续读下一块，
     * 不得返回 0（0 对调用方 = EOF）。 */
    d->read_calls++;
    while (total < max_frames) {
        long long frames = native_read_raw(d,
            out + (size_t)total * (size_t)ch,
            max_frames - total, out_channels);
        if (frames < 0) return (int)frames; /* <0：解码错误（-ZkStatus） */
        if (frames == 0) break;             /* EOF（正常文件尾） */
        if (d->trim_samples > 0) {
            if (d->trim_samples >= frames) {
                d->trim_samples -= frames;  /* 整块丢弃，继续读下一块 */
                continue;
            }
            int drop = (int)d->trim_samples;
            d->trim_samples = 0;
            memmove(out + (size_t)total * (size_t)ch,
                    out + (size_t)(total + drop) * (size_t)ch,
                    (size_t)(frames - drop) * (size_t)ch * sizeof(float));
            frames -= drop;
        }
        total += (int)frames;
    }
    return total;
}

int native_decoder_seek_ms(NativeDecoder *d, int64_t ms)
{
    if (!d) return -1;
    d->trim_samples = 0;
    int rc;
    if (d->is_stream) {
        rc = zk_engine_seek_ms(d->stream, (long long)ms) == 0 ? 0 : -1;
    } else {
        rc = zk_decoder_seek_ms(d->zk, (long long)ms) == 0 ? 0 : -1;
    }
    if (rc != 0) return -1;
    /* 样本级裁剪：目标样本 = ms×sr/1000；落点 = kernel position_samples
     * （首个待输出样本号）。所有内核格式都必须提供该 vtable：seek 允许落在
     * 包含目标的帧内（landing < target），C 层按样本差裁剪前导样本；不提供
     * 的格式会在 `decoder.zig` 的 vtable 契约/内核测试中直接暴露，不再走
     * 毫秒估算兜底（毫秒换算可能多裁/少裁，反而引入新的错位）。 */
    if (ms > 0 && d->info.sample_rate > 0) {
        unsigned long long sr = (unsigned long long)d->info.sample_rate;
        unsigned long long tms = (unsigned long long)ms;
        unsigned long long target = tms * sr / 1000ULL;
        long long landing = d->is_stream ? zk_engine_position_samples(d->stream)
                                         : zk_decoder_position_samples(d->zk);
        /* vtable 必填：landing < 0 属契约违约，直接让 seek 失败，绝不静默
         * 跳过裁剪（否则切档会整体错位且难以发现）。 */
        if (landing < 0) return -1;
        if (target > (unsigned long long)landing) {
            d->trim_samples = (int64_t)(target - (unsigned long long)landing);
        }
    }
    return 0;
}

int native_decoder_sample_rate(const NativeDecoder *d)
{
    return d ? d->info.sample_rate : 0;
}

int native_decoder_channels(const NativeDecoder *d)
{
    return d ? d->info.channels : 0;
}

int64_t native_decoder_duration_us(const NativeDecoder *d)
{
    return d ? (int64_t)d->info.duration_us : 0;
}

int64_t native_decoder_position_ms(const NativeDecoder *d)
{
    if (!d) return 0;
    long long ms = d->is_stream ? zk_engine_position_ms(d->stream)
                                : zk_decoder_position_ms(d->zk);
    return (int64_t)ms;
}

int64_t native_decoder_position_samples(NativeDecoder *d)
{
    if (!d) return -1;
    return d->is_stream ? (int64_t)zk_engine_position_samples(d->stream)
                        : (int64_t)zk_decoder_position_samples(d->zk);
}

const char *native_decoder_codec_name(const NativeDecoder *d)
{
    if (!d || !d->info.codec_name) return "unknown";
    return d->info.codec_name;
}

int native_decoder_is_stream(const NativeDecoder *d)
{
    return d ? d->is_stream : 0;
}

long long native_decoder_task_count(const NativeDecoder *d)
{
    if (!d || !d->is_stream || !d->stream) return 0;
    return (long long)zk_engine_stream_tasks(d->stream);
}

long long native_decoder_read_count(const NativeDecoder *d)
{
    return d ? d->read_calls : 0;
}

void native_decoder_abort(NativeDecoder *d)
{
    if (!d) return;
    if (!d->is_http) return;
    if (d->is_stream && d->stream) {
        zk_engine_abort(d->stream); /* 池化 URL 流：解阻塞 + 会话取消 */
    } else if (d->zk) {
        zk_decoder_abort(d->zk); /* 直连 URL 流 */
    }
}

void native_decoder_close(NativeDecoder *d)
{
    if (!d) return;
    if (d->is_stream) {
        if (d->stream) zk_engine_close(d->stream);
        ZkEngine *old = NULL;
        pool_lock();
        if (g_stream_refs > 0) g_stream_refs--;
        if (g_pool && g_biz_refs == 0 && g_temp_refs == 0 && g_stream_refs == 0 &&
            (g_warm_state == 0 || g_warm_state == 3)) {
            old = g_pool;
            g_pool = NULL;
            g_warm_state = 0;
            g_warm_deadline_ns = 0;
            g_warm_reaps++;
        }
        pool_unlock();
        if (old) zk_engine_shutdown(old);
    } else if (d->zk) {
        zk_decoder_close(d->zk);
    }
    free(d);
}

#else /* !HAS_ARCHOERA_KERNEL：内核未链接，编译期空实现（保持可编过） */

struct NativeDecoder { int _unused; };

int native_decoder_pool_begin(int min_w, int max_w, int cap)
{
    (void)min_w; (void)max_w; (void)cap;
    return -1; /* 无内核：池不可用，调用方沿用旧路径 */
}

void native_decoder_pool_end(void)
{
}

int native_decoder_pool_end_ex(int allow_warm)
{
    (void)allow_warm;
    return 0;
}

int native_decoder_pool_active(void)
{
    return 0;
}

int native_decoder_pool_set_warm_ms(int ms)
{
    (void)ms;
    return -1; /* 无内核：温存不可用 */
}

int native_decoder_pool_warm_info(uint64_t *gen, uint64_t *epoch,
                                  uint64_t *deadline_ns, uint64_t *now_ns,
                                  int *state)
{
    if (gen) *gen = 0;
    if (epoch) *epoch = 0;
    if (deadline_ns) *deadline_ns = 0;
    if (now_ns) *now_ns = 0;
    if (state) *state = 0;
    return 0;
}

int native_decoder_pool_reap_due(uint64_t gen, uint64_t epoch,
                                 uint64_t deadline_ns, uint64_t now_ns)
{
    (void)gen; (void)epoch; (void)deadline_ns; (void)now_ns;
    return 0;
}

void native_decoder_pool_warm_get_stats(NativeDecoderWarmStats *out)
{
    if (!out) return;
    memset(out, 0, sizeof(*out));
}

long long native_decoder_stream_opens(void)
{
    return 0;
}

bool native_decoder_available(void)
{
    return false;
}

int native_decoder_taken_over_by_ext(const char *path)
{
    (void)path;
    return -1; /* 无内核：未知 → 调用方保留 try-then-fallback */
}

void native_decoder_stats(long long *attempts, long long *hits, long long *unsupported)
{
    if (attempts) *attempts = 0;
    if (hits) *hits = 0;
    if (unsupported) *unsupported = 0;
}

NativeDecoder *native_decoder_open(const char *path, NativeInfo *info,
                                   int *status_out,
                                   char *errbuf, int errbuf_size)
{
    (void)path; (void)info;
    if (status_out) *status_out = 1; /* ZK_UNSUPPORTED */
    if (errbuf && errbuf_size > 0) {
        snprintf(errbuf, errbuf_size, "archoera_kernel not linked (built without zig)");
    }
    return NULL;
}

NativeDecoder *native_decoder_open_playback(const char *path, int prime_frames,
                                            NativeInfo *info, int *status_out,
                                            char *errbuf, int errbuf_size)
{
    (void)prime_frames;
    return native_decoder_open(path, info, status_out, errbuf, errbuf_size);
}

NativeDecoder *native_decoder_open_mem(const void *data, size_t len, NativeInfo *info,
                                       int *status_out,
                                       char *errbuf, int errbuf_size)
{
    (void)data; (void)len; (void)info;
    if (status_out) *status_out = 1; /* ZK_UNSUPPORTED */
    if (errbuf && errbuf_size > 0) {
        snprintf(errbuf, errbuf_size, "archoera_kernel not linked (built without zig)");
    }
    return NULL;
}

NativeDecoder *native_decoder_open_mem_playback(const void *data, size_t len, int prime_frames,
                                                NativeInfo *info, int *status_out,
                                                char *errbuf, int errbuf_size)
{
    (void)prime_frames;
    return native_decoder_open_mem(data, len, info, status_out, errbuf, errbuf_size);
}

int native_decoder_is_stream(const NativeDecoder *d)
{
    (void)d;
    return 0;
}

long long native_decoder_task_count(const NativeDecoder *d)
{
    (void)d;
    return 0;
}

long long native_decoder_read_count(const NativeDecoder *d)
{
    (void)d;
    return 0;
}

NativeDecoder *native_decoder_open_cb(void *ctx,
                                      size_t (*on_read)(void *, unsigned char *, size_t),
                                      int (*on_seek)(void *, long long, int, size_t),
                                      unsigned long long size_hint,
                                      NativeInfo *info, int *status_out,
                                      char *errbuf, int errbuf_size)
{
    (void)ctx; (void)on_read; (void)on_seek; (void)size_hint; (void)info;
    if (status_out) *status_out = 1; /* ZK_UNSUPPORTED */
    if (errbuf && errbuf_size > 0) {
        snprintf(errbuf, errbuf_size, "archoera_kernel not linked (built without zig)");
    }
    return NULL;
}

NativeDecoder *native_decoder_open_url(const char *url, const char *headers, NativeInfo *info,
                                       int *status_out,
                                       char *errbuf, int errbuf_size)
{
    (void)url; (void)info; (void)headers;
    if (status_out) *status_out = 1; /* ZK_UNSUPPORTED */
    if (errbuf && errbuf_size > 0) {
        snprintf(errbuf, errbuf_size, "archoera_kernel not linked (built without zig)");
    }
    return NULL;
}

int native_decoder_read(NativeDecoder *d, float *out, int max_frames,
                        int *out_channels)
{
    (void)d; (void)out; (void)max_frames;
    if (out_channels) *out_channels = 0;
    return 0;
}

int native_decoder_seek_ms(NativeDecoder *d, int64_t ms)
{
    (void)d; (void)ms;
    return -1;
}

int native_decoder_sample_rate(const NativeDecoder *d)
{
    (void)d;
    return 0;
}

int native_decoder_channels(const NativeDecoder *d)
{
    (void)d;
    return 0;
}

int64_t native_decoder_duration_us(const NativeDecoder *d)
{
    (void)d;
    return 0;
}

int64_t native_decoder_position_ms(const NativeDecoder *d)
{
    (void)d;
    return 0;
}

int64_t native_decoder_position_samples(NativeDecoder *d)
{
    (void)d;
    return -1;
}

const char *native_decoder_codec_name(const NativeDecoder *d)
{
    (void)d;
    return "unknown";
}

void native_decoder_abort(NativeDecoder *d)
{
    (void)d;
}

void native_decoder_close(NativeDecoder *d)
{
    (void)d;
}

#endif /* HAS_ARCHOERA_KERNEL */
