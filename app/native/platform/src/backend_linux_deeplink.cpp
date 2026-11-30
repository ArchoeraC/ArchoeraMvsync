// ArchoeraMvsync 平台能力原生桥接
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Linux 后端 · deeplink：archoera:// 唤醒（desktop 文件注册、GIO 默认处理、
//! D-Bus OpenUri/信号转发与待取缓冲）。

#include "backend_linux_internal.h"

#include <dbus/dbus.h>
#include <dlfcn.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cstdio>
#include <cstdlib>
#include <mutex>
#include <string>

namespace archoera {
ARCHOERA_LINUX_HIDDEN_BEGIN
namespace linux_backend {

// ── DeepLink / 协议唤醒（per-user desktop + GIO 注册 + D-Bus OpenUri）──

void setPendingDeepLink(const char* uri) {
    if (uri == nullptr || *uri == '\0') return;
    {
        std::lock_guard<std::mutex> lock(g_deeplink_mutex);
        g_deeplink_pending = uri;
    }
    dispatch(makeDeepLink());
}

int32_t deepLinkTakeLinux(AplString* out) {
    if (out == nullptr) return ERR_STATE;
    std::lock_guard<std::mutex> lock(g_deeplink_mutex);
    if (g_deeplink_pending.empty()) {
        out->data = nullptr;
        out->len = 0;
        return 0;
    }
    g_deeplink_take_buf = g_deeplink_pending;
    g_deeplink_pending.clear();
    out->data = g_deeplink_take_buf.c_str();
    out->len = g_deeplink_take_buf.size();
    return 1;
}

DBusHandlerResult deepLinkObjectHandler(DBusConnection* c, DBusMessage* msg,
                                        void*) {
    if (dbus_message_is_method_call(msg, kDeepLinkIface, "OpenUri")) {
        const char* uri = nullptr;
        if (dbus_message_get_args(msg, nullptr, DBUS_TYPE_STRING, &uri,
                                  DBUS_TYPE_INVALID)) {
            setPendingDeepLink(uri);
        }
        DBusMessage* reply = dbus_message_new_method_return(msg);
        dbus_connection_send(c, reply, nullptr);
        dbus_message_unref(reply);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
}

dbus_bool_t registerDeepLinkObject(DBusConnection* c) {
    static const DBusObjectPathVTable vtable = {
        nullptr, deepLinkObjectHandler, nullptr,
        nullptr, nullptr, nullptr};
    return dbus_connection_register_object_path(c, kDeepLinkPath, &vtable,
                                               nullptr);
}

std::string readCmdlineUrl() {
    FILE* f = ::fopen("/proc/self/cmdline", "rb");
    if (f == nullptr) return std::string();
    std::string data;
    char buf[4096];
    size_t r;
    while ((r = std::fread(buf, 1, sizeof(buf), f)) > 0) data.append(buf, r);
    std::fclose(f);
    size_t start = 0;
    while (start < data.size()) {
        size_t end = data.find('\0', start);
        if (end == std::string::npos) end = data.size();
        const std::string arg = data.substr(start, end - start);
        if (arg.rfind("archoera://", 0) == 0) return arg;
        start = end + 1;
    }
    return std::string();
}

std::string desktopFilePath() {
    const char* home = std::getenv("HOME");
    if (home == nullptr || *home == '\0') return std::string();
    // 只用固定文件名（历史兼容）；当前 ABI 仅注册 archoera:// 一个方案。
    return std::string(home) + "/.local/share/applications/archoera_mvsync.desktop";
}

// scheme 会写进 .desktop 的 MimeType（外部输入）：只允许小写字母 / 数字 / 连字符。
bool isValidScheme(const char* scheme) {
    if (scheme == nullptr || *scheme == '\0') return false;
    for (const char* p = scheme; *p != '\0'; ++p) {
        const char c = *p;
        if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
              c == '-')) {
            return false;
        }
    }
    return true;
}


int32_t protocolRegisterImpl(const char* scheme) {
    if (!isValidScheme(scheme)) return ERR_STATE;
    const std::string path = desktopFilePath();
    if (path.empty()) return ERR_BACKEND;
    char exe[4096] = {0};
    const ssize_t n = ::readlink("/proc/self/exe", exe, sizeof(exe) - 1);
    if (n <= 0) return ERR_BACKEND;
    exe[n] = '\0';
    const size_t slash = path.find_last_of('/');
    if (slash != std::string::npos) {
        const std::string dir = path.substr(0, slash);
        // 只建最后一级；父目录（~/.local/share/applications）通常已存在。
        ::mkdir(dir.c_str(), 0700);
    }
    FILE* f = ::fopen(path.c_str(), "w");
    if (f == nullptr) return ERR_BACKEND;
    std::fprintf(f,
                 "[Desktop Entry]\n"
                 "Type=Application\n"
                 "Name=ArchoeraMvsync\n"
                 "Exec=\"%s\" %%U\n"
                 "Terminal=false\n"
                 "NoDisplay=true\n"
                 "MimeType=x-scheme-handler/%s;\n",
                 exe, scheme);
    std::fclose(f);
    // GIO 注册默认处理（best-effort，无 GIO 时仅写 desktop 文件）。
    void* gio = dlopen("libgio-2.0.so.0", RTLD_NOW);
    if (gio != nullptr) {
        auto new_from_file = reinterpret_cast<void* (*)(const char*)>(
            dlsym(gio, "g_desktop_app_info_new_from_filename"));
        auto set_default =
            reinterpret_cast<int (*)(void*, const char*, void*)>(
                dlsym(gio, "g_app_info_set_as_default_for_type"));
        if (new_from_file != nullptr && set_default != nullptr) {
            void* info = new_from_file(path.c_str());
            if (info != nullptr) {
                const std::string ct = std::string("x-scheme-handler/") + scheme;
                set_default(info, ct.c_str(), nullptr);
            }
        }
    }
    return OK;
}

int32_t protocolUnregisterImpl(const char* scheme) {
    if (!isValidScheme(scheme)) return ERR_STATE;
    const std::string path = desktopFilePath();
    if (!path.empty()) ::unlink(path.c_str());
    return OK;
}

int32_t deepLinkTakeImpl(AplString* out) { return deepLinkTakeLinux(out); }

int32_t deepLinkForwardImpl() {
    const std::string url = readCmdlineUrl();
    if (url.empty()) return 0;
    // 纯单向：广播信号后立即返回，不等首实例回复、不重试等待。
    DBusError err;
    dbus_error_init(&err);
    DBusConnection* c = dbus_bus_get(DBUS_BUS_SESSION, &err);
    if (c == nullptr) {
        dbus_error_free(&err);
        return ERR_BACKEND;
    }
    DBusMessage* msg = dbus_message_new_signal(
        kDeepLinkPath, "org.archoera.DeepLink", "Uri");
    if (msg == nullptr) {
        dbus_connection_unref(c);
        return ERR_BACKEND;
    }
    const char* u = url.c_str();
    dbus_message_append_args(msg, DBUS_TYPE_STRING, &u, DBUS_TYPE_INVALID);
    dbus_uint32_t serial = 0;
    const bool queued = dbus_connection_send(c, msg, &serial) != 0;
    dbus_message_unref(msg);
    if (queued) dbus_connection_flush(c);
    dbus_connection_unref(c);
    return queued ? 1 : ERR_BACKEND;
}
}  // namespace linux_backend
ARCHOERA_LINUX_HIDDEN_END
}  // namespace archoera
