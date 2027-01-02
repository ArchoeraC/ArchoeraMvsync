// ArchoeraMvsync 平台能力原生桥接
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Linux 后端（C++ + libdbus）：MPRIS2 媒体会话（系统媒体键/蓝牙 AVRCP/桌面
//! 媒体面板）、ScreenSaver 防休眠抑制、熄屏/锁屏事件、系统主题色（DE accent）、
//! 单实例文件锁；窗口状态经 dlopen GTK/GDK 轻轮询（X11/Wayland 统一）。
//!
//! D-Bus 连接懒建立：首次需要时连会话总线、申请 MPRIS 服务名、注册 match；
//! 泵线程 `dbus_connection_read_write_dispatch` 分发信号与方法调用。
//! `dbus_threads_init_default()` 保证 Dart 线程 send 与泵线程 dispatch 并发安全。

#include "backend_linux_internal.h"

#include "safe_file_posix.h"  // Linux/macOS 共用安全文件原语（header-only）

#include <fcntl.h>
#include <sys/file.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <string>

namespace archoera {

using namespace linux_backend;

namespace {
// ── 单实例（文件锁）───────────────────────────────────────────────
int g_instance_fd = -1;
}  // namespace

// ── 后端接口 ──────────────────────────────────────────────────────
uint32_t caps() {
    uint32_t c = CAP_POWER_INHIBIT | CAP_POWER_SCREEN_STATE | CAP_MEDIA_SESSION |
                 CAP_MEDIA_SEEK | CAP_MEDIA_ARTWORK | CAP_APP_INSTANCE |
                 CAP_SYSTEM_ACCENT | CAP_SYSTEM_THEME | CAP_DEEP_LINK |
                 CAP_REVEAL_PATH | CAP_TRAY | CAP_SECURE_FILE | CAP_ELEVATION |
                 CAP_SESSION_END;
    const bool hasDisplay = std::getenv("WAYLAND_DISPLAY") != nullptr ||
                            std::getenv("DISPLAY") != nullptr;
    if (hasDisplay && gtkwin::available()) c |= CAP_WINDOW_STATE | CAP_WINDOW_CONTROL;
    return c;
}

int32_t hardenProcess() {
#ifdef NDEBUG
    // 仅禁 core：core dump 会把宿主内存中的明文凭据**落盘**（SEC-48 实测：
    // `kill -SEGV` → systemd-coredump 落盘并对属主附加可读 ACL → 明文 cookie 直接可取，
    // 且泄露超出进程生命周期）。core 限制由子进程继承。
    //
    // **刻意不设 `PR_SET_DUMPABLE=0`**：它会让「子进程读父进程 `/proc/<ppid>/exe`」被内核
    // 拒绝，**直接打断 vault 的父进程血缘校验**（实测报错：独立运行被拒：无法读取父进程
    // 可执行文件路径），导致凭据库整体不可用——安全机制之间不能互相拆台。
    // 等价的内存读取路径（ptrace / process_vm_readv / /proc/pid/mem）由内核
    // `kernel.yama.ptrace_scope=1` 阻断（同用户**非父**进程不可 attach；本机即为 1）；
    // 这是已声明的 L2 残余（SEC-25），不以牺牲可用性换取。
    struct rlimit rl;
    rl.rlim_cur = 0;
    rl.rlim_max = 0;
    setrlimit(RLIMIT_CORE, &rl);
#endif
    return OK;
}

int32_t processElevation() {
    // sudo / root 登录 / setuid 均使有效 uid 为 0；普通启动恒为非 0。
    return ::geteuid() == 0 ? APL_ELEVATION_ROOT : APL_ELEVATION_NONE;
}

int32_t init() {
    dbus_threads_init_default();
    installSessionEndSignal();  // 关机/注销/终端结束 → TERM/HUP/INT（休眠不投递）
    g_running.store(true, std::memory_order_release);
    // 深链服务常驻：即使主题/防休眠从不订阅，也要建立会话总线并注册
    // OpenUri，否则次实例转发的 archoera:// 会因找不到服务而失败。
    g_deeplink_events.store(true, std::memory_order_release);
    g_pump = new std::thread(pumpLoop);
    // 冷启动：命令行中的 archoera:// URL（协议处理程序把 URL 作为 argv 传入）。
    const std::string cold = readCmdlineUrl();
    if (!cold.empty()) {
        std::lock_guard<std::mutex> lock(g_deeplink_mutex);
        g_deeplink_pending = cold;
    }
    return OK;
}

int32_t shutdown() {
    trayDestroy();  // 注销 SNI/dbusmenu 对象并 join 托盘泵线程
    g_running.store(false, std::memory_order_release);
    if (g_pump != nullptr) {
        if (g_pump->joinable()) g_pump->join();
        delete g_pump;
        g_pump = nullptr;
    }
    gtkwin::setEvents(false);
    std::lock_guard<std::mutex> lock(g_mtx);
    if (g_conn != nullptr) {
        dbus_connection_remove_filter(g_conn, filter, nullptr);
        dbus_connection_unref(g_conn);
        g_conn = nullptr;
    }
    g_cookie = 0;
    g_inhibit_on = false;
    g_screen_events.store(false, std::memory_order_release);
    g_accent_events.store(false, std::memory_order_release);
    g_session_end_requested.store(false, std::memory_order_release);
    restoreSessionEndSignal();
    return OK;
}

int32_t powerSetSleepInhibit(int32_t on) {
    // 只登记目标状态并立即返回：实际 Inhibit/UnInhibit 是阻塞式 DBus 调用，
    // 由泵线程异步执行（见 applyInhibit），避免在 Dart/主线程同步等待而卡住 UI。
    g_inhibit_want.store(on != 0, std::memory_order_release);
    g_inhibit_pending.store(true, std::memory_order_release);
    return OK;
}

int32_t powerSetScreenEvents(int32_t on) {
    // 只登记标志：连接由泵线程建立（见 pumpLoop），避免主线程启动期同步建连。
    g_screen_events.store(on != 0, std::memory_order_release);
    return OK;
}

int32_t mediaSetTrack(const AplTrackMeta* meta) {
    DBusConnection* c = conn();
    {
        std::lock_guard<std::mutex> lock(g_mtx);
        g_title.clear();
        g_artist.clear();
        g_album.clear();
        g_art.clear();
        g_track_serial++;
        g_duration_ms = -1;
        if (meta != nullptr) {
            auto str = [](const AplString& s) {
                return (s.data != nullptr && s.len > 0)
                           ? std::string(s.data, s.len)
                           : std::string();
            };
            g_title = str(meta->title);
            g_artist = str(meta->artist);
            g_album = str(meta->album);
            g_art = str(meta->art_url);
            g_duration_ms = meta->duration_ms;
            g_position_ms = 0;
            g_position_base = nowMs();
        }
    }
    emitChanged(c, {"Metadata"});
    return OK;
}

int32_t mediaSetPlayback(int32_t state, int64_t position_ms, double speed,
                         double volume, int32_t loop, int32_t shuffle) {
    DBusConnection* c = conn();
    bool state_changed;
    {
        std::lock_guard<std::mutex> lock(g_mtx);
        const int new_state = ((state % 3) + 3) % 3;
        state_changed = new_state != g_state;
        g_state = new_state;
        g_position_ms = position_ms;
        g_position_base = nowMs();
        g_rate = speed;
        g_volume = std::isfinite(volume) ? (volume < 0.0 ? 0.0 : (volume > 1.0 ? 1.0 : volume)) : 1.0;
        g_loop = loop < 0 ? 0 : (loop > 2 ? 2 : loop);
        g_shuffle = shuffle != 0;
    }
    std::vector<const char*> changed;
    if (state_changed) changed.push_back("PlaybackStatus");
    changed.push_back("Position");
    changed.push_back("Volume");
    changed.push_back("LoopStatus");
    changed.push_back("Shuffle");
    emitChanged(c, changed);
    return OK;
}

int32_t mediaSetWindow(int64_t) { return OK; }

int32_t appInstanceAcquire() {
    if (g_instance_fd >= 0) return 1;
    const char* runtime = std::getenv("XDG_RUNTIME_DIR");
    std::string dir = runtime != nullptr ? runtime : "/tmp";
    std::string path = dir + "/archoera_mvsync.lock";
    const int fd = ::open(path.c_str(), O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    if (fd < 0) return ERR_BACKEND;
    if (::flock(fd, LOCK_EX | LOCK_NB) != 0) {
        ::close(fd);
        return 0;
    }
    g_instance_fd = fd;
    return 1;
}

// ── 安全文件原语（POSIX open(2)）───────────────────────────────────
int32_t fileRead(const char* path, bool allow_symlink, int64_t max_bytes, uint8_t* out,
                 size_t* inout_len) {
    return safeFileReadPosix(path, allow_symlink, max_bytes, out, inout_len);
}

int32_t fileWriteAtomic(const char* path, const uint8_t* data, size_t len) {
    return safeFileWriteAtomicPosix(path, data, len);
}

// ── 窗口契约（实现见 backend_linux_window.cpp）──────────────────────
int32_t windowSetEvents(int32_t on) {
    return linux_backend::windowSetEventsImpl(on);
}

int32_t windowSetSize(int32_t w, int32_t h) {
    return linux_backend::windowSetSizeImpl(w, h);
}

int32_t windowSetMinSize(int32_t w, int32_t h) {
    return linux_backend::windowSetMinSizeImpl(w, h);
}

int32_t windowCenter() { return linux_backend::windowCenterImpl(); }
int32_t windowShow() { return linux_backend::windowShowImpl(); }
int32_t windowHide() { return linux_backend::windowHideImpl(); }
int32_t windowMinimize() { return linux_backend::windowMinimizeImpl(); }
int32_t windowRestore() { return linux_backend::windowRestoreImpl(); }

int32_t windowSetMaximized(int32_t on) {
    return linux_backend::windowSetMaximizedImpl(on);
}

int32_t windowSetFullscreen(int32_t on) {
    return linux_backend::windowSetFullscreenImpl(on);
}

int32_t windowSetAlwaysOnTop(int32_t on) {
    return linux_backend::windowSetAlwaysOnTopImpl(on);
}

int32_t windowSetResizable(int32_t on) {
    return linux_backend::windowSetResizableImpl(on);
}

int32_t windowSetDecor(int32_t mode) {
    return linux_backend::windowSetDecorImpl(mode);
}

int32_t windowSetMaterial(int32_t material) {
    return linux_backend::windowSetMaterialImpl(material);
}

int32_t windowGetPosition(int32_t* x, int32_t* y) {
    return linux_backend::windowGetPositionImpl(x, y);
}

int32_t windowGetSize(int32_t* w, int32_t* h) {
    return linux_backend::windowGetSizeImpl(w, h);
}

int32_t windowSetPosition(int32_t x, int32_t y) {
    return linux_backend::windowSetPositionImpl(x, y);
}

int32_t windowStartDrag() { return linux_backend::windowStartDragImpl(); }

int32_t windowStartResize(int32_t edge) {
    return linux_backend::windowStartResizeImpl(edge);
}

int32_t windowRequestClose() {
    return linux_backend::windowRequestCloseImpl();
}

int32_t windowStopEvents() { return linux_backend::windowStopEventsImpl(); }

int32_t windowActivate() { return linux_backend::windowActivateImpl(); }

// ── DeepLink / 协议唤醒契约（实现见 backend_linux_deeplink.cpp）─────
int32_t protocolRegister(const char* scheme) {
    return linux_backend::protocolRegisterImpl(scheme);
}

int32_t protocolUnregister(const char* scheme) {
    return linux_backend::protocolUnregisterImpl(scheme);
}

int32_t deepLinkTake(AplString* out) {
    return linux_backend::deepLinkTakeImpl(out);
}

int32_t deepLinkForward() {
    return linux_backend::deepLinkForwardImpl();
}

// ── 系统强调色 / 主题 / 通知 / 文件定位契约 ────────────────────────
// 实现见 backend_linux_system.cpp。
bool systemAccent(int32_t* r, int32_t* g, int32_t* b) {
    return linux_backend::systemAccentImpl(r, g, b);
}

int32_t systemAccentSetEvents(bool on) {
    return linux_backend::systemAccentSetEventsImpl(on);
}

int32_t systemThemeSetEvents(bool on) {
    return linux_backend::systemThemeSetEventsImpl(on);
}

int32_t notify(const char* title, const char* body) {
    return linux_backend::notifyImpl(title, body);
}

int32_t revealPath(const char* path) {
    return linux_backend::revealPathImpl(path);
}

// ── 系统托盘契约（实现见 backend_linux_tray.cpp）────────────────────
int32_t trayCreate(const char* icon_path) {
    return linux_backend::trayCreateImpl(icon_path);
}

int32_t trayDestroy() { return linux_backend::trayDestroyImpl(); }

int32_t traySetIcon(const char* icon_path) {
    return linux_backend::traySetIconImpl(icon_path);
}

int32_t traySetTooltip(const char* tooltip) {
    return linux_backend::traySetTooltipImpl(tooltip);
}

int32_t traySetVisible(bool visible) {
    return linux_backend::traySetVisibleImpl(visible);
}

int32_t traySetMenu(const AplTrayMenuItem* items, int32_t count) {
    return linux_backend::traySetMenuImpl(items, count);
}

int32_t traySetMenuTrigger(int32_t trigger) {
    return linux_backend::traySetMenuTriggerImpl(trigger);
}

}  // namespace archoera
