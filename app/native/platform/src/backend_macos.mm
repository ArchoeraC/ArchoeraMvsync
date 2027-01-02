// ArchoeraMvsync 平台能力原生桥接
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! macOS 后端（ObjC++）：NSProcessInfo 防休眠抑制、NSWorkspace 熄屏通知、
//! NSWindow 窗口状态、MPNowPlayingInfoCenter + MPRemoteCommandCenter 媒体会话、
//! NSColor 系统主题色、文件锁单实例、NSUserNotification 系统提示、
//! NSStatusItem 系统托盘（菜单栏图标 + 上下文菜单）。
//!
//! 由 CMake 以 clang++（-fobjc-arc）编译，直接链接 AppKit/MediaPlayer/Foundation。

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <Foundation/Foundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <UserNotifications/UserNotifications.h>
#import <objc/runtime.h>

#include "backend.h"

#include "core.h"
#include "safe_file_posix.h"  // Linux/macOS 共用安全文件原语（header-only）

#include <fcntl.h>
#include <sys/file.h>
#include <sys/resource.h>
#include <unistd.h>

#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>

// 系统托盘 target 前置声明（定义见文件后部；全局强引用避免 target 被释放，
// 因为 NSControl.target / NSMenuItem.target 均为弱引用）。
@class ArchoeraTrayTarget;

// 窗口关闭委托代理（定义见 ArchoeraPlatformObserver 之后）：程序化挂到主窗口
// 上，拦截 windowShouldClose:，其余选择器原样转发给原 delegate。
@class ArchoeraWindowCloseDelegate;

namespace archoera {
// 进程硬化（SEC-48）：**定义必须置于任何 #if 之外**（理由同 backend_windows.cpp）。
int32_t hardenProcess() {
#ifdef NDEBUG
    // 仅禁 core：core dump 会把宿主内存中的明文凭据落盘（SEC-48）。
    // 不设 `PT_DENY_ATTACH`：它与血缘校验所用的 `proc_pidpath` 同族自伤（可能使子进程
    // 读不到父进程可执行文件路径），且 macOS 的 `task_for_pid` 默认即要求 root/entitlement
    // ——同用户读内存本就不可行，无需牺牲可用性。
    struct rlimit rl;
    rl.rlim_cur = 0;
    rl.rlim_max = 0;
    setrlimit(RLIMIT_CORE, &rl);
#endif
    return OK;
}

int32_t processElevation() {
    // Darwin 没有 Win32 式令牌提权：root / sudo 是唯一的提权形态。
    // `sudo` 下 getuid() 仍是原用户，故只检查有效 uid。
    return ::geteuid() == 0 ? APL_ELEVATION_ROOT : APL_ELEVATION_NONE;
}


// 推送一次当前系统强调色（定义见文件后部）；平台推送模型，Dart 不查询。
void pushAccent();

// 推送一次当前系统深浅色（定义见文件后部）；平台推送模型，Dart 不查询。
void pushTheme();

// 记录一条待处理 deep link（定义见文件后部；macOS 经 AppleEvent 投递）。
void setPendingDeepLink(const char* uri);

namespace {

std::atomic<bool> g_screen_events{false};
std::atomic<bool> g_window_events{false};
std::atomic<bool> g_accent_events{false};
std::atomic<bool> g_theme_events{false};
std::atomic<bool> g_theme_dark{false};
std::atomic<bool> g_theme_valid{false};
std::atomic<bool> g_minimized{false};
std::atomic<bool> g_focused{true};
std::atomic<bool> g_maximized{false};
std::atomic<bool> g_fullscreen{false};
std::atomic<bool> g_hidden{false};

// ── 窗口控制 / 关闭拦截（ABI v10）────────────────────────────────
// 主窗口事件订阅期间：delegate 代理强引用、原 delegate 保存、终止钩子 IMP。
// g_terminating 由 shutdown() 置位：已在退出流程中的 terminate: 直接走原实现，
// 不再上报（避免 session-end → 退出路径自我循环）。
std::atomic<bool> g_terminating{false};
id g_original_window_delegate = nil;
NSWindow* g_event_window = nil;
ArchoeraWindowCloseDelegate* g_window_close_delegate = nil;
IMP g_original_terminate_imp = nullptr;

// 关闭拦截函数（定义见文件后部；windowSetEvents 通过它们挂载/卸载）。
void installCloseInterception();
void removeCloseInterception();
void installTerminateHook();
void removeTerminateHook();

id g_activity = nil;
bool g_remote_registered = false;

// ── 系统托盘状态（所有 AppKit 访问均编组到主线程）────────────────────
NSStatusItem* g_tray_item = nil;    // 菜单栏状态项
NSMenu* g_tray_menu = nil;          // 当前上下文菜单
ArchoeraTrayTarget* g_tray_target = nil;  // 按钮/菜单项 action 目标
NSString* g_tray_tooltip = nil;     // 最近提示文本（重建时复用）
int32_t g_tray_trigger = 1;         // 0=左键唤出菜单；1=右键唤出菜单（默认）
bool g_tray_visible = true;         // 状态项可见性

// 窗口类通知是否来自本应用主窗口。AppKit 的 NSWindow 通知以 object:nil 观察，
// 会对**所有** NSWindow 投递（原生打开/保存面板、抽屉、状态项菜单窗口等），
// 不过滤就会用别的窗口状态覆盖主窗口快照（例如面板最小化被判成主窗口最小化，
// 直接停帧）。优先用订阅时解析出的主窗口，其次 mainWindow/keyWindow。
bool isOwnWindow(NSNotification* note) {
    id object = note.object;
    if (![object isKindOfClass:[NSWindow class]]) return false;
    NSWindow* window = (NSWindow*)object;
    NSWindow* target = g_event_window;
    if (target == nil) target = [NSApp mainWindow];
    if (target == nil) target = [NSApp keyWindow];
    return target != nil && window == target;
}

// 已推送状态位（bit0 minimized / bit1 focused / bit2 maximized / bit3 fullscreen /
// bit4 hidden）：拖动缩放会连发大量几何通知，状态没变就不再重复推送（与
// Windows/Linux 同一口径）。0xFFFFFFFF = 尚未推送（重新订阅时复位）。
std::atomic<uint32_t> g_emitted_flags{0xFFFFFFFFu};

void emitWindow() {
    if (!g_window_events.load(std::memory_order_acquire)) return;
    const bool minimized = g_minimized.load(std::memory_order_acquire);
    const bool focused = g_focused.load(std::memory_order_acquire);
    const bool maximized = g_maximized.load(std::memory_order_acquire);
    const bool fullscreen = g_fullscreen.load(std::memory_order_acquire);
    const bool hidden = g_hidden.load(std::memory_order_acquire);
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

}  // namespace
}  // namespace archoera

// ── 系统托盘 action 目标 ──────────────────────────────────────────
// 不设置 statusItem.menu（否则任何点击都被系统吞去弹菜单、拿不到 CLICK）；
// 改为给 statusItem.button 设 target/action，在 action 内读 [NSApp currentEvent]
// 区分左右键与单击/双击。
//
// popUpStatusItemMenu: 自 10.14 起被标记废弃（官方推荐改用 menu 属性），但设置
// menu 属性会让系统自动吞掉所有点击，与「区分左右键」相冲突；此处仍需手动弹出，
// 故局部关闭该弃用告警。
static void popUpTrayMenu(NSStatusItem* item, NSMenu* menu) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [item popUpStatusItemMenu:menu];
#pragma clang diagnostic pop
}

@interface ArchoeraTrayTarget : NSObject
- (void)onTrayButton:(id)sender;
- (void)onTrayMenuItem:(id)sender;
@end

@implementation ArchoeraTrayTarget

- (void)onTrayButton:(id)sender {
    (void)sender;
    NSStatusItem* item = archoera::g_tray_item;
    if (item == nil) return;
    NSEvent* event = [NSApp currentEvent];
    const NSEventType type =
        event != nil ? event.type : NSEventTypeLeftMouseUp;
    const bool right =
        type == NSEventTypeRightMouseUp || type == NSEventTypeRightMouseDown;
    const bool left =
        type == NSEventTypeLeftMouseUp || type == NSEventTypeLeftMouseDown;
    NSMenu* menu = archoera::g_tray_menu;
    if (archoera::g_tray_trigger == 0) {
        // 0：左键唤出菜单（左键不再发 CLICK）；右键单独上报。
        if (left) {
            if (menu != nil && menu.numberOfItems > 0) {
                popUpTrayMenu(item, menu);
            }
        } else if (right) {
            archoera::dispatch(
                archoera::makeTrayClick(archoera::EVENT_TRAY_RIGHT_CLICK));
        }
        return;
    }
    // 1（默认）：右键唤出菜单；左键上报单击/双击。
    if (right) {
        if (menu != nil && menu.numberOfItems > 0) {
            popUpTrayMenu(item, menu);
        }
    } else if (left) {
        const NSInteger clicks = event != nil ? event.clickCount : 1;
        archoera::dispatch(archoera::makeTrayClick(
            clicks >= 2 ? archoera::EVENT_TRAY_DOUBLE_CLICK
                        : archoera::EVENT_TRAY_CLICK));
    }
}

- (void)onTrayMenuItem:(id)sender {
    if (![sender isKindOfClass:[NSMenuItem class]]) return;
    NSNumber* ident = [(NSMenuItem*)sender representedObject];
    if (![ident isKindOfClass:[NSNumber class]]) return;
    archoera::dispatch(archoera::makeTrayMenuCommand(ident.intValue));
}

@end

// ── 观察者（通知 + 远程命令目标）──────────────────────────────────
@interface ArchoeraPlatformObserver : NSObject
@end

@implementation ArchoeraPlatformObserver

- (void)onScreensSleep:(NSNotification*)note {
    (void)note;
    if (archoera::g_screen_events.load(std::memory_order_acquire)) {
        archoera::dispatch(archoera::makeScreenState(true));
    }
}

- (void)onScreensWake:(NSNotification*)note {
    (void)note;
    if (archoera::g_screen_events.load(std::memory_order_acquire)) {
        archoera::dispatch(archoera::makeScreenState(false));
    }
}

- (void)onMiniaturize:(NSNotification*)note {
    if (!archoera::isOwnWindow(note)) return;
    archoera::g_minimized.store(true, std::memory_order_release);
    archoera::emitWindow();
}

- (void)onDeminiaturize:(NSNotification*)note {
    if (!archoera::isOwnWindow(note)) return;
    archoera::g_minimized.store(false, std::memory_order_release);
    archoera::emitWindow();
}

/// 前台判定按**应用级**活动状态：`NSApplicationDidBecomeActive/ResignActive`
/// （官方定义：应用获得/让出 active 状态给其它应用）。不用 NSWindow 的
/// becomeKey/resignKey——主窗口在应用**仍在前台**时也会因为打开原生面板、
/// 抽屉、弹窗而 resignKey，用它判定会把前台误判成失焦（UI 降到 1 FPS）。
- (void)onAppBecomeActive:(NSNotification*)note {
    (void)note;
    archoera::g_focused.store(true, std::memory_order_release);
    archoera::emitWindow();
}

- (void)onAppResignActive:(NSNotification*)note {
    (void)note;
    archoera::g_focused.store(false, std::memory_order_release);
    archoera::emitWindow();
}

/// ⌘H「隐藏应用」：窗口仍在 isVisible 语义下存在，遮挡状态变化也不保证上报，
/// 必须经应用级 hide/unhide 通知才能把后台档正确置位（否则隐藏后仍满帧渲染）。
- (void)onAppHide:(NSNotification*)note {
    (void)note;
    archoera::g_hidden.store(true, std::memory_order_release);
    archoera::emitWindow();
}

- (void)onAppUnhide:(NSNotification*)note {
    (void)note;
    // 取消隐藏后窗口可能本来就被托盘 orderOut 过：按窗口实际可见性回写，
    // 否则会把「托盘隐藏」误当成回到前台。
    NSWindow* w = archoera::g_event_window;
    const bool stillHidden = w != nil && w.isVisible == NO;
    archoera::g_hidden.store(stillHidden, std::memory_order_release);
    archoera::emitWindow();
}

/// 通用窗口几何/层叠状态刷新：resize / zoom / 全屏 / order on-off 都走这里。
/// 通知在 AppKit 主线程派发，故这里可以安全读取 NSWindow 属性；Dart 线程只
/// 读原子快照（emitWindow 不做任何 AppKit 调用）。
- (void)onWindowStateChanged:(NSNotification*)note {
    if (!archoera::isOwnWindow(note)) return;
    NSWindow* window = (NSWindow*)note.object;
    const bool hidden = window.isVisible == NO;
    const bool minimized = window.isMiniaturized;
    const bool maximized = window.isZoomed;
    const bool fullscreen =
        (window.styleMask & NSWindowStyleMaskFullScreen) != 0;
    archoera::g_hidden.store(hidden, std::memory_order_release);
    archoera::g_minimized.store(minimized, std::memory_order_release);
    archoera::g_maximized.store(maximized, std::memory_order_release);
    archoera::g_fullscreen.store(fullscreen, std::memory_order_release);
    archoera::emitWindow();
}

- (void)onAccent:(NSNotification*)note {
    (void)note;
    if (archoera::g_accent_events.load(std::memory_order_acquire)) {
        archoera::pushAccent();
    }
}

- (void)onTheme:(NSNotification*)note {
    (void)note;
    if (archoera::g_theme_events.load(std::memory_order_acquire)) {
        archoera::pushTheme();
    }
}

/// 系统关机 / 重启 / 注销（**不是**休眠：休眠走 NSWorkspaceWillSleep /
/// ScreensDidSleep，不得触发退出）。仅上报一次会话结束，由 Dart 统一落盘退出。
- (void)onWillPowerOff:(NSNotification*)note {
    (void)note;
    archoera::log(1, "platform", "NSWorkspaceWillPowerOff -> system session ending");
    archoera::dispatch(archoera::makeSessionEnd());
}

- (MPRemoteCommandHandlerStatus)onPlay:(MPRemoteCommandEvent*)event {
    (void)event;
    archoera::dispatch(archoera::makeCommand(archoera::CMD_PLAY));
    return MPRemoteCommandHandlerStatusSuccess;
}

- (MPRemoteCommandHandlerStatus)onPause:(MPRemoteCommandEvent*)event {
    (void)event;
    archoera::dispatch(archoera::makeCommand(archoera::CMD_PAUSE));
    return MPRemoteCommandHandlerStatusSuccess;
}

- (MPRemoteCommandHandlerStatus)onToggle:(MPRemoteCommandEvent*)event {
    (void)event;
    archoera::dispatch(archoera::makeCommand(archoera::CMD_TOGGLE));
    return MPRemoteCommandHandlerStatusSuccess;
}

- (void)onOpenURL:(NSAppleEventDescriptor*)event
    withReplyEvent:(NSAppleEventDescriptor*)reply {
    (void)reply;
    NSString* url = [[event paramDescriptorForKeyword:keyDirectObject]
        stringValue];
    if (url != nil) {
        archoera::setPendingDeepLink([url UTF8String]);
    }
}

/// 次实例转发：同一用户会话内的分布式通知（无需 AppleEvents 授权，
/// 也不阻塞发送方）。首实例的 observer 收到后按 AppleEvent 同路径入队。
- (void)onDistributedDeepLink:(NSNotification*)notification {
    NSString* url = notification.userInfo[@"url"];
    if (url != nil) {
        archoera::setPendingDeepLink([url UTF8String]);
    }
}

- (MPRemoteCommandHandlerStatus)onNext:(MPRemoteCommandEvent*)event {
    (void)event;
    archoera::dispatch(archoera::makeCommand(archoera::CMD_NEXT));
    return MPRemoteCommandHandlerStatusSuccess;
}

- (MPRemoteCommandHandlerStatus)onPrev:(MPRemoteCommandEvent*)event {
    (void)event;
    archoera::dispatch(archoera::makeCommand(archoera::CMD_PREV));
    return MPRemoteCommandHandlerStatusSuccess;
}

- (MPRemoteCommandHandlerStatus)onStop:(MPRemoteCommandEvent*)event {
    (void)event;
    archoera::dispatch(archoera::makeCommand(archoera::CMD_STOP));
    return MPRemoteCommandHandlerStatusSuccess;
}

- (MPRemoteCommandHandlerStatus)onSeek:
    (MPChangePlaybackPositionCommandEvent*)event {
    if (event != nil) {
        const int64_t ms = static_cast<int64_t>(event.positionTime * 1000.0);
        archoera::dispatch(archoera::makeSeek(0, ms));
    }
    return MPRemoteCommandHandlerStatusSuccess;
}

@end

// ── 窗口关闭拦截（NSWindowDelegate 代理）────────────────────────────
// 只覆盖 windowShouldClose:；其余 delegate 方法经 forwardingTargetForSelector:
// 原样转发给原 delegate（respondsToSelector 同步声明，AppKit 才会调用它们）。
// NSWindow.delegate 是弱引用，代理由 g_window_close_delegate 强持有。
@interface ArchoeraWindowCloseDelegate : NSObject <NSWindowDelegate>
@end

@implementation ArchoeraWindowCloseDelegate

- (id)forwardingTargetForSelector:(SEL)selector {
    id target = archoera::g_original_window_delegate;
    if (target != nil && [target respondsToSelector:selector]) return target;
    return [super forwardingTargetForSelector:selector];
}

- (BOOL)respondsToSelector:(SEL)selector {
    if ([super respondsToSelector:selector]) return YES;
    id target = archoera::g_original_window_delegate;
    return target != nil && [target respondsToSelector:selector];
}

- (BOOL)windowShouldClose:(NSWindow*)sender {
    (void)sender;
    if (archoera::g_window_events.load(std::memory_order_acquire)) {
        archoera::dispatch(
            archoera::makeWindowCloseRequest(archoera::WINDOW_CLOSE));
    }
    // NO：阻止 AppKit 走默认关窗（closeForTermination 之类）；隐藏/退出由 Dart
    // 统一决策。代理未挂载时此方法不会被调用。
    return NO;
}

@end

// ⌘Q / 菜单 Quit / terminate AppleEvent 的钩子：只上报「应用退出请求」，
// 不结束进程；Dart 落盘后走 exit(0)。shutdown 已置 g_terminating 时回到原 IMP。
static void archoeraTerminateHook(id self, SEL command) {
    if (archoera::g_terminating.load(std::memory_order_acquire) ||
        !archoera::g_window_events.load(std::memory_order_acquire) ||
        archoera::g_original_terminate_imp == nullptr) {
        if (archoera::g_original_terminate_imp != nullptr) {
            reinterpret_cast<void (*)(id, SEL)>(archoera::g_original_terminate_imp)(
                self, command);
        }
        return;
    }
    archoera::dispatch(
        archoera::makeWindowCloseRequest(archoera::WINDOW_QUIT));
}

namespace archoera {

// 自绘缩放热区的本地事件监视器（ABI v10 补齐；定义在文件后部的 windowStartResize）。
// 退出 / 停事件时显式摘除，避免监视器在引擎销毁后仍被 AppKit 回调。
id g_resize_monitor = nil;
void stopResizeMonitor();

namespace {

ArchoeraPlatformObserver* g_observer = nil;

ArchoeraPlatformObserver* observer() {
    if (g_observer == nil) {
        g_observer = [[ArchoeraPlatformObserver alloc] init];
    }
    return g_observer;
}

NSString* nsstr(const char* s, size_t len) {
    if (s == nullptr) return @"";
    NSString* out = [[NSString alloc] initWithBytes:s
                                             length:len
                                           encoding:NSUTF8StringEncoding];
    return out != nil ? out : @"";
}

void observe(NSNotificationCenter* center, NSNotificationName name,
             SEL selector) {
    if (center == nil || name == nil) return;
    [center addObserver:observer() selector:selector name:name object:nil];
}

void unobserve(NSNotificationCenter* center, NSNotificationName name) {
    if (center == nil || name == nil) return;
    [center removeObserver:observer() name:name object:nil];
}

// ── 主窗口 / 关闭拦截 / 终止钩子（ABI v10）─────────────────────────
// 主窗口解析：mainWindow → keyWindow → 第一个可见的有序窗口。托盘菜单等
// 瞬时面板不会长期占据 mainWindow/keyWindow，故优先级足够。
NSWindow* mainWindow() {
    NSWindow* w = [NSApp mainWindow];
    if (w == nil) w = [NSApp keyWindow];
    if (w == nil) {
        for (NSWindow* candidate in [NSApp orderedWindows]) {
            if (candidate.isVisible) {
                w = candidate;
                break;
            }
        }
    }
    return w;
}

// AppKit 屏幕坐标原点在主屏左下角；Dart 侧坐标按主屏左上角（逻辑点）往返。
CGFloat primaryScreenHeight() {
    NSScreen* screen = [[NSScreen screens] firstObject];
    if (screen == nil) screen = [NSScreen mainScreen];
    return screen != nil ? screen.frame.size.height : 0;
}

// 挂载 delegate 代理（必须在主线程改 NSWindow.delegate；原 delegate 可能为 nil）。
// 顺带在主线程上把窗口快照同步成真值：Dart 侧订阅时 AppKit 属性只能在主线程读，
// 而 g_focused 的默认值 true 在「后台启动」时会撒谎（会让后台窗口满帧渲染）。
void installCloseInterception() {
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* w = mainWindow();
      if (w == nil) return;
      g_event_window = w;
      // 快照同步成主线程上的真值（emitWindow 自带「未变化不推送」，不会与
      // windowSetEvents 的初值重复推送）。
      g_focused.store([NSApp isActive] != NO, std::memory_order_release);
      g_hidden.store(w.isVisible == NO, std::memory_order_release);
      g_minimized.store(w.isMiniaturized, std::memory_order_release);
      g_maximized.store(w.isZoomed, std::memory_order_release);
      g_fullscreen.store((w.styleMask & NSWindowStyleMaskFullScreen) != 0,
                         std::memory_order_release);
      emitWindow();
      id current = w.delegate;
      if (g_window_close_delegate == nil) {
          g_window_close_delegate =
              [[ArchoeraWindowCloseDelegate alloc] init];
      }
      if (current == (id)g_window_close_delegate) {
          return;  // 已挂载（重复订阅）：窗口引用与快照已更新
      }
      g_original_window_delegate = current;
      w.delegate = g_window_close_delegate;
    });
}

// 还原原 delegate（幂等）；只在当前挂的仍是我们的代理时回写，避免覆盖
// 期间被其它代码替换的委托。
void removeCloseInterception() {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (g_event_window != nil &&
          g_event_window.delegate == (id)g_window_close_delegate) {
          g_event_window.delegate = g_original_window_delegate;
      }
      g_event_window = nil;
      g_original_window_delegate = nil;
      g_window_close_delegate = nil;
    });
}

// swizzle -[NSApplication terminate:]。保存原 IMP，stop/shutdown 时还原；
// 重复订阅幂等。只改 NSApplication 的类方法实现（进程内单实例）。
void installTerminateHook() {
    if (g_original_terminate_imp != nullptr) return;
    Method method =
        class_getInstanceMethod([NSApplication class], @selector(terminate:));
    if (method == nullptr) return;
    g_original_terminate_imp = method_getImplementation(method);
    method_setImplementation(method,
                             reinterpret_cast<IMP>(&archoeraTerminateHook));
}

void removeTerminateHook() {
    if (g_original_terminate_imp == nullptr) return;
    Method method =
        class_getInstanceMethod([NSApplication class], @selector(terminate:));
    if (method != nullptr) {
        method_setImplementation(method, g_original_terminate_imp);
    }
    g_original_terminate_imp = nullptr;
}

// ── 媒体会话 ──────────────────────────────────────────────────────
bool g_playing = false;
int64_t g_position_ms = 0;
int64_t g_duration_ms = -1;

NSImage* loadImage(const std::string& url) {
    NSString* s = nsstr(url.data(), url.size());
    if (s.length == 0) return nil;
    NSURL* nsurl = nil;
    if (url.rfind("http://", 0) == 0 || url.rfind("https://", 0) == 0) {
        nsurl = [NSURL URLWithString:s];
    } else {
        nsurl = [NSURL fileURLWithPath:s];
    }
    if (nsurl == nil) return nil;
    return [[NSImage alloc] initWithContentsOfURL:nsurl];
}

void ensureRemoteCommands() {
    MPRemoteCommandCenter* cc = [MPRemoteCommandCenter sharedCommandCenter];
    if (cc == nil) return;
    ArchoeraPlatformObserver* obs = observer();
    NSArray<NSArray*>* pairs = @[
        @[ cc.playCommand, NSStringFromSelector(@selector(onPlay:)) ],
        @[ cc.pauseCommand, NSStringFromSelector(@selector(onPause:)) ],
        @[ cc.togglePlayPauseCommand,
           NSStringFromSelector(@selector(onToggle:)) ],
        @[ cc.nextTrackCommand, NSStringFromSelector(@selector(onNext:)) ],
        @[ cc.previousTrackCommand,
           NSStringFromSelector(@selector(onPrev:)) ],
        @[ cc.stopCommand, NSStringFromSelector(@selector(onStop:)) ],
        @[ cc.changePlaybackPositionCommand,
           NSStringFromSelector(@selector(onSeek:)) ],
    ];
    for (NSArray* pair in pairs) {
        MPRemoteCommand* command = pair[0];
        NSString* action = pair[1];
        if (command == nil) continue;
        [command addTarget:obs action:NSSelectorFromString(action)];
    }
}

}  // namespace

// ── DeepLink / 协议唤醒（Info.plist 声明 scheme + AppleEvent 接收）──
std::mutex g_deeplink_mutex;
std::string g_deeplink_pending;   // UTF-8；单条待取
std::string g_deeplink_take_buf;  // take 返回缓冲

void setPendingDeepLink(const char* uri) {
    if (uri == nullptr || *uri == '\0') return;
    {
        std::lock_guard<std::mutex> lock(g_deeplink_mutex);
        g_deeplink_pending = uri;
    }
    dispatch(makeDeepLink());
}

// ── 后端接口 ──────────────────────────────────────────────────────
uint32_t caps() {
    return CAP_POWER_INHIBIT | CAP_POWER_SCREEN_STATE | CAP_WINDOW_STATE |
           CAP_MEDIA_SESSION | CAP_APP_INSTANCE | CAP_SYSTEM_ACCENT |
           CAP_SYSTEM_THEME | CAP_DEEP_LINK | CAP_REVEAL_PATH | CAP_TRAY |
           CAP_SECURE_FILE | CAP_ELEVATION | CAP_SESSION_END |
           CAP_WINDOW_CONTROL;
}


int32_t init() {
    ensureRemoteCommands();
    // 系统关机/重启/注销：NSWorkspace 通知中心的 WillPowerOff。
    // 刻意不订阅 WillSleep/ScreensDidSleep——休眠不是会话结束。
    NSWorkspace* ws = [NSWorkspace sharedWorkspace];
    if (ws != nil) {
        observe([ws notificationCenter], NSWorkspaceWillPowerOffNotification,
                @selector(onWillPowerOff:));
    }
    // 协议唤醒：注册 archoera:// AppleEvent 处理器（scheme 由 Info.plist
    // CFBundleURLTypes 静态声明；运行时无需写系统注册表）。
    NSAppleEventManager* aem = [NSAppleEventManager sharedAppleEventManager];
    if (aem != nil) {
        [aem setEventHandler:observer()
                 andSelector:@selector(onOpenURL:withReplyEvent:)
               forEventClass:kInternetEventClass
                  andEventID:kAEGetURL];
    }
    // 次实例转发：分布式通知（同用户会话），不阻塞发送方。
    [[NSDistributedNotificationCenter defaultCenter]
        addObserver:observer()
           selector:@selector(onDistributedDeepLink:)
               name:@"org.archoera.DeepLink.Uri"
             object:nil];
    // 冷启动：LaunchServices 把 URL 作为启动参数传入。
    for (NSString* arg in [[NSProcessInfo processInfo] arguments]) {
        if ([arg hasPrefix:@"archoera://"]) {
            setPendingDeepLink([arg UTF8String]);
            break;
        }
    }
    return OK;
}

int32_t shutdown() {
    if (g_activity != nil) {
        [[NSProcessInfo processInfo] endActivity:g_activity];
        g_activity = nil;
    }
    // 已在退出流程：若仍有 terminate: 进入（session-end 收尾），回到原 IMP，
    // 不再上报关闭请求。
    g_terminating.store(true, std::memory_order_release);
    // 退出前显式摘掉自己注册的窗口观察者 / delegate 代理 / terminate 钩子
    //（进程退出期 AppKit 仍会投递 resignKey / order-off 通知；观察者必须活着
    // 且有效，或已注销）。
    windowSetEvents(0);
    g_screen_events.store(false, std::memory_order_release);
    g_window_events.store(false, std::memory_order_release);
    trayDestroy();
    return OK;
}

int32_t powerSetSleepInhibit(int32_t on) {
    NSProcessInfo* pi = [NSProcessInfo processInfo];
    if (pi == nil) return ERR_BACKEND;
    if (on != 0) {
        if (g_activity != nil) return OK;
        g_activity = [pi beginActivityWithOptions:NSActivityUserInitiated
                                           reason:@"ArchoeraMvsync playback"];
        return g_activity != nil ? OK : ERR_BACKEND;
    }
    if (g_activity != nil) {
        [pi endActivity:g_activity];
        g_activity = nil;
    }
    return OK;
}

int32_t powerSetScreenEvents(int32_t on) {
    if (on != 0) {
        NSWorkspace* ws = [NSWorkspace sharedWorkspace];
        NSNotificationCenter* nc = [ws notificationCenter];
        observe(nc, NSWorkspaceScreensDidSleepNotification,
                @selector(onScreensSleep:));
        observe(nc, NSWorkspaceScreensDidWakeNotification,
                @selector(onScreensWake:));
        g_screen_events.store(true, std::memory_order_release);
    } else {
        g_screen_events.store(false, std::memory_order_release);
    }
    return OK;
}

int32_t windowSetEvents(int32_t on) {
    NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
    if (on != 0) {
        observe(nc, NSWindowDidMiniaturizeNotification,
                @selector(onMiniaturize:));
        observe(nc, NSWindowDidDeminiaturizeNotification,
                @selector(onDeminiaturize:));
        // 前台/失焦按**应用级**活动状态判定（官方语义：应用获得/让出 active）。
        // 不用 NSWindow 的 becomeKey/resignKey：主窗口在应用仍在前台时也会因为
        // 打开原生面板 / 抽屉 / 弹窗而 resignKey，用它判定会把前台误判成失焦。
        observe(nc, NSApplicationDidBecomeActiveNotification,
                @selector(onAppBecomeActive:));
        observe(nc, NSApplicationDidResignActiveNotification,
                @selector(onAppResignActive:));
        // ⌘H 隐藏 / 取消隐藏：窗口 isVisible 语义不保证变化、遮挡通知也不保证
        // 上报，必须用应用级 hide/unhide 通知才能把后台档置位。
        observe(nc, NSApplicationDidHideNotification, @selector(onAppHide:));
        observe(nc, NSApplicationDidUnhideNotification, @selector(onAppUnhide:));
        // 最大化 / 全屏 / 显示隐藏全部由 AppKit 通知驱动（不轮询）：
        // resize 覆盖 zoom 与全屏的几何变化，order on/off 覆盖托盘隐藏。
        observe(nc, NSWindowDidResizeNotification,
                @selector(onWindowStateChanged:));
        observe(nc, NSWindowDidEnterFullScreenNotification,
                @selector(onWindowStateChanged:));
        observe(nc, NSWindowDidExitFullScreenNotification,
                @selector(onWindowStateChanged:));
        // 隐藏 / 显示：AppKit 的 order on/off 没有公开通知名，用遮挡状态
        // 变化（isVisible 在回调里读取）覆盖托盘隐藏 / 还原。
        observe(nc, NSWindowDidChangeOcclusionStateNotification,
                @selector(onWindowStateChanged:));
        // 关闭请求：delegate 代理（windowShouldClose:）+ ⌘Q/terminate: 钩子。
        installCloseInterception();
        installTerminateHook();
        g_emitted_flags.store(0xFFFFFFFFu, std::memory_order_release);
        g_window_events.store(true, std::memory_order_release);
        emitWindow();  // 初值（原子快照；AppKit 属性只在通知回调里读）
    } else {
        g_window_events.store(false, std::memory_order_release);
        // 先撤关闭拦截（delegate 代理 + terminate 钩子）与缩放监视器，再摘通知观察者：
        // 观察者指向已释放对象正是第三方插件退出崩溃的根因。
        stopResizeMonitor();
        removeCloseInterception();
        removeTerminateHook();
        unobserve(nc, NSWindowDidMiniaturizeNotification);
        unobserve(nc, NSWindowDidDeminiaturizeNotification);
        unobserve(nc, NSApplicationDidBecomeActiveNotification);
        unobserve(nc, NSApplicationDidResignActiveNotification);
        unobserve(nc, NSApplicationDidHideNotification);
        unobserve(nc, NSApplicationDidUnhideNotification);
        unobserve(nc, NSWindowDidResizeNotification);
        unobserve(nc, NSWindowDidEnterFullScreenNotification);
        unobserve(nc, NSWindowDidExitFullScreenNotification);
        unobserve(nc, NSWindowDidChangeOcclusionStateNotification);
    }
    return OK;
}

int32_t mediaSetTrack(const AplTrackMeta* meta) {
    MPNowPlayingInfoCenter* center = [MPNowPlayingInfoCenter defaultCenter];
    if (center == nil) return ERR_BACKEND;
    if (meta == nullptr) {
        center.nowPlayingInfo = nil;
        return OK;
    }
    NSMutableDictionary* dict = [NSMutableDictionary dictionary];
    auto str = [](const AplString& s) {
        return (s.data != nullptr && s.len > 0)
                   ? std::string(s.data, s.len)
                   : std::string();
    };
    const std::string title = str(meta->title);
    const std::string artist = str(meta->artist);
    const std::string album = str(meta->album);
    const std::string art = str(meta->art_url);
    if (!title.empty()) {
        dict[MPMediaItemPropertyTitle] = nsstr(title.data(), title.size());
    }
    if (!artist.empty()) {
        dict[MPMediaItemPropertyArtist] = nsstr(artist.data(), artist.size());
    }
    if (!album.empty()) {
        dict[MPMediaItemPropertyAlbumTitle] = nsstr(album.data(), album.size());
    }
    if (!art.empty()) {
        NSImage* image = loadImage(art);
        if (image != nil) {
            // macOS 的 MPMediaItemArtwork 无 initWithImage:（那是 iOS）；用
            // initWithBoundsSize:requestHandler:（10.12.2+），按请求尺寸返回原图。
            dict[MPMediaItemPropertyArtwork] = [[MPMediaItemArtwork alloc]
                initWithBoundsSize:image.size
                    requestHandler:^NSImage*(CGSize) {
                      return image;
                    }];
        }
    }
    if (meta->duration_ms > 0) {
        dict[MPMediaItemPropertyPlaybackDuration] =
            @(static_cast<double>(meta->duration_ms) / 1000.0);
    }
    center.nowPlayingInfo = dict;
    return OK;
}

int32_t mediaSetPlayback(int32_t state, int64_t position_ms, double speed,
                         double, int32_t, int32_t) {
    MPNowPlayingInfoCenter* center = [MPNowPlayingInfoCenter defaultCenter];
    if (center == nil) return ERR_BACKEND;
    g_playing = state == 1;
    g_position_ms = position_ms;
    NSMutableDictionary* info = [center.nowPlayingInfo mutableCopy];
    if (info != nil) {
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] =
            @(static_cast<double>(position_ms) / 1000.0);
        info[MPNowPlayingInfoPropertyPlaybackRate] = @(speed);
        center.nowPlayingInfo = info;
    }
    return OK;
}

int32_t mediaSetWindow(int64_t) { return OK; }

int32_t appInstanceAcquire() {
    static int fd = -1;
    if (fd >= 0) return 1;
    const char* home = std::getenv("HOME");
    std::string dir = home != nullptr ? home : "/tmp";
    std::string path = dir + "/.archoera_mvsync.lock";
    fd = ::open(path.c_str(), O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    if (fd < 0) return ERR_BACKEND;
    if (::flock(fd, LOCK_EX | LOCK_NB) != 0) {
        ::close(fd);
        fd = -1;
        return 0;
    }
    return 1;
}

// scheme 由 Info.plist 静态声明，运行时注册为幂等空操作。
int32_t protocolRegister(const char*) { return OK; }
int32_t protocolUnregister(const char*) { return OK; }

int32_t deepLinkTake(AplString* out) {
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

// macOS 单实例由 LaunchServices 保证，URL 直接作为 AppleEvent 投递给运行中的
// 实例，无需自行转发。
int32_t deepLinkForward() { 
    @autoreleasepool {
        NSString* url = nil;
        for (NSString* arg in [[NSProcessInfo processInfo] arguments]) {
            if ([arg hasPrefix:@"archoera://"]) {
                url = arg;
                break;
            }
        }
        if (url == nil) return 0;
        // 单向广播，不等待回复；首实例若未运行，由 LaunchServices/冷启动路径处理。
        [[NSDistributedNotificationCenter defaultCenter]
            postNotificationName:@"org.archoera.DeepLink.Uri"
                          object:nil
                        userInfo:@{@"url" : url}
              deliverImmediately:YES];
        return 1;
    }
}

int32_t windowActivate() {
    dispatch_async(dispatch_get_main_queue(), ^{
      [NSApp activateIgnoringOtherApps:YES];
      NSWindow* w = [NSApp mainWindow];
      if (w == nil) w = [NSApp keyWindow];
      if (w != nil) [w makeKeyAndOrderFront:nil];
    });
    return OK;
}

// ── 窗口控制（ABI v10）────────────────────────────────────────────
// 写操作全部 dispatch_async 到主线程（AppKit 非线程安全）；get_position 是
// 只读快路径（Dart 随时查询），直接读 frame。坐标单位 = 逻辑点（DIP）。
int32_t windowSetSize(int32_t w, int32_t h) {
    if (w <= 0 || h <= 0) return ERR_STATE;
    if (mainWindow() == nil) return ERR_BACKEND;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win != nil) [win setContentSize:NSMakeSize(w, h)];
    });
    return OK;
}

int32_t windowSetMinSize(int32_t w, int32_t h) {
    if (w < 0 || h < 0) return ERR_STATE;
    if (mainWindow() == nil) return ERR_BACKEND;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win != nil) [win setContentMinSize:NSMakeSize(w, h)];
    });
    return OK;
}

int32_t windowCenter() {
    if (mainWindow() == nil) return ERR_BACKEND;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win != nil) [win center];
    });
    return OK;
}

int32_t windowShow() {
    if (mainWindow() == nil) return ERR_BACKEND;
    dispatch_async(dispatch_get_main_queue(), ^{
      [NSApp unhide:nil];
      [NSApp activateIgnoringOtherApps:YES];
      NSWindow* win = mainWindow();
      if (win != nil) [win makeKeyAndOrderFront:nil];
    });
    return OK;
}

int32_t windowHide() {
    if (mainWindow() == nil) return ERR_BACKEND;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win != nil) [win orderOut:nil];
    });
    return OK;
}

int32_t windowMinimize() {
    if (mainWindow() == nil) return ERR_BACKEND;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win != nil) [win miniaturize:nil];
    });
    return OK;
}

int32_t windowRestore() {
    if (mainWindow() == nil) return ERR_BACKEND;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win != nil) {
          [win deminiaturize:nil];
          [win makeKeyAndOrderFront:nil];
      }
    });
    return OK;
}

int32_t windowSetMaximized(int32_t on) {
    if (mainWindow() == nil) return ERR_BACKEND;
    const bool want = on != 0;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win == nil) return;
      // zoom: 按当前状态决定是否切换，避免重复调用来回翻转。
      if (win.isZoomed != want) [win zoom:nil];
    });
    return OK;
}

int32_t windowSetFullscreen(int32_t on) {
    if (mainWindow() == nil) return ERR_BACKEND;
    const bool want = on != 0;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win == nil) return;
      const bool now = (win.styleMask & NSWindowStyleMaskFullScreen) != 0;
      if (now != want) [win toggleFullScreen:nil];
    });
    return OK;
}

int32_t windowSetAlwaysOnTop(int32_t on) {
    if (mainWindow() == nil) return ERR_BACKEND;
    const bool want = on != 0;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win != nil) {
          win.level = want ? NSFloatingWindowLevel : NSNormalWindowLevel;
      }
    });
    return OK;
}

int32_t windowSetResizable(int32_t on) {
    if (mainWindow() == nil) return ERR_BACKEND;
    const bool want = on != 0;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win == nil) return;
      if ((win.styleMask & NSWindowStyleMaskFullScreen) != 0) return;
      NSWindowStyleMask mask = win.styleMask;
      if (want) {
          mask |= NSWindowStyleMaskResizable;
      } else {
          mask &= ~NSWindowStyleMaskResizable;
      }
      [win setStyleMask:mask];
    });
    return OK;
}

int32_t windowSetDecor(int32_t mode) {
    if (mode < APL_WINDOW_DECOR_SYSTEM || mode > APL_WINDOW_DECOR_BORDERLESS) {
        return ERR_STATE;
    }
    if (mainWindow() == nil) return ERR_BACKEND;
    const int32_t m = mode;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win == nil) return;
      if ((win.styleMask & NSWindowStyleMaskFullScreen) != 0) return;

      NSWindowStyleMask mask = win.styleMask;
      mask &= ~(NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView |
                NSWindowStyleMaskResizable | NSWindowStyleMaskClosable |
                NSWindowStyleMaskMiniaturizable);
      switch (m) {
          case APL_WINDOW_DECOR_SYSTEM:
              // 系统标题栏 + 边框 + 三个窗口按钮，标题可见。
              mask |= NSWindowStyleMaskTitled | NSWindowStyleMaskResizable |
                      NSWindowStyleMaskClosable |
                      NSWindowStyleMaskMiniaturizable;
              [win setStyleMask:mask];
              win.titlebarAppearsTransparent = NO;
              win.titleVisibility = NSWindowTitleVisible;
              break;
          case APL_WINDOW_DECOR_CAPTION:
              // 保留系统按钮/边框，但标题栏透明且内容铺到顶部（无标题文字）。
              mask |= NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView |
                      NSWindowStyleMaskResizable |
                      NSWindowStyleMaskClosable |
                      NSWindowStyleMaskMiniaturizable;
              [win setStyleMask:mask];
              win.titlebarAppearsTransparent = YES;
              win.titleVisibility = NSWindowTitleHidden;
              break;
          case APL_WINDOW_DECOR_BORDERLESS:
          default:
              // 无标题栏/边框；movable 允许系统拖拽，边缘缩放仍走原生。
              mask |= NSWindowStyleMaskBorderless | NSWindowStyleMaskResizable;
              [win setStyleMask:mask];
              win.movable = YES;
              break;
      }
    });
    return OK;
}

int32_t windowSetMaterial(int32_t material) {
    if (material < APL_WINDOW_MATERIAL_NONE ||
        material > APL_WINDOW_MATERIAL_ACRYLIC) {
        return ERR_STATE;
    }
    if (mainWindow() == nil) return ERR_BACKEND;
    const int32_t m = material;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win == nil) return;
      NSView* content = win.contentView;
      if (content == nil) return;
      // AppKit 的 NSView.tag 是只读属性，不能像 iOS UIView 那样写入；
      // 用 identifier 标记自己插入的材质层，便于后续切换/移除。
      const NSUserInterfaceItemIdentifier kMaterialId = @"archoera.window.material";
      NSView* existing = nil;
      for (NSView* sub in content.subviews) {
          if ([sub.identifier isEqualToString:kMaterialId]) {
              existing = sub;
              break;
          }
      }
      if (m == APL_WINDOW_MATERIAL_NONE) {
          if (existing != nil) [existing removeFromSuperview];
          win.opaque = YES;
          win.backgroundColor = [NSColor windowBackgroundColor];
          return;
      }
      NSVisualEffectView* fx = nil;
      if ([existing isKindOfClass:[NSVisualEffectView class]]) {
          fx = (NSVisualEffectView*)existing;
      } else {
          if (existing != nil) [existing removeFromSuperview];
          fx = [[NSVisualEffectView alloc] initWithFrame:content.bounds];
          fx.identifier = kMaterialId;
          fx.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
          fx.blendingMode = NSVisualEffectBlendingModeBehindWindow;
          fx.state = NSVisualEffectStateActive;
          [content addSubview:fx positioned:NSWindowBelow relativeTo:nil];
      }
      if (m == APL_WINDOW_MATERIAL_MICA) {
          fx.material = NSVisualEffectMaterialUnderWindowBackground;
      } else {
          fx.material = NSVisualEffectMaterialHUDWindow;
      }
      win.opaque = NO;
      win.backgroundColor = [NSColor clearColor];
    });
    return OK;
}

int32_t windowGetPosition(int32_t* x, int32_t* y) {
    if (x == nullptr || y == nullptr) return ERR_STATE;
    NSWindow* win = mainWindow();
    if (win == nil) return ERR_BACKEND;
    const NSRect frame = win.frame;  // 屏幕坐标，左下角原点
    const CGFloat screen_h = primaryScreenHeight();
    *x = static_cast<int32_t>(std::lround(frame.origin.x));
    *y = static_cast<int32_t>(
        std::lround(screen_h - frame.origin.y - frame.size.height));
    return OK;
}

int32_t windowSetPosition(int32_t x, int32_t y) {
    if (mainWindow() == nil) return ERR_BACKEND;
    const int32_t px = x;
    const int32_t py = y;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win == nil) return;
      const NSRect frame = win.frame;
      const CGFloat screen_h = primaryScreenHeight();
      // Dart 用「主屏左上角」为原点；AppKit 是左下角 → 换算 origin.y。
      const CGFloat origin_y =
          screen_h - static_cast<CGFloat>(py) - frame.size.height;
      NSRect target = NSMakeRect(static_cast<CGFloat>(px), origin_y,
                                 frame.size.width, frame.size.height);
      // 越界矫正：与任一屏的 visibleFrame 相交就原样应用（多屏 / 负坐标布局
      // 不受影响）；只有完全越界（拔屏 / 分辨率变小 / 旧偏好来自另一套布局）
      // 才把窗口拉回「中心最近」的那块屏。
      BOOL visible = NO;
      for (NSScreen* s in [NSScreen screens]) {
        if (NSIntersectsRect(target, s.visibleFrame)) {
          visible = YES;
          break;
        }
      }
      if (!visible) {
        NSScreen* best = [NSScreen mainScreen];
        CGFloat best_d = -1;
        for (NSScreen* s in [NSScreen screens]) {
          const NSRect vf = s.visibleFrame;
          const CGFloat dx = NSMidX(target) - NSMidX(vf);
          const CGFloat dy = NSMidY(target) - NSMidY(vf);
          const CGFloat d = dx * dx + dy * dy;
          if (best_d < 0 || d < best_d) {
            best_d = d;
            best = s;
          }
        }
        if (best != nil) {
          const NSRect vf = best.visibleFrame;
          CGFloat ox = target.origin.x;
          CGFloat oy = target.origin.y;
          if (ox + target.size.width > NSMaxX(vf)) {
            ox = NSMaxX(vf) - target.size.width;
          }
          if (ox < NSMinX(vf)) ox = NSMinX(vf);
          if (oy + target.size.height > NSMaxY(vf)) {
            oy = NSMaxY(vf) - target.size.height;
          }
          if (oy < NSMinY(vf)) oy = NSMinY(vf);
          target.origin = NSMakePoint(ox, oy);
        }
      }
      [win setFrameOrigin:target.origin];
    });
    return OK;
}

// ABI v11：内容区尺寸（与 windowSetSize 的 setContentSize 口径一致）。
// AppKit 视图属性只能在主线程读 → 非主线程走 dispatch_sync，避免帧读取竞态。
int32_t windowGetSize(int32_t* w, int32_t* h) {
    if (w == nullptr || h == nullptr) return ERR_STATE;
    if (mainWindow() == nil) return ERR_BACKEND;
    __block int32_t ww = 0;
    __block int32_t hh = 0;
    __block bool ok = false;
    void (^read)(void) = ^{
      NSWindow* win = mainWindow();
      if (win == nil) return;
      NSView* content = win.contentView;
      if (content == nil) return;
      const NSRect frame = content.frame;
      ww = static_cast<int32_t>(std::lround(frame.size.width));
      hh = static_cast<int32_t>(std::lround(frame.size.height));
      ok = ww > 0 && hh > 0;
    };
    if ([NSThread isMainThread]) {
        read();
    } else {
        dispatch_sync(dispatch_get_main_queue(), read);
    }
    if (!ok) return ERR_BACKEND;
    *w = ww;
    *h = hh;
    return OK;
}

// 系统标题栏拖拽：把当前鼠标事件交给窗口（AppKit 自己处理跨屏/吸附）。
// 自绘标题栏在 mouseDown 时调用；无当前事件时静默忽略。
int32_t windowStartDrag() {
    if (mainWindow() == nil) return ERR_BACKEND;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win == nil) return;
      NSEvent* event = [NSApp currentEvent];
      if (event != nil) [win performWindowDragWithEvent:event];
    });
    return OK;
}

// 自绘缩放热区（ABI v10 补齐）：AppKit 没有「开始边缘缩放」的公开 API，
// 这里用本地事件监视器跟踪左键拖动，按起始 frame + 鼠标位移直接 setFrame。
// 与 Windows（WM_NCLBUTTONDOWN）/ Linux（gtk_window_begin_resize_drag）语义对齐：
// edge 顺序同 APL_WINDOW_EDGE_*，坐标均为屏幕逻辑点（左下角原点）。
// 监视器只在拖动期间存在；mouseUp / stop_events / shutdown 都会摘除。
void stopResizeMonitor() {
    // NSEvent 监视器的增删都必须在主线程；Dart FFI 可能在任意线程调用
    // set_events(0) / shutdown()，这里统一编组回主循环。
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ stopResizeMonitor(); });
        return;
    }
    if (g_resize_monitor == nil) return;
    [NSEvent removeMonitor:g_resize_monitor];
    g_resize_monitor = nil;
}

int32_t windowStartResize(int32_t edge) {
    if (edge < APL_WINDOW_EDGE_TOP_LEFT || edge > APL_WINDOW_EDGE_BOTTOM_RIGHT)
        return ERR_STATE;
    if (mainWindow() == nil) return ERR_BACKEND;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSWindow* win = mainWindow();
      if (win == nil) return;
      // 全屏 / 原生全屏过渡期间不接管几何（退出全屏后系统自行恢复）。
      if ((win.styleMask & NSWindowStyleMaskFullScreen) != 0) return;

      stopResizeMonitor();
      const NSPoint startMouse = [NSEvent mouseLocation];
      const NSRect startFrame = win.frame;
      const NSSize minContent = win.contentMinSize;
      const NSSize minFrame =
          [win frameRectForContentRect:NSMakeRect(0, 0, minContent.width, minContent.height)].size;
      const bool hasMin = minContent.width > 0 || minContent.height > 0;
      const bool left = edge == APL_WINDOW_EDGE_TOP_LEFT ||
                        edge == APL_WINDOW_EDGE_LEFT ||
                        edge == APL_WINDOW_EDGE_BOTTOM_LEFT;
      const bool right = edge == APL_WINDOW_EDGE_TOP_RIGHT ||
                         edge == APL_WINDOW_EDGE_RIGHT ||
                         edge == APL_WINDOW_EDGE_BOTTOM_RIGHT;
      const bool top = edge == APL_WINDOW_EDGE_TOP_LEFT ||
                       edge == APL_WINDOW_EDGE_TOP ||
                       edge == APL_WINDOW_EDGE_TOP_RIGHT;
      const bool bottom = edge == APL_WINDOW_EDGE_BOTTOM_LEFT ||
                          edge == APL_WINDOW_EDGE_BOTTOM ||
                          edge == APL_WINDOW_EDGE_BOTTOM_RIGHT;

      g_resize_monitor = [NSEvent
          addLocalMonitorForEventsMatchingMask:(NSEventMaskLeftMouseDragged |
                                                 NSEventMaskLeftMouseUp)
                                       handler:^NSEvent*(NSEvent* event) {
            if (event.type == NSEventTypeLeftMouseUp) {
                // 不能在本 handler 内 removeMonitor 自身：交给下一轮主循环。
                dispatch_async(dispatch_get_main_queue(), ^{ stopResizeMonitor(); });
                return event;
            }

            const NSPoint p = [NSEvent mouseLocation];
            const CGFloat dx = p.x - startMouse.x;
            const CGFloat dy = p.y - startMouse.y;
            NSRect frame = startFrame;
            if (left) {
                frame.origin.x += dx;
                frame.size.width -= dx;
            } else if (right) {
                frame.size.width += dx;
            }
            if (top) {
                // AppKit 原点在左下：上边缘移动只改高度，底边固定。
                frame.size.height += dy;
            } else if (bottom) {
                frame.origin.y += dy;
                frame.size.height -= dy;
            }

            if (hasMin && frame.size.width < minFrame.width) {
                if (left)
                    frame.origin.x = startFrame.origin.x + startFrame.size.width - minFrame.width;
                frame.size.width = minFrame.width;
            }
            if (hasMin && frame.size.height < minFrame.height) {
                if (bottom)
                    frame.origin.y =
                        startFrame.origin.y + startFrame.size.height - minFrame.height;
                frame.size.height = minFrame.height;
            }

            [win setFrame:frame display:YES];
            return event;
        }];
    });
    return OK;
}

int32_t windowRequestClose() {
    // 只投递事件，绝不自动关窗/退出；Dart 决策后走 hide 或 exit(0)。
    dispatch(makeWindowCloseRequest(WINDOW_CLOSE));
    return OK;
}

int32_t windowStopEvents() { return windowSetEvents(0); }

bool systemAccent(int32_t* r, int32_t* g, int32_t* b) {
    NSColor* color = [NSColor controlAccentColor];
    if (color == nil) return false;
    NSColor* srgb = [color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
    NSColor* use = srgb != nil ? srgb : color;
    CGFloat rr = 0, gg = 0, bb = 0, aa = 0;
    [use getRed:&rr green:&gg blue:&bb alpha:&aa];
    if (aa <= 0.0 && rr == 0.0 && gg == 0.0 && bb == 0.0) return false;
    auto toU8 = [](CGFloat x) -> int32_t {
        CGFloat v = x * 255.0 + 0.5;
        if (v <= 0.0) return 0;
        if (v >= 255.0) return 255;
        return static_cast<int32_t>(v);
    };
    if (r != nullptr) *r = toU8(rr);
    if (g != nullptr) *g = toU8(gg);
    if (b != nullptr) *b = toU8(bb);
    return true;
}

void pushAccent() {
    int32_t r = 0, g = 0, b = 0;
    if (systemAccent(&r, &g, &b)) dispatch(makeSystemAccent(r, g, b));
}

int32_t systemAccentSetEvents(bool on) {
    if (on) {
        g_accent_events.store(true, std::memory_order_release);
        // 订阅即推送一次当前值（平台推送模型）。
        pushAccent();
        NSDistributedNotificationCenter* dnc =
            [NSDistributedNotificationCenter defaultCenter];
        observe(dnc, @"AppleColorPreferencesChangedNotification",
                @selector(onAccent:));
        NSNotificationCenter* nc = [NSNotificationCenter defaultCenter];
        observe(nc, NSSystemColorsDidChangeNotification, @selector(onAccent:));
    } else {
        g_accent_events.store(false, std::memory_order_release);
    }
    return OK;
}

// 系统深浅色：读 NSApp.effectiveAppearance 是否 DarkAqua 并推送。
void pushTheme() {
    NSApplication* app = [NSApplication sharedApplication];
    NSAppearance* appearance = app != nil ? app.effectiveAppearance : nil;
    bool dark = false;
    if (appearance != nil) {
        dark = [appearance.name isEqualToString:NSAppearanceNameDarkAqua];
    }
    const bool first = !g_theme_valid.exchange(true, std::memory_order_acq_rel);
    const bool changed =
        dark != g_theme_dark.exchange(dark, std::memory_order_acq_rel);
    if (first || changed) dispatch(makeSystemTheme(dark));
}

int32_t systemThemeSetEvents(bool on) {
    if (on) {
        g_theme_events.store(true, std::memory_order_release);
        // 订阅即推送一次当前值（平台推送模型）。
        pushTheme();
        NSDistributedNotificationCenter* dnc =
            [NSDistributedNotificationCenter defaultCenter];
        observe(dnc, @"AppleInterfaceThemeChangedNotification",
                @selector(onTheme:));
    } else {
        g_theme_events.store(false, std::memory_order_release);
    }
    return OK;
}

int32_t notify(const char* title, const char* body) {
    // NSUserNotification 自 macOS 11 起废弃且现代系统上不再投递 → 改用
    // UserNotifications.framework 的 UNUserNotificationCenter（10.14+）。
    // 需应用为带 bundle id 的 .app 且（新系统）代码签名，否则投递会失败。
    UNUserNotificationCenter* center =
        [UNUserNotificationCenter currentNotificationCenter];
    if (center == nil) return ERR_BACKEND;
    [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert |
                                             UNAuthorizationOptionSound)
                          completionHandler:^(BOOL granted, NSError* error) {
                            (void)granted;
                            (void)error;
                          }];
    UNMutableNotificationContent* content =
        [[UNMutableNotificationContent alloc] init];
    content.title = nsstr(title, title != nullptr ? strlen(title) : 0);
    content.body = nsstr(body, body != nullptr ? strlen(body) : 0);
    NSString* ident = [NSString
        stringWithFormat:@"archoera-%lld",
                         (long long)([NSDate date].timeIntervalSince1970 * 1000)];
    UNNotificationRequest* request =
        [UNNotificationRequest requestWithIdentifier:ident
                                             content:content
                                             trigger:nil];
    [center addNotificationRequest:request
             withCompletionHandler:^(NSError* error) {
               (void)error;
             }];
    return OK;
}

int32_t revealPath(const char* path) {
    if (path == nullptr || *path == '\0') return ERR_STATE;
    @autoreleasepool {
        NSString* p = [NSString stringWithUTF8String:path];
        if (p == nil) return ERR_BACKEND;
        BOOL isDir = NO;
        if (![[NSFileManager defaultManager] fileExistsAtPath:p
                                                  isDirectory:&isDir]) {
            return ERR_BACKEND;  // 路径不存在
        }
        NSURL* url = [NSURL fileURLWithPath:p];
        NSWorkspace* ws = [NSWorkspace sharedWorkspace];
        if (isDir) {
            // 目录：直接打开（Finder）。
            [ws openURL:url];
        } else {
            // 文件：在 Finder 中打开所在目录并选中该文件。
            [ws activateFileViewerSelectingURLs:@[ url ]];
        }
    }
    return OK;
}

// ── 安全文件原语（POSIX open(2)）───────────────────────────────────
int32_t fileRead(const char* path, bool allow_symlink, int64_t max_bytes, uint8_t* out,
                 size_t* inout_len) {
    return safeFileReadPosix(path, allow_symlink, max_bytes, out, inout_len);
}

int32_t fileWriteAtomic(const char* path, const uint8_t* data, size_t len) {
    return safeFileWriteAtomicPosix(path, data, len);
}

// ── SystemTray（菜单栏状态项 + 扁平上下文菜单）──────────────────────
namespace {

// 应用图标：18x18 菜单栏模板图（随系统主题自动明暗）；加载失败保留旧图。
void applyTrayIcon(NSStatusItem* item, NSString* path) {
    if (item == nil || item.button == nil) return;
    if (path == nil || path.length == 0) return;
    NSImage* image = [[NSImage alloc] initWithContentsOfFile:path];
    if (image == nil) {
        log(2, "platform", "tray: failed to load icon");
        return;
    }
    image.size = NSMakeSize(18.0, 18.0);
    // template 在 ObjC++ 里是 C++ 保留字（点语法不可用），改用 setter。
    [image setTemplate:YES];  // 菜单栏模板图，随主题变色（彩色图标应改 NO）
    item.button.image = image;
}

// 主线程：按 [specs] 重建菜单（扁平；id==0 为分隔符）。
void applyTrayMenu(NSArray<NSDictionary*>* specs) {
    ArchoeraTrayTarget* target = g_tray_target;
    if (target == nil) {
        target = [[ArchoeraTrayTarget alloc] init];
        g_tray_target = target;
    }
    NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
    menu.autoenablesItems = NO;  // 以显式 enabled 为准
    for (NSDictionary* spec in specs) {
        NSNumber* ident = spec[@"id"];
        if (ident == nil) continue;
        const int32_t mid = ident.intValue;
        if (mid == 0) {
            [menu addItem:[NSMenuItem separatorItem]];
            continue;
        }
        NSString* label = spec[@"label"];
        NSMenuItem* item =
            [[NSMenuItem alloc] initWithTitle:(label != nil ? label : @"")
                                      action:@selector(onTrayMenuItem:)
                               keyEquivalent:@""];
        item.target = target;
        item.representedObject = ident;
        NSNumber* enabled = spec[@"enabled"];
        item.enabled = enabled == nil ? YES : enabled.boolValue;
        NSNumber* checked = spec[@"checked"];
        if (checked != nil && checked.intValue >= 0) {
            item.state = checked.intValue != 0 ? NSControlStateValueOn
                                               : NSControlStateValueOff;
        }
        [menu addItem:item];
    }
    g_tray_menu = menu;
}

}  // namespace

int32_t trayCreate(const char* icon_path) {
    NSString* path =
        nsstr(icon_path, icon_path != nullptr ? strlen(icon_path) : 0);
    dispatch_async(dispatch_get_main_queue(), ^{
      if (g_tray_item == nil) {
          NSStatusBar* bar = [NSStatusBar systemStatusBar];
          if (bar == nil) {
              log(3, "platform", "trayCreate: systemStatusBar unavailable");
              return;
          }
          NSStatusItem* item =
              [bar statusItemWithLength:NSVariableStatusItemLength];
          NSStatusBarButton* button = item != nil ? item.button : nil;
          if (item == nil || button == nil) {
              log(3, "platform", "trayCreate: statusItem creation failed");
              if (item != nil) [bar removeStatusItem:item];
              return;
          }
          ArchoeraTrayTarget* target = [[ArchoeraTrayTarget alloc] init];
          button.target = target;
          button.action = @selector(onTrayButton:);
          // 同时接收左右键 mouseUp，action 内再按 trigger 分派。
          [button
              sendActionOn:(NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp)];
          item.visible = g_tray_visible;
          if (g_tray_tooltip != nil) button.toolTip = g_tray_tooltip;
          g_tray_item = item;
          g_tray_target = target;
      }
      applyTrayIcon(g_tray_item, path);
    });
    return OK;
}

int32_t trayDestroy() {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (g_tray_item != nil) {
          [[NSStatusBar systemStatusBar] removeStatusItem:g_tray_item];
          g_tray_item = nil;
      }
      g_tray_menu = nil;
      g_tray_target = nil;
      g_tray_tooltip = nil;
      g_tray_trigger = 1;
      g_tray_visible = true;
    });
    return OK;
}

int32_t traySetIcon(const char* icon_path) {
    NSString* path =
        nsstr(icon_path, icon_path != nullptr ? strlen(icon_path) : 0);
    dispatch_async(dispatch_get_main_queue(), ^{
      applyTrayIcon(g_tray_item, path);
    });
    return OK;
}

int32_t traySetTooltip(const char* tooltip) {
    NSString* tip = nsstr(tooltip, tooltip != nullptr ? strlen(tooltip) : 0);
    dispatch_async(dispatch_get_main_queue(), ^{
      g_tray_tooltip = tip;
      if (g_tray_item != nil && g_tray_item.button != nil) {
          g_tray_item.button.toolTip = tip;
      }
    });
    return OK;
}

int32_t traySetVisible(bool visible) {
    const bool v = visible;
    dispatch_async(dispatch_get_main_queue(), ^{
      g_tray_visible = v;
      if (g_tray_item != nil) g_tray_item.visible = v;
    });
    return OK;
}

int32_t traySetMenu(const AplTrayMenuItem* items, int32_t count) {
    NSMutableArray<NSDictionary*>* specs =
        [NSMutableArray arrayWithCapacity:(NSUInteger)(count > 0 ? count : 0)];
    for (int32_t i = 0; i < count; ++i) {
        const AplTrayMenuItem& src = items[i];
        NSString* label = nsstr(src.label.data, src.label.len);
        [specs addObject:@{
            @"id" : @(src.id),
            @"enabled" : @(src.enabled != 0),
            @"checked" : @(src.checked),
            @"label" : label != nil ? label : @"",
        }];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      applyTrayMenu(specs);
    });
    return OK;
}

int32_t traySetMenuTrigger(int32_t trigger) {
    const int32_t t = trigger != 0 ? 1 : 0;
    dispatch_async(dispatch_get_main_queue(), ^{
      g_tray_trigger = t;
    });
    return OK;
}

}  // namespace archoera
