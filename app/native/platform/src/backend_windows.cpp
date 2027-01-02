// ArchoeraMvsync 平台能力原生桥接
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Windows 后端（MSVC C++）：Win32（防休眠 / 熄屏 / 窗口状态 / 单实例 /
//! 主题色）+ WinRT（SMTC 媒体会话、原生 Toast）。
//!
//! 由 CMake 以 MSVC 编译（见 CMakeLists.txt）。WinRT 部分在 cppwinrt 头可得时
//! 自动启用（`__has_include(<winrt/base.h>)`）；否则降级（SMTC 静默禁用、Toast
//! 走 MessageBox）。
//!
//! SMTC 对齐 Chromium `system_media_controls_win.cc`：C++/WinRT 标准委托注册
//! `ButtonPressed`；窗口用调用线程自建的隐藏窗口（对齐 `gfx::SingletonHwnd`）。

#include "backend.h"

#include "core.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <unknwn.h>

#include <dwmapi.h>
#include <propkey.h>
#include <propvarutil.h>
#include <shlobj.h>
// ShellExecuteW / ILCreateFromPathW / ILFree 等 shell 助手：WIN32_LEAN_AND_MEAN
// 下 windows.h 不再隐式包含 shellapi.h，需显式引入（否则 MSVC C2039/C3861）。
#include <shellapi.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include <deque>
#include <mutex>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

#if defined(__has_include)
#if __has_include(<winrt/base.h>)
#define ARCHOERA_WINRT 1
#endif
#endif

#ifdef ARCHOERA_WINRT
#include <winrt/base.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.h>
#include <winrt/Windows.Media.Core.h>
#include <winrt/Windows.Media.Playback.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.UI.h>
#include <winrt/Windows.UI.Notifications.h>
#include <winrt/Windows.UI.ViewManagement.h>
#include <winrt/Windows.Data.Xml.Dom.h>
#endif

namespace archoera {
// 进程硬化（SEE crypto/安全文档 SEC-48）：**定义必须置于任何 #if 之外** ——
// 曾误插入 `#ifdef ARCHOERA_WINRT` 块内，而该宏在部分 CI 配置下未定义 →
// 整个块不编译 → `apl.cpp` 链接期 LNK2019 unresolved external（2026-10-14 实录）。
int32_t hardenProcess() {
#ifdef NDEBUG
    // 关闭致命错误框；WER 崩溃转储按系统策略 best-effort 抑制
    // （Windows 没有等价于 Linux PR_SET_DUMPABLE 的进程级开关，残余见安全文档）。
    ::SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX);
    HMODULE wer = ::LoadLibraryW(L"wer.dll");
    if (wer != nullptr) {
        using WerSetFlagsFn = HRESULT(WINAPI*)(DWORD);
        auto fn = reinterpret_cast<WerSetFlagsFn>(::GetProcAddress(wer, "WerSetFlags"));
        if (fn != nullptr) fn(0x2 /* WER_FAULT_REPORTING_NO_UI */);
    }
#endif
    return OK;
}

int32_t processElevation() {
    // TokenElevation 反映 UAC 是否**实际授予**了提权令牌：管理员账户以普通
    // 方式启动时为 0（受支持的默认方式），只有「以管理员身份运行」/提权进程为 1。
    HANDLE token = nullptr;
    if (!::OpenProcessToken(::GetCurrentProcess(), TOKEN_QUERY, &token)) {
        return ERR_BACKEND;
    }
    TOKEN_ELEVATION info{};
    DWORD returned = 0;
    const BOOL ok = ::GetTokenInformation(token, TokenElevation, &info,
                                          sizeof(info), &returned);
    ::CloseHandle(token);
    if (!ok) return ERR_BACKEND;
    return info.TokenIsElevated != 0 ? APL_ELEVATION_ADMIN : APL_ELEVATION_NONE;
}

namespace {

// ── 诊断日志 ──────────────────────────────────────────────────────
// 统一走宿主注入的 sink（libarchoera_log：格式/颜色/落盘/轮转），同时经
// OutputDebugStringA 供 DebugView 观察；不再自建 SMTC 日志文件。
void logAt(int level, const char* msg) {
    ::OutputDebugStringA(msg);
    archoera::log(level, "platform/smtc", msg);
}

void logRaw(const char* line) { logAt(1 /* INFO */, line); }

void log(const char* msg) { logAt(1 /* INFO */, msg); }
void logHr(const char* prefix, int32_t hr) {
    char buf[160];
    std::snprintf(buf, sizeof(buf), "%s hr=0x%08X", prefix,
                  static_cast<unsigned>(hr));
    logAt(3 /* ERROR */, buf);
}

// 统一日志核心自行轮转；此处保留为 no-op（兼容既有调用点）。
void logReset() {}

// ── AppUserModelID + Toast 快捷方式 ──────────────────────────────
// Windows Toast 前提（官方文档 enable-desktop-toast-with-appusermodelid）：
//   1) 进程设显式 AUMID；
//   2) 开始菜单/All Programs 有一个带 `System.AppUserModel.ID` 的快捷方式，
//      其值与 CreateToastNotifier(appId) 一致——否则桌面应用**无法弹 Toast**。
// 安装器通常负责；便携版/首次运行由这里补齐（COM IShellLink 方案）。
constexpr wchar_t kAumid[] = L"Archoera.ArchoeraMvsync";

void setAumid() {
    if (HMODULE shell = ::LoadLibraryA("shell32.dll")) {
        using Fn = HRESULT(WINAPI*)(PCWSTR);
        auto fn = reinterpret_cast<Fn>(
            ::GetProcAddress(shell, "SetCurrentProcessExplicitAppUserModelID"));
        if (fn != nullptr) fn(kAumid);
    }
}

// 是否"安装版"（与安装目录无关，用户可自定义）：
//   - Inno Setup（现行）在安装模式对应的 hive 写 Software\ArchoeraMvsync（HKA：
//     per-user → HKCU，per-machine → HKLM）；
//   - 旧 NSIS（HKLM\...\Uninstall\ArchoeraMvsync）、旧 per-user 卸载项（HKCU 同名）。
// 便携版无任何标记 → 不创建快捷方式（无痕）。读取 HKCU/HKLM 普通用户即可。
bool regKeyExists(HKEY root, const wchar_t* sub) {
    HKEY key = nullptr;
    const LSTATUS rc = ::RegOpenKeyExW(root, sub, 0, KEY_READ, &key);
    if (rc != ERROR_SUCCESS) return false;
    ::RegCloseKey(key);
    return true;
}

constexpr wchar_t kUninstallSubkey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\ArchoeraMvsync";

// per-machine（为所有用户安装）：卸载项在 HKLM（Inno 在 admin 模式写 HKLM）。
// per-user 只在 HKCU；便携版两者皆无。
bool isAdminInstall() {
    return regKeyExists(HKEY_LOCAL_MACHINE, L"Software\\ArchoeraMvsync") ||
           regKeyExists(HKEY_LOCAL_MACHINE, kUninstallSubkey);
}

bool isInstalled() {
    return isAdminInstall() ||
           regKeyExists(HKEY_CURRENT_USER, L"Software\\ArchoeraMvsync") ||
           regKeyExists(HKEY_CURRENT_USER, kUninstallSubkey);
}

bool shortcutDisabledAt(HKEY root) {
    HKEY key = nullptr;
    if (::RegOpenKeyExW(root, L"Software\\ArchoeraMvsync", 0, KEY_READ, &key) !=
        ERROR_SUCCESS) {
        return false;
    }
    DWORD value = 1;
    DWORD size = sizeof(value);
    DWORD type = 0;
    const LSTATUS rc = ::RegQueryValueExW(
        key, L"StartMenuShortcut", nullptr, &type,
        reinterpret_cast<LPBYTE>(&value), &size);
    ::RegCloseKey(key);
    return rc == ERROR_SUCCESS && type == REG_DWORD && value == 0;
}

// 安装器按用户在向导里的选择写入的开始菜单快捷方式偏好（1=创建，0=不创建）。
// 偏好写在安装模式对应的 hive（HKA）；缺省/旧版无此值 → 按创建处理。
// 用户禁用时不得为 Toast 悄悄重建。
bool startMenuShortcutDisabled() {
    return shortcutDisabledAt(isAdminInstall() ? HKEY_LOCAL_MACHINE
                                               : HKEY_CURRENT_USER);
}

// Toast 快捷方式必须与安装器建在**同一路径**，否则开始菜单会出现两份
// （安装器一份、这里一份）。安装器现已直接写 AUMID（见 [Icons] AppUserModelID），
// 这里仅作兜底：路径按安装模式取（per-machine → All Users 开始菜单），
// 若已带正确 AUMID 则不动；无写权限时保存失败即放弃（不产生第二份用户级快捷方式）。
void ensureToastShortcut() {
    if (!isInstalled()) return;              // 便携版不落任何痕迹
    if (startMenuShortcutDisabled()) return;  // 用户未选择开始菜单快捷方式

    // per-machine 用 %PROGRAMDATA%（All Users 开始菜单），per-user 用 %APPDATA%。
    const wchar_t* baseEnv = isAdminInstall() ? L"PROGRAMDATA" : L"APPDATA";
    wchar_t base[MAX_PATH] = {0};
    if (::GetEnvironmentVariableW(baseEnv, base, MAX_PATH) == 0) return;
    wchar_t dir[MAX_PATH];
    if (std::swprintf(
            dir, MAX_PATH,
            L"%s\\Microsoft\\Windows\\Start Menu\\Programs\\ArchoeraMvsync",
            base) <= 0) {
        return;
    }
    wchar_t lnk[MAX_PATH];
    if (std::swprintf(lnk, MAX_PATH, L"%s\\ArchoeraMvsync.lnk", dir) <= 0) return;

    ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);  // 冲突/重复初始化忽略
    IShellLinkW* link = nullptr;
    if (FAILED(::CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(&link)))) {
        return;
    }

    // 已存在且 AUMID 正确 → 不重写（避免每次启动触碰 .lnk）
    IPersistFile* file = nullptr;
    if (SUCCEEDED(link->QueryInterface(IID_PPV_ARGS(&file)))) {
        if (SUCCEEDED(file->Load(lnk, STGM_READ))) {
            IPropertyStore* store = nullptr;
            if (SUCCEEDED(link->QueryInterface(IID_PPV_ARGS(&store)))) {
                PROPVARIANT pv;
                ::PropVariantInit(&pv);
                const bool same =
                    SUCCEEDED(store->GetValue(PKEY_AppUserModel_ID, &pv)) &&
                    pv.vt == VT_LPWSTR && std::wcscmp(pv.pwszVal, kAumid) == 0;
                ::PropVariantClear(&pv);
                store->Release();
                if (same) {
                    file->Release();
                    link->Release();
                    return;
                }
            }
        }
        file->Release();
    }

    wchar_t exe[MAX_PATH] = {0};
    if (::GetModuleFileNameW(nullptr, exe, MAX_PATH) == 0) {
        link->Release();
        return;
    }

    ::CreateDirectoryW(dir, nullptr);  // 安装器已建；缺了则补建
    link->SetPath(exe);
    // 与安装器（Inno）默认一致：工作目录 = exe 所在目录
    wchar_t workdir[MAX_PATH] = {0};
    if (std::swprintf(workdir, MAX_PATH, L"%s", exe) > 0) {
        if (wchar_t* slash = std::wcsrchr(workdir, L'\\')) *slash = L'\0';
    }
    link->SetWorkingDirectory(workdir);
    link->SetArguments(L"");
    IPropertyStore* store = nullptr;
    if (SUCCEEDED(link->QueryInterface(IID_PPV_ARGS(&store)))) {
        PROPVARIANT pv;
        ::InitPropVariantFromString(kAumid, &pv);
        store->SetValue(PKEY_AppUserModel_ID, pv);
        store->Commit();
        ::PropVariantClear(&pv);
        store->Release();
    }
    if (SUCCEEDED(link->QueryInterface(IID_PPV_ARGS(&file)))) {
        if (FAILED(file->Save(lnk, TRUE))) {
            log("apl/smtc: toast shortcut save failed (no write access?)");
        }
        file->Release();
    }
    link->Release();
    log("apl/smtc: toast shortcut ensured");
}

// ── 窗口发现（Flutter Windows 顶层窗口）───────────────────────────
constexpr wchar_t kFlutterClass[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

HWND findFlutterWindow() {
    HWND hwnd = ::FindWindowW(kFlutterClass, nullptr);
    if (hwnd == nullptr) return nullptr;
    DWORD pid = 0;
    ::GetWindowThreadProcessId(hwnd, &pid);
    if (pid != ::GetCurrentProcessId()) return nullptr;
    return hwnd;
}

// ── 防休眠抑制（ES_CONTINUOUS 按线程生效 → 专用常驻线程）──────────
std::atomic<bool> g_inhibit_want{false};
std::atomic<bool> g_inhibit_run{false};
// 堆指针：宿主未调 apl_shutdown 就退出时不触发静态 std::thread 析构的 terminate。
std::thread* g_inhibit_thread = nullptr;

void inhibitThread() {
    bool applied = false;
    while (g_inhibit_run.load(std::memory_order_acquire)) {
        const bool want = g_inhibit_want.load(std::memory_order_acquire);
        if (want != applied) {
            ::SetThreadExecutionState(want
                                          ? (ES_CONTINUOUS | ES_SYSTEM_REQUIRED)
                                          : ES_CONTINUOUS);
            applied = want;
        }
        ::Sleep(200);
    }
    if (applied) ::SetThreadExecutionState(ES_CONTINUOUS);
}

// ── 熄屏检测（PowerSettingRegisterNotification + 回调）────────────
using HPOWERNOTIFY = PVOID;
extern "C" {
DWORD WINAPI PowerSettingRegisterNotification(LPCGUID SettingGuid, DWORD Flags,
                                              HANDLE Recipient,
                                              HPOWERNOTIFY* RegistrationHandle);
DWORD WINAPI PowerSettingUnregisterNotification(HPOWERNOTIFY RegistrationHandle);
}

constexpr DWORD kDeviceNotifyCallback = 2;

// GUID_CONSOLE_DISPLAY_STATE {6fe69556-704a-47a0-8f24-c28d936fda47}
const GUID kGuidConsoleDisplayState = {
    0x6fe69556,
    0x704a,
    0x47a0,
    {0x8f, 0x24, 0xc2, 0x8d, 0x93, 0x6f, 0xda, 0x47}};

struct PowerBroadcastSetting {
    GUID power_setting;
    DWORD data_len;
    UCHAR data[1];
};

// 字段顺序对齐 Windows：DEVICE_NOTIFY_SUBSCRIBE_PARAMETERS { Callback; Context; }
struct DeviceNotifySubscribeParams {
    ULONG(WINAPI* callback)(PVOID, ULONG, PVOID);
    PVOID context;
};

std::atomic<bool> g_screen_events{false};
HPOWERNOTIFY g_power_notify = nullptr;

ULONG WINAPI powerCallback(PVOID, ULONG, PVOID setting) {
    if (!g_screen_events.load(std::memory_order_acquire)) return 0;
    if (setting == nullptr) return 0;
    const auto* s = static_cast<const PowerBroadcastSetting*>(setting);
    if (s->data_len < 1) return 0;
    const bool on = s->data[0] != 0;  // 0=关屏 1=开屏
    dispatch(makeScreenState(!on));
    return 0;
}

DeviceNotifySubscribeParams g_subscribe = {&powerCallback, nullptr};

int32_t registerScreen() {
    if (g_power_notify != nullptr) return OK;
    const DWORD rc = PowerSettingRegisterNotification(
        &kGuidConsoleDisplayState, kDeviceNotifyCallback,
        reinterpret_cast<HANDLE>(&g_subscribe), &g_power_notify);
    return rc == 0 ? OK : ERR_BACKEND;
}

void unregisterScreen() {
    if (g_power_notify != nullptr) {
        PowerSettingUnregisterNotification(g_power_notify);
        g_power_notify = nullptr;
    }
}

// ── 窗口状态（子类化 Flutter 顶层 WndProc）+ WM_APPCOMMAND 媒体键 ──
WNDPROC g_orig_wndproc = nullptr;
HWND g_hwnd = nullptr;
std::atomic<bool> g_window_events{false};

// ── 窗口控制（ABI v10）────────────────────────────────────────────
// 最小尺寸缓存（DIP）：WM_GETMINMAXINFO 里按窗口 DPI 换算成物理像素。
std::atomic<int32_t> g_min_width{0};
std::atomic<int32_t> g_min_height{0};
// 全屏前快照：样式 + 摆放位置（含最大化/最小化状态）；退出时原样恢复。
std::atomic<bool> g_fullscreen_active{false};
LONG_PTR g_fullscreen_style = 0;
WINDOWPLACEMENT g_fullscreen_placement{};
RECT g_fullscreen_rect{};

// 目标窗口：优先子类化时缓存的句柄，未 init / 尚未发现时现场查找。
HWND windowHandle() {
    if (g_hwnd != nullptr) return g_hwnd;
    return findFlutterWindow();
}

// 窗口 DPI：GetDpiForWindow 由 user32 动态解析（兼容老系统 / 不同 SDK 头版本），
// 取不到时回退 96（100% 缩放）。所有窗口几何输入输出均为逻辑像素（DIP）。
UINT windowDpi(HWND hwnd) {
    using GetDpiForWindowFn = UINT(WINAPI*)(HWND);
    static GetDpiForWindowFn fn = reinterpret_cast<GetDpiForWindowFn>(
        ::GetProcAddress(::GetModuleHandleW(L"user32.dll"),
                         "GetDpiForWindow"));
    if (fn != nullptr && hwnd != nullptr) {
        const UINT v = fn(hwnd);
        if (v >= 48 && v <= 480) return v;
    }
    return 96;
}

int32_t dipToPx(int32_t dip, UINT dpi) {
    return ::MulDiv(static_cast<int>(dip), static_cast<int>(dpi), 96);
}

int32_t pxToDip(int32_t px, UINT dpi) {
    return ::MulDiv(static_cast<int>(px), 96, static_cast<int>(dpi));
}

// 系统标题栏相关样式位：装饰模式切换时整体摘掉再按档位加回。
constexpr LONG_PTR kFrameStyleBits =
    WS_CAPTION | WS_THICKFRAME | WS_SYSMENU | WS_MINIMIZEBOX | WS_MAXIMIZEBOX;

// 直接从系统查询前台状态，而不是只依赖 WM_ACTIVATE 累计出的布尔值：
// - 同进程的其它顶层窗口（原生文件对话框、托盘菜单宿主等）激活时，主窗口
//   仍算「应用在前台」，不应降频；
// - 最小化 / 隐藏（含系统还原路径未按预期派发消息的情况）一律以
//   IsIconic / IsWindowVisible 为准，避免残留后台态把前台窗口降到 1 FPS。
// 激活状态（消息语义）。**不能只靠 GetForegroundWindow 查询**：WM_ACTIVATE
// 到达时前台窗口不一定已经切换完成（与 GTK is-active 的时序问题同类），
// 只查系统会让「刚被激活」判成未激活、UI 停在 1 FPS；反过来去激活时查询也
// 可能仍指向本进程，导致失焦漏报（满帧浪费）。
// - g_window_activated：本条窗口最近一次 WM_ACTIVATE 是否 WA_ACTIVE/CLICKACTIVE；
// - g_app_activated：WM_ACTIVATEAPP 语义（同进程其它窗口在前台也算前台）；
// - g_activation_known：是否已收到过激活消息。此前（订阅早于首次激活）只能用查询。
std::atomic<bool> g_window_activated{false};
std::atomic<bool> g_app_activated{false};
std::atomic<bool> g_activation_known{false};

// 已推送给 Dart 的状态位（bit0 minimized / bit1 focused / bit2 maximized /
// bit3 fullscreen / bit4 hidden）。鼠标拖动缩放会连发大量 WM_SIZE，逐条推送
// 只会让 Dart 侧反复重算帧率档位；与 Linux poll() 一样「状态真变化才推送」。
// 0xFFFFFFFF = 尚未推送（重新订阅时复位，保证首帧必发）。
std::atomic<uint32_t> g_emitted_flags{0xFFFFFFFFu};

void emitWindow() {
    if (!g_window_events.load(std::memory_order_acquire)) return;
    const HWND hwnd = g_hwnd;
    bool minimized = false;
    bool focused = false;
    bool maximized = false;
    bool fullscreen = false;
    bool hidden = false;
    if (hwnd != nullptr) {
        minimized = ::IsIconic(hwnd) != 0;
        hidden = ::IsWindowVisible(hwnd) == 0;
        maximized = ::IsZoomed(hwnd) != 0;
        // 全屏判定（window_manager/nativeapi 走边框样式 + 覆盖整块显示器）：
        // 无标题栏 / 无可调边框，且窗口矩形与所在显示器矩形一致。只作状态展示，
        // 不做控制；误差容忍 1 px，避免 DPI 取整把全屏误判成最大化。
        LONG style = ::GetWindowLongW(hwnd, GWL_STYLE);
        RECT wr{};
        if ((style & (WS_CAPTION | WS_THICKFRAME)) == 0 &&
            ::GetWindowRect(hwnd, &wr) != 0) {
            MONITORINFO mi{};
            mi.cbSize = sizeof(mi);
            HMONITOR mon = ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
            if (mon != nullptr && ::GetMonitorInfoW(mon, &mi) != 0) {
                const RECT& mr = mi.rcMonitor;
                fullscreen = wr.left <= mr.left + 1 && wr.top <= mr.top + 1 &&
                             wr.right >= mr.right - 1 && wr.bottom >= mr.bottom - 1;
            }
        }
        if (!minimized && !hidden) {
            const HWND foreground = ::GetForegroundWindow();
            DWORD pid = 0;
            if (foreground != nullptr) {
                ::GetWindowThreadProcessId(foreground, &pid);
            }
            const bool foregroundOurs =
                foreground != nullptr && pid == ::GetCurrentProcessId();
            if (g_activation_known.load(std::memory_order_acquire)) {
                // 激活消息语义权威：比查询及时，且 WM_ACTIVATEAPP 覆盖「同进程
                // 其它窗口（原生对话框/托盘菜单）在前台」的情形。
                focused = g_window_activated.load(std::memory_order_acquire) ||
                          g_app_activated.load(std::memory_order_acquire);
            } else {
                // 尚未收到任何激活消息（订阅早于首次激活）：退回系统查询。
                focused = foregroundOurs;
            }
        }
    }
    uint32_t flags = 0;
    if (minimized) flags |= 1u << 0;
    if (focused) flags |= 1u << 1;
    if (maximized) flags |= 1u << 2;
    if (fullscreen) flags |= 1u << 3;
    if (hidden) flags |= 1u << 4;
    if (g_emitted_flags.exchange(flags, std::memory_order_acq_rel) == flags) {
        return;  // 快照未变化：不重复推送
    }
    dispatch(makeWindowState(minimized, focused, maximized, fullscreen, hidden));
}

// 现代 Windows 把媒体键（含蓝牙 AVRCP）经 SMTC 派发；SMTC 非当前会话/仅前台时
// 系统退化为 WM_APPCOMMAND。二者通常互斥，故并列处理不产生双触发。
bool dispatchAppCommand(LPARAM lparam) {
    const auto raw = static_cast<unsigned long long>(lparam);
    const unsigned app = static_cast<unsigned>((raw >> 16) & 0x0FFF);
    int32_t cmd = -1;
    switch (app) {
        case 11:  // APPCOMMAND_MEDIA_NEXTTRACK
            cmd = CMD_NEXT;
            break;
        case 12:  // APPCOMMAND_MEDIA_PREVIOUSTRACK
            cmd = CMD_PREV;
            break;
        case 13:  // APPCOMMAND_MEDIA_STOP
            cmd = CMD_STOP;
            break;
        case 14:  // APPCOMMAND_MEDIA_PLAY_PAUSE
            cmd = CMD_TOGGLE;
            break;
        case 46:  // APPCOMMAND_MEDIA_PLAY
            cmd = CMD_PLAY;
            break;
        case 47:  // APPCOMMAND_MEDIA_PAUSE
            cmd = CMD_PAUSE;
            break;
        default:
            return false;
    }
    dispatch(makeCommand(cmd));
    return true;
}

LRESULT CALLBACK wndProc(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam) {
    switch (msg) {
        case WM_GETMINMAXINFO: {
            // 最小尺寸（DIP）按窗口 DPI 换算；DefWindowProc 会使用修改后的值。
            auto* mmi = reinterpret_cast<MINMAXINFO*>(lparam);
            if (mmi != nullptr) {
                const int32_t mw = g_min_width.load(std::memory_order_acquire);
                const int32_t mh = g_min_height.load(std::memory_order_acquire);
                if (mw > 0 || mh > 0) {
                    const UINT dpi = windowDpi(hwnd);
                    if (mw > 0) mmi->ptMinTrackSize.x = dipToPx(mw, dpi);
                    if (mh > 0) mmi->ptMinTrackSize.y = dipToPx(mh, dpi);
                }
            }
            break;
        }
        case WM_CLOSE:
            // 用户关窗（关闭按钮 / Alt+F4 / 任务栏关闭）：订阅中只上报，返回 0
            // 阻止 DestroyWindow；隐藏到托盘还是退出由 Dart 决策。未订阅时交回
            // 原 WndProc（保持旧行为）。绝不在这里再调用 WM_CLOSE，避免递归。
            if (g_window_events.load(std::memory_order_acquire)) {
                dispatch(makeWindowCloseRequest(WINDOW_CLOSE));
                return 0;
            }
            break;
        case WM_SIZE:
            // 消息只作为「状态可能已变化」的触发；真实状态统一由
            // emitWindow() 向系统查询（见上方说明）。
            emitWindow();
            break;
        case WM_STYLECHANGED:
            // 全屏切换会改窗口样式（去标题栏 / 边框），WM_SIZE 不一定触发。
            emitWindow();
            break;
        case WM_ACTIVATE:
            // 低位：WA_ACTIVE/WA_CLICKACTIVE=被激活，WA_INACTIVE=被去激活。
            g_activation_known.store(true, std::memory_order_release);
            g_window_activated.store(LOWORD(wparam) != WA_INACTIVE,
                                     std::memory_order_release);
            emitWindow();
            break;
        case WM_ACTIVATEAPP:
            // 其它应用被激活（FALSE）时一并清位：保证消息语义不会残留为「仍在前台」。
            g_activation_known.store(true, std::memory_order_release);
            if (wparam == 0) {
                g_app_activated.store(false, std::memory_order_release);
                g_window_activated.store(false, std::memory_order_release);
            } else {
                g_app_activated.store(true, std::memory_order_release);
            }
            emitWindow();
            break;
        case WM_SHOWWINDOW:
            // 显示/隐藏（关闭到托盘 / 托盘还原）：隐藏同样视为不可见 → 降频；
            // 显示即复位。**不能**用 WM_CLOSE 判定——关闭是否真的隐藏由
            // window_manager 的 preventClose + Dart 侧决策（退出/隐藏/询问）
            // 决定：用户取消关闭确认框、或还原窗口后，WM_CLOSE 会让状态永久
            // 停在「已最小化」而误降频。
            emitWindow();
            break;
        case WM_APPCOMMAND:
            if (dispatchAppCommand(lparam)) return 1;  // 已消费，不再下传
            break;
        // 系统关机 / 重启 / 注销。按官方契约：WM_QUERYENDSESSION 只**立即**回复
        // 是否允许结束会话（TRUE），清理与退出必须留到 WM_ENDSESSION——若在查询
        // 阶段就上报退出，一旦其它应用返回 FALSE（或用户取消关机），本进程会
        // 在会话实际没有结束的情况下误退出，播放现场也被白写一次。
        // **休眠/待机不会走这里**——它走 WM_POWERBROADCAST(PBT_APMSUSPEND)。
        case WM_QUERYENDSESSION:
            return TRUE;
        case WM_ENDSESSION:
            // wParam=TRUE：会话确实要结束（关机/重启/注销），此时才上报；
            // FALSE：查询阶段的关机/注销被取消，进程必须继续存活。
            if (wparam != 0) dispatch(makeSessionEnd());
            break;
        case WM_POWERBROADCAST:
            // 休眠/待机（PBT_APMSUSPEND 等）不是会话结束：明确不派发
            // SESSION_END，交回原 WndProc 处理，进程继续存活。
            break;
        default:
            break;
    }
    return ::CallWindowProcW(g_orig_wndproc, hwnd, msg, wparam, lparam);
}

int32_t subclassWindow() {
    if (g_hwnd != nullptr) return OK;
    HWND hwnd = findFlutterWindow();
    if (hwnd == nullptr) return ERR_BACKEND;
    const auto proc = reinterpret_cast<LONG_PTR>(&wndProc);
    const LONG_PTR orig = ::SetWindowLongPtrW(hwnd, GWLP_WNDPROC, proc);
    if (orig == 0) return ERR_BACKEND;
    g_orig_wndproc = reinterpret_cast<WNDPROC>(orig);
    g_hwnd = hwnd;
    return OK;
}

void unsubclassWindow() {
    if (g_hwnd != nullptr && g_orig_wndproc != nullptr) {
        ::SetWindowLongPtrW(g_hwnd, GWLP_WNDPROC,
                            reinterpret_cast<LONG_PTR>(g_orig_wndproc));
    }
    g_hwnd = nullptr;
    g_orig_wndproc = nullptr;
}

// ── 单实例（命名互斥体，Local\ = 每登录会话一个实例）───────────────
HANDLE g_instance_mutex = nullptr;

// ── 系统主题色：HKCU\...\DWM\AccentColor（ABGR）→ DwmGetColorizationColor ──
constexpr DWORD kRrfRtRegDword = 0x00000010;

bool readDwmDword(const wchar_t* value, DWORD* out) {
    DWORD v = 0;
    DWORD sz = sizeof(v);
    const LSTATUS rc = ::RegGetValueW(
        HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\DWM", value,
        kRrfRtRegDword, nullptr, &v, &sz);
    if (rc != ERROR_SUCCESS) return false;
    *out = v;
    return true;
}

std::atomic<bool> g_accent_on{false};
std::thread* g_accent_thread = nullptr;

// systemAccent 由 backend.h 在 archoera 命名空间声明（定义见文件后部）。
void pushAccent() {
    int32_t r = 0, g = 0, b = 0;
    if (systemAccent(&r, &g, &b)) dispatch(makeSystemAccent(r, g, b));
}

void accentThread() {
    HKEY hkey = nullptr;
    if (::RegOpenKeyExW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\DWM",
                        0, KEY_NOTIFY, &hkey) != ERROR_SUCCESS) {
        return;
    }
    HANDLE ev = ::CreateEventW(nullptr, FALSE, FALSE, nullptr);
    if (ev == nullptr) {
        ::RegCloseKey(hkey);
        return;
    }
    // 订阅即推送一次当前值（平台推送模型）。
    pushAccent();
    while (g_accent_on.load(std::memory_order_acquire)) {
        if (::RegNotifyChangeKeyValue(hkey, FALSE, REG_NOTIFY_CHANGE_LAST_SET, ev,
                                      TRUE) != ERROR_SUCCESS) {
            break;
        }
        // 500ms 轮询退出标志（RegNotifyChangeKeyValue 阻塞不可取消）
        if (::WaitForSingleObject(ev, 500) == WAIT_OBJECT_0 &&
            g_accent_on.load(std::memory_order_acquire)) {
            pushAccent();
        }
    }
    ::CloseHandle(ev);
    ::RegCloseKey(hkey);
}

// ── 系统深浅色：HKCU\...\Themes\Personalize\AppsUseLightTheme（1=浅 0=深）──
std::atomic<bool> g_theme_on{false};
std::thread* g_theme_thread = nullptr;

bool readThemeDark() {
    DWORD v = 0;
    DWORD sz = sizeof(v);
    const LSTATUS rc = ::RegGetValueW(
        HKEY_CURRENT_USER,
        L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        L"AppsUseLightTheme", kRrfRtRegDword, nullptr, &v, &sz);
    if (rc != ERROR_SUCCESS) return false;  // 缺省浅色
    return v == 0;                          // 0=深色
}

void themeThread() {
    HKEY hkey = nullptr;
    if (::RegOpenKeyExW(
            HKEY_CURRENT_USER,
            L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
            0, KEY_NOTIFY, &hkey) != ERROR_SUCCESS) {
        return;
    }
    HANDLE ev = ::CreateEventW(nullptr, FALSE, FALSE, nullptr);
    if (ev == nullptr) {
        ::RegCloseKey(hkey);
        return;
    }
    // 订阅即推送当前值（平台推送模型）。
    dispatch(makeSystemTheme(readThemeDark()));
    while (g_theme_on.load(std::memory_order_acquire)) {
        if (::RegNotifyChangeKeyValue(hkey, FALSE, REG_NOTIFY_CHANGE_LAST_SET, ev,
                                      TRUE) != ERROR_SUCCESS) {
            break;
        }
        if (::WaitForSingleObject(ev, 500) == WAIT_OBJECT_0 &&
            g_theme_on.load(std::memory_order_acquire)) {
            dispatch(makeSystemTheme(readThemeDark()));
        }
    }
    ::CloseHandle(ev);
    ::RegCloseKey(hkey);
}

// ── WinRT：SMTC + Toast ───────────────────────────────────────────
#ifdef ARCHOERA_WINRT
namespace winrt_smtc {

using namespace winrt::Windows::Foundation;
using namespace winrt::Windows::Media;
using namespace winrt::Windows::Media::Playback;
using namespace winrt::Windows::Storage::Streams;

// SMTC 走 `MediaPlayer` 自带的 SystemMediaTransportControls（见 init()）：
// - 不再用 ISystemMediaTransportControlsInterop::GetForWindow + 自建隐藏窗口。
//   GetForWindow 要求目标窗口所属线程泵消息（内部投递并等待），真机曾死锁；
// - MediaPlayer 由系统内部创建并持有一个 SMTC，无需窗口、无需消息泵，
//   也就没有"隐藏窗口 + 泵消息"的可疑特征（对齐用户决策）。

struct State {
    // 仅为承载 SMTC 而创建的 MediaPlayer（不喂 Source、不播放）。系统为每个
    // MediaPlayer 实例内部创建一个 SystemMediaTransportControls，故无需窗口。
    MediaPlayer player{nullptr};
    SystemMediaTransportControls controls{nullptr};
    SystemMediaTransportControlsDisplayUpdater updater{nullptr};
    MusicDisplayProperties music{nullptr};
    winrt::event_token button_token{};
    bool button_registered = false;
    bool initialized = false;
    int64_t duration_ms = 0;
    InMemoryRandomAccessStream icon_stream{nullptr};
    DataWriter icon_writer{nullptr};
    IAsyncOperation<uint32_t> icon_op{nullptr};
};

State*& stateSlot() {
    static State* s = nullptr;
    return s;
}

State& state() {
    State*& s = stateSlot();
    if (s == nullptr) s = new State();
    return *s;
}

winrt::hstring H(const char* data, int32_t len) {
    if (data == nullptr || len <= 0) return {};
    return winrt::to_hstring(std::string_view(data, static_cast<size_t>(len)));
}

void setThumbnailFromBytes(const uint8_t* bytes, int32_t len) {
    auto& s = state();
    if (!s.updater || bytes == nullptr || len <= 0) return;
    try {
        auto stream = InMemoryRandomAccessStream();
        DataWriter writer(stream.as<IOutputStream>());
        writer.WriteBytes(winrt::array_view<const uint8_t>(bytes, bytes + len));
        auto op = writer.StoreAsync();
        s.icon_stream = stream;
        s.icon_writer = writer;
        s.icon_op = op;
        op.Completed([stream](IAsyncOperation<uint32_t> const&, AsyncStatus status) {
            if (status != AsyncStatus::Completed) return;
            State*& sp = stateSlot();
            if (sp == nullptr || !sp->updater) return;
            try {
                auto ref = RandomAccessStreamReference::CreateFromStream(stream);
                sp->updater.Thumbnail(ref);
                sp->updater.Update();
            } catch (...) {
            }
        });
    } catch (...) {
    }
}

void setThumbnailFromUri(winrt::hstring const& url) {
    auto& s = state();
    if (!s.updater || url.empty()) return;
    try {
        auto ref = RandomAccessStreamReference::CreateFromUri(Uri(url));
        s.updater.Thumbnail(ref);
        s.updater.Update();
    } catch (...) {
    }
}

void probe() {
    char exe[MAX_PATH] = {0};
    ::GetModuleFileNameA(nullptr, exe, MAX_PATH);
    char buf[MAX_PATH + 64];
    std::snprintf(buf, sizeof(buf), "apl/smtc: dll loaded (probe) exe=%s", exe);
    logRaw(buf);
}


int32_t init() {
    auto& s = state();
    if (s.initialized) return OK;
    logReset();
    log("apl/smtc: init begin");
    try {
        try {
            winrt::init_apartment(winrt::apartment_type::single_threaded);
        } catch (winrt::hresult_error const& e) {
            logHr("apl/smtc: init_apartment", e.code());
        } catch (...) {
            log("apl/smtc: init_apartment unknown");
        }

        // 创建 MediaPlayer 只为拿它内部的 SMTC（不喂 Source、不播放）。关掉
        // CommandManager，避免它自动接管媒体键——我们自己在 ButtonPressed 里处理。
        s.player = MediaPlayer();
        log("apl/smtc: MediaPlayer created");
        auto command_manager = s.player.CommandManager();
        if (command_manager != nullptr) {
            command_manager.IsEnabled(false);
            log("apl/smtc: CommandManager disabled");
        }

        s.controls = s.player.SystemMediaTransportControls();
        if (s.controls == nullptr) {
            log("apl/smtc: SMTC null");
            return ERR_BACKEND;
        }
        log("apl/smtc: SMTC acquired");

        s.updater = s.controls.DisplayUpdater();
        s.updater.Type(MediaPlaybackType::Music);
        s.music = s.updater.MusicProperties();
        log("apl/smtc: display updater ok");

        s.button_token = s.controls.ButtonPressed(
            [](SystemMediaTransportControls const&,
               SystemMediaTransportControlsButtonPressedEventArgs const& args) {
                int32_t cmd = -1;
                switch (args.Button()) {
                    case SystemMediaTransportControlsButton::Play:
                        cmd = CMD_PLAY;
                        break;
                    case SystemMediaTransportControlsButton::Pause:
                        cmd = CMD_PAUSE;
                        break;
                    case SystemMediaTransportControlsButton::Stop:
                        cmd = CMD_STOP;
                        break;
                    case SystemMediaTransportControlsButton::Next:
                        cmd = CMD_NEXT;
                        break;
                    case SystemMediaTransportControlsButton::Previous:
                        cmd = CMD_PREV;
                        break;
                    default:
                        return;
                }
                log("apl/smtc: ButtonPressed");
                dispatch(makeCommand(cmd));
            });
        s.button_registered = true;
        log("apl/smtc: ButtonPressed registered");

        s.controls.IsEnabled(true);
        s.controls.IsPlayEnabled(true);
        s.controls.IsPauseEnabled(true);
        s.controls.IsNextEnabled(true);
        s.controls.IsPreviousEnabled(true);
        s.controls.IsStopEnabled(true);

        s.initialized = true;
        log("apl/smtc: ready");
        return OK;
    } catch (winrt::hresult_error const& e) {
        logHr("apl/smtc: init failed", e.code());
        return ERR_BACKEND;
    } catch (...) {
        log("apl/smtc: init failed unknown");
        return ERR_BACKEND;
    }
}

void setTrack(const AplTrackMeta* meta) {
    auto& s = state();
    if (!s.initialized || !s.updater) {
        log("apl/smtc: set_track but not initialized");
        return;
    }
    try {
        const AplString empty{};
        const AplString title = meta ? meta->title : empty;
        if (title.data == nullptr || title.len == 0) {
            s.updater.ClearAll();
            s.controls.IsEnabled(false);
            s.duration_ms = 0;
            return;
        }
        const AplString artist = meta ? meta->artist : empty;
        const AplString art_url = meta ? meta->art_url : empty;
        const AplString art_bytes = meta ? meta->art_bytes : empty;
        const int64_t duration = meta ? meta->duration_ms : -1;

        s.duration_ms = duration > 0 ? duration : 0;
        s.updater.Type(MediaPlaybackType::Music);
        s.music.Title(H(title.data, static_cast<int32_t>(title.len)));
        s.music.Artist(H(artist.data, static_cast<int32_t>(artist.len)));
        s.music.AlbumArtist(H(artist.data, static_cast<int32_t>(artist.len)));
        s.controls.IsEnabled(true);
        s.updater.Update();

        if (art_bytes.data != nullptr && art_bytes.len > 0) {
            setThumbnailFromBytes(
                reinterpret_cast<const uint8_t*>(art_bytes.data),
                static_cast<int32_t>(art_bytes.len));
        } else {
            setThumbnailFromUri(
                H(art_url.data, static_cast<int32_t>(art_url.len)));
        }
        log("apl/smtc: set_track done");
    } catch (winrt::hresult_error const& e) {
        logHr("apl/smtc: set_track failed", e.code());
    } catch (...) {
        log("apl/smtc: set_track failed unknown");
    }
}

void setPlayback(int32_t playback_state, int64_t position_ms, double speed) {
    auto& s = state();
    if (!s.initialized || !s.controls) {
        log("apl/smtc: set_playback but not initialized");
        return;
    }
    try {
        MediaPlaybackStatus st = MediaPlaybackStatus::Paused;
        switch (playback_state) {
            case 0:
                st = MediaPlaybackStatus::Stopped;
                break;
            case 1:
                st = MediaPlaybackStatus::Playing;
                break;
            default:
                st = MediaPlaybackStatus::Paused;
                break;
        }
        s.controls.PlaybackStatus(st);

        auto controls2 = s.controls.try_as<ISystemMediaTransportControls2>();
        if (controls2) {
            SystemMediaTransportControlsTimelineProperties timeline;
            const int64_t end = s.duration_ms > 0 ? s.duration_ms * 10000 : 0;
            timeline.StartTime(TimeSpan{0});
            timeline.MinSeekTime(TimeSpan{0});
            timeline.Position(TimeSpan{position_ms * 10000});
            timeline.EndTime(TimeSpan{end});
            timeline.MaxSeekTime(TimeSpan{end});
            controls2.UpdateTimelineProperties(timeline);
            controls2.PlaybackRate(speed);
        }
        log("apl/smtc: set_playback done");
    } catch (winrt::hresult_error const& e) {
        logHr("apl/smtc: set_playback failed", e.code());
    } catch (...) {
        log("apl/smtc: set_playback failed unknown");
    }
}

void deinit() {
    State*& sp = stateSlot();
    if (sp == nullptr || !sp->initialized) return;
    State& s = *sp;
    try {
        if (s.button_registered && s.controls) {
            s.controls.ButtonPressed(s.button_token);
            s.button_registered = false;
        }
        if (s.updater) s.updater.ClearAll();
        if (s.controls) s.controls.IsEnabled(false);
    } catch (...) {
    }
    s.icon_op = nullptr;
    s.icon_writer = nullptr;
    s.icon_stream = nullptr;
    s.music = nullptr;
    s.updater = nullptr;
    s.controls = nullptr;
    s.player = nullptr;
    s.duration_ms = 0;
    s.initialized = false;
    delete sp;
    sp = nullptr;
}

}  // namespace winrt_smtc

bool toastNative(const char* title, const char* body) {
    try {
        using namespace winrt::Windows::UI::Notifications;
        using namespace winrt::Windows::Data::Xml::Dom;

        try {
            winrt::init_apartment(winrt::apartment_type::multi_threaded);
        } catch (...) {
        }

        const std::string_view t = title != nullptr ? title : "";
        const std::string_view b = body != nullptr ? body : "";

        auto tmpl = ToastNotificationManager::GetTemplateContent(
            ToastTemplateType::ToastText02);
        auto texts = tmpl.GetElementsByTagName(L"text");
        texts.Item(0).AppendChild(tmpl.CreateTextNode(winrt::to_hstring(t)));
        texts.Item(1).AppendChild(tmpl.CreateTextNode(winrt::to_hstring(b)));
        ToastNotificationManager::CreateToastNotifier(winrt::hstring(kAumid))
            .Show(ToastNotification(tmpl));
        return true;
    } catch (...) {
        return false;
    }
}
#endif  // ARCHOERA_WINRT

void messageBox(const char* title, const char* body) {
    const int wn = ::MultiByteToWideChar(CP_UTF8, 0, body, -1, nullptr, 0);
    const int tn = ::MultiByteToWideChar(CP_UTF8, 0, title, -1, nullptr, 0);
    if (wn <= 0 || tn <= 0) return;
    std::wstring wbody(static_cast<size_t>(wn), L'\0');
    std::wstring wtitle(static_cast<size_t>(tn), L'\0');
    ::MultiByteToWideChar(CP_UTF8, 0, body, -1, wbody.data(), wn);
    ::MultiByteToWideChar(CP_UTF8, 0, title, -1, wtitle.data(), tn);
    ::MessageBoxW(nullptr, wbody.c_str(), wtitle.c_str(), MB_ICONINFORMATION);
}

// ── DeepLink / 协议唤醒（HKCU 注册 + 隐藏消息窗口 + WM_COPYDATA 转发）──
// 全程当前用户、免提权：scheme 写 HKCU\Software\Classes；跨实例转发用隐藏
// 消息窗口 + WM_COPYDATA（不依赖提权，也不起子进程）。
constexpr wchar_t kDeepLinkClass[] = L"ArchoeraMvsync.DeepLink";
// 单向转发：第二实例把 URI 写入共享内存，再 PostMessage 通知隐藏窗口；
// 不 SendMessage / 不等待首实例处理（UI 线程卡住也不会拖死第二实例）。
constexpr wchar_t kDeepLinkMapName[] = L"Local\\ArchoeraMvsync.DeepLink.Uri";
constexpr UINT kDeepLinkPushMsg = WM_APP + 0x52;
constexpr DWORD kDeepLinkMapSize = 8192;
// 隐藏窗口必须运行在**自己的消息循环线程**上：Dart FFI 调用发生在 UI
// task runner，该线程不一定泵 Win32 消息；窗口若建在 UI 线程，
// `PostMessage` 会永远停在队列里（表现为第二实例转发了 URI 但首实例无回调）。
std::atomic<HWND> g_deeplink_hwnd{nullptr};
HANDLE g_deeplink_map = nullptr;  // 仅深链线程访问
std::thread* g_deeplink_thread = nullptr;
std::atomic<bool> g_deeplink_stop{false};
std::mutex g_deeplink_ready_mutex;
std::condition_variable g_deeplink_ready_cv;
bool g_deeplink_ready = false;
bool g_deeplink_ok = false;
std::mutex g_deeplink_mutex;
std::string g_deeplink_pending;  // UTF-8；单条待取

void deepLinkThreadProc();

std::wstring utf8ToWideLocal(const char* s) {
    if (s == nullptr) return std::wstring();
    const int n = ::MultiByteToWideChar(CP_UTF8, 0, s, -1, nullptr, 0);
    if (n <= 1) return std::wstring();
    std::wstring out(static_cast<size_t>(n - 1), L'\0');
    ::MultiByteToWideChar(CP_UTF8, 0, s, -1, out.data(), n);
    return out;
}

std::string wideToUtf8Local(const wchar_t* s) {
    if (s == nullptr) return std::string();
    const int n =
        ::WideCharToMultiByte(CP_UTF8, 0, s, -1, nullptr, 0, nullptr, nullptr);
    if (n <= 1) return std::string();
    std::string out(static_cast<size_t>(n - 1), '\0');
    ::WideCharToMultiByte(CP_UTF8, 0, s, -1, out.data(), n, nullptr, nullptr);
    return out;
}

// 从命令行中提取首个 `archoera://` 参数（去引号；只认前缀，不解析内容）。
std::string extractUrlFromCommandLine(const wchar_t* cmd) {
    if (cmd == nullptr) return std::string();
    const std::wstring line(cmd);
    const std::wstring wprefix = L"archoera://";
    size_t pos = 0;
    while (pos < line.size()) {
        while (pos < line.size() && (line[pos] == L' ' || line[pos] == L'\t')) {
            pos++;
        }
        if (pos >= line.size()) break;
        std::wstring token;
        if (line[pos] == L'"') {
            pos++;
            while (pos < line.size() && line[pos] != L'"') {
                token.push_back(line[pos++]);
            }
            if (pos < line.size()) pos++;
        } else {
            while (pos < line.size() && line[pos] != L' ' && line[pos] != L'\t') {
                token.push_back(line[pos++]);
            }
        }
        if (token.size() >= wprefix.size() &&
            ::_wcsnicmp(token.c_str(), wprefix.c_str(), wprefix.size()) == 0) {
            return wideToUtf8Local(token.c_str());
        }
    }
    return std::string();
}

void activateFlutterWindow() {
    HWND hwnd = findFlutterWindow();
    if (hwnd == nullptr) return;
    if (::IsIconic(hwnd)) ::ShowWindow(hwnd, SW_RESTORE);
    ::SetForegroundWindow(hwnd);
}

void setPendingDeepLink(const std::string& url) {
    if (url.empty()) return;
    {
        std::lock_guard<std::mutex> lock(g_deeplink_mutex);
        g_deeplink_pending = url;
    }
    dispatch(makeDeepLink());
    activateFlutterWindow();
}

LRESULT CALLBACK deepLinkWndProc(HWND hwnd, UINT msg, WPARAM wparam,
                                 LPARAM lparam) {
    if (msg == WM_COPYDATA) {
        auto* cds = reinterpret_cast<COPYDATASTRUCT*>(lparam);
        if (cds != nullptr && cds->lpData != nullptr && cds->cbData > 0 &&
            cds->cbData < 8192) {
            std::string url(static_cast<const char*>(cds->lpData), cds->cbData);
            setPendingDeepLink(url);
            return TRUE;
        }
    } else if (msg == kDeepLinkPushMsg) {
        HANDLE map = ::OpenFileMappingW(FILE_MAP_READ, FALSE, kDeepLinkMapName);
        if (map != nullptr) {
            void* view = ::MapViewOfFile(map, FILE_MAP_READ, 0, 0, 0);
            if (view != nullptr) {
                uint32_t len = 0;
                std::memcpy(&len, view, sizeof(len));
                if (len > 0 && len < kDeepLinkMapSize - sizeof(len)) {
                    std::string url(
                        static_cast<const char*>(view) + sizeof(len), len);
                    setPendingDeepLink(url);
                }
                ::UnmapViewOfFile(view);
            }
            ::CloseHandle(map);
        }
        return 0;
    } else if (msg == WM_APP + 0x51) {
        activateFlutterWindow();
        return 0;
    } else if (msg == WM_DESTROY) {
        ::PostQuitMessage(0);
        return 0;
    }
    return ::DefWindowProcW(hwnd, msg, wparam, lparam);
}

void deepLinkThreadProc() {
    const HINSTANCE inst = ::GetModuleHandleW(nullptr);
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = deepLinkWndProc;
    wc.hInstance = inst;
    wc.lpszClassName = kDeepLinkClass;
    ::RegisterClassExW(&wc);  // 已注册返回 0，忽略

    HWND hwnd = ::CreateWindowExW(
        WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, kDeepLinkClass,
        L"ArchoeraMvsync.DeepLink", WS_POPUP, 0, 0, 0, 0, nullptr, nullptr, inst,
        nullptr);
    HANDLE map = nullptr;
    if (hwnd != nullptr) {
        map = ::CreateFileMappingW(INVALID_HANDLE_VALUE, nullptr, PAGE_READWRITE,
                                   0, kDeepLinkMapSize, kDeepLinkMapName);
    }
    {
        std::lock_guard<std::mutex> lock(g_deeplink_ready_mutex);
        g_deeplink_hwnd.store(hwnd, std::memory_order_release);
        g_deeplink_map = map;
        g_deeplink_ok = hwnd != nullptr && map != nullptr;
        g_deeplink_ready = true;
    }
    g_deeplink_ready_cv.notify_all();
    if (hwnd == nullptr) return;

    // stop 覆盖「窗口尚未创建时 destroy 已到达」的启动期竞态。
    if (!g_deeplink_stop.load(std::memory_order_acquire)) {
        MSG msg;
        while (::GetMessageW(&msg, nullptr, 0, 0) > 0) {
            ::TranslateMessage(&msg);
            ::DispatchMessageW(&msg);
        }
    }

    if (g_deeplink_map != nullptr) {
        ::CloseHandle(g_deeplink_map);
        g_deeplink_map = nullptr;
    }
    ::DestroyWindow(hwnd);
    ::UnregisterClassW(kDeepLinkClass, inst);
    {
        std::lock_guard<std::mutex> lock(g_deeplink_ready_mutex);
        g_deeplink_hwnd.store(nullptr, std::memory_order_release);
        g_deeplink_ok = false;
        // 保持 ready=true：表示「初始化已完成 / 线程可 join」，避免
        // destroyDeepLinkWindow 在读取就绪态时永久等待。
        g_deeplink_ready = true;
    }
}

void ensureDeepLinkWindow() {
    if (g_deeplink_thread == nullptr) {
        g_deeplink_stop.store(false, std::memory_order_release);
        {
            std::lock_guard<std::mutex> lock(g_deeplink_ready_mutex);
            g_deeplink_ready = false;
            g_deeplink_ok = false;
        }
        try {
            g_deeplink_thread = new std::thread(deepLinkThreadProc);
        } catch (...) {
            g_deeplink_thread = nullptr;
            std::lock_guard<std::mutex> lock(g_deeplink_ready_mutex);
            g_deeplink_ready = true;
            g_deeplink_ok = false;
            return;
        }
    }
    std::unique_lock<std::mutex> lock(g_deeplink_ready_mutex);
    g_deeplink_ready_cv.wait(lock, [] { return g_deeplink_ready; });
}

void destroyDeepLinkWindow() {
    g_deeplink_stop.store(true, std::memory_order_release);
    HWND hwnd = nullptr;
    {
        std::unique_lock<std::mutex> lock(g_deeplink_ready_mutex);
        if (g_deeplink_thread != nullptr) {
            g_deeplink_ready_cv.wait(lock, [] { return g_deeplink_ready; });
            hwnd = g_deeplink_hwnd.load(std::memory_order_acquire);
        }
    }
    if (hwnd != nullptr) ::PostMessageW(hwnd, WM_CLOSE, 0, 0);
    if (g_deeplink_thread != nullptr) {
        if (g_deeplink_thread->joinable()) g_deeplink_thread->join();
        delete g_deeplink_thread;
        g_deeplink_thread = nullptr;
    }
    g_deeplink_stop.store(false, std::memory_order_release);
}

// scheme 会拼进 HKCU 注册表路径：只允许小写字母 / 数字 / 连字符。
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

int32_t protocolRegisterWin(const char* scheme) {
    if (!isValidScheme(scheme)) return ERR_STATE;
    const std::wstring base =
        L"Software\\Classes\\" + utf8ToWideLocal(scheme);
    HKEY hkey = nullptr;
    if (::RegCreateKeyExW(HKEY_CURRENT_USER, base.c_str(), 0, nullptr, 0,
                          KEY_WRITE, nullptr, &hkey, nullptr) != ERROR_SUCCESS) {
        return ERR_BACKEND;
    }
    const wchar_t* desc = L"URL:ArchoeraMvsync";
    ::RegSetValueExW(
        hkey, nullptr, 0, REG_SZ,
        reinterpret_cast<const BYTE*>(desc),
        static_cast<DWORD>((std::wcslen(desc) + 1) * sizeof(wchar_t)));
    const wchar_t* url_protocol = L"";
    ::RegSetValueExW(hkey, L"URL Protocol", 0, REG_SZ,
                     reinterpret_cast<const BYTE*>(url_protocol),
                     sizeof(wchar_t));
    ::RegCloseKey(hkey);

    const std::wstring cmd_key = base + L"\\shell\\open\\command";
    if (::RegCreateKeyExW(HKEY_CURRENT_USER, cmd_key.c_str(), 0, nullptr, 0,
                          KEY_WRITE, nullptr, &hkey, nullptr) != ERROR_SUCCESS) {
        return ERR_BACKEND;
    }
    wchar_t exe[MAX_PATH] = {0};
    ::GetModuleFileNameW(nullptr, exe, MAX_PATH);
    const std::wstring cmd = L"\"" + std::wstring(exe) + L"\" \"%1\"";
    ::RegSetValueExW(hkey, nullptr, 0, REG_SZ,
                     reinterpret_cast<const BYTE*>(cmd.c_str()),
                     static_cast<DWORD>((cmd.size() + 1) * sizeof(wchar_t)));
    ::RegCloseKey(hkey);
    return OK;
}

int32_t protocolUnregisterWin(const char* scheme) {
    if (!isValidScheme(scheme)) return ERR_STATE;
    const std::wstring base =
        L"Software\\Classes\\" + utf8ToWideLocal(scheme);
    ::RegDeleteTreeW(HKEY_CURRENT_USER, base.c_str());
    return OK;
}

// 静态缓冲：out 指向它，下次调用前有效（Dart 立即拷贝）。
std::string g_deeplink_take_buf;

int32_t deepLinkTakeWin(AplString* out) {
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

struct DeepLinkWindowSearch {
    DWORD self_pid = 0;
    HWND found = nullptr;
};

BOOL CALLBACK findOtherDeepLinkWindow(HWND hwnd, LPARAM lp) {
    auto* search = reinterpret_cast<DeepLinkWindowSearch*>(lp);
    DWORD pid = 0;
    ::GetWindowThreadProcessId(hwnd, &pid);
    // 必须跳过本进程：第二实例在 apl_init 时也可能建过同名隐藏窗口，
    // FindWindow 若命中自己就会把 URI 投回本进程，首实例永远收不到。
    if (pid == search->self_pid) return TRUE;
    wchar_t cls[64] = {0};
    if (::GetClassNameW(hwnd, cls, 64) == 0) return TRUE;
    if (std::wcscmp(cls, kDeepLinkClass) != 0) return TRUE;
    search->found = hwnd;
    return FALSE;
}

int32_t deepLinkForwardWin() {
    const std::string url = extractUrlFromCommandLine(::GetCommandLineW());
    if (url.empty()) return 0;

    // 纯单向：写入共享内存 → PostMessage（不等待）。首实例若尚未创建映射，
    // 直接失败返回；此时冷启动路径会负责处理该 URI。
    HANDLE map = ::OpenFileMappingW(FILE_MAP_WRITE, FALSE, kDeepLinkMapName);
    if (map == nullptr) return ERR_BACKEND;
    void* view = ::MapViewOfFile(map, FILE_MAP_WRITE, 0, 0, 0);
    if (view == nullptr) {
        ::CloseHandle(map);
        return ERR_BACKEND;
    }
    const size_t max_len = kDeepLinkMapSize - sizeof(uint32_t);
    const uint32_t len = static_cast<uint32_t>(
        url.size() < max_len ? url.size() : max_len);
    std::memcpy(static_cast<char*>(view) + sizeof(uint32_t), url.data(), len);
    std::memcpy(view, &len, sizeof(len));  // 长度最后写，读端以非 0 为准
    ::UnmapViewOfFile(view);
    ::CloseHandle(map);

    DeepLinkWindowSearch search;
    search.self_pid = ::GetCurrentProcessId();
    ::EnumWindows(findOtherDeepLinkWindow, reinterpret_cast<LPARAM>(&search));
    if (search.found == nullptr) return ERR_BACKEND;
    if (::PostMessageW(search.found, kDeepLinkPushMsg, 0, 0) == 0) {
        return ERR_BACKEND;
    }
    return 1;
}

// ── 系统托盘（Shell_NotifyIconW + 隐藏消息窗口线程）───────────────
// Dart 可从任意线程调用 tray*；所有 Win32 窗口/菜单操作都投递到独立托盘窗口
// 线程执行（PostMessage 自定义消息 + 队列），避免跨线程直接碰 HWND/HMENU。
constexpr wchar_t kTrayClass[] = L"ArchoeraMvsync.Tray";
constexpr UINT kTrayCallback = WM_APP + 0x64;  // NOTIFYICONDATAW::uCallbackMessage
constexpr UINT kTrayTask = WM_APP + 0x65;      // 投递到窗口线程的任务
constexpr UINT kTrayQuit = WM_APP + 0x66;      // 请求窗口线程退出
constexpr UINT kTrayIconId = 1;

// 菜单项（桥接持有 label 拷贝，Dart 调用返回后即释放原内存）。
struct TrayMenuItem {
    int32_t id = 0;
    bool enabled = true;
    int32_t checked = -1;
    std::wstring label;
};

enum class TrayOp { SetIcon, SetTooltip, SetVisible, SetMenu, SetTrigger };

struct TrayTask {
    TrayOp op = TrayOp::SetTooltip;
    std::wstring text;               // SetIcon 的路径 / SetTooltip 文本
    bool visible = true;             // SetVisible
    int32_t trigger = 1;             // SetTrigger
    std::vector<TrayMenuItem> menu;  // SetMenu
};

enum class TrayInit { Pending, Ok, Failed };

std::mutex g_tray_mutex;
std::condition_variable g_tray_cv;
std::deque<TrayTask> g_tray_tasks;             // 待窗口线程执行（互斥保护）
std::atomic<HWND> g_tray_hwnd{nullptr};        // 托盘窗口（就绪后置位）
std::thread* g_tray_thread = nullptr;          // 堆指针，避免静态析构 terminate
TrayInit g_tray_init = TrayInit::Pending;
std::atomic<bool> g_tray_stop{false};          // 线程启动期请求退出

// ── 以下仅托盘窗口线程访问 ────────────────────────────────────────
NOTIFYICONDATAW g_tray_nid{};
HMENU g_tray_menu = nullptr;
HICON g_tray_icon = nullptr;
bool g_tray_icon_owned = false;
bool g_tray_icon_added = false;
bool g_tray_visible = true;
std::wstring g_tray_tooltip;
int32_t g_tray_trigger = 1;  // 0=左键唤菜单 1=右键唤菜单（默认）
UINT g_tray_taskbar_created = 0;

LRESULT CALLBACK trayWndProc(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam);

// 按路径加载 .ico：失败回退系统默认图标（非自有，不销毁）。
HICON loadTrayIcon(const std::wstring& path, bool* owned) {
    HICON icon = nullptr;
    if (!path.empty()) {
        const int cx = ::GetSystemMetrics(SM_CXSMICON);
        const int cy = ::GetSystemMetrics(SM_CYSMICON);
        icon = reinterpret_cast<HICON>(::LoadImageW(
            nullptr, path.c_str(), IMAGE_ICON, cx, cy, LR_LOADFROMFILE));
    }
    if (icon != nullptr) {
        *owned = true;
        return icon;
    }
    *owned = false;
    // IDI_APPLICATION 的 ANSI 展开依赖 UNICODE 宏；显式用宽字符资源。
    return ::LoadIconW(nullptr, MAKEINTRESOURCEW(32512));
}

// 依据当前状态同步托盘图标（新增/修改/删除）。
void traySync() {
    if (g_tray_hwnd.load(std::memory_order_relaxed) == nullptr) return;
    g_tray_nid.cbSize = sizeof(NOTIFYICONDATAW);
    g_tray_nid.hWnd = g_tray_hwnd.load(std::memory_order_relaxed);
    g_tray_nid.uID = kTrayIconId;
    g_tray_nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    g_tray_nid.uCallbackMessage = kTrayCallback;
    g_tray_nid.hIcon = g_tray_icon != nullptr
                           ? g_tray_icon
                           : ::LoadIconW(nullptr, MAKEINTRESOURCEW(32512));
    ::lstrcpynW(g_tray_nid.szTip, g_tray_tooltip.c_str(),
                static_cast<int>(ARRAYSIZE(g_tray_nid.szTip)));
    if (g_tray_visible) {
        if (g_tray_icon_added) {
            ::Shell_NotifyIconW(NIM_MODIFY, &g_tray_nid);
        } else if (::Shell_NotifyIconW(NIM_ADD, &g_tray_nid)) {
            g_tray_icon_added = true;
        }
    } else if (g_tray_icon_added) {
        ::Shell_NotifyIconW(NIM_DELETE, &g_tray_nid);
        g_tray_icon_added = false;
    }
}

void trayApplyIcon(const std::wstring& path) {
    bool owned = false;
    HICON icon = loadTrayIcon(path, &owned);
    if (g_tray_icon_owned && g_tray_icon != nullptr) {
        ::DestroyIcon(g_tray_icon);
    }
    g_tray_icon = icon;
    g_tray_icon_owned = owned;
    traySync();
}

void trayRebuildMenu(const std::vector<TrayMenuItem>& items) {
    if (g_tray_menu != nullptr) {
        ::DestroyMenu(g_tray_menu);
        g_tray_menu = nullptr;
    }
    if (items.empty()) return;  // count==0 清除
    HMENU menu = ::CreatePopupMenu();
    if (menu == nullptr) return;
    for (const auto& item : items) {
        if (item.id == 0) {
            ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
            continue;
        }
        UINT flags = MF_STRING;
        if (!item.enabled) flags |= MF_GRAYED;
        if (item.checked == 1) flags |= MF_CHECKED;
        ::AppendMenuW(menu, flags, static_cast<UINT_PTR>(item.id),
                      item.label.c_str());
    }
    g_tray_menu = menu;
}

void trayShowMenu(HWND hwnd) {
    if (g_tray_menu == nullptr) return;
    POINT pt{};
    if (!::GetCursorPos(&pt)) return;
    ::SetForegroundWindow(hwnd);  // TrackPopupMenu 前台要求
    ::TrackPopupMenu(g_tray_menu, TPM_RIGHTBUTTON, pt.x, pt.y, 0, hwnd, nullptr);
    ::PostMessageW(hwnd, WM_NULL, 0, 0);  // 收起菜单
}

void trayExec(const TrayTask& task) {
    switch (task.op) {
        case TrayOp::SetIcon:
            trayApplyIcon(task.text);
            break;
        case TrayOp::SetTooltip:
            g_tray_tooltip = task.text;
            traySync();
            break;
        case TrayOp::SetVisible:
            g_tray_visible = task.visible;
            traySync();
            break;
        case TrayOp::SetMenu:
            trayRebuildMenu(task.menu);
            break;
        case TrayOp::SetTrigger:
            g_tray_trigger = task.trigger;
            break;
    }
}

// 仅窗口线程：取出并执行所有已入队任务。
void trayDrain() {
    std::deque<TrayTask> tasks;
    {
        std::lock_guard<std::mutex> lock(g_tray_mutex);
        tasks.swap(g_tray_tasks);
    }
    for (const auto& task : tasks) trayExec(task);
}

LRESULT CALLBACK trayWndProc(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam) {
    if (g_tray_taskbar_created != 0 && msg == g_tray_taskbar_created) {
        // 资源管理器重启：重新添加图标（否则托盘项消失）。
        g_tray_icon_added = false;
        traySync();
        return 0;
    }
    if (msg == kTrayTask) {
        trayDrain();
        return 0;
    }
    if (msg == kTrayQuit) {
        ::PostQuitMessage(0);
        return 0;
    }
    if (msg == kTrayCallback) {
        switch (static_cast<UINT>(lparam)) {
            case WM_LBUTTONUP:
                if (g_tray_trigger == 0) {
                    trayShowMenu(hwnd);  // 左键唤菜单（不再发 CLICK）
                } else {
                    dispatch(makeTrayClick(EVENT_TRAY_CLICK));
                }
                return 0;
            case WM_LBUTTONDBLCLK:
                if (g_tray_trigger == 0) {
                    trayShowMenu(hwnd);
                } else {
                    dispatch(makeTrayClick(EVENT_TRAY_DOUBLE_CLICK));
                }
                return 0;
            case WM_RBUTTONUP:
                if (g_tray_trigger == 1) {
                    trayShowMenu(hwnd);  // 右键唤菜单（不再发 RIGHT_CLICK）
                } else {
                    dispatch(makeTrayClick(EVENT_TRAY_RIGHT_CLICK));
                }
                return 0;
            default:
                return 0;
        }
    }
    if (msg == WM_COMMAND) {
        const int32_t id = static_cast<int32_t>(LOWORD(wparam));
        if (id > 0) dispatch(makeTrayMenuCommand(id));
        return 0;
    }
    return ::DefWindowProcW(hwnd, msg, wparam, lparam);
}

void trayThreadProc() {
    const HINSTANCE inst = ::GetModuleHandleW(nullptr);
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.style = CS_DBLCLKS;
    wc.lpfnWndProc = trayWndProc;
    wc.hInstance = inst;
    wc.lpszClassName = kTrayClass;
    ::RegisterClassExW(&wc);  // 已注册返回 0，忽略

    g_tray_trigger = 1;
    g_tray_visible = true;
    g_tray_icon_added = false;
    g_tray_taskbar_created = ::RegisterWindowMessageW(L"TaskbarCreated");

    const HWND hwnd = ::CreateWindowExW(
        WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, kTrayClass, L"ArchoeraMvsync.Tray",
        WS_POPUP, 0, 0, 0, 0, nullptr, nullptr, inst, nullptr);
    {
        std::lock_guard<std::mutex> lock(g_tray_mutex);
        g_tray_hwnd.store(hwnd, std::memory_order_release);
        g_tray_init = hwnd != nullptr ? TrayInit::Ok : TrayInit::Failed;
    }
    g_tray_cv.notify_all();
    if (hwnd == nullptr) return;

    trayDrain();  // 处理窗口就绪前入队的任务

    // stop 覆盖「窗口尚未创建时 trayDestroy 已到达」的启动期竞态。
    if (!g_tray_stop.load(std::memory_order_acquire)) {
        MSG msg;
        while (::GetMessageW(&msg, nullptr, 0, 0) > 0) {
            ::TranslateMessage(&msg);
            ::DispatchMessageW(&msg);
        }
    }

    if (g_tray_icon_added) {
        ::Shell_NotifyIconW(NIM_DELETE, &g_tray_nid);
        g_tray_icon_added = false;
    }
    if (g_tray_menu != nullptr) {
        ::DestroyMenu(g_tray_menu);
        g_tray_menu = nullptr;
    }
    if (g_tray_icon_owned && g_tray_icon != nullptr) {
        ::DestroyIcon(g_tray_icon);
    }
    g_tray_icon = nullptr;
    g_tray_icon_owned = false;
    g_tray_tooltip.clear();
    ::DestroyWindow(hwnd);
    ::UnregisterClassW(kTrayClass, inst);
    {
        std::lock_guard<std::mutex> lock(g_tray_mutex);
        g_tray_hwnd.store(nullptr, std::memory_order_release);
        g_tray_tasks.clear();
        g_tray_init = TrayInit::Pending;
    }
}

// UTF-8（带长度，不要求 NUL 结尾）→ 宽字符。
std::wstring utf8ToWideLen(const char* data, size_t len) {
    if (data == nullptr || len == 0) return std::wstring();
    const int n = ::MultiByteToWideChar(CP_UTF8, 0, data,
                                        static_cast<int>(len), nullptr, 0);
    if (n <= 0) return std::wstring();
    std::wstring out(static_cast<size_t>(n), L'\0');
    ::MultiByteToWideChar(CP_UTF8, 0, data, static_cast<int>(len), out.data(), n);
    return out;
}

// 入队并唤醒窗口线程（窗口未就绪时任务留待线程启动后 drain）。
void trayEnqueue(TrayTask task) {
    HWND hwnd = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_tray_mutex);
        g_tray_tasks.push_back(std::move(task));
        hwnd = g_tray_hwnd.load(std::memory_order_acquire);
    }
    if (hwnd != nullptr) ::PostMessageW(hwnd, kTrayTask, 0, 0);
}

bool trayAlive() {
    std::lock_guard<std::mutex> lock(g_tray_mutex);
    return g_tray_thread != nullptr;
}

}  // namespace

// ── 后端接口 ──────────────────────────────────────────────────────

uint32_t caps() {
    return CAP_POWER_INHIBIT | CAP_POWER_SCREEN_STATE | CAP_WINDOW_STATE |
           CAP_MEDIA_SESSION | CAP_APP_INSTANCE | CAP_SYSTEM_ACCENT |
           CAP_SYSTEM_THEME | CAP_DEEP_LINK | CAP_REVEAL_PATH | CAP_TRAY |
           CAP_SECURE_FILE | CAP_ELEVATION | CAP_SESSION_END |
           CAP_WINDOW_CONTROL;
}

int32_t init() {
    setAumid();             // 显式 AUMID（媒体浮出/任务栏分组 + Toast 身份）
    ensureToastShortcut();  // Toast 前提：开始菜单快捷方式带同一 AUMID
    // 系统关机/注销早于首次窗口事件订阅：尽早子类化顶层窗口，确保
    // WM_QUERYENDSESSION 能被收到（失败无妨，windowSetEvents 会再试）。
    subclassWindow();
    // 协议唤醒：冷启动 argv 中的 URI 先入队；隐藏消息窗口只在**首实例**
    // 通过 appInstanceAcquire 后创建（见下方），避免第二实例建同名窗口后
    // 把自己的 URI 投回自己。
    {
        const std::string cold =
            extractUrlFromCommandLine(::GetCommandLineW());
        if (!cold.empty()) {
            std::lock_guard<std::mutex> lock(g_deeplink_mutex);
            g_deeplink_pending = cold;
        }
    }
#ifdef ARCHOERA_WINRT
    winrt_smtc::probe();  // 确认 DLL 已加载（写日志，便于排查）
#endif
    return OK;
}

int32_t shutdown() {
    g_inhibit_want.store(false, std::memory_order_release);
    g_inhibit_run.store(false, std::memory_order_release);
    if (g_inhibit_thread != nullptr) {
        if (g_inhibit_thread->joinable()) g_inhibit_thread->join();
        delete g_inhibit_thread;
        g_inhibit_thread = nullptr;
    }
    unregisterScreen();
    // 先停事件（WM_CLOSE 不再上报），再还原 wndproc；避免收尾期仍向已释放的
    // Dart listener 投递关闭请求。
    g_window_events.store(false, std::memory_order_release);
    unsubclassWindow();
    g_fullscreen_active = false;
    g_min_width.store(0, std::memory_order_release);
    g_min_height.store(0, std::memory_order_release);
#ifdef ARCHOERA_WINRT
    winrt_smtc::deinit();
#endif
    g_accent_on.store(false, std::memory_order_release);
    if (g_accent_thread != nullptr) {
        if (g_accent_thread->joinable()) g_accent_thread->join();
        delete g_accent_thread;
        g_accent_thread = nullptr;
    }
    if (g_instance_mutex != nullptr) {
        ::CloseHandle(g_instance_mutex);
        g_instance_mutex = nullptr;
    }
    destroyDeepLinkWindow();
    trayDestroy();  // 移除托盘图标并回收窗口线程（幂等）
    g_screen_events.store(false, std::memory_order_release);
    g_window_events.store(false, std::memory_order_release);
    return OK;
}

int32_t powerSetSleepInhibit(int32_t on) {
    if (g_inhibit_thread == nullptr) {
        g_inhibit_run.store(true, std::memory_order_release);
        try {
            g_inhibit_thread = new std::thread(inhibitThread);
        } catch (...) {
            g_inhibit_run.store(false, std::memory_order_release);
            return ERR_BACKEND;
        }
    }
    g_inhibit_want.store(on != 0, std::memory_order_release);
    return OK;
}

int32_t powerSetScreenEvents(int32_t on) {
    if (on != 0) {
        const int32_t rc = registerScreen();
        if (rc != OK) return rc;
        g_screen_events.store(true, std::memory_order_release);
    } else {
        g_screen_events.store(false, std::memory_order_release);
    }
    return OK;
}

int32_t windowSetEvents(int32_t on) {
    if (on != 0) {
        const int32_t rc = subclassWindow();
        if (rc != OK) return rc;
        // 重新订阅：状态位与激活语义都回到「未知」，由首帧查询给出初值。
        g_emitted_flags.store(0xFFFFFFFFu, std::memory_order_release);
        g_activation_known.store(false, std::memory_order_release);
        g_window_activated.store(false, std::memory_order_release);
        g_app_activated.store(false, std::memory_order_release);
        g_window_events.store(true, std::memory_order_release);
        emitWindow();  // 立即给初值
    } else {
        g_window_events.store(false, std::memory_order_release);
    }
    return OK;
}

int32_t mediaSetTrack(const AplTrackMeta* meta) {
#ifdef ARCHOERA_WINRT
    if (winrt_smtc::init() != OK) return ERR_BACKEND;
    winrt_smtc::setTrack(meta);
    return OK;
#else
    (void)meta;
    return ERR_UNSUPPORTED;
#endif
}

int32_t mediaSetPlayback(int32_t state, int64_t position_ms, double speed,
                         double, int32_t, int32_t) {
#ifdef ARCHOERA_WINRT
    if (winrt_smtc::init() != OK) return ERR_BACKEND;
    winrt_smtc::setPlayback(state, position_ms, speed);
    return OK;
#else
    (void)state;
    (void)position_ms;
    (void)speed;
    return ERR_UNSUPPORTED;
#endif
}

int32_t mediaSetWindow(int64_t) {
    // 窗口句柄由 findFlutterWindow 自动发现（Dart 无需传）；保留 ABI 槽位。
    return OK;
}

int32_t appInstanceAcquire() {
    if (g_instance_mutex != nullptr) {
        ensureDeepLinkWindow(); // 幂等：保证隐藏窗口/共享内存存在
        return 1;
    }
    HANDLE h = ::CreateMutexW(nullptr, FALSE, L"Local\\ArchoeraMvsync.SingleInstance");
    if (h == nullptr) return ERR_BACKEND;
    if (::GetLastError() == ERROR_ALREADY_EXISTS) {
        ::CloseHandle(h);
        return 0;  // 已有实例持有
    }
    g_instance_mutex = h;
    // 只有首实例接收次实例转发；第二实例不建隐藏窗口（否则 FindWindow
    // 可能命中自己，URI 回环后随第二实例退出而丢失）。
    ensureDeepLinkWindow();
    return 1;
}

int32_t protocolRegister(const char* scheme) {
    return protocolRegisterWin(scheme);
}

int32_t protocolUnregister(const char* scheme) {
    return protocolUnregisterWin(scheme);
}

int32_t deepLinkTake(AplString* out) { return deepLinkTakeWin(out); }

int32_t deepLinkForward() { return deepLinkForwardWin(); }

int32_t windowActivate() {
    if (findFlutterWindow() == nullptr) return ERR_BACKEND;
    activateFlutterWindow();
    return OK;
}

// ── 窗口控制（ABI v10）────────────────────────────────────────────
// 输入输出全是逻辑像素（DIP）；内部按窗口 DPI 换算后再交给 Win32。
int32_t windowSetSize(int32_t w, int32_t h) {
    if (w <= 0 || h <= 0) return ERR_STATE;
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    const UINT dpi = windowDpi(hwnd);
    if (!::SetWindowPos(hwnd, nullptr, 0, 0, dipToPx(w, dpi), dipToPx(h, dpi),
                        SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE)) {
        return ERR_BACKEND;
    }
    return OK;
}

int32_t windowSetMinSize(int32_t w, int32_t h) {
    if (w < 0 || h < 0) return ERR_STATE;
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    g_min_width.store(w, std::memory_order_release);
    g_min_height.store(h, std::memory_order_release);
    // 若当前窗口小于新下限，立即放大到下限（最小化/最大化/全屏时不干预，
    // 系统会在还原时重新查询 WM_GETMINMAXINFO）。
    if (!::IsIconic(hwnd) && !::IsZoomed(hwnd) && !g_fullscreen_active) {
        RECT wr{};
        if (::GetWindowRect(hwnd, &wr) != 0) {
            const UINT dpi = windowDpi(hwnd);
            const int cur_w = static_cast<int>(wr.right - wr.left);
            const int cur_h = static_cast<int>(wr.bottom - wr.top);
            const int min_w = w > 0 ? dipToPx(w, dpi) : 0;
            const int min_h = h > 0 ? dipToPx(h, dpi) : 0;
            const int new_w = min_w > cur_w ? min_w : cur_w;
            const int new_h = min_h > cur_h ? min_h : cur_h;
            if (new_w != cur_w || new_h != cur_h) {
                ::SetWindowPos(hwnd, nullptr, 0, 0, new_w, new_h,
                               SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
            }
        }
    }
    return OK;
}

int32_t windowCenter() {
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    RECT wr{};
    if (::GetWindowRect(hwnd, &wr) == 0) return ERR_BACKEND;
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    const HMONITOR mon = ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
    if (mon == nullptr || ::GetMonitorInfoW(mon, &mi) == 0) return ERR_BACKEND;
    const RECT& wa = mi.rcWork;
    const int w = static_cast<int>(wr.right - wr.left);
    const int h = static_cast<int>(wr.bottom - wr.top);
    const int x = wa.left + (static_cast<int>(wa.right - wa.left) - w) / 2;
    const int y = wa.top + (static_cast<int>(wa.bottom - wa.top) - h) / 2;
    if (!::SetWindowPos(hwnd, nullptr, x, y, 0, 0,
                        SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE)) {
        return ERR_BACKEND;
    }
    return OK;
}

int32_t windowShow() {
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    ::ShowWindow(hwnd, ::IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
    ::SetForegroundWindow(hwnd);
    return OK;
}

int32_t windowHide() {
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    ::ShowWindow(hwnd, SW_HIDE);
    return OK;
}

int32_t windowMinimize() {
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    ::ShowWindow(hwnd, SW_MINIMIZE);
    return OK;
}

int32_t windowRestore() {
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    if (::IsIconic(hwnd)) {
        ::ShowWindow(hwnd, SW_RESTORE);
    } else {
        ::ShowWindow(hwnd, SW_SHOW);
    }
    ::SetForegroundWindow(hwnd);
    return OK;
}

int32_t windowSetMaximized(int32_t on) {
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    if (on != 0) {
        if (!::IsZoomed(hwnd)) ::ShowWindow(hwnd, SW_MAXIMIZE);
    } else if (::IsZoomed(hwnd)) {
        ::ShowWindow(hwnd, SW_RESTORE);
    }
    return OK;
}

int32_t windowSetFullscreen(int32_t on) {
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    const bool want = on != 0;
    if (want == g_fullscreen_active) return OK;

    if (want) {
        // 入全屏：快照原样式 + 摆放位置，再切成无标题栏/无边框并覆盖整块显示器。
        g_fullscreen_style = ::GetWindowLongPtrW(hwnd, GWL_STYLE);
        g_fullscreen_placement = {};
        g_fullscreen_placement.length = sizeof(g_fullscreen_placement);
        const bool has_placement =
            ::GetWindowPlacement(hwnd, &g_fullscreen_placement) != 0;
        if (!has_placement) g_fullscreen_placement.length = 0;
        ::GetWindowRect(hwnd, &g_fullscreen_rect);
        const LONG_PTR style = g_fullscreen_style & ~kFrameStyleBits;
        ::SetWindowLongPtrW(hwnd, GWL_STYLE, style);
        MONITORINFO mi{};
        mi.cbSize = sizeof(mi);
        const HMONITOR mon =
            ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        RECT target = g_fullscreen_rect;
        if (mon != nullptr && ::GetMonitorInfoW(mon, &mi) != 0) {
            target = mi.rcMonitor;
        }
        if (!::SetWindowPos(
                hwnd, HWND_TOP, target.left, target.top,
                static_cast<int>(target.right - target.left),
                static_cast<int>(target.bottom - target.top),
                SWP_FRAMECHANGED | SWP_NOOWNERZORDER | SWP_NOACTIVATE)) {
            // 失败：样式已改，回滚并报告后端错误。
            ::SetWindowLongPtrW(hwnd, GWL_STYLE, g_fullscreen_style);
            ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                           SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE |
                               SWP_NOZORDER | SWP_NOACTIVATE);
            return ERR_BACKEND;
        }
        g_fullscreen_active = true;
    } else {
        // 退全屏：先恢复样式再恢复摆放（含最大化/最小化状态）。
        if (g_fullscreen_style != 0) {
            ::SetWindowLongPtrW(hwnd, GWL_STYLE, g_fullscreen_style);
        }
        ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                       SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE |
                           SWP_NOZORDER | SWP_NOACTIVATE);
        if (g_fullscreen_placement.length != 0) {
            ::SetWindowPlacement(hwnd, &g_fullscreen_placement);
        } else if (g_fullscreen_rect.right > g_fullscreen_rect.left) {
            ::SetWindowPos(hwnd, nullptr, g_fullscreen_rect.left,
                           g_fullscreen_rect.top,
                           static_cast<int>(g_fullscreen_rect.right -
                                           g_fullscreen_rect.left),
                           static_cast<int>(g_fullscreen_rect.bottom -
                                           g_fullscreen_rect.top),
                           SWP_NOZORDER | SWP_NOACTIVATE);
        }
        g_fullscreen_active = false;
        g_fullscreen_style = 0;
    }
    emitWindow();  // 状态事件继续工作（全屏判定看样式 + 显示器矩形）
    return OK;
}

int32_t windowSetAlwaysOnTop(int32_t on) {
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    if (!::SetWindowPos(hwnd, on != 0 ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0,
                        0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE)) {
        return ERR_BACKEND;
    }
    return OK;
}

int32_t windowSetResizable(int32_t on) {
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    LONG_PTR style = ::GetWindowLongPtrW(hwnd, GWL_STYLE);
    if (on != 0) {
        style |= (WS_THICKFRAME | WS_MAXIMIZEBOX);
    } else {
        style &= ~(WS_THICKFRAME | WS_MAXIMIZEBOX);
    }
    ::SetWindowLongPtrW(hwnd, GWL_STYLE, style);
    if (on == 0 && ::IsZoomed(hwnd) != 0) ::ShowWindow(hwnd, SW_RESTORE);
    ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                   SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE |
                       SWP_NOZORDER | SWP_NOACTIVATE);
    emitWindow();
    return OK;
}

int32_t windowSetDecor(int32_t mode) {
    if (mode < APL_WINDOW_DECOR_SYSTEM || mode > APL_WINDOW_DECOR_BORDERLESS) {
        return ERR_STATE;
    }
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    // 全屏期间样式由 fullscreen 自己拥有；退出全屏会恢复入全屏前的装饰。
    if (g_fullscreen_active) return OK;
    LONG_PTR style = ::GetWindowLongPtrW(hwnd, GWL_STYLE);
    style &= ~(kFrameStyleBits | WS_POPUP);
    switch (mode) {
        case APL_WINDOW_DECOR_SYSTEM:
            style |= WS_CAPTION | WS_THICKFRAME | WS_SYSMENU |
                     WS_MINIMIZEBOX | WS_MAXIMIZEBOX;
            break;
        case APL_WINDOW_DECOR_CAPTION:
            // 无标题栏（摘掉 WS_CAPTION），保留 WS_THICKFRAME 可缩放边框；
            // 标题栏按钮由自绘 UI 接管（无 caption 时系统不会绘制它们）。
            style |= WS_THICKFRAME | WS_SYSMENU | WS_MINIMIZEBOX |
                     WS_MAXIMIZEBOX;
            break;
        case APL_WINDOW_DECOR_BORDERLESS:
        default:
            // 无边框：只摘掉边框样式，保持 WS_OVERLAPPED 基类（不改 WS_POPUP，
            // 否则窗口会从任务栏消失）；窗口按钮由自绘 UI 接管。
            break;
    }
    ::SetWindowLongPtrW(hwnd, GWL_STYLE, style);
    ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                   SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE |
                       SWP_NOZORDER | SWP_NOACTIVATE);
    emitWindow();
    return OK;
}

int32_t windowSetMaterial(int32_t material) {
    if (material < APL_WINDOW_MATERIAL_NONE ||
        material > APL_WINDOW_MATERIAL_ACRYLIC) {
        return ERR_STATE;
    }
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;

    // Windows 11 22H2+：DWMWA_SYSTEMBACKDROP_TYPE (38)
    //   0=Auto 1=None 2=Mica 3=Acrylic 4=Tabbed
    const DWORD kDwmwaUseImmersiveDarkMode = 20;
    const DWORD kDwmwaSystemBackdropType = 38;
    BOOL dark = TRUE;
    ::DwmSetWindowAttribute(hwnd, kDwmwaUseImmersiveDarkMode, &dark,
                            sizeof(dark));
    int backdrop = 1;  // DWMSBT_NONE
    if (material == APL_WINDOW_MATERIAL_MICA) backdrop = 2;
    if (material == APL_WINDOW_MATERIAL_ACRYLIC) backdrop = 3;
    HRESULT hr = ::DwmSetWindowAttribute(hwnd, kDwmwaSystemBackdropType,
                                         &backdrop, sizeof(backdrop));

    // 旧版 Windows 10 / 11 21H2 回退：SetWindowCompositionAttribute
    // ACCENT_ENABLE_BLURBEHIND / ACCENT_ENABLE_ACRYLICBLURBEHIND。
    if (FAILED(hr) && material != APL_WINDOW_MATERIAL_NONE) {
        struct AccentPolicyLocal {
            int accentState;
            int accentFlags;
            DWORD gradientColor;
            int animationId;
        };
        struct WindowCompositionAttribDataLocal {
            int attrib;
            void* data;
            size_t sizeOfData;
        };
        using SetWindowCompositionAttributeFn =
            BOOL(WINAPI*)(HWND, WindowCompositionAttribDataLocal*);
        HMODULE user32 = ::GetModuleHandleW(L"user32.dll");
        auto fn = user32 != nullptr
                      ? reinterpret_cast<SetWindowCompositionAttributeFn>(
                            ::GetProcAddress(user32,
                                             "SetWindowCompositionAttribute"))
                      : nullptr;
        if (fn != nullptr) {
            AccentPolicyLocal policy{};
            policy.accentState = material == APL_WINDOW_MATERIAL_ACRYLIC ? 4 : 3;
            policy.accentFlags = 2;
            policy.gradientColor = 0x00000000;
            WindowCompositionAttribDataLocal data{19, &policy, sizeof(policy)};
            hr = fn(hwnd, &data) ? S_OK : E_FAIL;
        }
    }

    // 让 DWM 背景延伸到客户区（Flutter 内容若为透明/半透明即可透出材质）。
    MARGINS margins{-1, -1, -1, -1};
    ::DwmExtendFrameIntoClientArea(hwnd, &margins);
    ::SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                   SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE |
                       SWP_NOZORDER | SWP_NOACTIVATE);
    return SUCCEEDED(hr) ? OK : ERR_BACKEND;
}

// 位置越界矫正：目标矩形与「最近显示器」的工作区相交就原样应用（多屏 / 负坐标
// 布局不受影响——MonitorFromPoint 在点落在某块屏上时返回那块屏），只有完全越界
// （拔掉外接屏 / 分辨率变小 / 旧偏好来自另一套布局）才把原点拉回该工作区内。
POINT clampOriginToWorkArea(HWND hwnd, POINT want) {
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    HMONITOR mon = ::MonitorFromPoint(want, MONITOR_DEFAULTTONEAREST);
    if (mon == nullptr || ::GetMonitorInfoW(mon, &mi) == 0) return want;
    const RECT work = mi.rcWork;
    RECT wr{};
    int w = 0;
    int h = 0;
    if (::GetWindowRect(hwnd, &wr) != 0) {
        w = static_cast<int>(wr.right - wr.left);
        h = static_cast<int>(wr.bottom - wr.top);
    }
    RECT target{want.x, want.y, want.x + w, want.y + h};
    RECT inter{};
    if (::IntersectRect(&inter, &target, &work) != 0 && !::IsRectEmpty(&inter)) {
        return want;
    }
    POINT out = want;
    const int max_x = static_cast<int>(work.right) - w;
    const int max_y = static_cast<int>(work.bottom) - h;
    if (out.x > max_x) out.x = max_x > work.left ? max_x : work.left;
    if (out.x < work.left) out.x = work.left;
    if (out.y > max_y) out.y = max_y > work.top ? max_y : work.top;
    if (out.y < work.top) out.y = work.top;
    return out;
}

int32_t windowGetPosition(int32_t* x, int32_t* y) {
    if (x == nullptr || y == nullptr) return ERR_STATE;
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    RECT wr{};
    if (::GetWindowRect(hwnd, &wr) == 0) return ERR_BACKEND;
    const UINT dpi = windowDpi(hwnd);
    *x = pxToDip(static_cast<int32_t>(wr.left), dpi);
    *y = pxToDip(static_cast<int32_t>(wr.top), dpi);
    return OK;
}

int32_t windowSetPosition(int32_t x, int32_t y) {
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    const UINT dpi = windowDpi(hwnd);
    POINT want{};
    want.x = dipToPx(x, dpi);
    want.y = dipToPx(y, dpi);
    const POINT at = clampOriginToWorkArea(hwnd, want);
    if (!::SetWindowPos(hwnd, nullptr, at.x, at.y, 0, 0,
                        SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE)) {
        return ERR_BACKEND;
    }
    return OK;
}

// ABI v11：外框尺寸（与 windowSetSize 的 SetWindowPos 口径一致），DIP。
int32_t windowGetSize(int32_t* w, int32_t* h) {
    if (w == nullptr || h == nullptr) return ERR_STATE;
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    RECT wr{};
    if (::GetWindowRect(hwnd, &wr) == 0) return ERR_BACKEND;
    const UINT dpi = windowDpi(hwnd);
    *w = pxToDip(static_cast<int32_t>(wr.right - wr.left), dpi);
    *h = pxToDip(static_cast<int32_t>(wr.bottom - wr.top), dpi);
    return OK;
}

// 自绘标题栏拖拽：走 Win32 非客户区命中测试，获得系统原生拖拽/吸附行为。
int32_t windowStartDrag() {
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    ::ReleaseCapture();
    ::SendMessageW(hwnd, WM_NCLBUTTONDOWN, HTCAPTION, 0);
    return OK;
}

int32_t windowStartResize(int32_t edge) {
    HWND hwnd = windowHandle();
    if (hwnd == nullptr) return ERR_BACKEND;
    int hit = 0;
    switch (edge) {
        case APL_WINDOW_EDGE_TOP_LEFT:
            hit = HTTOPLEFT;
            break;
        case APL_WINDOW_EDGE_TOP:
            hit = HTTOP;
            break;
        case APL_WINDOW_EDGE_TOP_RIGHT:
            hit = HTTOPRIGHT;
            break;
        case APL_WINDOW_EDGE_LEFT:
            hit = HTLEFT;
            break;
        case APL_WINDOW_EDGE_RIGHT:
            hit = HTRIGHT;
            break;
        case APL_WINDOW_EDGE_BOTTOM_LEFT:
            hit = HTBOTTOMLEFT;
            break;
        case APL_WINDOW_EDGE_BOTTOM:
            hit = HTBOTTOM;
            break;
        case APL_WINDOW_EDGE_BOTTOM_RIGHT:
            hit = HTBOTTOMRIGHT;
            break;
        default:
            return ERR_STATE;
    }
    ::ReleaseCapture();
    ::SendMessageW(hwnd, WM_NCLBUTTONDOWN, hit, 0);
    return OK;
}

int32_t windowRequestClose() {
    // 只投递事件，不关窗。
    dispatch(makeWindowCloseRequest(WINDOW_CLOSE));
    return OK;
}

int32_t windowStopEvents() { return windowSetEvents(0); }

bool systemAccent(int32_t* r, int32_t* g, int32_t* b) {
#ifdef ARCHOERA_WINRT
    // 1) 官方 API：UISettings.GetColorValue(UIColorType::Accent)（返回 Windows.UI.Color）
    try {
        try {
            winrt::init_apartment(winrt::apartment_type::multi_threaded);
        } catch (...) {
        }
        winrt::Windows::UI::ViewManagement::UISettings settings;
        const auto color = settings.GetColorValue(
            winrt::Windows::UI::ViewManagement::UIColorType::Accent);
        if (color.A != 0 || color.R != 0 || color.G != 0 || color.B != 0) {
            if (r != nullptr) *r = static_cast<int32_t>(color.R);
            if (g != nullptr) *g = static_cast<int32_t>(color.G);
            if (b != nullptr) *b = static_cast<int32_t>(color.B);
            return true;
        }
    } catch (...) {
    }
#endif
    // 2) 注册表 DWM\AccentColor：DWORD 按 ABGR 存（0xAABBGGRR）→ R=低字节
    DWORD v = 0;
    if (readDwmDword(L"AccentColor", &v)) {
        if (r != nullptr) *r = static_cast<int32_t>(v & 0xFF);
        if (g != nullptr) *g = static_cast<int32_t>((v >> 8) & 0xFF);
        if (b != nullptr) *b = static_cast<int32_t>((v >> 16) & 0xFF);
        return true;
    }
    // 3) 回退：DWM 着色色（0xAARRGGBB）
    DWORD c = 0;
    BOOL blend = FALSE;
    if (::DwmGetColorizationColor(&c, &blend) == S_OK && c != 0) {
        if (r != nullptr) *r = static_cast<int32_t>((c >> 16) & 0xFF);
        if (g != nullptr) *g = static_cast<int32_t>((c >> 8) & 0xFF);
        if (b != nullptr) *b = static_cast<int32_t>(c & 0xFF);
        return true;
    }
    return false;
}

int32_t systemAccentSetEvents(bool on) {
    const bool was = g_accent_on.exchange(on, std::memory_order_acq_rel);
    if (on && !was) {
        try {
            g_accent_thread = new std::thread(accentThread);
        } catch (...) {
            g_accent_on.store(false, std::memory_order_release);
            return ERR_BACKEND;
        }
    }
    return OK;
}

int32_t systemThemeSetEvents(bool on) {
    const bool was = g_theme_on.exchange(on, std::memory_order_acq_rel);
    if (on && !was) {
        try {
            g_theme_thread = new std::thread(themeThread);
        } catch (...) {
            g_theme_on.store(false, std::memory_order_release);
            return ERR_BACKEND;
        }
    }
    return OK;
}

int32_t notify(const char* title, const char* body) {
#ifdef ARCHOERA_WINRT
    if (toastNative(title, body)) return OK;
#endif
    messageBox(title, body);
    return OK;
}

int32_t revealPath(const char* path) {
    if (path == nullptr || *path == '\0') return ERR_STATE;
    const std::wstring w = utf8ToWideLocal(path);
    if (w.empty()) return ERR_BACKEND;
    const DWORD attrs = ::GetFileAttributesW(w.c_str());
    if (attrs == INVALID_FILE_ATTRIBUTES) return ERR_BACKEND;  // 路径不存在
    if ((attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) {
        // 目录：直接用文件管理器打开。
        const auto r = reinterpret_cast<INT_PTR>(::ShellExecuteW(
            nullptr, L"open", w.c_str(), nullptr, nullptr, SW_SHOWNORMAL));
        return r > 32 ? OK : ERR_BACKEND;
    }
    // 文件：打开所在目录并选中该文件。
    PIDLIST_ABSOLUTE pidl = ::ILCreateFromPathW(w.c_str());
    if (pidl == nullptr) return ERR_BACKEND;
    const HRESULT hr = ::SHOpenFolderAndSelectItems(pidl, 0, nullptr, 0);
    ::ILFree(pidl);
    return SUCCEEDED(hr) ? OK : ERR_BACKEND;
}

// ── 安全文件原语（Win32 CreateFileW；见 APL_CAP_SECURE_FILE）────────
// 打开后按**句柄**分类：仅普通磁盘文件放行（管道/字符设备/目录一律拒绝；
// allow_symlink==0 时以 FILE_FLAG_OPEN_REPARSE_POINT 打开并拒绝重解析点）。
static int32_t winClassifyHandle(HANDLE h, bool reject_reparse, int64_t max_bytes,
                                 uint64_t* out_size) {
    if (::GetFileType(h) != FILE_TYPE_DISK) return ERR_STATE;  // 管道/字符设备
    BY_HANDLE_FILE_INFORMATION info{};
    if (!::GetFileInformationByHandle(h, &info)) return ERR_BACKEND;
    if ((info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) return ERR_STATE;
    if (reject_reparse && (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
        return ERR_STATE;  // 符号链接/挂载点（O_NOFOLLOW 语义）
    }
    const uint64_t size =
        (static_cast<uint64_t>(info.nFileSizeHigh) << 32) | info.nFileSizeLow;
    if (max_bytes > 0 && size > static_cast<uint64_t>(max_bytes)) return ERR_STATE;
    if (out_size != nullptr) *out_size = size;
    return OK;
}

int32_t fileRead(const char* path, bool allow_symlink, int64_t max_bytes, uint8_t* out,
                 size_t* inout_len) {
    if (path == nullptr || inout_len == nullptr || max_bytes <= 0) return ERR_STATE;
    const std::wstring w = utf8ToWideLocal(path);
    if (w.empty()) return ERR_STATE;
    DWORD flags = FILE_ATTRIBUTE_NORMAL;
    if (!allow_symlink) flags |= FILE_FLAG_OPEN_REPARSE_POINT;
    HANDLE h = ::CreateFileW(w.c_str(), GENERIC_READ,
                             FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                             nullptr, OPEN_EXISTING, flags, nullptr);
    if (h == INVALID_HANDLE_VALUE) return ERR_BACKEND;
    uint64_t size = 0;
    const int32_t rc = winClassifyHandle(h, !allow_symlink, max_bytes, &size);
    if (rc != OK) {
        ::CloseHandle(h);
        return rc;
    }
    if (out == nullptr) {  // 探测大小
        ::CloseHandle(h);
        *inout_len = static_cast<size_t>(size);
        return OK;
    }
    if (*inout_len < static_cast<size_t>(size)) {
        ::CloseHandle(h);
        return ERR_STATE;
    }
    size_t got = 0;
    while (got < static_cast<size_t>(size)) {
        uint64_t remain = static_cast<uint64_t>(size) - got;
        DWORD want = remain > (1u << 20) ? (1u << 20) : static_cast<DWORD>(remain);
        DWORD rd = 0;
        if (!::ReadFile(h, out + got, want, &rd, nullptr)) {
            ::CloseHandle(h);
            return ERR_BACKEND;
        }
        if (rd == 0) break;  // 并发截断
        got += rd;
    }
    ::CloseHandle(h);
    *inout_len = got;
    return OK;
}

int32_t fileWriteAtomic(const char* path, const uint8_t* data, size_t len) {
    if (path == nullptr || (len > 0 && data == nullptr)) return ERR_STATE;
    const std::wstring w = utf8ToWideLocal(path);
    if (w.empty()) return ERR_STATE;
    // 同目录随机唯一临时名（CREATE_NEW 独占；预置同名符号链接会直接失败）。
    static std::atomic<uint64_t> counter{0};
    const uint64_t seq = counter.fetch_add(1, std::memory_order_relaxed);
    const std::wstring tmp = w + L".archoera-safe." +
                             std::to_wstring(::GetCurrentProcessId()) + L"." +
                             std::to_wstring(seq) + L".tmp";
    HANDLE h = ::CreateFileW(tmp.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW,
                             FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
    if (h == INVALID_HANDLE_VALUE) return ERR_BACKEND;
    bool ok = true;
    size_t written = 0;
    while (written < len) {
        size_t remain = len - written;
        DWORD want = remain > (1u << 20) ? (1u << 20) : static_cast<DWORD>(remain);
        DWORD wr = 0;
        if (!::WriteFile(h, data + written, want, &wr, nullptr)) {
            ok = false;
            break;
        }
        written += wr;
    }
    if (ok && !::FlushFileBuffers(h)) ok = false;
    ::CloseHandle(h);
    if (!ok) {
        ::DeleteFileW(tmp.c_str());
        return ERR_BACKEND;
    }
    // 原子替换目标（MOVEFILE_REPLACE_EXISTING：符号链接只被替换、不被穿透）。
    if (!::MoveFileExW(tmp.c_str(), w.c_str(),
                       MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        ::DeleteFileW(tmp.c_str());
        return ERR_BACKEND;
    }
    return OK;
}

// ── 系统托盘接口 ──────────────────────────────────────────────────

int32_t trayCreate(const char* icon_path) {
    if (icon_path == nullptr || *icon_path == '\0') return ERR_STATE;
    std::thread* fresh = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_tray_mutex);
        if (g_tray_thread == nullptr) {
            g_tray_init = TrayInit::Pending;
            g_tray_stop.store(false, std::memory_order_release);
            try {
                fresh = new std::thread(trayThreadProc);
            } catch (...) {
                g_tray_init = TrayInit::Failed;
                return ERR_BACKEND;
            }
            g_tray_thread = fresh;
        }
    }
    if (fresh != nullptr) {
        // 等待窗口就绪（同步返回真实成败）；后续调用异步投递即可。
        std::unique_lock<std::mutex> lock(g_tray_mutex);
        g_tray_cv.wait_for(lock, std::chrono::seconds(3),
                           [] { return g_tray_init != TrayInit::Pending; });
        if (g_tray_init != TrayInit::Ok) {
            g_tray_thread = nullptr;
            lock.unlock();
            if (fresh->joinable()) fresh->join();
            delete fresh;
            return ERR_BACKEND;
        }
    }
    TrayTask task;
    task.op = TrayOp::SetIcon;
    task.text = utf8ToWideLocal(icon_path);
    trayEnqueue(std::move(task));
    return OK;
}

int32_t trayDestroy() {
    std::thread* th = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_tray_mutex);
        th = g_tray_thread;
        g_tray_thread = nullptr;
    }
    if (th == nullptr) return OK;  // 幂等
    g_tray_stop.store(true, std::memory_order_release);
    const HWND hwnd = g_tray_hwnd.load(std::memory_order_acquire);
    if (hwnd != nullptr) ::PostMessageW(hwnd, kTrayQuit, 0, 0);
    if (th->joinable()) th->join();
    delete th;
    return OK;
}

int32_t traySetIcon(const char* icon_path) {
    if (icon_path == nullptr || *icon_path == '\0') return ERR_STATE;
    if (!trayAlive()) return ERR_STATE;
    TrayTask task;
    task.op = TrayOp::SetIcon;
    task.text = utf8ToWideLocal(icon_path);
    trayEnqueue(std::move(task));
    return OK;
}

int32_t traySetTooltip(const char* tooltip) {
    if (!trayAlive()) return ERR_STATE;
    TrayTask task;
    task.op = TrayOp::SetTooltip;
    if (tooltip != nullptr) task.text = utf8ToWideLocal(tooltip);
    trayEnqueue(std::move(task));
    return OK;
}

int32_t traySetVisible(bool visible) {
    if (!trayAlive()) return ERR_STATE;
    TrayTask task;
    task.op = TrayOp::SetVisible;
    task.visible = visible;
    trayEnqueue(std::move(task));
    return OK;
}

int32_t traySetMenu(const AplTrayMenuItem* items, int32_t count) {
    if (count < 0 || (count > 0 && items == nullptr)) return ERR_STATE;
    if (!trayAlive()) return ERR_STATE;
    TrayTask task;
    task.op = TrayOp::SetMenu;
    task.menu.reserve(static_cast<size_t>(count));
    for (int32_t i = 0; i < count; ++i) {
        TrayMenuItem item;
        item.id = items[i].id;
        item.enabled = items[i].enabled != 0;
        item.checked = items[i].checked;
        if (items[i].id != 0) {
            item.label =
                utf8ToWideLen(items[i].label.data, items[i].label.len);
        }
        task.menu.push_back(std::move(item));
    }
    trayEnqueue(std::move(task));
    return OK;
}

int32_t traySetMenuTrigger(int32_t trigger) {
    if (!trayAlive()) return ERR_STATE;
    TrayTask task;
    task.op = TrayOp::SetTrigger;
    task.trigger = trigger != 0 ? 1 : 0;
    trayEnqueue(std::move(task));
    return OK;
}

}  // namespace archoera
