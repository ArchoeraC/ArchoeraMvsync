// ArchoeraMvsync 平台能力原生桥接
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

//! 平台能力桥接 core（C++）：错误码 / 事件结构 / 回调注册与分发。
//!
//! 线程模型：后端可在任意 OS 线程调 dispatch()；回调指针注册走互斥锁
//! （注册与注销线程安全），分发时取快照后在锁外调用，避免回调重入死锁。
//! Dart 侧回调必须用 NativeCallable.listener。
//!
//! 事件可靠性：dispatch() 先写入原生事件环（固定容量，满则丢最旧），再用
//! 回调唤醒 Dart；Dart 回调经 pollEvent() 按到达顺序逐条取副本，不再读取
//! 异步回调参数指针（listener 执行时指针所指槽位可能已被后续事件覆盖）。

#ifndef ARCHOERA_CORE_H
#define ARCHOERA_CORE_H

#include <cstddef>
#include <cstdint>

#include "archoera_platform.h"

namespace archoera {

// ── 错误码（对齐 include/archoera_platform.h）─────────────────────
constexpr int32_t OK = 0;
constexpr int32_t ERR_UNSUPPORTED = -1;
constexpr int32_t ERR_BACKEND = -2;
constexpr int32_t ERR_STATE = -3;

// ── 能力位图 ──────────────────────────────────────────────────────
constexpr uint32_t CAP_POWER_INHIBIT = 1u << 0;
constexpr uint32_t CAP_POWER_SCREEN_STATE = 1u << 1;
constexpr uint32_t CAP_MEDIA_SESSION = 1u << 2;
constexpr uint32_t CAP_MEDIA_SEEK = 1u << 3;
constexpr uint32_t CAP_MEDIA_ARTWORK = 1u << 4;
constexpr uint32_t CAP_WINDOW_STATE = 1u << 5;
constexpr uint32_t CAP_APP_INSTANCE = 1u << 6;
constexpr uint32_t CAP_SYSTEM_ACCENT = 1u << 7;
constexpr uint32_t CAP_SYSTEM_THEME = 1u << 8;
constexpr uint32_t CAP_DEEP_LINK = 1u << 9;
constexpr uint32_t CAP_REVEAL_PATH = 1u << 10;
constexpr uint32_t CAP_TRAY = 1u << 11;
constexpr uint32_t CAP_SECURE_FILE = 1u << 12;
// 1u << 13 保留：原 CAP_OPEN_URL（ABI v7 移除，勿复用）。
constexpr uint32_t CAP_ELEVATION = 1u << 14;
constexpr uint32_t CAP_SESSION_END = 1u << 15;
constexpr uint32_t CAP_WINDOW_CONTROL = 1u << 16;

// ── 事件类型 / 命令 ───────────────────────────────────────────────
constexpr int32_t EVENT_MEDIA_COMMAND = 1;
constexpr int32_t EVENT_MEDIA_SEEK = 2;
constexpr int32_t EVENT_SCREEN_STATE = 3;
constexpr int32_t EVENT_WINDOW_STATE = 4;
constexpr int32_t EVENT_BACKEND_STATE = 5;
constexpr int32_t EVENT_SYSTEM_ACCENT = 6;
constexpr int32_t EVENT_SYSTEM_THEME = 7;
constexpr int32_t EVENT_DEEP_LINK = 8;
constexpr int32_t EVENT_TRAY_CLICK = 9;
constexpr int32_t EVENT_TRAY_DOUBLE_CLICK = 10;
constexpr int32_t EVENT_TRAY_RIGHT_CLICK = 11;
constexpr int32_t EVENT_TRAY_MENU_COMMAND = 12;
constexpr int32_t EVENT_SESSION_END = 13;
constexpr int32_t EVENT_WINDOW_CLOSE_REQUEST = 14;
constexpr int32_t EVENT_MEDIA_VOLUME = 15;
constexpr int32_t EVENT_MEDIA_SHUFFLE = 16;
constexpr int32_t EVENT_MEDIA_LOOP = 17;

// 循环模式（对齐 include/archoera_platform.h APL_MEDIA_LOOP_*）。
constexpr int32_t LOOP_OFF = 0;
constexpr int32_t LOOP_ONE = 1;
constexpr int32_t LOOP_LIST = 2;

// 关闭请求原因（对齐 include/archoera_platform.h APL_WINDOW_CLOSE/_QUIT）。
constexpr int32_t WINDOW_CLOSE = 0;
constexpr int32_t WINDOW_QUIT = 1;

// 窗口状态 flags（对齐 include/archoera_platform.h APL_WINDOW_FLAG_*）。
constexpr int32_t WINDOW_FLAG_MINIMIZED = 1 << 0;
constexpr int32_t WINDOW_FLAG_FOCUSED = 1 << 1;
constexpr int32_t WINDOW_FLAG_MAXIMIZED = 1 << 2;
constexpr int32_t WINDOW_FLAG_FULLSCREEN = 1 << 3;
constexpr int32_t WINDOW_FLAG_HIDDEN = 1 << 4;

constexpr int32_t CMD_PLAY = 0;
constexpr int32_t CMD_PAUSE = 1;
constexpr int32_t CMD_TOGGLE = 2;
constexpr int32_t CMD_STOP = 3;
constexpr int32_t CMD_NEXT = 4;
constexpr int32_t CMD_PREV = 5;

// ── 生命周期 ──────────────────────────────────────────────────────
bool isInitialized();
void setInitialized(bool v);

// 注册/注销（NULL）事件回调；线程安全、幂等。
void setEventCallback(AplEventCallback cb, void* user_data);

// ── 统一日志 ──────────────────────────────────────────────────────
// 宿主注入的 sink（见 archoera_platform.h 的 AplLogFn）；原子读写，可在任意
// 线程调用 log()。未注入时回退 stderr（纯文本，无时间戳约定）。
void setLogSink(AplLogFn fn);
AplLogFn logSink();

// 写一条日志：有 sink 交 sink，否则 fprintf(stderr)。level: 0..4。
void log(int level, const char* tag, const char* message);

// 把事件投递入原生事件环并唤醒 Dart 回调（任意线程可调；回调期间不持锁）。
// 无回调 / 未注册时静默丢弃。回调参数仅作唤醒占位（指向最新事件快照，兼容
// 旧消费方）；可靠消费必须调 pollEvent() 逐条取副本。
void dispatch(const AplEvent& event);

// 取出一条待处理事件（副本）；true=有事件，false=队列为空。线程安全。
bool pollEvent(AplEvent* out);

// ── 便捷构造 ──────────────────────────────────────────────────────
AplEvent makeCommand(int32_t command);
AplEvent makeSeek(int64_t rel_ms, int64_t abs_ms);
// 外壳回写媒体属性（MPRIS Properties.Set 等）：音量/随机/循环模式。
AplEvent makeMediaVolume(double volume);
AplEvent makeMediaShuffle(bool shuffle);
AplEvent makeMediaLoop(int32_t loop);
AplEvent makeScreenState(bool active);
AplEvent makeWindowState(bool minimized, bool focused, bool maximized,
                         bool fullscreen, bool hidden);
AplEvent makeBackendLost(bool lost);
AplEvent makeSystemAccent(int32_t r, int32_t g, int32_t b);
AplEvent makeSystemTheme(bool dark);

// deep link 待取信号（u.deep_link=1）。
AplEvent makeDeepLink();

// 托盘：点击事件（左键单击/双击/右键）与菜单项命令。
AplEvent makeTrayClick(int32_t type /* EVENT_TRAY_* */);
AplEvent makeTrayMenuCommand(int32_t id);

// 系统会话结束（关机/重启/注销；**不含**休眠/待机/锁屏/熄屏）。
AplEvent makeSessionEnd();

// 窗口关闭请求（用户点系统关闭按钮 / ⌘Q / Alt+F4）：桥接只上报，不关窗。
// reason: WINDOW_CLOSE（普通关闭）或 WINDOW_QUIT（明确退出，如 ⌘Q）。
AplEvent makeWindowCloseRequest(int32_t reason);

}  // namespace archoera

#endif  // ARCHOERA_CORE_H
