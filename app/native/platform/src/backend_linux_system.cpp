// ArchoeraMvsync 平台能力原生桥接
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Linux 后端 · system：系统强调色/深浅色（XDG portal 异步查询）、
//! 桌面通知与文件管理器定位（零子进程）。

#include "backend_linux_internal.h"

#include <dbus/dbus.h>
#include <dlfcn.h>
#include <sys/stat.h>

#include <mutex>
#include <string>

namespace archoera {
ARCHOERA_LINUX_HIDDEN_BEGIN
namespace linux_backend {

// ── 系统提示 ──────────────────────────────────────────────────────
bool notifyViaDbus(const char* title, const char* body) {
    DBusConnection* c = conn();
    if (c == nullptr) return false;
    DBusMessage* msg = dbus_message_new_method_call(
        "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
        "org.freedesktop.Notifications", "Notify");
    DBusMessageIter it, actions, hints;
    dbus_message_iter_init_append(msg, &it);
    const char* app = "ArchoeraMvsync";
    uint32_t replaces = 0;
    const char* icon = "";
    const char* summary = title;
    const char* text = body;
    int32_t timeout = -1;
    dbus_message_iter_append_basic(&it, DBUS_TYPE_STRING, &app);
    dbus_message_iter_append_basic(&it, DBUS_TYPE_UINT32, &replaces);
    dbus_message_iter_append_basic(&it, DBUS_TYPE_STRING, &icon);
    dbus_message_iter_append_basic(&it, DBUS_TYPE_STRING, &summary);
    dbus_message_iter_append_basic(&it, DBUS_TYPE_STRING, &text);
    dbus_message_iter_open_container(&it, DBUS_TYPE_ARRAY, "s", &actions);
    dbus_message_iter_close_container(&it, &actions);
    dbus_message_iter_open_container(&it, DBUS_TYPE_ARRAY, "{sv}", &hints);
    dbus_message_iter_close_container(&it, &hints);
    dbus_message_iter_append_basic(&it, DBUS_TYPE_INT32, &timeout);
    DBusError err;
    dbus_error_init(&err);
    DBusMessage* reply =
        dbus_connection_send_with_reply_and_block(c, msg, 3000, &err);
    dbus_message_unref(msg);
    const bool ok = reply != nullptr;
    if (reply != nullptr) dbus_message_unref(reply);
    dbus_error_free(&err);
    return ok;
}

}  // namespace linux_backend
ARCHOERA_LINUX_HIDDEN_END

using namespace linux_backend;

// 系统主题色（DE accent）：XDG Desktop Portal（跨 DE 标准）：
//   org.freedesktop.portal.Desktop /org/freedesktop/portal/desktop
//   org.freedesktop.portal.Settings.ReadOne("org.freedesktop.appearance","accent-color")
//   → v 内含 (ddd)（sRGB，[0,1]）。
//
// 关键：查询走**异步** DBus（send_with_reply + notify），绝不在 Dart/主线程
// 同步等待——切回应用会重读强调色，同步 send_with_reply_and_block 会阻塞 UI。
// 结果缓存；就绪/变化时发 SYSTEM_ACCENT 事件通知 Dart 重读。
void onAccentReply(DBusPendingCall* pending, void*) {
    DBusMessage* reply = dbus_pending_call_steal_reply(pending);
    if (reply == nullptr) return;
    bool ok = false;
    double rr = 0, gg = 0, bb = 0;
    DBusMessageIter it, var, st;
    if (dbus_message_iter_init(reply, &it) &&
        dbus_message_iter_get_arg_type(&it) == DBUS_TYPE_VARIANT) {
        dbus_message_iter_recurse(&it, &var);
        if (dbus_message_iter_get_arg_type(&var) == DBUS_TYPE_STRUCT) {
            dbus_message_iter_recurse(&var, &st);
            if (dbus_message_iter_get_arg_type(&st) == DBUS_TYPE_DOUBLE) {
                dbus_message_iter_get_basic(&st, &rr);
                dbus_message_iter_next(&st);
                dbus_message_iter_get_basic(&st, &gg);
                dbus_message_iter_next(&st);
                dbus_message_iter_get_basic(&st, &bb);
                ok = true;
            }
        }
    }
    dbus_message_unref(reply);
    if (!ok) return;
    auto toU8 = [](double v) -> int32_t {
        if (v <= 0.0) return 0;
        if (v >= 1.0) return 255;
        return static_cast<int32_t>(v * 255.0 + 0.5);
    };
    const int32_t r8 = toU8(rr), g8 = toU8(gg), b8 = toU8(bb);
    bool changed;
    {
        std::lock_guard<std::mutex> lock(g_accent_mtx);
        changed = !g_accent_valid || g_accent_r != r8 || g_accent_g != g8 ||
                  g_accent_b != b8;
        g_accent_r = r8;
        g_accent_g = g8;
        g_accent_b = b8;
        g_accent_valid = true;
    }
    if (changed) dispatch(makeSystemAccent(r8, g8, b8));
}

// 触发一次异步强调色查询（非阻塞）；结果由 onAccentReply 缓存并发事件。
void requestAccent() {
    DBusConnection* c = conn();
    if (c == nullptr) return;
    DBusMessage* msg = dbus_message_new_method_call(
        "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
        "org.freedesktop.portal.Settings", "ReadOne");
    if (msg == nullptr) return;
    const char* ns = "org.freedesktop.appearance";
    const char* key = "accent-color";
    dbus_message_append_args(msg, DBUS_TYPE_STRING, &ns, DBUS_TYPE_STRING, &key,
                             DBUS_TYPE_INVALID);
    DBusPendingCall* pending = nullptr;
    if (dbus_connection_send_with_reply(c, msg, &pending, 3000) &&
        pending != nullptr) {
        dbus_pending_call_set_notify(pending, onAccentReply, nullptr, nullptr);
        dbus_pending_call_unref(pending);
    }
    dbus_message_unref(msg);
}

// 系统深浅色：解析 portal color-scheme（0=未指定 1=深色 2=浅色）并推送。
void onThemeReply(DBusPendingCall* pending, void*) {
    DBusMessage* reply = dbus_pending_call_steal_reply(pending);
    if (reply == nullptr) return;
    bool ok = false;
    uint32_t v = 0;
    DBusMessageIter it, var;
    if (dbus_message_iter_init(reply, &it) &&
        dbus_message_iter_get_arg_type(&it) == DBUS_TYPE_VARIANT) {
        dbus_message_iter_recurse(&it, &var);
        if (dbus_message_iter_get_arg_type(&var) == DBUS_TYPE_UINT32) {
            dbus_message_iter_get_basic(&var, &v);
            ok = true;
        }
    }
    dbus_message_unref(reply);
    if (!ok) return;
    const bool dark = (v == 1);
    const bool first = !g_theme_valid.exchange(true, std::memory_order_acq_rel);
    const bool changed =
        dark != g_theme_dark.exchange(dark, std::memory_order_acq_rel);
    if (first || changed) dispatch(makeSystemTheme(dark));
}

// 触发一次异步深浅色查询（非阻塞）。
void requestTheme() {
    DBusConnection* c = conn();
    if (c == nullptr) return;
    DBusMessage* msg = dbus_message_new_method_call(
        "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
        "org.freedesktop.portal.Settings", "ReadOne");
    if (msg == nullptr) return;
    const char* ns = "org.freedesktop.appearance";
    const char* key = "color-scheme";
    dbus_message_append_args(msg, DBUS_TYPE_STRING, &ns, DBUS_TYPE_STRING, &key,
                             DBUS_TYPE_INVALID);
    DBusPendingCall* pending = nullptr;
    if (dbus_connection_send_with_reply(c, msg, &pending, 3000) &&
        pending != nullptr) {
        dbus_pending_call_set_notify(pending, onThemeReply, nullptr, nullptr);
        dbus_pending_call_unref(pending);
    }
    dbus_message_unref(msg);
}


ARCHOERA_LINUX_HIDDEN_BEGIN
namespace linux_backend {

bool systemAccentImpl(int32_t* r, int32_t* g, int32_t* b) {
    // 立即返回缓存（不阻塞）；无缓存时触发一次异步查询并返回 false（Dart
    // 回退默认色，待事件到达后重读）。
    int32_t rr, gg, bb;
    bool valid;
    {
        std::lock_guard<std::mutex> lock(g_accent_mtx);
        valid = g_accent_valid;
        rr = g_accent_r;
        gg = g_accent_g;
        bb = g_accent_b;
    }
    if (valid) {
        if (r != nullptr) *r = rr;
        if (g != nullptr) *g = gg;
        if (b != nullptr) *b = bb;
        return true;
    }
    requestAccent();
    return false;
}

int32_t systemAccentSetEventsImpl(bool on) {
    // 只登记标志：连接由泵线程建立（见 pumpLoop），避免主线程同步建连。
    g_accent_events.store(on, std::memory_order_release);
    if (on) {
        // 订阅即推送当前值（泵线程连接就绪后异步查询并发 SYSTEM_ACCENT 事件）。
        g_accent_pending.store(true, std::memory_order_release);
    }
    return OK;
}

int32_t systemThemeSetEventsImpl(bool on) {
    g_theme_events.store(on, std::memory_order_release);
    if (on) {
        // 订阅即推送当前值（泵线程连接就绪后异步查询并发 SYSTEM_THEME 事件）。
        g_theme_pending.store(true, std::memory_order_release);
    }
    return OK;
}

int32_t notifyImpl(const char* title, const char* body) {
    // 仅走 D-Bus org.freedesktop.Notifications（零子进程）。
    return notifyViaDbus(title, body) ? OK : ERR_BACKEND;
}

// ── 文件管理器定位（零子进程：FileManager1 D-Bus + GIO 回退）─────────
namespace {

// GIO（dlopen）：path → file:// URI（含百分号转义）与「用默认应用打开」回退。
struct GioReveal {
    void* handle = nullptr;
    void* (*file_new_for_path)(const char*) = nullptr;
    char* (*file_get_uri)(void*) = nullptr;
    void (*object_unref)(void*) = nullptr;
    void (*gfree)(void*) = nullptr;
    int (*launch_default_for_uri)(const char*, void*, void**) = nullptr;
    void (*error_free)(void*) = nullptr;

    bool ok() const {
        return handle != nullptr && file_new_for_path != nullptr &&
               file_get_uri != nullptr && launch_default_for_uri != nullptr;
    }
};

const GioReveal& gioReveal() {
    static const GioReveal api = [] {
        GioReveal a;
        a.handle = dlopen("libgio-2.0.so.0", RTLD_NOW);
        if (a.handle == nullptr) a.handle = dlopen(nullptr, RTLD_NOW);
        if (a.handle != nullptr) {
            a.file_new_for_path =
                reinterpret_cast<decltype(a.file_new_for_path)>(
                    dlsym(a.handle, "g_file_new_for_path"));
            a.file_get_uri = reinterpret_cast<decltype(a.file_get_uri)>(
                dlsym(a.handle, "g_file_get_uri"));
            a.object_unref = reinterpret_cast<decltype(a.object_unref)>(
                dlsym(a.handle, "g_object_unref"));
            a.gfree = reinterpret_cast<decltype(a.gfree)>(
                dlsym(a.handle, "g_free"));
            a.launch_default_for_uri =
                reinterpret_cast<decltype(a.launch_default_for_uri)>(
                    dlsym(a.handle, "g_app_info_launch_default_for_uri"));
            a.error_free = reinterpret_cast<decltype(a.error_free)>(
                dlsym(a.handle, "g_error_free"));
        }
        return a;
    }();
    return api;
}

std::string pathToUri(const std::string& path) {
    const auto& gio = gioReveal();
    if (!gio.ok()) return std::string();
    void* f = gio.file_new_for_path(path.c_str());
    if (f == nullptr) return std::string();
    char* uri = gio.file_get_uri(f);
    std::string out = uri != nullptr ? uri : std::string();
    if (uri != nullptr && gio.gfree != nullptr) gio.gfree(uri);
    if (gio.object_unref != nullptr) gio.object_unref(f);
    return out;
}

std::string parentDir(const std::string& path) {
    const auto pos = path.find_last_of('/');
    if (pos == std::string::npos) return path;
    if (pos == 0) return std::string("/");
    return path.substr(0, pos);
}

bool gioOpenDir(const std::string& dir) {
    const auto& gio = gioReveal();
    if (!gio.ok()) return false;
    const std::string uri = pathToUri(dir);
    if (uri.empty()) return false;
    void* err = nullptr;
    const int ok = gio.launch_default_for_uri(uri.c_str(), nullptr, &err);
    if (err != nullptr && gio.error_free != nullptr) gio.error_free(err);
    return ok != 0;
}

// org.freedesktop.FileManager1.ShowItems(as uris, s startup_id)
bool fileManagerShowItems(const std::string& uri) {
    DBusError err;
    dbus_error_init(&err);
    DBusConnection* c = dbus_bus_get(DBUS_BUS_SESSION, &err);
    if (c == nullptr) {
        dbus_error_free(&err);
        return false;
    }
    DBusMessage* msg = dbus_message_new_method_call(
        "org.freedesktop.FileManager1", "/org/freedesktop/FileManager1",
        "org.freedesktop.FileManager1", "ShowItems");
    bool ok = false;
    if (msg != nullptr) {
        // ShowItems(as uris, s startup_id)：数组用迭代器构造（append_args 的
        // 数组变参极易写错指针层级，实测会段错误）。
        DBusMessageIter it;
        DBusMessageIter arr;
        dbus_message_iter_init_append(msg, &it);
        const char* u = uri.c_str();
        if (dbus_message_iter_open_container(
                &it, DBUS_TYPE_ARRAY, DBUS_TYPE_STRING_AS_STRING, &arr) &&
            dbus_message_iter_append_basic(&arr, DBUS_TYPE_STRING, &u) &&
            dbus_message_iter_close_container(&it, &arr)) {
            const char* startup = "";
            if (dbus_message_iter_append_basic(&it, DBUS_TYPE_STRING,
                                               &startup)) {
                DBusError e2;
                dbus_error_init(&e2);
                DBusMessage* reply =
                    dbus_connection_send_with_reply_and_block(c, msg, 3000,
                                                              &e2);
                ok = reply != nullptr;
                if (reply != nullptr) dbus_message_unref(reply);
                dbus_error_free(&e2);
            }
        }
        dbus_message_unref(msg);
    }
    dbus_error_free(&err);
    dbus_connection_unref(c);
    return ok;
}

}  // namespace

int32_t revealPathImpl(const char* path) {
    if (path == nullptr || *path == '\0') return ERR_STATE;
    struct stat st;
    if (::stat(path, &st) != 0) return ERR_BACKEND;  // 路径不存在
    const std::string p(path);
    const bool isDir = S_ISDIR(st.st_mode) != 0;
    // 优先 FileManager1 定位（文件会被选中；目录被打开）。
    const std::string uri = pathToUri(p);
    if (!uri.empty() && fileManagerShowItems(uri)) return OK;
    // 回退：GIO 用默认应用打开所在目录（文件）或本目录（目录）。
    const std::string dir = isDir ? p : parentDir(p);
    if (!dir.empty() && gioOpenDir(dir)) return OK;
    return ERR_BACKEND;
}
}  // namespace linux_backend
ARCHOERA_LINUX_HIDDEN_END
}  // namespace archoera
