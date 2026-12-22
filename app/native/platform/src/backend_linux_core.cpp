// ArchoeraMvsync 平台能力原生桥接
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Linux 后端 · core：MPRIS 常量与状态、D-Bus 属性读写、回复助手、方法分发
//! 与信号过滤；全局状态实例由 backend_linux_internal.h 统一持有。

#include "backend_linux_internal.h"

#include <dbus/dbus.h>

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

namespace archoera {
ARCHOERA_LINUX_HIDDEN_BEGIN
namespace linux_backend {

// ── 全局状态定义（声明见 backend_linux_internal.h，全库单一实例）─────
std::mutex g_mtx;
DBusConnection* g_conn = nullptr;
std::atomic<bool> g_running{false};
// 堆指针：即使宿主未调 apl_shutdown 就退出，也不触发静态 std::thread 析构的
// std::terminate（仅泄漏，不崩）。
std::thread* g_pump = nullptr;

std::string g_service = "org.mpris.MediaPlayer2.archoera";
std::string g_ss_service = kSsFreedesktop;
std::string g_ss_path = kSsFreedesktopPath;

int g_state = 0;  // 0=stopped 1=playing 2=paused
int g_loop = 0;   // 0=off(None) 1=one(Track) 2=list(Playlist)
bool g_shuffle = false;
double g_volume = 1.0;
int64_t g_position_ms = 0;
int64_t g_position_base = 0;
double g_rate = 1.0;

uint32_t g_track_serial = 0;
std::string g_title, g_artist, g_album, g_art;
int64_t g_duration_ms = -1;

uint32_t g_cookie = 0;
bool g_inhibit_on = false;

std::atomic<bool> g_inhibit_want{false};
std::atomic<bool> g_inhibit_pending{false};

std::atomic<bool> g_screen_events{false};
std::atomic<bool> g_accent_events{false};
std::atomic<bool> g_accent_pending{false};

std::atomic<bool> g_theme_events{false};
std::atomic<bool> g_theme_pending{false};
std::atomic<bool> g_theme_dark{false};
std::atomic<bool> g_theme_valid{false};

std::atomic<bool> g_deeplink_events{false};

std::atomic<bool> g_session_end_requested{false};

std::mutex g_accent_mtx;
int32_t g_accent_r = 0, g_accent_g = 0, g_accent_b = 0;
bool g_accent_valid = false;

std::mutex g_deeplink_mutex;
std::string g_deeplink_pending;   // UTF-8；单条待取
std::string g_deeplink_take_buf;  // take 返回缓冲

int64_t nowMs() {
    using namespace std::chrono;
    return duration_cast<milliseconds>(steady_clock::now().time_since_epoch())
        .count();
}

// ── 小工具 ────────────────────────────────────────────────────────
DBusConnection* conn() {
    std::lock_guard<std::mutex> lock(g_mtx);
    return g_conn;
}

void appendSvString(DBusMessageIter* arr, const char* key, const char* value) {
    DBusMessageIter entry, var;
    dbus_message_iter_open_container(arr, DBUS_TYPE_DICT_ENTRY, nullptr, &entry);
    dbus_message_iter_append_basic(&entry, DBUS_TYPE_STRING, &key);
    dbus_message_iter_open_container(&entry, DBUS_TYPE_VARIANT, "s", &var);
    dbus_message_iter_append_basic(&var, DBUS_TYPE_STRING, &value);
    dbus_message_iter_close_container(&entry, &var);
    dbus_message_iter_close_container(arr, &entry);
}

void appendSvBool(DBusMessageIter* arr, const char* key, dbus_bool_t value) {
    DBusMessageIter entry, var;
    dbus_message_iter_open_container(arr, DBUS_TYPE_DICT_ENTRY, nullptr, &entry);
    dbus_message_iter_append_basic(&entry, DBUS_TYPE_STRING, &key);
    dbus_message_iter_open_container(&entry, DBUS_TYPE_VARIANT, "b", &var);
    dbus_message_iter_append_basic(&var, DBUS_TYPE_BOOLEAN, &value);
    dbus_message_iter_close_container(&entry, &var);
    dbus_message_iter_close_container(arr, &entry);
}

void appendSvDouble(DBusMessageIter* arr, const char* key, double value) {
    DBusMessageIter entry, var;
    dbus_message_iter_open_container(arr, DBUS_TYPE_DICT_ENTRY, nullptr, &entry);
    dbus_message_iter_append_basic(&entry, DBUS_TYPE_STRING, &key);
    dbus_message_iter_open_container(&entry, DBUS_TYPE_VARIANT, "d", &var);
    dbus_message_iter_append_basic(&var, DBUS_TYPE_DOUBLE, &value);
    dbus_message_iter_close_container(&entry, &var);
    dbus_message_iter_close_container(arr, &entry);
}

void appendSvInt64(DBusMessageIter* arr, const char* key, int64_t value) {
    DBusMessageIter entry, var;
    dbus_message_iter_open_container(arr, DBUS_TYPE_DICT_ENTRY, nullptr, &entry);
    dbus_message_iter_append_basic(&entry, DBUS_TYPE_STRING, &key);
    dbus_message_iter_open_container(&entry, DBUS_TYPE_VARIANT, "x", &var);
    dbus_message_iter_append_basic(&var, DBUS_TYPE_INT64, &value);
    dbus_message_iter_close_container(&entry, &var);
    dbus_message_iter_close_container(arr, &entry);
}

int64_t currentPositionMs() {
    std::lock_guard<std::mutex> lock(g_mtx);
    if (g_state == 1) return g_position_ms + (nowMs() - g_position_base);
    return g_position_ms;
}

// ── 属性读写 ──────────────────────────────────────────────────────
const char* propSignature(const char* iface, const char* name) {
    if (std::strcmp(iface, kIfaceRoot) == 0) {
        if (std::strcmp(name, "CanQuit") == 0 ||
            std::strcmp(name, "CanRaise") == 0 ||
            std::strcmp(name, "HasTrackList") == 0) {
            return "b";
        }
        if (std::strcmp(name, "Identity") == 0 ||
            std::strcmp(name, "DesktopEntry") == 0) {
            return "s";
        }
        if (std::strcmp(name, "SupportedUriSchemes") == 0 ||
            std::strcmp(name, "SupportedMimeTypes") == 0) {
            return "as";
        }
        return nullptr;
    }
    if (std::strcmp(iface, kIfacePlayer) == 0) {
        if (std::strcmp(name, "PlaybackStatus") == 0 ||
            std::strcmp(name, "LoopStatus") == 0) {
            return "s";
        }
        if (std::strcmp(name, "Rate") == 0 || std::strcmp(name, "Volume") == 0 ||
            std::strcmp(name, "MinimumRate") == 0 ||
            std::strcmp(name, "MaximumRate") == 0) {
            return "d";
        }
        if (std::strcmp(name, "Shuffle") == 0 ||
            std::strcmp(name, "CanGoNext") == 0 ||
            std::strcmp(name, "CanGoPrevious") == 0 ||
            std::strcmp(name, "CanPlay") == 0 ||
            std::strcmp(name, "CanPause") == 0 ||
            std::strcmp(name, "CanSeek") == 0 ||
            std::strcmp(name, "CanControl") == 0) {
            return "b";
        }
        if (std::strcmp(name, "Metadata") == 0) return "a{sv}";
        if (std::strcmp(name, "Position") == 0) return "x";
        return nullptr;
    }
    return nullptr;
}

// 写属性值到 iter（不含外层 variant 包装）。
void writePropValue(DBusMessageIter* it, const char* iface, const char* name) {
    if (std::strcmp(iface, kIfaceRoot) == 0) {
        if (std::strcmp(name, "CanQuit") == 0) {
            dbus_bool_t v = FALSE;
            dbus_message_iter_append_basic(it, DBUS_TYPE_BOOLEAN, &v);
        } else if (std::strcmp(name, "CanRaise") == 0) {
            dbus_bool_t v = TRUE;
            dbus_message_iter_append_basic(it, DBUS_TYPE_BOOLEAN, &v);
        } else if (std::strcmp(name, "HasTrackList") == 0) {
            dbus_bool_t v = FALSE;
            dbus_message_iter_append_basic(it, DBUS_TYPE_BOOLEAN, &v);
        } else if (std::strcmp(name, "Identity") == 0) {
            const char* v = "ArchoeraMvsync";
            dbus_message_iter_append_basic(it, DBUS_TYPE_STRING, &v);
        } else if (std::strcmp(name, "DesktopEntry") == 0) {
            const char* v = "awa.archoera.betastudio2.archoera_mvsync";
            dbus_message_iter_append_basic(it, DBUS_TYPE_STRING, &v);
        } else {
            DBusMessageIter arr;
            dbus_message_iter_open_container(it, DBUS_TYPE_ARRAY, "s", &arr);
            dbus_message_iter_close_container(it, &arr);
        }
        return;
    }
    // Player
    if (std::strcmp(name, "PlaybackStatus") == 0) {
        const char* v = "Stopped";
        {
            std::lock_guard<std::mutex> lock(g_mtx);
            v = g_state == 1 ? "Playing" : (g_state == 2 ? "Paused" : "Stopped");
        }
        dbus_message_iter_append_basic(it, DBUS_TYPE_STRING, &v);
    } else if (std::strcmp(name, "LoopStatus") == 0) {
        int loop;
        {
            std::lock_guard<std::mutex> lock(g_mtx);
            loop = g_loop;
        }
        const char* v = loop == 1 ? "Track"
                        : loop == 2 ? "Playlist"
                                    : "None";
        dbus_message_iter_append_basic(it, DBUS_TYPE_STRING, &v);
    } else if (std::strcmp(name, "Rate") == 0 ||
               std::strcmp(name, "MinimumRate") == 0 ||
               std::strcmp(name, "MaximumRate") == 0) {
        double v = 1.0;
        dbus_message_iter_append_basic(it, DBUS_TYPE_DOUBLE, &v);
    } else if (std::strcmp(name, "Shuffle") == 0) {
        dbus_bool_t v;
        {
            std::lock_guard<std::mutex> lock(g_mtx);
            v = g_shuffle ? TRUE : FALSE;
        }
        dbus_message_iter_append_basic(it, DBUS_TYPE_BOOLEAN, &v);
    } else if (std::strcmp(name, "Volume") == 0) {
        double v;
        {
            std::lock_guard<std::mutex> lock(g_mtx);
            v = g_volume;
        }
        dbus_message_iter_append_basic(it, DBUS_TYPE_DOUBLE, &v);
    } else if (std::strcmp(name, "Position") == 0) {
        int64_t v = currentPositionMs() * 1000;
        dbus_message_iter_append_basic(it, DBUS_TYPE_INT64, &v);
    } else if (std::strcmp(name, "Metadata") == 0) {
        std::string title, artist, album, art;
        int64_t dur;
        uint32_t serial;
        {
            std::lock_guard<std::mutex> lock(g_mtx);
            title = g_title;
            artist = g_artist;
            album = g_album;
            art = g_art;
            dur = g_duration_ms;
            serial = g_track_serial;
        }
        char trackid[64];
        std::snprintf(trackid, sizeof(trackid),
                      "/org/mpris/MediaPlayer2/Track/%u", serial);
        DBusMessageIter arr;
        dbus_message_iter_open_container(it, DBUS_TYPE_ARRAY, "{sv}", &arr);
        const char* tid = trackid;
        {
            DBusMessageIter entry, var;
            dbus_message_iter_open_container(&arr, DBUS_TYPE_DICT_ENTRY, nullptr,
                                             &entry);
            const char* k = "mpris:trackid";
            dbus_message_iter_append_basic(&entry, DBUS_TYPE_STRING, &k);
            dbus_message_iter_open_container(&entry, DBUS_TYPE_VARIANT, "o", &var);
            dbus_message_iter_append_basic(&var, DBUS_TYPE_OBJECT_PATH, &tid);
            dbus_message_iter_close_container(&entry, &var);
            dbus_message_iter_close_container(&arr, &entry);
        }
        if (dur > 0) appendSvInt64(&arr, "mpris:length", dur * 1000);
        if (!title.empty()) appendSvString(&arr, "xesam:title", title.c_str());
        if (!artist.empty()) {
            DBusMessageIter entry, var, list;
            dbus_message_iter_open_container(&arr, DBUS_TYPE_DICT_ENTRY, nullptr,
                                             &entry);
            const char* k = "xesam:artist";
            dbus_message_iter_append_basic(&entry, DBUS_TYPE_STRING, &k);
            dbus_message_iter_open_container(&entry, DBUS_TYPE_VARIANT, "as",
                                             &var);
            dbus_message_iter_open_container(&var, DBUS_TYPE_ARRAY, "s", &list);
            const char* a = artist.c_str();
            dbus_message_iter_append_basic(&list, DBUS_TYPE_STRING, &a);
            dbus_message_iter_close_container(&var, &list);
            dbus_message_iter_close_container(&entry, &var);
            dbus_message_iter_close_container(&arr, &entry);
        }
        if (!album.empty()) appendSvString(&arr, "xesam:album", album.c_str());
        if (!art.empty()) appendSvString(&arr, "mpris:artUrl", art.c_str());
        dbus_message_iter_close_container(it, &arr);
    } else {
        // Can*：首期恒真
        dbus_bool_t v = TRUE;
        dbus_message_iter_append_basic(it, DBUS_TYPE_BOOLEAN, &v);
    }
}

const char* const kPlayerProps[] = {
    "PlaybackStatus", "LoopStatus", "Rate",  "Shuffle", "Metadata",
    "Volume",         "Position",   "MinimumRate", "MaximumRate",
    "CanGoNext",      "CanGoPrevious", "CanPlay", "CanPause", "CanSeek",
    "CanControl"};
const char* const kRootProps[] = {
    "CanQuit",      "CanRaise",           "HasTrackList",
    "Identity",     "DesktopEntry",       "SupportedUriSchemes",
    "SupportedMimeTypes"};

// ── 回复助手 ──────────────────────────────────────────────────────
void send(DBusConnection* c, DBusMessage* reply) {
    if (reply == nullptr) return;
    // 只入队，不在此处 flush：dbus_connection_flush 会同步等待 socket 可写，
    // 在 Dart/主线程上调用会阻塞 UI（播放时推送 MPRIS PropertiesChanged 即触发
    // 「应用未响应」）。泵线程的 dbus_connection_read_write_dispatch 会持续把
    // 发送队列写出，无需调用方阻塞 flush。
    dbus_connection_send(c, reply, nullptr);
    dbus_message_unref(reply);
}

void replyEmpty(DBusConnection* c, DBusMessage* msg) {
    send(c, dbus_message_new_method_return(msg));
}

void replyError(DBusConnection* c, DBusMessage* msg, const char* name,
                const char* text) {
    send(c, dbus_message_new_error(msg, name, text));
}

void replyString(DBusConnection* c, DBusMessage* msg, const char* s) {
    DBusMessage* reply = dbus_message_new_method_return(msg);
    dbus_message_append_args(reply, DBUS_TYPE_STRING, &s, DBUS_TYPE_INVALID);
    send(c, reply);
}

// ── Properties ────────────────────────────────────────────────────
void propGet(DBusConnection* c, DBusMessage* msg) {
    DBusError err;
    dbus_error_init(&err);
    const char* iface = nullptr;
    const char* name = nullptr;
    if (!dbus_message_get_args(msg, &err, DBUS_TYPE_STRING, &iface,
                               DBUS_TYPE_STRING, &name, DBUS_TYPE_INVALID)) {
        dbus_error_free(&err);
        return replyError(c, msg, DBUS_ERROR_INVALID_ARGS, "Get");
    }
    const char* sig = propSignature(iface, name);
    if (sig == nullptr) {
        return replyError(c, msg, "org.freedesktop.DBus.Error.UnknownProperty",
                          name);
    }
    DBusMessage* reply = dbus_message_new_method_return(msg);
    DBusMessageIter it, var;
    dbus_message_iter_init_append(reply, &it);
    dbus_message_iter_open_container(&it, DBUS_TYPE_VARIANT, sig, &var);
    writePropValue(&var, iface, name);
    dbus_message_iter_close_container(&it, &var);
    send(c, reply);
}

void propGetAll(DBusConnection* c, DBusMessage* msg) {
    DBusError err;
    dbus_error_init(&err);
    const char* iface = nullptr;
    if (!dbus_message_get_args(msg, &err, DBUS_TYPE_STRING, &iface,
                               DBUS_TYPE_INVALID)) {
        dbus_error_free(&err);
        return replyError(c, msg, DBUS_ERROR_INVALID_ARGS, "GetAll");
    }
    const char* const* names = nullptr;
    size_t count = 0;
    if (std::strcmp(iface, kIfacePlayer) == 0) {
        names = kPlayerProps;
        count = sizeof(kPlayerProps) / sizeof(kPlayerProps[0]);
    } else if (std::strcmp(iface, kIfaceRoot) == 0) {
        names = kRootProps;
        count = sizeof(kRootProps) / sizeof(kRootProps[0]);
    } else {
        return replyError(c, msg, DBUS_ERROR_UNKNOWN_INTERFACE, iface);
    }
    DBusMessage* reply = dbus_message_new_method_return(msg);
    DBusMessageIter it, arr;
    dbus_message_iter_init_append(reply, &it);
    dbus_message_iter_open_container(&it, DBUS_TYPE_ARRAY, "{sv}", &arr);
    for (size_t i = 0; i < count; i++) {
        const char* sig = propSignature(iface, names[i]);
        if (sig == nullptr) continue;
        DBusMessageIter entry, var;
        dbus_message_iter_open_container(&arr, DBUS_TYPE_DICT_ENTRY, nullptr,
                                         &entry);
        dbus_message_iter_append_basic(&entry, DBUS_TYPE_STRING, &names[i]);
        dbus_message_iter_open_container(&entry, DBUS_TYPE_VARIANT, sig, &var);
        writePropValue(&var, iface, names[i]);
        dbus_message_iter_close_container(&entry, &var);
        dbus_message_iter_close_container(&arr, &entry);
    }
    dbus_message_iter_close_container(&it, &arr);
    send(c, reply);
}

void propSet(DBusConnection* c, DBusMessage* msg) {
    DBusMessageIter it;
    if (!dbus_message_iter_init(msg, &it)) {
        return replyError(c, msg, DBUS_ERROR_INVALID_ARGS, "Set");
    }
    // org.freedesktop.DBus.Properties.Set(ssv)：接口名、属性名、变体值。
    if (dbus_message_iter_get_arg_type(&it) != DBUS_TYPE_STRING) {
        return replyError(c, msg, DBUS_ERROR_INVALID_ARGS, "Set");
    }
    const char* iface = nullptr;
    dbus_message_iter_get_basic(&it, &iface);
    dbus_message_iter_next(&it);
    if (dbus_message_iter_get_arg_type(&it) != DBUS_TYPE_STRING) {
        return replyError(c, msg, DBUS_ERROR_INVALID_ARGS, "Set");
    }
    const char* name = nullptr;
    dbus_message_iter_get_basic(&it, &name);
    dbus_message_iter_next(&it);
    if (dbus_message_iter_get_arg_type(&it) != DBUS_TYPE_VARIANT) {
        return replyError(c, msg, DBUS_ERROR_INVALID_ARGS, "Set");
    }
    DBusMessageIter var;
    dbus_message_iter_recurse(&it, &var);
    const int type = dbus_message_iter_get_arg_type(&var);
    if (iface == nullptr || std::strcmp(iface, kIfacePlayer) != 0) {
        return replyError(c, msg, DBUS_ERROR_UNKNOWN_INTERFACE,
                          iface != nullptr ? iface : "");
    }
    if (name == nullptr) {
        return replyError(c, msg, DBUS_ERROR_INVALID_ARGS, "Set");
    }
    bool value_changed = false;
    bool read_only = false;
    bool invalid_value = false;
    AplEvent event{};
    bool has_event = false;
    {
        std::lock_guard<std::mutex> lock(g_mtx);
        if (std::strcmp(name, "Volume") == 0) {
            if (type != DBUS_TYPE_DOUBLE) {
                invalid_value = true;
            } else {
                double v = 0;
                dbus_message_iter_get_basic(&var, &v);
                if (!std::isfinite(v)) {
                    invalid_value = true;
                } else {
                    if (v < 0.0) v = 0.0;
                    if (v > 1.0) v = 1.0;
                    if (g_volume != v) {
                        g_volume = v;
                        value_changed = true;
                    }
                    event = makeMediaVolume(g_volume);
                    has_event = true;
                }
            }
        } else if (std::strcmp(name, "LoopStatus") == 0) {
            if (type != DBUS_TYPE_STRING) {
                invalid_value = true;
            } else {
                const char* v = nullptr;
                dbus_message_iter_get_basic(&var, &v);
                int loop = -1;
                if (v != nullptr && std::strcmp(v, "Track") == 0) {
                    loop = 1;
                } else if (v != nullptr && std::strcmp(v, "Playlist") == 0) {
                    loop = 2;
                } else if (v != nullptr && std::strcmp(v, "None") == 0) {
                    loop = 0;
                }
                if (loop < 0) {
                    invalid_value = true;
                } else {
                    if (g_loop != loop) {
                        g_loop = loop;
                        value_changed = true;
                    }
                    event = makeMediaLoop(g_loop);
                    has_event = true;
                }
            }
        } else if (std::strcmp(name, "Shuffle") == 0) {
            if (type != DBUS_TYPE_BOOLEAN) {
                invalid_value = true;
            } else {
                dbus_bool_t v = FALSE;
                dbus_message_iter_get_basic(&var, &v);
                const bool on = v != FALSE;
                if (g_shuffle != on) {
                    g_shuffle = on;
                    value_changed = true;
                }
                event = makeMediaShuffle(g_shuffle);
                has_event = true;
            }
        } else {
            read_only = true;
        }
    }
    if (invalid_value) {
        return replyError(c, msg, DBUS_ERROR_INVALID_ARGS, name);
    }
    if (read_only) {
        return replyError(c, msg, DBUS_ERROR_PROPERTY_READ_ONLY, name);
    }
    if (value_changed) emitChanged(c, {name});
    replyEmpty(c, msg);
    if (has_event) dispatch(event);
}

// ── PropertiesChanged 推送 ────────────────────────────────────────
void emitChanged(DBusConnection* c,
                 const std::vector<const char*>& changed) {
    if (c == nullptr) return;
    DBusMessage* sig = dbus_message_new_signal(kObjectPath, kIfaceProps,
                                               "PropertiesChanged");
    DBusMessageIter it, arr, invalid;
    dbus_message_iter_init_append(sig, &it);
    const char* iface = kIfacePlayer;
    dbus_message_iter_append_basic(&it, DBUS_TYPE_STRING, &iface);
    dbus_message_iter_open_container(&it, DBUS_TYPE_ARRAY, "{sv}", &arr);
    for (const char* name : changed) {
        const char* psig = propSignature(kIfacePlayer, name);
        if (psig == nullptr) continue;
        DBusMessageIter entry, var;
        dbus_message_iter_open_container(&arr, DBUS_TYPE_DICT_ENTRY, nullptr,
                                         &entry);
        dbus_message_iter_append_basic(&entry, DBUS_TYPE_STRING, &name);
        dbus_message_iter_open_container(&entry, DBUS_TYPE_VARIANT, psig, &var);
        writePropValue(&var, kIfacePlayer, name);
        dbus_message_iter_close_container(&entry, &var);
        dbus_message_iter_close_container(&arr, &entry);
    }
    dbus_message_iter_close_container(&it, &arr);
    dbus_message_iter_open_container(&it, DBUS_TYPE_ARRAY, "s", &invalid);
    dbus_message_iter_close_container(&it, &invalid);
    send(c, sig);
}

// ── MPRIS 方法分发 ────────────────────────────────────────────────
void playerCommand(DBusConnection* c, DBusMessage* msg, int32_t command) {
    dispatch(makeCommand(command));
    replyEmpty(c, msg);
}

void emitSeeked(DBusConnection* c, int64_t position_us) {
    if (c == nullptr) return;
    DBusMessage* sig = dbus_message_new_signal(kObjectPath, kIfacePlayer,
                                               "Seeked");
    if (sig == nullptr) return;
    dbus_message_append_args(sig, DBUS_TYPE_INT64, &position_us,
                             DBUS_TYPE_INVALID);
    send(c, sig);
}

void applySeekTarget(int64_t target_ms) {
    if (target_ms < 0) target_ms = 0;
    std::lock_guard<std::mutex> lock(g_mtx);
    g_position_ms = target_ms;
    g_position_base = nowMs();
}

void handleMethodCall(DBusConnection* c, DBusMessage* msg) {
    const char* path = dbus_message_get_path(msg);
    if (path == nullptr || std::strcmp(path, kObjectPath) != 0) {
        return replyError(c, msg, DBUS_ERROR_UNKNOWN_OBJECT,
                          path != nullptr ? path : "");
    }
    const char* iface = dbus_message_get_interface(msg);
    const char* member = dbus_message_get_member(msg);
    if (iface == nullptr || member == nullptr) {
        return replyError(c, msg, DBUS_ERROR_UNKNOWN_METHOD, "");
    }
    if (std::strcmp(iface, kIfaceProps) == 0) {
        if (std::strcmp(member, "Get") == 0) return propGet(c, msg);
        if (std::strcmp(member, "GetAll") == 0) return propGetAll(c, msg);
        if (std::strcmp(member, "Set") == 0) return propSet(c, msg);
        return replyError(c, msg, DBUS_ERROR_UNKNOWN_METHOD, member);
    }
    if (std::strcmp(iface, kIfaceIntrospect) == 0) {
        return replyString(c, msg, kIntrospectXml);
    }
    if (std::strcmp(iface, kIfaceRoot) == 0) {
        if (std::strcmp(member, "Raise") == 0) return replyEmpty(c, msg);
        if (std::strcmp(member, "Quit") == 0) {
            dispatch(makeCommand(CMD_STOP));
            return replyEmpty(c, msg);
        }
        return replyError(c, msg, DBUS_ERROR_UNKNOWN_METHOD, member);
    }
    if (std::strcmp(iface, kIfacePlayer) == 0) {
        if (std::strcmp(member, "Play") == 0) return playerCommand(c, msg, CMD_PLAY);
        if (std::strcmp(member, "Pause") == 0) return playerCommand(c, msg, CMD_PAUSE);
        if (std::strcmp(member, "PlayPause") == 0) return playerCommand(c, msg, CMD_TOGGLE);
        if (std::strcmp(member, "Stop") == 0) return playerCommand(c, msg, CMD_STOP);
        if (std::strcmp(member, "Next") == 0) return playerCommand(c, msg, CMD_NEXT);
        if (std::strcmp(member, "Previous") == 0) return playerCommand(c, msg, CMD_PREV);
        if (std::strcmp(member, "Seek") == 0) {
            DBusError err;
            dbus_error_init(&err);
            int64_t offset = 0;
            if (dbus_message_get_args(msg, &err, DBUS_TYPE_INT64, &offset,
                                      DBUS_TYPE_INVALID)) {
                const int64_t rel_ms = offset / 1000;
                const int64_t target_ms = currentPositionMs() + rel_ms;
                applySeekTarget(target_ms);
                dispatch(makeSeek(rel_ms, 0));
                emitSeeked(c, (target_ms < 0 ? 0 : target_ms) * 1000);
            }
            dbus_error_free(&err);
            return replyEmpty(c, msg);
        }
        if (std::strcmp(member, "SetPosition") == 0) {
            DBusMessageIter it;
            if (dbus_message_iter_init(msg, &it)) {
                dbus_message_iter_next(&it);  // 跳过 trackid
                if (dbus_message_iter_get_arg_type(&it) == DBUS_TYPE_INT64) {
                    int64_t pos = 0;
                    dbus_message_iter_get_basic(&it, &pos);
                    const int64_t target_ms = pos / 1000;
                    applySeekTarget(target_ms);
                    dispatch(makeSeek(0, target_ms));
                    emitSeeked(c, (target_ms < 0 ? 0 : target_ms) * 1000);
                }
            }
            return replyEmpty(c, msg);
        }
        if (std::strcmp(member, "OpenUri") == 0) return replyEmpty(c, msg);
        return replyError(c, msg, DBUS_ERROR_UNKNOWN_METHOD, member);
    }
    return replyError(c, msg, DBUS_ERROR_UNKNOWN_INTERFACE, iface);
}

// ── 信号过滤 ──────────────────────────────────────────────────────
void setPendingDeepLink(const char* uri);

DBusHandlerResult filter(DBusConnection* c, DBusMessage* msg, void*) {
    const int type = dbus_message_get_type(msg);
    if (type == DBUS_MESSAGE_TYPE_METHOD_CALL) {
        handleMethodCall(c, msg);
        return DBUS_HANDLER_RESULT_HANDLED;
    }
    if (type == DBUS_MESSAGE_TYPE_SIGNAL) {
        const char* member = dbus_message_get_member(msg);
        if (member == nullptr) return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
        if (dbus_message_is_signal(msg, "org.archoera.DeepLink", "Uri")) {
            const char* uri = nullptr;
            if (dbus_message_get_args(msg, nullptr, DBUS_TYPE_STRING, &uri,
                                      DBUS_TYPE_INVALID)) {
                setPendingDeepLink(uri);
            }
            return DBUS_HANDLER_RESULT_HANDLED;
        }
        if (g_screen_events.load(std::memory_order_acquire)) {
            if (std::strcmp(member, "ActiveChanged") == 0) {
                dbus_bool_t active = FALSE;
                if (dbus_message_get_args(msg, nullptr, DBUS_TYPE_BOOLEAN,
                                          &active, DBUS_TYPE_INVALID)) {
                    dispatch(makeScreenState(active != FALSE));
                }
                return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
            }
            if (std::strcmp(member, "Lock") == 0) {
                dispatch(makeScreenState(true));
                return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
            }
            if (std::strcmp(member, "Unlock") == 0) {
                dispatch(makeScreenState(false));
                return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
            }
        }
        if (std::strcmp(member, "SettingChanged") == 0 ||
            std::strcmp(member, "notifyChange") == 0) {
            // 异步重查并缓存；值变化时由各自 reply 回调发事件通知 Dart。
            if (g_accent_events.load(std::memory_order_acquire)) requestAccent();
            if (g_theme_events.load(std::memory_order_acquire)) requestTheme();
        }
    }
    return DBUS_HANDLER_RESULT_NOT_YET_HANDLED;
}

}  // namespace linux_backend
ARCHOERA_LINUX_HIDDEN_END
}  // namespace archoera
