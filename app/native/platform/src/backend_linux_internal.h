// ArchoeraMvsync 平台能力原生桥接
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Linux 后端内部共享接口（backend_linux*.cpp 分块实现）。
//!
//! 本头文件只承载跨翻译单元共享的常量、全局状态与内部函数声明；其中的符号
//! 统一按 hidden visibility 编译，不进入动态符号表。C ABI（apl_*）仍由
//! apl.cpp 统一导出，后端对外契约见 backend.h。

#ifndef ARCHOERA_BACKEND_LINUX_INTERNAL_H
#define ARCHOERA_BACKEND_LINUX_INTERNAL_H

#include <dbus/dbus.h>

#include <atomic>
#include <cstdint>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "backend.h"
#include "core.h"

#if defined(__GNUC__) || defined(__clang__)
#define ARCHOERA_LINUX_HIDDEN_BEGIN _Pragma("GCC visibility push(hidden)")
#define ARCHOERA_LINUX_HIDDEN_END _Pragma("GCC visibility pop")
#else
#define ARCHOERA_LINUX_HIDDEN_BEGIN
#define ARCHOERA_LINUX_HIDDEN_END
#endif

namespace archoera {

// 异步刷新系统强调色缓存（定义见文件后部）；供 DBus 信号过滤器调用。
void requestAccent();

// 异步查询系统深浅色并推送（定义见文件后部）；供 DBus 信号过滤器调用。
void requestTheme();

ARCHOERA_LINUX_HIDDEN_BEGIN
namespace linux_backend {

// ── 常量 ──────────────────────────────────────────────────────────
inline constexpr const char* kObjectPath = "/org/mpris/MediaPlayer2";
inline constexpr const char* kIfaceRoot = "org.mpris.MediaPlayer2";
inline constexpr const char* kIfacePlayer = "org.mpris.MediaPlayer2.Player";
inline constexpr const char* kIfaceProps = "org.freedesktop.DBus.Properties";
inline constexpr const char* kIfaceIntrospect = "org.freedesktop.DBus.Introspectable";

inline constexpr const char* kSsFreedesktop = "org.freedesktop.ScreenSaver";
inline constexpr const char* kSsFreedesktopPath = "/org/freedesktop/ScreenSaver";
inline constexpr const char* kSsGnome = "org.gnome.ScreenSaver";
inline constexpr const char* kSsGnomePath = "/org/gnome/ScreenSaver";

inline constexpr const char* kIntrospectXml =
    "<!DOCTYPE node PUBLIC \"-//freedesktop//DTD D-BUS Object Introspection 1.0//EN\" "
    "\"http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd\">"
    "<node><interface name=\"org.mpris.MediaPlayer2.Player\">"
    "<method name=\"Play\"/><method name=\"Pause\"/><method name=\"PlayPause\"/>"
    "<method name=\"Stop\"/><method name=\"Next\"/><method name=\"Previous\"/>"
    "<method name=\"Seek\"><arg direction=\"in\" type=\"x\"/></method>"
    "<method name=\"SetPosition\"><arg direction=\"in\" type=\"o\"/><arg direction=\"in\" type=\"x\"/></method>"
    "<method name=\"OpenUri\"><arg direction=\"in\" type=\"s\"/></method>"
    "<signal name=\"Seeked\"><arg name=\"Position\" type=\"x\"/></signal>"
    "<property name=\"PlaybackStatus\" type=\"s\" access=\"read\"/>"
    "<property name=\"LoopStatus\" type=\"s\" access=\"readwrite\"/>"
    "<property name=\"Rate\" type=\"d\" access=\"readwrite\"/>"
    "<property name=\"Shuffle\" type=\"b\" access=\"readwrite\"/>"
    "<property name=\"Metadata\" type=\"a{sv}\" access=\"read\"/>"
    "<property name=\"Volume\" type=\"d\" access=\"readwrite\"/>"
    "<property name=\"Position\" type=\"x\" access=\"read\"/>"
    "<property name=\"MinimumRate\" type=\"d\" access=\"read\"/>"
    "<property name=\"MaximumRate\" type=\"d\" access=\"read\"/>"
    "<property name=\"CanGoNext\" type=\"b\" access=\"read\"/>"
    "<property name=\"CanGoPrevious\" type=\"b\" access=\"read\"/>"
    "<property name=\"CanPlay\" type=\"b\" access=\"read\"/>"
    "<property name=\"CanPause\" type=\"b\" access=\"read\"/>"
    "<property name=\"CanSeek\" type=\"b\" access=\"read\"/>"
    "<property name=\"CanControl\" type=\"b\" access=\"read\"/>"
    "</interface><interface name=\"org.mpris.MediaPlayer2\">"
    "<method name=\"Raise\"/><method name=\"Quit\"/>"
    "<property name=\"CanQuit\" type=\"b\" access=\"read\"/>"
    "<property name=\"CanRaise\" type=\"b\" access=\"read\"/>"
    "<property name=\"HasTrackList\" type=\"b\" access=\"read\"/>"
    "<property name=\"Identity\" type=\"s\" access=\"read\"/>"
    "<property name=\"DesktopEntry\" type=\"s\" access=\"read\"/>"
    "<property name=\"SupportedUriSchemes\" type=\"as\" access=\"read\"/>"
    "<property name=\"SupportedMimeTypes\" type=\"as\" access=\"read\"/>"
    "</interface></node>";

// ── 全局状态 ──────────────────────────────────────────────────────
extern std::mutex g_mtx;
extern DBusConnection* g_conn;
extern std::atomic<bool> g_running;
// 堆指针：即使宿主未调 apl_shutdown 就退出，也不触发静态 std::thread 析构的
// std::terminate（仅泄漏，不崩）。
extern std::thread* g_pump;

extern std::string g_service;
extern std::string g_ss_service;
extern std::string g_ss_path;

extern int g_state;  // 0=stopped 1=playing 2=paused
extern int g_loop;   // 0=off(None) 1=one(Track) 2=list(Playlist)
extern bool g_shuffle;
extern double g_volume;
extern int64_t g_position_ms;
extern int64_t g_position_base;
extern double g_rate;

extern uint32_t g_track_serial;
extern std::string g_title, g_artist, g_album, g_art;
extern int64_t g_duration_ms;

extern uint32_t g_cookie;
extern bool g_inhibit_on;

// 防休眠注册/释放的异步请求：Dart/主线程只登记目标状态，实际阻塞式 DBus
// 调用由泵线程执行，避免播放时主线程同步等待导致 UI「未响应」。
extern std::atomic<bool> g_inhibit_want;
extern std::atomic<bool> g_inhibit_pending;

extern std::atomic<bool> g_screen_events;
extern std::atomic<bool> g_accent_events;
// 订阅时请求泵线程立即推送一次当前强调色（连接就绪后消费）。
extern std::atomic<bool> g_accent_pending;

// 系统深浅色（light/dark）事件订阅 + 推送缓存。
extern std::atomic<bool> g_theme_events;
extern std::atomic<bool> g_theme_pending;
extern std::atomic<bool> g_theme_dark;
extern std::atomic<bool> g_theme_valid;

// 深链接收常驻：与主题/防休眠订阅无关，启动即建立会话总线连接并注册
// OpenUri，保证次实例转发的 archoera:// 总能成功送达。
extern std::atomic<bool> g_deeplink_events;

// 系统会话结束（关机/重启/注销/终端会话结束）：SIGTERM（logind 终止用户会话）、
// SIGHUP（会话首进程/终端关闭）、SIGINT（Ctrl+C）任一到达即按会话结束处理。
// **休眠/待机/锁屏不会投递这些信号**，因此不会误判为结束会话。
// 信号处理器只允许 async-signal-safe 操作 → 仅置原子位，实际事件由泵线程派发。
extern std::atomic<bool> g_session_end_requested;

// 系统强调色缓存（异步查询结果）：apl_system_accent 立即返回缓存，避免在
// Dart/主线程同步等待 XDG portal（切回应用时会重读，同步调用会卡住 UI）。
extern std::mutex g_accent_mtx;
extern int32_t g_accent_r, g_accent_g, g_accent_b;
extern bool g_accent_valid;

// ── DeepLink / 协议唤醒（per-user desktop + GIO 注册 + D-Bus OpenUri）──
inline constexpr const char* kDeepLinkIface = "org.archoera.ArchooeraMusic";
inline constexpr const char* kDeepLinkPath = "/org/archoera/ArchooeraMusic";
inline constexpr const char* kDeepLinkName = "org.archoera.ArchooeraMusic";

extern std::mutex g_deeplink_mutex;
extern std::string g_deeplink_pending;   // UTF-8；单条待取
extern std::string g_deeplink_take_buf;  // take 返回缓冲

// ── 内部函数 ──────────────────────────────────────────────────────
int64_t nowMs();

void installSessionEndSignal();
void restoreSessionEndSignal();

DBusConnection* conn();

void appendSvString(DBusMessageIter* arr, const char* key, const char* value);
void appendSvBool(DBusMessageIter* arr, const char* key, dbus_bool_t value);
void appendSvDouble(DBusMessageIter* arr, const char* key, double value);
void appendSvInt64(DBusMessageIter* arr, const char* key, int64_t value);

void send(DBusConnection* c, DBusMessage* reply);
void replyEmpty(DBusConnection* c, DBusMessage* msg);
void replyError(DBusConnection* c, DBusMessage* msg, const char* name,
                const char* text);
void replyString(DBusConnection* c, DBusMessage* msg, const char* s);

void emitChanged(DBusConnection* c, const std::vector<const char*>& changed);

DBusHandlerResult filter(DBusConnection* c, DBusMessage* msg, void*);

// 防休眠注册/释放（阻塞式 DBus 调用，只在泵线程执行）。
void applyInhibit(DBusConnection* c);

// 会话总线泵线程（生命周期 init/shutdown 启动并 join）。
void pumpLoop();

// 协议唤醒：次实例通过 MPRIS 之外的第二个 well-known name 转发 URI。
void setPendingDeepLink(const char* uri);
dbus_bool_t registerDeepLinkObject(DBusConnection* c);
std::string readCmdlineUrl();


// ── 后端契约实现（backend.h 契约本体在 backend_linux.cpp 薄转发）────
int32_t windowSetEventsImpl(int32_t on);
int32_t windowSetSizeImpl(int32_t w, int32_t h);
int32_t windowSetMinSizeImpl(int32_t w, int32_t h);
int32_t windowCenterImpl();
int32_t windowShowImpl();
int32_t windowHideImpl();
int32_t windowMinimizeImpl();
int32_t windowRestoreImpl();
int32_t windowSetMaximizedImpl(int32_t on);
int32_t windowSetFullscreenImpl(int32_t on);
int32_t windowSetAlwaysOnTopImpl(int32_t on);
int32_t windowSetResizableImpl(int32_t on);
int32_t windowSetDecorImpl(int32_t mode);
int32_t windowSetMaterialImpl(int32_t material);
int32_t windowGetPositionImpl(int32_t* x, int32_t* y);
int32_t windowGetSizeImpl(int32_t* w, int32_t* h);
int32_t windowSetPositionImpl(int32_t x, int32_t y);
int32_t windowStartDragImpl();
int32_t windowStartResizeImpl(int32_t edge);
int32_t windowRequestCloseImpl();
int32_t windowStopEventsImpl();
int32_t windowActivateImpl();

int32_t protocolRegisterImpl(const char* scheme);
int32_t protocolUnregisterImpl(const char* scheme);
int32_t deepLinkTakeImpl(AplString* out);
int32_t deepLinkForwardImpl();

bool systemAccentImpl(int32_t* r, int32_t* g, int32_t* b);
int32_t systemAccentSetEventsImpl(bool on);
int32_t systemThemeSetEventsImpl(bool on);
int32_t notifyImpl(const char* title, const char* body);
int32_t revealPathImpl(const char* path);

int32_t trayCreateImpl(const char* icon_path);
int32_t trayDestroyImpl();
int32_t traySetIconImpl(const char* icon_path);
int32_t traySetTooltipImpl(const char* tooltip);
int32_t traySetVisibleImpl(bool visible);
int32_t traySetMenuImpl(const AplTrayMenuItem* items, int32_t count);
int32_t traySetMenuTriggerImpl(int32_t trigger);

namespace gtkwin {
bool available();
int32_t setEvents(bool on);
}  // namespace gtkwin

}  // namespace linux_backend
ARCHOERA_LINUX_HIDDEN_END

}  // namespace archoera

#endif  // ARCHOERA_BACKEND_LINUX_INTERNAL_H
