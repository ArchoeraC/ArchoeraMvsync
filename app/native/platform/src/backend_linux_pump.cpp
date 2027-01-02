// ArchoeraMvsync 平台能力原生桥接
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Linux 后端 · pump：会话结束信号、会话总线连接建立、泵线程与防休眠抑制。

#include "backend_linux_internal.h"

#include <dbus/dbus.h>
#include <signal.h>
#include <unistd.h>

#include <chrono>
#include <cstdio>
#include <cstring>
#include <string>
#include <thread>

namespace archoera {
ARCHOERA_LINUX_HIDDEN_BEGIN
namespace linux_backend {

// 系统会话结束（关机/重启/注销/终端会话结束）。信号来源并不统一：
// - SIGTERM：systemd/logind 终止用户会话、`systemctl poweroff`、`kill`；
// - SIGHUP：会话首进程/终端关闭（注销、关闭启动它的终端）；
// - SIGINT：终端 Ctrl+C（开发/前台运行场景）。
// 三者都意味着「本会话即将消失」，统一按会话结束处理，否则进程会被直接杀掉，
// 播放现场来不及落盘。**休眠/待机/锁屏不投递这些信号**，因此不会误判。
// 信号处理器只允许 async-signal-safe 操作 → 仅置原子位，实际事件由泵线程派发。
bool g_sigterm_installed = false;
constexpr int kSessionEndSignals[] = {SIGTERM, SIGHUP, SIGINT};
constexpr size_t kSessionEndSignalCount =
    sizeof(kSessionEndSignals) / sizeof(kSessionEndSignals[0]);
struct sigaction g_prev_session_end[kSessionEndSignalCount] {};
bool g_session_end_ok[kSessionEndSignalCount] = {};

void onSessionEndSignal(int) {
    g_session_end_requested.store(true, std::memory_order_release);
}

void installSessionEndSignal() {
    if (g_sigterm_installed) return;
    struct sigaction sa {};
    sa.sa_handler = onSessionEndSignal;
    sigemptyset(&sa.sa_mask);
    sa.sa_flags = SA_RESTART;  // 不打断 D-Bus 读等系统调用
    for (size_t i = 0; i < kSessionEndSignalCount; i++) {
        g_session_end_ok[i] =
            ::sigaction(kSessionEndSignals[i], &sa, &g_prev_session_end[i]) == 0;
    }
    // SIGTERM 是主要路径（logind/关机）；其余信号失败（被忽略/受限）不影响它。
    if (g_session_end_ok[0]) g_sigterm_installed = true;
}

void restoreSessionEndSignal() {
    if (!g_sigterm_installed) return;
    for (size_t i = 0; i < kSessionEndSignalCount; i++) {
        if (g_session_end_ok[i]) {
            ::sigaction(kSessionEndSignals[i], &g_prev_session_end[i], nullptr);
            g_session_end_ok[i] = false;
        }
    }
    g_sigterm_installed = false;
}
// ── 连接管理 ──────────────────────────────────────────────────────
void addMatch(DBusConnection* c, const char* rule) {
    DBusError err;
    dbus_error_init(&err);
    dbus_bus_add_match(c, rule, &err);
    dbus_error_free(&err);
}

bool tryRequestName(DBusConnection* c, const char* name) {
    DBusError err;
    dbus_error_init(&err);
    const int rc = dbus_bus_request_name(c, name, DBUS_NAME_FLAG_DO_NOT_QUEUE,
                                         &err);
    dbus_error_free(&err);
    return rc == DBUS_REQUEST_NAME_REPLY_PRIMARY_OWNER ||
           rc == DBUS_REQUEST_NAME_REPLY_ALREADY_OWNER;
}

void pickScreensaver(DBusConnection* c) {
    const struct {
        const char* name;
        const char* path;
    } candidates[] = {{kSsFreedesktop, kSsFreedesktopPath},
                      {kSsGnome, kSsGnomePath}};
    for (const auto& cand : candidates) {
        DBusError err;
        dbus_error_init(&err);
        DBusMessage* msg = dbus_message_new_method_call(
            "org.freedesktop.DBus", "/org/freedesktop/DBus",
            "org.freedesktop.DBus", "GetNameOwner");
        dbus_message_append_args(msg, DBUS_TYPE_STRING, &cand.name,
                                 DBUS_TYPE_INVALID);
        DBusMessage* reply =
            dbus_connection_send_with_reply_and_block(c, msg, 3000, &err);
        dbus_message_unref(msg);
        if (reply != nullptr) {
            std::lock_guard<std::mutex> lock(g_mtx);
            g_ss_service = cand.name;
            g_ss_path = cand.path;
            dbus_message_unref(reply);
            dbus_error_free(&err);
            return;
        }
        dbus_error_free(&err);
    }
}

DBusConnection* ensureConn() {
    {
        std::lock_guard<std::mutex> lock(g_mtx);
        if (g_conn != nullptr) return g_conn;
    }
    DBusError err;
    dbus_error_init(&err);
    DBusConnection* c = dbus_bus_get(DBUS_BUS_SESSION, &err);
    if (c == nullptr) {
        dbus_error_free(&err);
        return nullptr;
    }
    dbus_error_free(&err);
    dbus_connection_set_exit_on_disconnect(c, FALSE);

    if (!tryRequestName(c, "org.mpris.MediaPlayer2.archoera")) {
        char fallback[96];
        std::snprintf(fallback, sizeof(fallback),
                      "org.mpris.MediaPlayer2.archoera.instance%d",
                      static_cast<int>(::getpid()));
        if (tryRequestName(c, fallback)) {
            std::lock_guard<std::mutex> lock(g_mtx);
            g_service = fallback;
        }
    }

    // 协议唤醒：第二个 well-known name（与 MPRIS 名不同，互不冲突），
    // 导出 OpenUri 供次实例转发（见 backend 接口 deepLinkForward）。
    const bool dl_name_ok = tryRequestName(c, kDeepLinkName);
    const dbus_bool_t dl_obj_ok = registerDeepLinkObject(c);
    log(1, "platform", dl_name_ok ? "deeplink name ok"
                                  : "deeplink name busy (another instance)");
    log(1, "platform", dl_obj_ok ? "deeplink object ok"
                                 : "deeplink object register FAILED");

    pickScreensaver(c);
    addMatch(c,
             "type='signal',interface='org.freedesktop.ScreenSaver',member='ActiveChanged'");
    addMatch(c,
             "type='signal',interface='org.gnome.ScreenSaver',member='ActiveChanged'");
    addMatch(c,
             "type='signal',interface='org.freedesktop.login1.Session',member='Lock'");
    addMatch(c,
             "type='signal',interface='org.freedesktop.login1.Session',member='Unlock'");
    addMatch(c,
             "type='signal',interface='org.freedesktop.portal.Settings',member='SettingChanged'");
    addMatch(c,
             "type='signal',interface='org.kde.KGlobalSettings',member='notifyChange'");
    addMatch(c,
             "type='signal',interface='org.archoera.DeepLink',member='Uri'");
    dbus_connection_add_filter(c, filter, nullptr, nullptr);

    {
        std::lock_guard<std::mutex> lock(g_mtx);
        g_conn = c;
    }
    return c;
}

void applyInhibit(DBusConnection* c);

namespace {
// logind is on the system bus. Keep its queue separate from MPRIS and GTK.
class ShutdownWatch {
    DBusConnection* bus = nullptr;
    int delay = -1;

public:
    ShutdownWatch() {
        bus = dbus_bus_get_private(DBUS_BUS_SYSTEM, nullptr);
        if (!bus) return;
        dbus_connection_set_exit_on_disconnect(bus, FALSE);
        DBusError error = DBUS_ERROR_INIT;
        dbus_bus_add_match(bus,
            "type='signal',sender='org.freedesktop.login1',"
            "path='/org/freedesktop/login1',interface='org.freedesktop.login1.Manager',"
            "member='PrepareForShutdown'", &error);
        if (dbus_error_is_set(&error)) {
            dbus_error_free(&error);
            return;
        }
        // A delay lock gives Dart time to persist before the compositor exits.
        // If policy denies it, keep listening for the early notification.
        if (!dbus_connection_can_send_type(bus, DBUS_TYPE_UNIX_FD)) return;
        auto* call = dbus_message_new_method_call("org.freedesktop.login1",
            "/org/freedesktop/login1", "org.freedesktop.login1.Manager", "Inhibit");
        if (!call) return;
        const char *what = "shutdown", *who = "ArchoeraMvsync",
                   *why = "Save playback session", *mode = "delay";
        if (dbus_message_append_args(call, DBUS_TYPE_STRING, &what,
                DBUS_TYPE_STRING, &who, DBUS_TYPE_STRING, &why,
                DBUS_TYPE_STRING, &mode, DBUS_TYPE_INVALID)) {
            auto* reply = dbus_connection_send_with_reply_and_block(bus, call, 1000, nullptr);
            if (reply) {
                dbus_message_get_args(reply, nullptr, DBUS_TYPE_UNIX_FD, &delay,
                                      DBUS_TYPE_INVALID);
                dbus_message_unref(reply);
            }
        }
        dbus_message_unref(call);
    }

    ~ShutdownWatch() {
        if (delay >= 0) ::close(delay);
        if (bus) {
            dbus_connection_close(bus);
            dbus_connection_unref(bus);
        }
    }

    bool requested() {
        if (!bus) return false;
        dbus_connection_read_write(bus, 0);
        bool shutdown = false;
        while (auto* msg = dbus_connection_pop_message(bus)) {
            dbus_bool_t active = FALSE;
            if (!dbus_message_get_destination(msg) &&
                dbus_message_is_signal(msg, "org.freedesktop.login1.Manager", "PrepareForShutdown") &&
                dbus_message_get_args(msg, nullptr, DBUS_TYPE_BOOLEAN, &active, DBUS_TYPE_INVALID)) {
                shutdown = active;
            }
            dbus_message_unref(msg);
        }
        return shutdown;
    }
};
}  // namespace

void pumpLoop() {
    ShutdownWatch shutdown;
    bool ending = false;
    while (g_running.load(std::memory_order_acquire)) {
        // 会话结束（SIGTERM/SIGHUP/SIGINT，见 onSessionEndSignal）：信号处理器
        // 只置位，这里负责派发到 Dart。只发一次，避免重复触发退出流程。
        const bool term = g_session_end_requested.exchange(false, std::memory_order_acq_rel);
        if (!ending && (term || shutdown.requested())) {
            ending = true;
            log(1, "platform",
                term ? "session end signal (TERM/HUP/INT)"
                     : "logind PrepareForShutdown");
            dispatch(makeSessionEnd());
        }
        DBusConnection* c = nullptr;
        {
            std::lock_guard<std::mutex> lock(g_mtx);
            c = g_conn;
        }
        if (c == nullptr) {
            if (g_screen_events.load(std::memory_order_acquire) ||
                g_accent_events.load(std::memory_order_acquire) ||
                g_theme_events.load(std::memory_order_acquire) ||
                g_deeplink_events.load(std::memory_order_acquire) ||
                g_inhibit_pending.load(std::memory_order_acquire) ||
                g_inhibit_on) {
                c = ensureConn();
            }
        }
        if (c != nullptr) {
            // 防休眠注册/释放：阻塞式 DBus 调用只在泵线程执行。
            if (g_inhibit_pending.exchange(false, std::memory_order_acq_rel)) {
                applyInhibit(c);
            }
            // 订阅强调色/深浅色：连接就绪后立即异步推送一次当前值。
            if (g_accent_pending.exchange(false, std::memory_order_acq_rel)) {
                requestAccent();
            }
            if (g_theme_pending.exchange(false, std::memory_order_acq_rel)) {
                requestTheme();
            }
            dbus_connection_read_write_dispatch(c, 50);
        } else {
            std::this_thread::sleep_for(std::chrono::milliseconds(300));
        }
    }
}

// ── 防休眠抑制 ────────────────────────────────────────────────────
DBusMessage* inhibitCall(DBusConnection* c, const char* method,
                         const char* a, const char* b, uint32_t cookie) {
    std::string svc, path;
    {
        std::lock_guard<std::mutex> lock(g_mtx);
        svc = g_ss_service;
        path = g_ss_path;
    }
    DBusMessage* msg = dbus_message_new_method_call(svc.c_str(), path.c_str(),
                                                    svc.c_str(), method);
    if (std::strcmp(method, "Inhibit") == 0) {
        dbus_message_append_args(msg, DBUS_TYPE_STRING, &a, DBUS_TYPE_STRING, &b,
                                 DBUS_TYPE_INVALID);
    } else {
        dbus_message_append_args(msg, DBUS_TYPE_UINT32, &cookie,
                                 DBUS_TYPE_INVALID);
    }
    DBusError err;
    dbus_error_init(&err);
    DBusMessage* reply =
        dbus_connection_send_with_reply_and_block(c, msg, 5000, &err);
    dbus_message_unref(msg);
    dbus_error_free(&err);
    return reply;
}

// 在泵线程按 g_inhibit_want 执行 Inhibit/UnInhibit（阻塞式 DBus 调用）。
void applyInhibit(DBusConnection* c) {
    const bool want = g_inhibit_want.load(std::memory_order_acquire);
    bool on;
    {
        std::lock_guard<std::mutex> lock(g_mtx);
        on = g_inhibit_on;
    }
    if (want == on) return;
    if (want) {
        DBusMessage* reply =
            inhibitCall(c, "Inhibit", "ArchoeraMvsync", "playback", 0);
        if (reply == nullptr) return;
        uint32_t cookie = 0;
        const bool ok = dbus_message_get_args(reply, nullptr, DBUS_TYPE_UINT32,
                                              &cookie, DBUS_TYPE_INVALID);
        dbus_message_unref(reply);
        if (!ok || cookie == 0) return;
        std::lock_guard<std::mutex> lock(g_mtx);
        g_cookie = cookie;
        g_inhibit_on = true;
    } else {
        uint32_t cookie;
        {
            std::lock_guard<std::mutex> lock(g_mtx);
            cookie = g_cookie;
        }
        if (cookie != 0) {
            DBusMessage* reply =
                inhibitCall(c, "UnInhibit", nullptr, nullptr, cookie);
            if (reply != nullptr) dbus_message_unref(reply);
        }
        std::lock_guard<std::mutex> lock(g_mtx);
        g_cookie = 0;
        g_inhibit_on = false;
    }
}

}  // namespace linux_backend
ARCHOERA_LINUX_HIDDEN_END
}  // namespace archoera
