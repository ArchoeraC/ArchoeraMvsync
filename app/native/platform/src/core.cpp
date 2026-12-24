// ArchoeraMvsync 平台能力原生桥接
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#include "core.h"

#include <atomic>
#include <cstdio>
#include <mutex>

namespace archoera {
namespace {

std::mutex g_mutex;
bool g_initialized = false;
AplEventCallback g_callback = nullptr;
void* g_user_data = nullptr;

// 统一日志 sink：宿主注入后由各后端经 log() 调用；原子读写避免与分发竞争。
std::atomic<AplLogFn> g_log_sink{nullptr};

// 原生事件环：dispatch() 入队后仅用回调「唤醒」Dart，Dart 经 pollEvent()
// 取走副本。不能把栈上或单槽 AplEvent 指针交给异步 NativeCallable.listener：
// Dart 稍后读取时槽位可能已被后续事件覆盖，导致媒体键/连接等事件丢失或重复。
constexpr size_t kEventRingCapacity = 256;
AplEvent g_event_ring[kEventRingCapacity]{};
size_t g_event_ring_head = 0;
size_t g_event_ring_count = 0;

// 兼容旧消费方的「最新事件」快照，同时作为回调的唤醒占位指针。
AplEvent g_event_slot{};

}  // namespace

bool isInitialized() {
    std::lock_guard<std::mutex> lock(g_mutex);
    return g_initialized;
}

void setInitialized(bool v) {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_initialized = v;
}

void setEventCallback(AplEventCallback cb, void* user_data) {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_callback = cb;
    g_user_data = user_data;
}

void setLogSink(AplLogFn fn) { g_log_sink.store(fn, std::memory_order_release); }

AplLogFn logSink() { return g_log_sink.load(std::memory_order_acquire); }

void log(int level, const char* tag, const char* message) {
    AplLogFn fn = g_log_sink.load(std::memory_order_acquire);
    if (fn != nullptr) {
        fn(level, tag, message);
        return;
    }
    // 未注入：stderr 兜底（避免静默丢失桥接诊断）。
    std::fprintf(stderr, "[%s] %s\n", tag != nullptr ? tag : "platform",
                 message != nullptr ? message : "");
}

void dispatch(const AplEvent& event) {
    AplEventCallback cb;
    void* user;
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        cb = g_callback;
        user = g_user_data;
        if (cb == nullptr) return;
        if (g_event_ring_count == kEventRingCapacity) {
            // 满：丢最旧事件，保留后续顺序。
            g_event_ring_head = (g_event_ring_head + 1) % kEventRingCapacity;
            --g_event_ring_count;
        }
        const size_t tail =
            (g_event_ring_head + g_event_ring_count) % kEventRingCapacity;
        g_event_ring[tail] = event;
        ++g_event_ring_count;
        g_event_slot = event;
    }
    cb(&g_event_slot, user);
}

bool pollEvent(AplEvent* out) {
    if (out == nullptr) return false;
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_event_ring_count == 0) return false;
    *out = g_event_ring[g_event_ring_head];
    g_event_ring_head = (g_event_ring_head + 1) % kEventRingCapacity;
    --g_event_ring_count;
    return true;
}

AplEvent makeCommand(int32_t command) {
    AplEvent e{};
    e.type = APL_EVENT_MEDIA_COMMAND;
    e.u.command = command;
    return e;
}

AplEvent makeSeek(int64_t rel_ms, int64_t abs_ms) {
    AplEvent e{};
    e.type = APL_EVENT_MEDIA_SEEK;
    e.u.seek.rel_ms = rel_ms;
    e.u.seek.abs_ms = abs_ms;
    return e;
}

AplEvent makeMediaVolume(double volume) {
    AplEvent e{};
    e.type = APL_EVENT_MEDIA_VOLUME;
    e.u.volume = volume;
    return e;
}

AplEvent makeMediaShuffle(bool shuffle) {
    AplEvent e{};
    e.type = APL_EVENT_MEDIA_SHUFFLE;
    e.u.shuffle = shuffle ? 1 : 0;
    return e;
}

AplEvent makeMediaLoop(int32_t loop) {
    AplEvent e{};
    e.type = APL_EVENT_MEDIA_LOOP;
    e.u.loop = loop;
    return e;
}

AplEvent makeScreenState(bool active) {
    AplEvent e{};
    e.type = APL_EVENT_SCREEN_STATE;
    e.u.active = active ? 1 : 0;
    return e;
}

AplEvent makeWindowState(bool minimized, bool focused, bool maximized,
                         bool fullscreen, bool hidden) {
    AplEvent e{};
    e.type = APL_EVENT_WINDOW_STATE;
    e.u.window.minimized = minimized ? 1 : 0;
    e.u.window.focused = focused ? 1 : 0;
    int32_t flags = 0;
    if (minimized) flags |= WINDOW_FLAG_MINIMIZED;
    if (focused) flags |= WINDOW_FLAG_FOCUSED;
    if (maximized) flags |= WINDOW_FLAG_MAXIMIZED;
    if (fullscreen) flags |= WINDOW_FLAG_FULLSCREEN;
    if (hidden) flags |= WINDOW_FLAG_HIDDEN;
    e.u.window.flags = flags;
    return e;
}

AplEvent makeBackendLost(bool lost) {
    AplEvent e{};
    e.type = APL_EVENT_BACKEND_STATE;
    e.u.backend_lost = lost ? 1 : 0;
    return e;
}

AplEvent makeSystemAccent(int32_t r, int32_t g, int32_t b) {
    AplEvent e{};
    e.type = APL_EVENT_SYSTEM_ACCENT;
    e.u.accent.r = r;
    e.u.accent.g = g;
    e.u.accent.b = b;
    return e;
}

AplEvent makeSystemTheme(bool dark) {
    AplEvent e{};
    e.type = APL_EVENT_SYSTEM_THEME;
    e.u.theme.dark = dark ? 1 : 0;
    return e;
}

AplEvent makeDeepLink() {
    AplEvent e{};
    e.type = APL_EVENT_DEEP_LINK;
    e.u.deep_link = 1;
    return e;
}

AplEvent makeTrayClick(int32_t type) {
    AplEvent e{};
    e.type = type;
    e.u.tray = 1;
    return e;
}

AplEvent makeTrayMenuCommand(int32_t id) {
    AplEvent e{};
    e.type = APL_EVENT_TRAY_MENU_COMMAND;
    e.u.tray_command.id = id;
    return e;
}

AplEvent makeSessionEnd() {
    AplEvent e{};
    e.type = APL_EVENT_SESSION_END;
    e.u.session_end = 1;
    return e;
}

AplEvent makeWindowCloseRequest(int32_t reason) {
    AplEvent e{};
    e.type = APL_EVENT_WINDOW_CLOSE_REQUEST;
    e.u.window_close.reason = reason == WINDOW_QUIT ? WINDOW_QUIT : WINDOW_CLOSE;
    return e;
}

}  // namespace archoera
