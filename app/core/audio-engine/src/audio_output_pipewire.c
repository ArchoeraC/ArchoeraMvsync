// ArchoeraMvsync Audio Framework
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/**
 * audio_output_pipewire.c — Linux 原生 PipeWire 输出后端
 *
 * 以 miniaudio custom backend 的形式接入（枚举 / ma_engine / ma_device /
 * stream 环形缓冲播放全部复用既有路径）：
 *   - context：pw_thread_loop + pw_context + pw_core + 常驻 registry 监听；
 *   - 枚举：registry 发现 Audio/Sink，绑定 pw_node 读完整属性（蓝牙编解码器、
 *     总线、form-factor、audio.channels 等），再绑定 default metadata 读默认 sink；
 *   - 播放：每设备一条 pw_stream（autoconnect，输出 F32LE），process 回调里
 *     经 ma_device_handle_backend_data_callback 从统一的 miniaudio 转换/回调
 *     路径取 PCM；显式 sink 通过 target.object=node.name 绑定，且禁止自动改道。
 *
 * 兼容性约束（用户决策 2026-12-14）：
 *   1) PipeWire 优先，PulseAudio 兼容回退（见 audio_output_linux.c 后端顺序）；
 *   2) 不链接 libpipewire、不硬编码 libpipewire-0.3.so.0：运行期发现候选动态库
 *      （环境变量 / pkg-config 构建期目录 / 标准库目录扫描），并对每个候选
 *      dlopen 后校验所需符号；全部失败则 context 初始化失败，miniaudio 自动
 *      回退 PulseAudio → ALSA。
 *
 * 注意：动态库句柄与 pw_init 全局保持到进程退出（与 audio_output_linux.c 的
 * 插件 pin 策略一致，避免卸载库时仍有 PipeWire 线程/回调引用代码段）。
 */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1
#endif
#define _POSIX_C_SOURCE 200809L

#include "audio_output_pipewire.h"

#include <errno.h>
#include <dirent.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "era_log.h"

#ifdef ERA_HAVE_PIPEWIRE

#include <pipewire/pipewire.h>
#include <pipewire/extensions/metadata.h>
#include <spa/param/audio/raw.h>
#include <spa/param/audio/format-utils.h>
#include <spa/pod/builder.h>
#include <spa/utils/dict.h>

#include "audio_output_platform.h"

#ifndef PW_KEY_TARGET_OBJECT
#define PW_KEY_TARGET_OBJECT "target.object"
#endif
#ifndef PW_KEY_NODE_DONT_RECONNECT
#define PW_KEY_NODE_DONT_RECONNECT "node.dont-reconnect"
#endif

/* ── 运行期 libpipewire 动态符号表 ─────────────────────────────────── */

typedef struct {
    void *handle;
    void (*pw_init)(int *argc, char ***argv);
    struct pw_thread_loop *(*thread_loop_new)(const char *name,
                                               const struct spa_dict *props);
    void (*thread_loop_destroy)(struct pw_thread_loop *loop);
    int (*thread_loop_start)(struct pw_thread_loop *loop);
    void (*thread_loop_stop)(struct pw_thread_loop *loop);
    void (*thread_loop_lock)(struct pw_thread_loop *loop);
    void (*thread_loop_unlock)(struct pw_thread_loop *loop);
    void (*thread_loop_signal)(struct pw_thread_loop *loop,
                               bool wait_for_accept);
    int (*thread_loop_get_time)(struct pw_thread_loop *loop,
                                struct timespec *abstime, int64_t timeout);
    int (*thread_loop_timed_wait_full)(struct pw_thread_loop *loop,
                                       const struct timespec *abstime);
    struct pw_loop *(*thread_loop_get_loop)(struct pw_thread_loop *loop);
    struct pw_context *(*context_new)(struct pw_loop *main_loop,
                                      struct pw_properties *props,
                                      size_t user_data_size);
    void (*context_destroy)(struct pw_context *context);
    struct pw_core *(*context_connect)(struct pw_context *context,
                                       struct pw_properties *properties,
                                       size_t user_data_size);
    int (*core_disconnect)(struct pw_core *core);
    struct pw_properties *(*properties_new)(const char *key, ...);
    void (*properties_free)(struct pw_properties *properties);
    struct pw_stream *(*stream_new)(struct pw_core *core, const char *name,
                                    struct pw_properties *props);
    void (*stream_add_listener)(struct pw_stream *stream,
                                struct spa_hook *listener,
                                const struct pw_stream_events *events,
                                void *data);
    int (*stream_connect)(struct pw_stream *stream,
                          enum pw_direction direction, uint32_t target_id,
                          enum pw_stream_flags flags,
                          const struct spa_pod **params, uint32_t n_params);
    void (*stream_destroy)(struct pw_stream *stream);
    int (*stream_set_active)(struct pw_stream *stream, bool active);
    int (*stream_flush)(struct pw_stream *stream, bool drain);
    struct pw_buffer *(*stream_dequeue_buffer)(struct pw_stream *stream);
    int (*stream_queue_buffer)(struct pw_stream *stream, struct pw_buffer *buffer);
    enum pw_stream_state (*stream_get_state)(struct pw_stream *stream,
                                             const char **error);
    void (*proxy_destroy)(struct pw_proxy *proxy);
} ao_pw_api;

static pthread_mutex_t g_pw_lock = PTHREAD_MUTEX_INITIALIZER;
static ao_pw_api g_pw;
static int g_pw_state;       /* 0=未尝试 1=可用 -1=不可用 */
static void *g_pw_handle;    /* 常驻，不 dlclose */

#define AO_PW_SYM(api, h, field, sym)                                      \
    do {                                                                    \
        void *p_ = dlsym((h), (sym));                                       \
        if (!p_) return 0;                                                  \
        memcpy(&(api)->field, &p_, sizeof(p_));                             \
    } while (0)

static int ao_pw_bind_symbols(void *h, ao_pw_api *a)
{
    memset(a, 0, sizeof(*a));
    AO_PW_SYM(a, h, pw_init, "pw_init");
    AO_PW_SYM(a, h, thread_loop_new, "pw_thread_loop_new");
    AO_PW_SYM(a, h, thread_loop_destroy, "pw_thread_loop_destroy");
    AO_PW_SYM(a, h, thread_loop_start, "pw_thread_loop_start");
    AO_PW_SYM(a, h, thread_loop_stop, "pw_thread_loop_stop");
    AO_PW_SYM(a, h, thread_loop_lock, "pw_thread_loop_lock");
    AO_PW_SYM(a, h, thread_loop_unlock, "pw_thread_loop_unlock");
    AO_PW_SYM(a, h, thread_loop_signal, "pw_thread_loop_signal");
    AO_PW_SYM(a, h, thread_loop_get_time, "pw_thread_loop_get_time");
    AO_PW_SYM(a, h, thread_loop_timed_wait_full,
              "pw_thread_loop_timed_wait_full");
    AO_PW_SYM(a, h, thread_loop_get_loop, "pw_thread_loop_get_loop");
    AO_PW_SYM(a, h, context_new, "pw_context_new");
    AO_PW_SYM(a, h, context_destroy, "pw_context_destroy");
    AO_PW_SYM(a, h, context_connect, "pw_context_connect");
    AO_PW_SYM(a, h, core_disconnect, "pw_core_disconnect");
    AO_PW_SYM(a, h, properties_new, "pw_properties_new");
    AO_PW_SYM(a, h, properties_free, "pw_properties_free");
    AO_PW_SYM(a, h, stream_new, "pw_stream_new");
    AO_PW_SYM(a, h, stream_add_listener, "pw_stream_add_listener");
    AO_PW_SYM(a, h, stream_connect, "pw_stream_connect");
    AO_PW_SYM(a, h, stream_destroy, "pw_stream_destroy");
    AO_PW_SYM(a, h, stream_set_active, "pw_stream_set_active");
    AO_PW_SYM(a, h, stream_flush, "pw_stream_flush");
    AO_PW_SYM(a, h, stream_dequeue_buffer, "pw_stream_dequeue_buffer");
    AO_PW_SYM(a, h, stream_queue_buffer, "pw_stream_queue_buffer");
    AO_PW_SYM(a, h, stream_get_state, "pw_stream_get_state");
    AO_PW_SYM(a, h, proxy_destroy, "pw_proxy_destroy");
    return 1;
}
#undef AO_PW_SYM

/* ── 动态库发现（不硬编码单一 soname）─────────────────────────────── */

#define AO_PW_PATH_CAP  512
#define AO_PW_CAND_CAP  128

static void ao_pw_cand_add(char paths[][AO_PW_PATH_CAP], int *n, int cap,
                           const char *dir, const char *name)
{
    int i;
    char full[AO_PW_PATH_CAP];
    if (!paths || !n || *n >= cap || !dir || !name) return;
    snprintf(full, sizeof(full), "%s/%s", dir, name);
    for (i = 0; i < *n; ++i) {
        if (strcmp(paths[i], full) == 0) return;
    }
    snprintf(paths[*n], AO_PW_PATH_CAP, "%s", full);
    (*n)++;
}

static void ao_pw_scan_dir(const char *dir, int scan_multilib,
                           char paths[][AO_PW_PATH_CAP], int *n, int cap)
{
    DIR *d;
    struct dirent *de;
    if (!dir || !dir[0]) return;
    d = opendir(dir);
    if (!d) return;
    while ((de = readdir(d)) != NULL && *n < cap) {
        const char *name = de->d_name;
        if (name[0] == '.') continue;
        if (audio_output_pipewire_is_library_name(name)) {
            ao_pw_cand_add(paths, n, cap, dir, name);
            continue;
        }
        if (scan_multilib && strstr(name, "-linux-gnu") != NULL) {
            char sub[AO_PW_PATH_CAP];
            DIR *sd;
            struct dirent *se;
            snprintf(sub, sizeof(sub), "%s/%s", dir, name);
            sd = opendir(sub);
            if (!sd) continue;
            while ((se = readdir(sd)) != NULL && *n < cap) {
                if (audio_output_pipewire_is_library_name(se->d_name))
                    ao_pw_cand_add(paths, n, cap, sub, se->d_name);
            }
            closedir(sd);
        }
    }
    closedir(d);
}

static void ao_pw_collect_candidates(char paths[][AO_PW_PATH_CAP], int *n, int cap)
{
    static const char *kStdDirs[] = {
        "/usr/lib", "/usr/lib64", "/lib", "/lib64",
        "/usr/local/lib", "/usr/local/lib64", NULL
    };
    const char *env;
    int i;

    env = getenv("ARCHOERA_PIPEWIRE_LIB");
    if (env && env[0] && *n < cap) {
        if (strcmp(env, "off") == 0 || strcmp(env, "none") == 0 ||
            strcmp(env, "0") == 0) {
            /* 显式关闭原生后端（用于验证 PulseAudio 兼容回退） */
            return;
        }
        /* 显式路径或运行期库名/soname 优先尝试 */
        snprintf(paths[*n], AO_PW_PATH_CAP, "%s", env);
        (*n)++;
    }

#ifdef ERA_PIPEWIRE_LIB_DIR
    ao_pw_scan_dir(ERA_PIPEWIRE_LIB_DIR, 0, paths, n, cap);
#endif
    env = getenv("LD_LIBRARY_PATH");
    if (env && env[0]) {
        const char *p = env;
        while (*p && *n < cap) {
            const char *colon = strchr(p, ':');
            char dir[AO_PW_PATH_CAP];
            size_t len = colon ? (size_t)(colon - p) : strlen(p);
            if (len > 0 && len < sizeof(dir)) {
                memcpy(dir, p, len);
                dir[len] = '\0';
                ao_pw_scan_dir(dir, 0, paths, n, cap);
            }
            if (!colon) break;
            p = colon + 1;
        }
    }

    /* 可执行文件/引擎库同目录：兼容 AppImage/私有前缀把客户端库放在旁边的场景 */
    {
        char exe[AO_PW_PATH_CAP];
        ssize_t len = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
        if (len > 0 && (size_t)len < sizeof(exe)) {
            char *slash;
            exe[len] = '\0';
            slash = strrchr(exe, '/');
            if (slash) {
                slash[1] = '\0';
                ao_pw_scan_dir(exe, 0, paths, n, cap);
                {
                    char sub[AO_PW_PATH_CAP + 16];
                    snprintf(sub, sizeof(sub), "%slib", exe);
                    ao_pw_scan_dir(sub, 0, paths, n, cap);
                    snprintf(sub, sizeof(sub), "%snative", exe);
                    ao_pw_scan_dir(sub, 0, paths, n, cap);
                }
            }
        }
    }

    for (i = 0; kStdDirs[i] && *n < cap; ++i)
        ao_pw_scan_dir(kStdDirs[i], 1, paths, n, cap);
}

static int ao_pw_api_load(void)
{
    char candidates[AO_PW_CAND_CAP][AO_PW_PATH_CAP];
    int n = 0;
    int i;
    int loaded = 0;

    pthread_mutex_lock(&g_pw_lock);
    if (g_pw_state != 0) {
        int ok = (g_pw_state > 0);
        pthread_mutex_unlock(&g_pw_lock);
        return ok;
    }

    ao_pw_collect_candidates(candidates, &n, AO_PW_CAND_CAP);
    for (i = 0; i < n; ++i) {
        void *h = dlopen(candidates[i], RTLD_NOW | RTLD_LOCAL);
        ao_pw_api api;
        if (!h) continue;
        if (!ao_pw_bind_symbols(h, &api)) {
            dlclose(h);
            continue;
        }
        g_pw = api;
        g_pw_handle = h;
        {
            int argc = 0;
            char **argv = NULL;
            g_pw.pw_init(&argc, &argv);
        }
        g_pw_state = 1;
        loaded = 1;
        ERA_LOGI(NULL, "[audio-output] PipeWire client library: %s\n", candidates[i]);
        break;
    }
    if (!loaded) {
        g_pw_state = -1;
        ERA_LOGD(NULL, "[audio-output] no usable libpipewire found (falling back to PulseAudio/ALSA)\n");
    }
    pthread_mutex_unlock(&g_pw_lock);
    return loaded;
}

/* ── 元数据/属性解析 ───────────────────────────────────────────────── */

#define AO_PW_MAX_SINKS 64
#define AO_PW_ID_CAP    256
#define AO_PW_NAME_CAP  256

static const char *ao_pw_prop(const struct spa_dict *d, const char *key)
{
    uint32_t i;
    if (!d || !key) return NULL;
    for (i = 0; i < d->n_items; ++i) {
        if (d->items[i].key && strcmp(d->items[i].key, key) == 0)
            return d->items[i].value;
    }
    return NULL;
}

static unsigned ao_pw_prop_uint(const struct spa_dict *d, const char *key)
{
    const char *v = ao_pw_prop(d, key);
    char *end = NULL;
    unsigned long n;
    if (!v || !v[0]) return 0;
    errno = 0;
    n = strtoul(v, &end, 10);
    if (errno != 0 || end == v) return 0;
    return (unsigned)n;
}

/* WirePlumber default metadata 的 value 是 JSON：{"name":"..."}。 */
static int ao_pw_json_name(const char *value, char *out, size_t cap)
{
    const char *p, *e;
    size_t len;
    if (!value || !out || cap == 0) return 0;
    p = strstr(value, "\"name\"");
    if (!p) return 0;
    p += 6;
    while (*p == ' ' || *p == '\t') ++p;
    if (*p != ':') return 0;
    ++p;
    while (*p == ' ' || *p == '\t') ++p;
    if (*p != '"') return 0;
    ++p;
    e = strchr(p, '"');
    if (!e) return 0;
    len = (size_t)(e - p);
    if (len >= cap) len = cap - 1;
    memcpy(out, p, len);
    out[len] = '\0';
    return 1;
}

typedef struct ao_pw_sink {
    int in_use;
    uint32_t global_id;
    char id[AO_PW_ID_CAP];
    char name[AO_PW_NAME_CAP];
    char node_name[AO_PW_ID_CAP];
    char node_desc[AO_PW_NAME_CAP];
    char node_nick[AO_PW_NAME_CAP];
    char codec[32];
    char profile[64];
    char device_api[64];
    char form_factor[64];
    char bus[64];
    char dclass[64];
    int node_virtual;
    int is_bt, is_hfp, is_hdmi, is_usb;
    int is_internal, is_virtual, is_monitor;
    unsigned rate;
    unsigned channels;
    int available;
    struct pw_node *node;
    struct spa_hook node_hook;
} ao_pw_sink;

typedef struct ao_pw_pub {
    char id[AO_PW_ID_CAP];
    char name[AO_PW_NAME_CAP];
    char codec[32];
    int is_bt, is_hfp, is_hdmi, is_usb;
    int is_internal, is_virtual, is_monitor, available;
    int has_native;
    unsigned rate, channels;
} ao_pw_pub;

static pthread_mutex_t g_meta_lock = PTHREAD_MUTEX_INITIALIZER;
static ao_pw_pub g_meta[AO_PW_MAX_SINKS];
static int g_meta_n;

typedef struct ao_pw_dev ao_pw_dev;

typedef struct ao_pw_ctx {
    struct pw_thread_loop *tl;
    struct pw_context *pwc;
    struct pw_core *core;
    struct pw_registry *registry;
    struct spa_hook core_hook;
    struct spa_hook registry_hook;
    struct pw_metadata *metadata;
    struct spa_hook metadata_hook;
    uint32_t metadata_id;
    char default_sink[AO_PW_ID_CAP];
    char default_configured[AO_PW_ID_CAP];
    ao_pw_sink sinks[AO_PW_MAX_SINKS];
    ao_pw_dev *devices;
    int sync_done;
    int sync_seq;
    int fatal_error;
    int initializing;
} ao_pw_ctx;

struct ao_pw_dev {
    struct ao_pw_dev *next;
    ao_pw_ctx *ctx;
    ma_device *dev;
    struct pw_stream *stream;
    struct spa_hook stream_hook;
    enum pw_stream_state state;
    int errored;
    char error[128];
    unsigned rate;
    unsigned channels;
    char target[AO_PW_ID_CAP];
};

static void ao_pw_sink_apply_props(ao_pw_sink *s, const struct spa_dict *props)
{
    const char *v;
    unsigned explicit_ch, explicit_rate;

    if (!s || !props) return;
    if ((v = ao_pw_prop(props, PW_KEY_NODE_NAME)) && v[0])
        ao_copy(s->node_name, sizeof(s->node_name), v);
    if ((v = ao_pw_prop(props, PW_KEY_NODE_DESCRIPTION)) && v[0])
        ao_copy(s->node_desc, sizeof(s->node_desc), v);
    if ((v = ao_pw_prop(props, PW_KEY_NODE_NICK)) && v[0])
        ao_copy(s->node_nick, sizeof(s->node_nick), v);
    if ((v = ao_pw_prop(props, "api.bluez5.codec")) && v[0])
        ao_copy(s->codec, sizeof(s->codec), v);
    if ((v = ao_pw_prop(props, "api.bluez5.profile")) && v[0])
        ao_copy(s->profile, sizeof(s->profile), v);
    if ((v = ao_pw_prop(props, "device.api")) && v[0])
        ao_copy(s->device_api, sizeof(s->device_api), v);
    if ((v = ao_pw_prop(props, "device.form-factor")) && v[0])
        ao_copy(s->form_factor, sizeof(s->form_factor), v);
    if ((v = ao_pw_prop(props, "device.bus")) && v[0])
        ao_copy(s->bus, sizeof(s->bus), v);
    if ((v = ao_pw_prop(props, "device.class")) && v[0])
        ao_copy(s->dclass, sizeof(s->dclass), v);
    if ((v = ao_pw_prop(props, "node.virtual")) &&
        (strcmp(v, "true") == 0 || strcmp(v, "1") == 0))
        s->node_virtual = 1;

    ao_copy(s->id, sizeof(s->id), s->node_name);
    if (s->node_desc[0])
        ao_copy(s->name, sizeof(s->name), s->node_desc);
    else if (s->node_nick[0])
        ao_copy(s->name, sizeof(s->name), s->node_nick);
    else
        ao_copy(s->name, sizeof(s->name), s->node_name);

    explicit_ch = ao_pw_prop_uint(props, "audio.channels");
    explicit_rate = ao_pw_prop_uint(props, "audio.rate");

    s->is_bt = ao_contains_ci(s->device_api, "bluez") ||
               ao_contains_ci(s->profile, "headset") ||
               ao_contains_ci(s->node_name, "bluez") ||
               ao_contains_ci(s->node_name, "bluetooth") ||
               ao_contains_ci(s->name, "bluetooth") ||
               s->codec[0] != '\0' ||
               s->profile[0] != '\0';
    s->is_hfp = s->is_bt &&
                (ao_contains_ci(s->profile, "headset") ||
                 ao_contains_ci(s->profile, "hands-free") ||
                 ao_contains_ci(s->profile, "hfp") ||
                 ao_contains_ci(s->node_name, "headset") ||
                 ao_contains_ci(s->node_name, "hands-free") ||
                 ao_contains_ci(s->node_name, "hfp") ||
                 ao_contains_ci(s->name, "headset"));

    s->channels = explicit_ch > 0 ? explicit_ch
                                  : ((s->is_bt && s->is_hfp) ? 1u : 2u);
    if (explicit_rate > 0)
        s->rate = explicit_rate;
    else if (s->is_bt && s->is_hfp)
        s->rate = 16000;
    else
        s->rate = 48000;
    if (s->channels == 0) s->channels = 2;
    if (s->rate == 0) s->rate = 48000;

    s->is_hdmi = ao_contains_ci(s->form_factor, "hdmi") ||
                 ao_contains_ci(s->node_name, "hdmi") ||
                 ao_contains_ci(s->name, "hdmi");
    s->is_usb = ao_contains_ci(s->bus, "usb") ||
                ao_contains_ci(s->node_name, "usb") ||
                ao_contains_ci(s->name, "usb");
    s->is_virtual = s->node_virtual ||
                    ao_contains_ci(s->dclass, "abstract") ||
                    ao_contains_ci(s->node_name, "null") ||
                    ao_contains_ci(s->node_name, "virtual") ||
                    ao_contains_ci(s->node_name, "dummy") ||
                    ao_contains_ci(s->name, "virtual") ||
                    ao_contains_ci(s->name, "dummy");
    s->is_monitor = ao_contains_ci(s->node_name, "monitor") ||
                    ao_contains_ci(s->name, "monitor");
    s->is_internal = !s->is_bt && !s->is_hdmi && !s->is_usb &&
                     !s->is_virtual && !s->is_monitor;
    s->available = 1;
}

static const char *ao_pw_effective_default(const ao_pw_ctx *c)
{
    if (!c) return "";
    if (c->default_sink[0]) return c->default_sink;
    return c->default_configured;
}

static void ao_pw_publish(const ao_pw_ctx *c)
{
    int i, n = 0;
    if (!c) return;
    pthread_mutex_lock(&g_meta_lock);
    memset(g_meta, 0, sizeof(g_meta));
    for (i = 0; i < AO_PW_MAX_SINKS && n < AO_PW_MAX_SINKS; ++i) {
        const ao_pw_sink *s = &c->sinks[i];
        ao_pw_pub *p;
        if (!s->in_use) continue;
        p = &g_meta[n++];
        ao_copy(p->id, sizeof(p->id), s->id);
        ao_copy(p->name, sizeof(p->name), s->name);
        ao_copy(p->codec, sizeof(p->codec), s->codec);
        p->is_bt = s->is_bt;
        p->is_hfp = s->is_hfp;
        p->is_hdmi = s->is_hdmi;
        p->is_usb = s->is_usb;
        p->is_internal = s->is_internal;
        p->is_virtual = s->is_virtual;
        p->is_monitor = s->is_monitor;
        p->available = s->available;
        p->has_native = 1;
        p->rate = s->rate;
        p->channels = s->channels;
    }
    g_meta_n = n;
    pthread_mutex_unlock(&g_meta_lock);
}

static ao_pw_sink *ao_pw_find_sink(ao_pw_ctx *c, const char *id)
{
    int i;
    if (!c || !id || !id[0]) return NULL;
    for (i = 0; i < AO_PW_MAX_SINKS; ++i) {
        if (c->sinks[i].in_use && strcmp(c->sinks[i].id, id) == 0)
            return &c->sinks[i];
    }
    return NULL;
}

static ao_pw_sink *ao_pw_default_sink(ao_pw_ctx *c)
{
    const char *def = ao_pw_effective_default(c);
    ao_pw_sink *s;
    if (def && def[0] && (s = ao_pw_find_sink(c, def)) != NULL) return s;
    return NULL;
}

/* ── PipeWire 回调 ─────────────────────────────────────────────────── */

static void ao_pw_signal(ao_pw_ctx *c)
{
    if (c && c->tl) g_pw.thread_loop_signal(c->tl, false);
}

static void ao_pw_core_done(void *data, uint32_t id, int seq)
{
    ao_pw_ctx *c = (ao_pw_ctx *)data;
    (void)id;
    if (!c) return;
    if (seq == c->sync_seq) {
        c->sync_done = 1;
        ao_pw_signal(c);
    }
}

static void ao_pw_core_error(void *data, uint32_t id, int seq, int res,
                             const char *message)
{
    ao_pw_ctx *c = (ao_pw_ctx *)data;
    (void)id; (void)seq;
    if (!c) return;
    ERA_LOGW(NULL, "[audio-output] PipeWire core error %d: %s\n",
             res, message ? message : "");
    if (c->initializing) {
        c->fatal_error = res ? res : -1;
        ao_pw_signal(c);
    }
}

static void ao_pw_core_ping(void *data, uint32_t id, int seq)
{
    ao_pw_ctx *c = (ao_pw_ctx *)data;
    if (!c || !c->core) return;
    pw_core_pong(c->core, id, seq);
}

static const struct pw_core_events kCoreEvents = {
    .version = PW_VERSION_CORE_EVENTS,
    .done = ao_pw_core_done,
    .error = ao_pw_core_error,
    .ping = ao_pw_core_ping,
};

static void ao_pw_node_info_cb(void *data, const struct pw_node_info *info)
{
    ao_pw_sink *s = (ao_pw_sink *)data;
    if (!s || !info || !info->props) return;
    ao_pw_sink_apply_props(s, info->props);
}

static const struct pw_node_events kNodeEvents = {
    .version = PW_VERSION_NODE_EVENTS,
    .info = ao_pw_node_info_cb,
};

static int ao_pw_metadata_prop_cb(void *data, uint32_t subject,
                                  const char *key, const char *type,
                                  const char *value)
{
    ao_pw_ctx *c = (ao_pw_ctx *)data;
    char name[AO_PW_ID_CAP];
    (void)type;
    if (!c || subject != 0) return 0;
    if (!key) {
        c->default_sink[0] = '\0';
        c->default_configured[0] = '\0';
        return 0;
    }
    if (strcmp(key, "default.audio.sink") == 0) {
        if (!value || !value[0])
            c->default_sink[0] = '\0';
        else if (ao_pw_json_name(value, name, sizeof(name)))
            ao_copy(c->default_sink, sizeof(c->default_sink), name);
    } else if (strcmp(key, "default.configured.audio.sink") == 0) {
        if (!value || !value[0])
            c->default_configured[0] = '\0';
        else if (ao_pw_json_name(value, name, sizeof(name)))
            ao_copy(c->default_configured, sizeof(c->default_configured), name);
    }
    return 0;
}

static const struct pw_metadata_events kMetadataEvents = {
    .version = PW_VERSION_METADATA_EVENTS,
    .property = ao_pw_metadata_prop_cb,
};

static void ao_pw_registry_global(void *data, uint32_t id, uint32_t perms,
                                  const char *type, uint32_t version,
                                  const struct spa_dict *props)
{
    ao_pw_ctx *c = (ao_pw_ctx *)data;
    const char *mc;
    (void)perms;
    if (!c || !type || !props) return;

    mc = ao_pw_prop(props, PW_KEY_MEDIA_CLASS);
    if (mc && strcmp(mc, "Audio/Sink") == 0) {
        int i;
        ao_pw_sink *s = NULL;
        for (i = 0; i < AO_PW_MAX_SINKS; ++i) {
            if (!c->sinks[i].in_use) { s = &c->sinks[i]; break; }
        }
        if (!s) return;
        memset(s, 0, sizeof(*s));
        s->in_use = 1;
        s->global_id = id;
        ao_pw_sink_apply_props(s, props);
        {
            uint32_t v = version < PW_VERSION_NODE ? version : PW_VERSION_NODE;
            s->node = (struct pw_node *)pw_registry_bind(
                c->registry, id, PW_TYPE_INTERFACE_Node, v, 0);
            if (s->node) {
                memset(&s->node_hook, 0, sizeof(s->node_hook));
                pw_node_add_listener(s->node, &s->node_hook, &kNodeEvents, s);
            }
        }
        return;
    }

    if (strcmp(type, PW_TYPE_INTERFACE_Metadata) == 0) {
        const char *mn = ao_pw_prop(props, PW_KEY_METADATA_NAME);
        if (mn && strcmp(mn, "default") == 0) {
            uint32_t v = version < PW_VERSION_METADATA ? version
                                                       : PW_VERSION_METADATA;
            if (c->metadata) {
                g_pw.proxy_destroy((struct pw_proxy *)c->metadata);
                c->metadata = NULL;
            }
            c->metadata = (struct pw_metadata *)pw_registry_bind(
                c->registry, id, PW_TYPE_INTERFACE_Metadata, v, 0);
            if (c->metadata) {
                c->metadata_id = id;
                memset(&c->metadata_hook, 0, sizeof(c->metadata_hook));
                pw_metadata_add_listener(c->metadata, &c->metadata_hook,
                                         &kMetadataEvents, c);
            }
        }
    }
}

static void ao_pw_registry_remove(void *data, uint32_t id)
{
    ao_pw_ctx *c = (ao_pw_ctx *)data;
    int i;
    if (!c) return;
    for (i = 0; i < AO_PW_MAX_SINKS; ++i) {
        ao_pw_sink *s = &c->sinks[i];
        if (!s->in_use || s->global_id != id) continue;
        if (s->node) {
            g_pw.proxy_destroy((struct pw_proxy *)s->node);
            s->node = NULL;
        }
        memset(s, 0, sizeof(*s));
    }
    if (c->metadata && c->metadata_id == id) {
        g_pw.proxy_destroy((struct pw_proxy *)c->metadata);
        c->metadata = NULL;
        c->metadata_id = 0;
    }
}

static const struct pw_registry_events kRegistryEvents = {
    .version = PW_VERSION_REGISTRY_EVENTS,
    .global = ao_pw_registry_global,
    .global_remove = ao_pw_registry_remove,
};

/* ── 等待辅助（必须在持有 thread_loop lock 时调用）─────────────────── */

static int ao_pw_wait_ready(ao_pw_ctx *c, int timeout_ms,
                            int (*ready)(void *), void *arg)
{
    struct timespec abstime;
    if (!c || !c->tl || !ready) return -1;
    if (g_pw.thread_loop_get_time(c->tl, &abstime,
                                  (int64_t)timeout_ms * 1000000LL) < 0)
        return -1;
    for (;;) {
        int rc;
        if (ready(arg)) return 0;
        if (c->fatal_error) return -1;
        rc = g_pw.thread_loop_timed_wait_full(c->tl, &abstime);
        if (ready(arg)) return 0;
        if (c->fatal_error) return -1;
        if (rc < 0) return -1;
    }
}

static int ao_pw_ready_sync(void *arg)
{
    ao_pw_ctx *c = (ao_pw_ctx *)arg;
    return c && (c->sync_done || c->fatal_error);
}

static int ao_pw_roundtrip(ao_pw_ctx *c, int timeout_ms)
{
    int seq;
    if (!c || !c->core) return -1;
    c->sync_done = 0;
    /* pw_core_sync 返回服务端实际使用的序列号（不是传入值），done 事件带回它。 */
    seq = pw_core_sync(c->core, PW_ID_CORE, 0);
    if (seq < 0) return -1;
    c->sync_seq = seq;
    if (ao_pw_wait_ready(c, timeout_ms, ao_pw_ready_sync, c) != 0) return -1;
    return c->sync_done && !c->fatal_error ? 0 : -1;
}

static int ao_pw_ready_stream(void *arg)
{
    ao_pw_dev *d = (ao_pw_dev *)arg;
    if (!d) return 1;
    return d->state == PW_STREAM_STATE_PAUSED ||
           d->state == PW_STREAM_STATE_STREAMING ||
           d->state == PW_STREAM_STATE_ERROR ||
           d->errored;
}

/* ── miniaudio custom backend callbacks ────────────────────────────── */

static void ao_pw_destroy_ctx_locked(ao_pw_ctx *c)
{
    int i;
    ao_pw_dev *d;
    if (!c) return;
    for (i = 0; i < AO_PW_MAX_SINKS; ++i) {
        if (c->sinks[i].node) {
            g_pw.proxy_destroy((struct pw_proxy *)c->sinks[i].node);
            c->sinks[i].node = NULL;
        }
        c->sinks[i].in_use = 0;
    }
    if (c->metadata) {
        g_pw.proxy_destroy((struct pw_proxy *)c->metadata);
        c->metadata = NULL;
    }
    if (c->registry) {
        g_pw.proxy_destroy((struct pw_proxy *)c->registry);
        c->registry = NULL;
    }
    if (c->core) {
        g_pw.core_disconnect(c->core);
        c->core = NULL;
    }
    if (c->pwc) {
        g_pw.context_destroy(c->pwc);
        c->pwc = NULL;
    }
    d = c->devices;
    while (d) {
        ao_pw_dev *next = d->next;
        if (d->stream) {
            g_pw.stream_destroy(d->stream);
            d->stream = NULL;
        }
        d->ctx = NULL;
        free(d);
        d = next;
    }
    c->devices = NULL;
}

static ma_result ao_pw_ctx_init(ma_context *ma_ctx,
                                const ma_context_config *cfg,
                                ma_backend_callbacks *cbs)
{
    ao_pw_ctx *c;
    struct pw_properties *props;
    (void)cfg; (void)cbs;

    if (!ao_pw_api_load()) return MA_NO_BACKEND;

    c = (ao_pw_ctx *)calloc(1, sizeof(*c));
    if (!c) return MA_OUT_OF_MEMORY;
    c->sync_seq = -1;
    c->initializing = 1;

    c->tl = g_pw.thread_loop_new("archoera-pw", NULL);
    if (!c->tl) {
        ERA_LOGI(NULL, "[audio-output] PipeWire init failed: thread_loop_new\n");
        free(c);
        return MA_NO_BACKEND;
    }
    if (g_pw.thread_loop_start(c->tl) < 0) {
        ERA_LOGI(NULL, "[audio-output] PipeWire init failed: thread_loop_start\n");
        g_pw.thread_loop_destroy(c->tl);
        free(c);
        return MA_NO_BACKEND;
    }

    g_pw.thread_loop_lock(c->tl);
    c->pwc = g_pw.context_new(g_pw.thread_loop_get_loop(c->tl), NULL, 0);
    if (!c->pwc) {
        ERA_LOGI(NULL, "[audio-output] PipeWire init failed: context_new\n");
        g_pw.thread_loop_unlock(c->tl);
        g_pw.thread_loop_stop(c->tl);
        g_pw.thread_loop_destroy(c->tl);
        free(c);
        return MA_NO_BACKEND;
    }
    props = g_pw.properties_new(
        PW_KEY_APP_NAME, "ArchoeraMvsync",
        PW_KEY_APP_ID, "awa.archoera.betastudio2.archoera_mvsync",
        PW_KEY_CLIENT_NAME, "archoera-mvsync",
        NULL);
    c->core = g_pw.context_connect(c->pwc, props, 0);
    if (!c->core) {
        ERA_LOGI(NULL, "[audio-output] PipeWire init failed: context_connect\n");
        ao_pw_destroy_ctx_locked(c);
        g_pw.thread_loop_unlock(c->tl);
        g_pw.thread_loop_stop(c->tl);
        g_pw.thread_loop_destroy(c->tl);
        free(c);
        return MA_NO_BACKEND;
    }
    pw_core_add_listener(c->core, &c->core_hook, &kCoreEvents, c);
    c->registry = pw_core_get_registry(c->core, PW_VERSION_REGISTRY, 0);
    if (!c->registry) {
        ERA_LOGI(NULL, "[audio-output] PipeWire init failed: get_registry\n");
        ao_pw_destroy_ctx_locked(c);
        g_pw.thread_loop_unlock(c->tl);
        g_pw.thread_loop_stop(c->tl);
        g_pw.thread_loop_destroy(c->tl);
        free(c);
        return MA_NO_BACKEND;
    }
    pw_registry_add_listener(c->registry, &c->registry_hook,
                             &kRegistryEvents, c);

    /* 首轮：拿到 registry 全部 global（含 sink node + default metadata 绑定）；
       后续：收齐绑定 node 的 info 与 metadata property 事件。 */
    if (ao_pw_roundtrip(c, 1500) != 0 ||
        ao_pw_roundtrip(c, 1500) != 0 ||
        ao_pw_roundtrip(c, 800) != 0) {
        ERA_LOGI(NULL, "[audio-output] PipeWire init failed: roundtrip (fatal=%d)\n",
                 c->fatal_error);
        ao_pw_destroy_ctx_locked(c);
        g_pw.thread_loop_unlock(c->tl);
        g_pw.thread_loop_stop(c->tl);
        g_pw.thread_loop_destroy(c->tl);
        free(c);
        return MA_NO_BACKEND;
    }
    c->fatal_error = 0;
    c->initializing = 0;
    g_pw.thread_loop_unlock(c->tl);

    ma_ctx->pUserData = c;
    return MA_SUCCESS;
}

static ma_result ao_pw_ctx_uninit(ma_context *ma_ctx)
{
    ao_pw_ctx *c = ma_ctx ? (ao_pw_ctx *)ma_ctx->pUserData : NULL;
    if (!c) return MA_SUCCESS;
    g_pw.thread_loop_lock(c->tl);
    ao_pw_destroy_ctx_locked(c);
    g_pw.thread_loop_unlock(c->tl);
    g_pw.thread_loop_stop(c->tl);
    g_pw.thread_loop_destroy(c->tl);
    free(c);
    ma_ctx->pUserData = NULL;
    return MA_SUCCESS;
}

static void ao_pw_fill_info(const ao_pw_ctx *c, const ao_pw_sink *s,
                            ma_device_info *info)
{
    memset(info, 0, sizeof(*info));
    if (!s) {
        info->isDefault = MA_TRUE;
        ao_copy(info->name, sizeof(info->name), "Default");
        return;
    }
    ao_copy(info->id.custom.s, sizeof(info->id.custom.s), s->id);
    ao_copy(info->name, sizeof(info->name), s->name[0] ? s->name : s->id);
    info->isDefault = (strcmp(s->id, ao_pw_effective_default(c)) == 0)
                          ? MA_TRUE : MA_FALSE;
    info->nativeDataFormatCount = 1;
    info->nativeDataFormats[0].format = ma_format_f32;
    info->nativeDataFormats[0].channels = s->channels ? s->channels : 2;
    info->nativeDataFormats[0].sampleRate = s->rate ? s->rate : 48000;
    info->nativeDataFormats[0].flags = 0;
}

static ma_result ao_pw_ctx_enumerate(ma_context *ma_ctx,
                                     ma_enum_devices_callback_proc callback,
                                     void *user_data)
{
    ao_pw_ctx *c = ma_ctx ? (ao_pw_ctx *)ma_ctx->pUserData : NULL;
    int i;
    if (!c) return MA_NO_DEVICE;
    g_pw.thread_loop_lock(c->tl);
    ao_pw_publish(c);
    for (i = 0; i < AO_PW_MAX_SINKS; ++i) {
        ma_device_info info;
        ma_bool32 keep_going;
        if (!c->sinks[i].in_use || !c->sinks[i].id[0]) continue;
        ao_pw_fill_info(c, &c->sinks[i], &info);
        keep_going = callback(ma_ctx, ma_device_type_playback, &info,
                              user_data);
        if (!keep_going) break;
    }
    g_pw.thread_loop_unlock(c->tl);
    return MA_SUCCESS;
}

static ma_result ao_pw_ctx_get_info(ma_context *ma_ctx,
                                    ma_device_type device_type,
                                    const ma_device_id *device_id,
                                    ma_device_info *device_info)
{
    ao_pw_ctx *c = ma_ctx ? (ao_pw_ctx *)ma_ctx->pUserData : NULL;
    const ao_pw_sink *s = NULL;
    if (!c || !device_info) return MA_INVALID_ARGS;
    if (device_type != ma_device_type_playback) return MA_NO_DEVICE;
    g_pw.thread_loop_lock(c->tl);
    if (device_id && device_id->custom.s[0]) {
        ao_pw_sink *found = ao_pw_find_sink(c, device_id->custom.s);
        s = found;
    } else {
        s = ao_pw_default_sink(c);
        if (!s) {
            int i;
            for (i = 0; i < AO_PW_MAX_SINKS; ++i) {
                if (c->sinks[i].in_use) { s = &c->sinks[i]; break; }
            }
        }
    }
    if (!s) {
        g_pw.thread_loop_unlock(c->tl);
        return MA_NO_DEVICE;
    }
    ao_pw_fill_info(c, s, device_info);
    g_pw.thread_loop_unlock(c->tl);
    return MA_SUCCESS;
}

static void ao_pw_stream_state_cb(void *data, enum pw_stream_state old,
                                  enum pw_stream_state state,
                                  const char *error)
{
    ao_pw_dev *d = (ao_pw_dev *)data;
    ao_pw_ctx *c;
    (void)old;
    if (!d) return;
    c = d->ctx;
    d->state = state;
    if (state == PW_STREAM_STATE_ERROR) {
        d->errored = 1;
        ao_copy(d->error, sizeof(d->error), error ? error : "PipeWire stream error");
    }
    if (c) ao_pw_signal(c);
}

static void ao_pw_stream_process_cb(void *data)
{
    ao_pw_dev *d = (ao_pw_dev *)data;
    struct pw_buffer *b;
    struct spa_data *sdata;
    uint32_t stride;
    uint32_t max_frames;
    uint32_t want;

    if (!d || !d->stream || !d->dev) return;
    b = g_pw.stream_dequeue_buffer(d->stream);
    if (!b || !b->buffer || b->buffer->n_datas == 0) return;
    sdata = &b->buffer->datas[0];
    if (!sdata->data) {
        g_pw.stream_queue_buffer(d->stream, b);
        return;
    }
    if (!sdata->chunk) {
        g_pw.stream_queue_buffer(d->stream, b);
        return;
    }
    stride = d->channels * (uint32_t)sizeof(float);
    if (stride == 0) {
        g_pw.stream_queue_buffer(d->stream, b);
        return;
    }
    max_frames = sdata->maxsize / stride;
    want = max_frames;
    if (b->requested > 0 && b->requested < (uint64_t)want)
        want = (uint32_t)b->requested;
    if (want == 0) {
        g_pw.stream_queue_buffer(d->stream, b);
        return;
    }
    (void)ma_device_handle_backend_data_callback(d->dev, sdata->data, NULL,
                                                 want);
    sdata->chunk->offset = 0;
    sdata->chunk->size = want * stride;
    sdata->chunk->stride = (int32_t)stride;
    sdata->chunk->flags = 0;
    b->size = want;
    g_pw.stream_queue_buffer(d->stream, b);
}

static const struct pw_stream_events kStreamEvents = {
    .version = PW_VERSION_STREAM_EVENTS,
    .state_changed = ao_pw_stream_state_cb,
    .process = ao_pw_stream_process_cb,
};

static ma_result ao_pw_dev_init(ma_device *dev, const ma_device_config *cfg,
                                ma_device_descriptor *play_desc,
                                ma_device_descriptor *cap_desc)
{
    ma_context *ma_ctx;
    ao_pw_ctx *c;
    ao_pw_dev *d;
    struct pw_properties *props;
    const ao_pw_sink *sink = NULL;
    char target[AO_PW_ID_CAP];
    unsigned rate, channels;
    uint8_t pod_buf[1024];
    struct spa_pod_builder builder;
    struct spa_audio_info_raw info;
    const struct spa_pod *params[1];
    uint32_t flags;
    int r;

    (void)cap_desc;
    if (!dev || !cfg || !play_desc) return MA_INVALID_ARGS;
    if (cfg->deviceType != ma_device_type_playback) return MA_NOT_IMPLEMENTED;
    ma_ctx = dev->pContext;
    c = ma_ctx ? (ao_pw_ctx *)ma_ctx->pUserData : NULL;
    if (!c) return MA_INVALID_ARGS;

    target[0] = '\0';
    if (cfg->playback.pDeviceID && cfg->playback.pDeviceID->custom.s[0]) {
        ao_copy(target, sizeof(target),
                cfg->playback.pDeviceID->custom.s);
    }

    g_pw.thread_loop_lock(c->tl);
    if (target[0]) {
        sink = ao_pw_find_sink(c, target);
        if (!sink) {
            /* 指定设备已不在：不能回退默认设备（尊重用户显式路由） */
            g_pw.thread_loop_unlock(c->tl);
            return MA_NO_DEVICE;
        }
    } else {
        sink = ao_pw_default_sink(c);
    }
    rate = cfg->sampleRate;
    channels = cfg->playback.channels;
    if (rate == 0) rate = sink ? sink->rate : 48000;
    if (channels == 0) channels = sink ? sink->channels : 2;
    if (rate == 0) rate = 48000;
    if (channels == 0) channels = 2;
    if (channels > 32) channels = 32;

    d = (ao_pw_dev *)calloc(1, sizeof(*d));
    if (!d) {
        g_pw.thread_loop_unlock(c->tl);
        return MA_OUT_OF_MEMORY;
    }
    d->ctx = c;
    d->dev = dev;
    d->rate = rate;
    d->channels = channels;
    d->state = PW_STREAM_STATE_UNCONNECTED;
    ao_copy(d->target, sizeof(d->target), target);

    if (target[0]) {
        props = g_pw.properties_new(
            PW_KEY_MEDIA_TYPE, "Audio",
            PW_KEY_MEDIA_CATEGORY, "Playback",
            PW_KEY_MEDIA_ROLE, "Music",
            PW_KEY_APP_NAME, "ArchoeraMvsync",
            PW_KEY_NODE_NAME, "archoera-mvsync",
            PW_KEY_NODE_DESCRIPTION, "ArchoeraMvsync",
            PW_KEY_NODE_AUTOCONNECT, "true",
            PW_KEY_TARGET_OBJECT, target,
            PW_KEY_NODE_DONT_RECONNECT, "true",
            NULL);
    } else {
        props = g_pw.properties_new(
            PW_KEY_MEDIA_TYPE, "Audio",
            PW_KEY_MEDIA_CATEGORY, "Playback",
            PW_KEY_MEDIA_ROLE, "Music",
            PW_KEY_APP_NAME, "ArchoeraMvsync",
            PW_KEY_NODE_NAME, "archoera-mvsync",
            PW_KEY_NODE_DESCRIPTION, "ArchoeraMvsync",
            PW_KEY_NODE_AUTOCONNECT, "true",
            NULL);
    }
    if (!props) {
        free(d);
        g_pw.thread_loop_unlock(c->tl);
        return MA_OUT_OF_MEMORY;
    }
    d->stream = g_pw.stream_new(c->core, "ArchoeraMvsync", props);
    if (!d->stream) {
        free(d);
        g_pw.thread_loop_unlock(c->tl);
        return MA_FAILED_TO_INIT_BACKEND;
    }
    memset(&d->stream_hook, 0, sizeof(d->stream_hook));
    g_pw.stream_add_listener(d->stream, &d->stream_hook, &kStreamEvents, d);

    memset(&info, 0, sizeof(info));
    info.format = SPA_AUDIO_FORMAT_F32_LE;
    info.rate = rate;
    info.channels = channels;
    if (channels == 1) {
        info.position[0] = SPA_AUDIO_CHANNEL_MONO;
    } else if (channels == 2) {
        info.position[0] = SPA_AUDIO_CHANNEL_FL;
        info.position[1] = SPA_AUDIO_CHANNEL_FR;
    } else {
        info.flags |= SPA_AUDIO_FLAG_UNPOSITIONED;
    }
    memset(pod_buf, 0, sizeof(pod_buf));
    builder = SPA_POD_BUILDER_INIT(pod_buf, sizeof(pod_buf));
    params[0] = spa_format_audio_raw_build(&builder, SPA_PARAM_EnumFormat,
                                           &info);
    if (!params[0]) {
        g_pw.stream_destroy(d->stream);
        free(d);
        g_pw.thread_loop_unlock(c->tl);
        return MA_ERROR;
    }

    d->next = c->devices;
    c->devices = d;

    flags = PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_INACTIVE |
            PW_STREAM_FLAG_MAP_BUFFERS;
    r = g_pw.stream_connect(d->stream, PW_DIRECTION_OUTPUT, PW_ID_ANY,
                            (enum pw_stream_flags)flags, params, 1);
    if (r < 0 ||
        ao_pw_wait_ready(c, 2000, ao_pw_ready_stream, d) != 0 ||
        d->state == PW_STREAM_STATE_ERROR || d->errored) {
        ERA_LOGW(NULL, "[audio-output] PipeWire stream %s init failed"
                       " (sink=%s device=%s)\n",
                 r < 0 ? "connect" : (d->error[0] ? d->error : "timeout"),
                 target[0] ? target : "<default>",
                 sink ? sink->id : "<default>");
        /* 从链表摘除并释放 */
        {
            ao_pw_dev **pp = &c->devices;
            while (*pp && *pp != d) pp = &(*pp)->next;
            if (*pp == d) *pp = d->next;
        }
        if (d->stream) g_pw.stream_destroy(d->stream);
        free(d);
        g_pw.thread_loop_unlock(c->tl);
        return MA_FAILED_TO_INIT_BACKEND;
    }

    memset(play_desc, 0, sizeof(*play_desc));
    play_desc->pDeviceID = cfg->playback.pDeviceID;
    play_desc->shareMode = cfg->playback.shareMode;
    play_desc->format = ma_format_f32;
    play_desc->channels = channels;
    play_desc->sampleRate = rate;
    play_desc->periodSizeInFrames = rate / 100;
    if (play_desc->periodSizeInFrames < 64) play_desc->periodSizeInFrames = 64;
    play_desc->periodCount = 2;
    ma_channel_map_init_standard(ma_standard_channel_map_default,
                                 play_desc->channelMap, MA_MAX_CHANNELS,
                                 channels);
    ERA_LOGI(NULL, "[audio-output] PipeWire sink=%s target=%s "
                   "format=f32/%uhz/%uch\n",
             sink ? (sink->name[0] ? sink->name : sink->id) : "<default>",
             target[0] ? target : "<default>", rate, channels);
    g_pw.thread_loop_unlock(c->tl);
    return MA_SUCCESS;
}

static ao_pw_dev *ao_pw_find_dev(ao_pw_ctx *c, ma_device *dev)
{
    ao_pw_dev *d = c ? c->devices : NULL;
    while (d) {
        if (d->dev == dev) return d;
        d = d->next;
    }
    return NULL;
}

static ma_result ao_pw_dev_uninit(ma_device *dev)
{
    ao_pw_ctx *c;
    ao_pw_dev *d;
    if (!dev || !dev->pContext) return MA_SUCCESS;
    c = (ao_pw_ctx *)dev->pContext->pUserData;
    if (!c) return MA_SUCCESS;
    g_pw.thread_loop_lock(c->tl);
    d = ao_pw_find_dev(c, dev);
    if (d) {
        ao_pw_dev **pp = &c->devices;
        while (*pp && *pp != d) pp = &(*pp)->next;
        if (*pp == d) *pp = d->next;
        if (d->stream) {
            g_pw.stream_destroy(d->stream);
            d->stream = NULL;
        }
    }
    g_pw.thread_loop_unlock(c->tl);
    if (d) free(d);
    return MA_SUCCESS;
}

static ma_result ao_pw_dev_start(ma_device *dev)
{
    ao_pw_ctx *c;
    ao_pw_dev *d;
    int r;
    if (!dev || !dev->pContext) return MA_INVALID_ARGS;
    c = (ao_pw_ctx *)dev->pContext->pUserData;
    if (!c) return MA_INVALID_ARGS;
    g_pw.thread_loop_lock(c->tl);
    d = ao_pw_find_dev(c, dev);
    if (!d || !d->stream || d->errored ||
        d->state == PW_STREAM_STATE_ERROR) {
        g_pw.thread_loop_unlock(c->tl);
        return MA_ERROR;
    }
    r = g_pw.stream_set_active(d->stream, true);
    g_pw.thread_loop_unlock(c->tl);
    return r < 0 ? MA_ERROR : MA_SUCCESS;
}

static ma_result ao_pw_dev_stop(ma_device *dev)
{
    ao_pw_ctx *c;
    ao_pw_dev *d;
    int r;
    if (!dev || !dev->pContext) return MA_SUCCESS;
    c = (ao_pw_ctx *)dev->pContext->pUserData;
    if (!c) return MA_SUCCESS;
    g_pw.thread_loop_lock(c->tl);
    d = ao_pw_find_dev(c, dev);
    if (!d || !d->stream) {
        g_pw.thread_loop_unlock(c->tl);
        return MA_SUCCESS;
    }
    r = g_pw.stream_set_active(d->stream, false);
    if (r >= 0) (void)g_pw.stream_flush(d->stream, false);
    g_pw.thread_loop_unlock(c->tl);
    return MA_SUCCESS;
}

static ma_result ao_pw_dev_get_info(ma_device *dev, ma_device_type type,
                                    ma_device_info *info)
{
    ao_pw_ctx *c;
    ao_pw_dev *d;
    const ao_pw_sink *s = NULL;
    if (!dev || !dev->pContext || !info) return MA_INVALID_ARGS;
    if (type != ma_device_type_playback) return MA_NO_DEVICE;
    c = (ao_pw_ctx *)dev->pContext->pUserData;
    if (!c) return MA_INVALID_ARGS;
    g_pw.thread_loop_lock(c->tl);
    d = ao_pw_find_dev(c, dev);
    if (d && d->target[0]) s = ao_pw_find_sink(c, d->target);
    if (!s) s = ao_pw_default_sink(c);
    if (s) {
        ao_pw_fill_info(c, s, info);
    } else {
        memset(info, 0, sizeof(*info));
        ao_copy(info->name, sizeof(info->name), "ArchoeraMvsync");
    }
    g_pw.thread_loop_unlock(c->tl);
    return MA_SUCCESS;
}

static ma_result ao_pw_prepare(ma_context_config *config)
{
    if (!config) return 0;
    if (!ao_pw_api_load()) return 0;
    memset(&config->custom, 0, sizeof(config->custom));
    config->custom.onContextInit = ao_pw_ctx_init;
    config->custom.onContextUninit = ao_pw_ctx_uninit;
    config->custom.onContextEnumerateDevices = ao_pw_ctx_enumerate;
    config->custom.onContextGetDeviceInfo = ao_pw_ctx_get_info;
    config->custom.onDeviceInit = ao_pw_dev_init;
    config->custom.onDeviceUninit = ao_pw_dev_uninit;
    config->custom.onDeviceStart = ao_pw_dev_start;
    config->custom.onDeviceStop = ao_pw_dev_stop;
    config->custom.onDeviceRead = NULL;
    config->custom.onDeviceWrite = NULL;
    config->custom.onDeviceDataLoop = NULL;
    config->custom.onDeviceDataLoopWakeup = NULL;
    config->custom.onDeviceGetInfo = ao_pw_dev_get_info;
    return 1;
}

int audio_output_pipewire_compiled(void)
{
    return 1;
}

int audio_output_pipewire_prepare_config(ma_context_config *config)
{
    /* 每次 context 初始化时探测一次；库缺失直接回退其它 backend。 */
    return ao_pw_prepare(config);
}

int audio_output_pipewire_classify(audio_output *io)
{
    int i;
    const ao_pw_pub *p = NULL;
    if (!io || !io->id[0]) return 0;
    pthread_mutex_lock(&g_meta_lock);
    for (i = 0; i < g_meta_n; ++i) {
        if (strcmp(g_meta[i].id, io->id) == 0) {
            p = &g_meta[i];
            break;
        }
    }
    if (!p) {
        pthread_mutex_unlock(&g_meta_lock);
        return 0;
    }
    {
        ao_pw_pub copy = *p;
        pthread_mutex_unlock(&g_meta_lock);
        int low = io->has_native &&
                  (io->sample_rate < 44100u || io->channels < 2u);
        if (copy.is_bt) {
            io->cls = copy.is_hfp ? AUDIO_OUTPUT_CLASS_HFP
                                  : AUDIO_OUTPUT_CLASS_A2DP;
        } else if (copy.is_hdmi) {
            io->cls = AUDIO_OUTPUT_CLASS_HDMI;
        } else if (low) {
            io->cls = AUDIO_OUTPUT_CLASS_LOW;
        } else if (copy.is_usb) {
            io->cls = AUDIO_OUTPUT_CLASS_USB;
        } else if (copy.is_monitor || copy.is_virtual) {
            io->cls = AUDIO_OUTPUT_CLASS_VIRTUAL;
        } else if (copy.is_internal) {
            io->cls = AUDIO_OUTPUT_CLASS_INTERNAL;
        } else {
            io->cls = AUDIO_OUTPUT_CLASS_UNKNOWN;
        }
        if (copy.is_virtual) io->flags |= AUDIO_OUTPUT_F_VIRTUAL;
        if (copy.is_monitor) io->flags |= AUDIO_OUTPUT_F_MONITOR;
        if (!copy.available) {
            io->flags &= ~(uint32_t)AUDIO_OUTPUT_F_AVAILABLE;
            io->flags &= ~(uint32_t)AUDIO_OUTPUT_F_PLUGGED;
        }
        if (copy.is_bt) {
            if (copy.is_hfp)
                snprintf(io->description, sizeof(io->description),
                         "Bluetooth HFP");
            else if (copy.codec[0])
                snprintf(io->description, sizeof(io->description),
                         "Bluetooth A2DP · %s", copy.codec);
            else
                snprintf(io->description, sizeof(io->description),
                         "Bluetooth");
        } else if (copy.is_hdmi) {
            ao_copy(io->description, sizeof(io->description), "HDMI");
        } else if (copy.is_usb) {
            ao_copy(io->description, sizeof(io->description), "USB");
        }
        return 1;
    }
}

#else /* !ERA_HAVE_PIPEWIRE */

int audio_output_pipewire_compiled(void) { return 0; }
int audio_output_pipewire_prepare_config(ma_context_config *config)
{
    (void)config;
    return 0;
}
int audio_output_pipewire_classify(audio_output *io)
{
    (void)io;
    return 0;
}

#endif /* ERA_HAVE_PIPEWIRE */
