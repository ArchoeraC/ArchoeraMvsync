# 平台能力原生桥接（Platform Native Bridge）设计
> 状态：设计稿 · 2026-09-10（**2026-09-12 后端迁移：Zig → 平台原生 C++/ObjC++/CMake**）。定位：平台能力统一化由独立原生模块承载——Dart 只调用统一接口
> （`SystemPower` / `SystemMedia` / `SystemWindow` 等），**全部平台转发、系统请求与事件回传都在桥接库内完成**，Dart 侧不出现任何平台原语。
>
> **后端语言（2026-09-12）**：原 Zig 桥接已**整体替换**为各平台官方工具链的 C++/ObjC++，构建改用 CMake：Windows → MSVC C++/WinRT；Linux → C++ + libdbus +
> dlopen GTK；macOS → ObjC++ + AppKit/MediaPlayer。C ABI（`apl_*`）**不变**，Dart 零改动（动因：Zig-clang 编 C++/WinRT 在真机 `GetForWindow` 崩溃且难排查）。
> 硬性约束（2026-09-10 用户决策）：① **零 JSON**（ABI 全部 extern struct + 定长字段 / UTF-8 指针+长度）；② **零子进程**（同进程动态链接库，`dart:ffi` 直调）；
> ③ **范围 = 桌面三平台**（Android/iOS 不在本期，JVM MediaSession 无法纯 dylib 承载）。
## 1. 架构总览
```
Dart（app/lib/services/platform/）
  system_power.dart / system_media.dart / system_window.dart / system_deep_link.dart / system_tray.dart  ← 契约（主程序仅依赖这层）
  platform_capabilities.dart ← 工厂：FFI 实现 ⇄ Noop 空实现（按能力位图）；platform_bindings.dart ← dart:ffi 绑定（apl_* + NativeCallable.listener）
        │  DynamicLibrary.open('libarchoera_platform')   同进程，无子进程、无 JSON
        ▼
原生桥接库（app/native/platform/ → libarchoera_platform.{so,dylib} / archoera_platform.dll）
  core.cpp 生命周期/能力位图/事件环 → Dart 回调；apl.cpp 导出 apl_* C ABI（C++，共享）
  backend_windows.cpp  Win32（SetThreadExecutionState / 窗口子类化 / 单实例 / 主题色 / 托盘）+ WinRT SMTC/Toast（C++/WinRT，MSVC）
  backend_linux.cpp    仅保留 backend.h 契约的薄转发；实现拆在 backend_linux_{core,pump,system,window,tray,deeplink}.cpp（libdbus MPRIS2 + Inhibit + dlopen GTK + SNI 托盘）
  backend_macos.mm     NSProcessInfo + NSWorkspace/NSWindow + MPRemoteCommandCenter / MPNowPlayingInfoCenter + NSStatusItem（ObjC++）
        ▼
OS：D-Bus 会话总线 / WinRT 媒体会话 / macOS Now Playing
```
- **正向**（Dart → OS）：`apl_power_*` / `apl_media_*` / `apl_window_*` 同步调用，返回错误码。
- **反向**（OS → Dart）：媒体键 / 蓝牙 AVRCP / 熄屏事件由桥接在 OS 回调线程接住，经 `AplEvent`（POD）写入原生事件环并触发 `AplEventCallback` 唤醒 Dart
  `NativeCallable.listener`；Dart 经 `apl_poll_event` 按到达顺序逐条取副本。原生侧固定容量环（**256**）在异步 listener 执行前不丢事件，满时才丢最旧一条。
  **事件环（ABI v14 恢复）**：曾用单个进程级 `g_event_slot` 交事件，后一事件会覆盖前一事件（蓝牙耳机 Next/Previous 丢失或重复）；v14 恢复 `apl_poll_event`，
  回调参数只作唤醒占位，Dart 在 `_onNativeEvent` 循环 poll 到空；`anyEvents` 仅作通用信号。
## 2. 目录结构与产物
```
app/native/platform/
├── CMakeLists.txt               # CMake（按平台选后端；产物统一 build/out/）
├── include/archoera_platform.h  # C ABI 契约（唯一头文件，Dart 绑定与各后端共同依据）
├── src/
│   ├── core.h / core.cpp        # 事件结构、能力位图、回调注册与分发（共享）
│   ├── backend.h                # 后端契约（各平台实现同一组函数）
│   ├── apl.cpp                  # apl_* C ABI 导出根（共享）
│   ├── backend_windows.cpp      # MSVC C++：Win32 + WinRT(SMTC/Toast)
│   ├── backend_linux.cpp        # backend.h 契约薄转发
│   ├── backend_linux_*.cpp      # Linux 实现：core/pump/system/window/tray/deeplink
│   ├── backend_macos.mm         # ObjC++：AppKit/MediaPlayer
│   └── backend_stub.cpp         # 未覆盖平台兜底（能力位图 0）
└── （后端契约的无条件性由 app/test/native_platform_abi_test.dart 静态守护）
```
| 平台 | 产物 | 打包 |
|---|---|---|
| Linux | `libarchoera_platform.so` | 随 `native/` 布局（同 mediaengine，见 `archive/ffi-libs-layout-plan.md`） |
| Windows | `archoera_platform.dll` | 同上 |
| macOS | `libarchoera_platform.dylib` | 同上 |

构建：`cmake -S app/native/platform -B app/native/platform/build -DCMAKE_BUILD_TYPE=Release && cmake --build app/native/platform/build`，产物落 `build/out/`；各 app 构建脚本
（`build-linux.sh` / `build-macos.sh` / Flutter windows/linux CMake 内嵌 target）打包前调用。Windows 需 C++/WinRT 头（`-DCPPWINRT_INCLUDE=` 或 vcpkg cppwinrt），缺失时
自动降级（SMTC 禁用、Toast 走 MessageBox）。
#### 契约符号的无条件性（`backend.h` ↔ 各后端）
`src/backend.h` 声明**跨平台无条件契约**，`src/apl.cpp` 无条件引用，因此**每个后端源文件**都必须在**预处理深度 0** 且**直接位于 `namespace archoera`** 处给出定义。
写进条件编译区（如 `#ifdef ARCHOERA_WINRT`）或嵌进别的 `namespace` 只会在**链接期**炸（MSVC `LNK2019` / `undefined reference`），Linux 本机与 Dart 测试都看不见。
守卫 `app/test/native_platform_abi_test.dart` 是纯文本静态分析（无需原生产物，三端可跑），逐个契约函数检查每个后端是否有合规定义；改桥接后先跑
`cd app && flutter test test/native_platform_abi_test.dart`。
### 平台与架构支持
| 平台 | 支持架构 | 说明 |
|---|---|---|
| Windows | **x64 / Arm64** | Flutter 官方仅 x64/Arm64，**不支持 32 位 x86**（平台限制，放弃） |
| Linux | x64 / Arm64 | |
| macOS | **arm64 / x86_64** | 两架构**分别构建、分别发包**；x86_64 为维护模式，要求 macOS 14+ |

- **macOS 发行包**：每架构 `ArchoeraMvsync-<ver>-macos-<arm64|x64>.dmg`（含 `应用程序` 快捷方式与首次打开说明）与 `.zip`（`ditto` 保留符号链接与可执行位），由
  `packaging/macos/build-release.sh` 生成；未做 Developer ID 签名与公证，首次打开需右键「打开」。不构建 universal（`native/` 下 FFmpeg、NativeAOT、Rust/Go
  均单架构）。部署目标 **macOS 14.0**（Flutter 3.47 自身最低 macOS 12）；真机启动/播放/扫描仍需发版前人工冒烟。
## 3. C ABI（`include/archoera_platform.h`）
### 3.1 基础约定
符号前缀 `apl_`；所有函数 `callconv(.C)`；错误码整型返回（跨 FFI 无异常）：

```c
#define APL_OK              0
#define APL_ERR_UNSUPPORTED -1   /* 本平台无此能力（未编译后端 / 缺系统服务） */
#define APL_ERR_BACKEND     -2   /* 后端调用失败（D-Bus 断连 / WinRT 拒绝等） */
#define APL_ERR_STATE       -3   /* 未 init / 参数非法 */

int32_t apl_abi_version(void);           /* 契约版本，Dart 侧校验 */
int32_t apl_init(void);                  /* 进程级一次；重复调用幂等 OK */
int32_t apl_shutdown(void);              /* join 线程、释放抑制、注销媒体会话 */
int32_t apl_harden_process(void);        /* 进程硬化：禁 core dump（release 生效，SEC-48） */
uint32_t apl_capabilities(void);         /* 能力位图 */
```

**能力位图**（Dart 据此决定 FFI 实现是否接管，缺位图 → Noop 静默降级）：

```c
#define APL_CAP_POWER_INHIBIT      (1u << 0)   /* 三平台全覆盖 */
#define APL_CAP_POWER_SCREEN_STATE (1u << 1)   /* 三平台全覆盖（2026-09-10 决策） */
#define APL_CAP_MEDIA_SESSION      (1u << 2)
#define APL_CAP_MEDIA_SEEK         (1u << 3)   /* 系统 UI 可拖进度条 */
#define APL_CAP_MEDIA_ARTWORK      (1u << 4)
#define APL_CAP_WINDOW_STATE       (1u << 5)   /* 窗口最小化/失焦事件 */
#define APL_CAP_APP_INSTANCE       (1u << 6)   /* 单实例仲裁（文件锁 / 命名互斥体） */
#define APL_CAP_SYSTEM_ACCENT      (1u << 7)   /* 系统主题色（DE accent） */
#define APL_CAP_SYSTEM_THEME       (1u << 8)   /* 系统深浅色（light/dark） */
#define APL_CAP_DEEP_LINK          (1u << 9)   /* archoera:// 协议唤醒（ABI v2） */
#define APL_CAP_REVEAL_PATH        (1u << 10)  /* 文件管理器定位路径（免提权、零子进程） */
#define APL_CAP_TRAY               (1u << 11)  /* 系统托盘图标 + 上下文菜单（ABI v3） */
#define APL_CAP_SECURE_FILE        (1u << 12)  /* 安全文件原语（原生 open(2)，ABI v4） */
/* 1u << 13 保留：原 APL_CAP_OPEN_URL（ABI v7 移除，勿复用） */
#define APL_CAP_ELEVATION          (1u << 14)  /* 提权探测：root / 管理员（只读，ABI v6） */
#define APL_CAP_SESSION_END        (1u << 15)  /* 系统会话结束：关机/重启/注销（ABI v8；不含休眠） */
/* 1u << 16: APL_CAP_WINDOW_CONTROL（ABI v10，见 §3.4） */
```

**协议唤醒**（`APL_CAP_DEEP_LINK`，ABI v2）：`apl_protocol_register/unregister` 注册当前用户处理程序（免提权）、`apl_deep_link_take` 取回待处理 URI、
`apl_deep_link_forward` 次实例转发、`apl_window_activate` 置前主窗口；接收侧发 `APL_EVENT_DEEP_LINK`，Dart 收到后调 `apl_deep_link_take`。

> **外部输入契约（SEC-31）**：deep link 接收的是**本机任意程序（含浏览器）都可触发**的外部 URI，三端后端只识别白名单方案前缀 `archoera://`（Linux 命令行 /
> `OpenUri`、Windows `WM_COPYDATA`/argv、macOS AppleEvent 均在入队前过滤），其余丢弃；交给 Dart 的内容仍按「只解析已知 host/path、未知 host 忽略」处理。免提权
> 注册，不接受任意 URL 打开/执行语义；次实例转发失败返回负值，`main` 据此静默退出。传输：Linux 单向 D-Bus 广播信号、Windows 共享内存 + `PostMessage`、macOS 分布式通知。

**文件管理器定位**（`APL_CAP_REVEAL_PATH`，ABI v2）：`apl_reveal_path(path)` 定位路径（文件 → 打开所在目录并选中；目录 → 打开）——音乐库「定位文件」、隔离区
「打开目录」统一走本能力，**不再起 `xdg-open`/`explorer` 子进程**。Linux 走 `org.freedesktop.FileManager1` D-Bus（回退 GIO 默认应用）；Windows 走
`SHOpenFolderAndSelectItems` / `ShellExecute`；macOS 走 `NSWorkspace`。

> **ABI 沿革**：v2 deep link / reveal_path → v3 托盘 → v4 安全文件 → v6 提权探测 → v7 移除 `apl_open_url` 与 `APL_CAP_OPEN_URL`（破坏性）→ v8
> `APL_EVENT_SESSION_END`/`APL_CAP_SESSION_END` → v9 窗口状态 `flags` → v10 `APL_CAP_WINDOW_CONTROL` + 关闭请求 → v11 `apl_window_get_size` → v12
> `APL_EVENT_MEDIA_VOLUME/SHUFFLE/LOOP` 与 `loop` 语义修正（`0=off 1=one 2=list`，原 0=list/1=one 无法表达关闭循环）→ v14 恢复 `apl_poll_event`。
> **现行 `kAbiVersion` = 14，Dart 侧精确匹配**，旧桥接库被版本门禁拒绝。

**提权探测**（`APL_CAP_ELEVATION`，ABI v6）：`apl_process_elevation()` **只读**返回 `APL_ELEVATION_NONE` / `ROOT` / `ADMIN`——Linux/POSIX 与 macOS 查
`geteuid() == 0`（sudo、root 登录、setuid 均命中）；Windows 用令牌 `TokenElevation`（UAC 未提权的管理员账户返回 `NONE`）。桥接不做任何提权/降权。提权启动门
`app/lib/app/elevation_gate.dart` 在单实例仲裁、凭据保险库与 SQLite 预加载**之前**拦截：默认退出，用户显式「仍要继续」才放行；探测失败按 `NONE` 降级。

> **输入契约（SEC-31）**：`apl_reveal_path` 只接受应用内已解析的**绝对本地路径**——`apl.cpp` 边界拒绝 URI（`scheme://`，含 `file://`/`http://`）与相对路径
> （返回 `APL_ERR_STATE`），各后端再要求路径**存在**；只做「定位/打开」，不执行目标。托盘图标路径同样由 Dart 落临时文件后传入。

**系统托盘**（`APL_CAP_TRAY`，ABI v3）：`apl_tray_create(icon_path)` / `apl_tray_destroy` / `apl_tray_set_icon` / `apl_tray_set_tooltip` / `apl_tray_set_visible` /
`apl_tray_set_menu(items,count)` / `apl_tray_set_menu_trigger(0=左键 1=右键)`——图标以**文件路径**传入（Windows `.ico`，其余 `.png`），菜单为**扁平**列表
（`AplTrayMenuItem`，`id==0` 分隔符、`id>0` 可点击）；点击回传 `APL_EVENT_TRAY_CLICK` / `_DOUBLE_CLICK` / `_RIGHT_CLICK`、菜单项 `APL_EVENT_TRAY_MENU_COMMAND`
（`u.tray_command.id`）。实现：Windows `Shell_NotifyIconW` + 专属消息窗口线程；Linux `org.kde.StatusNotifierItem` + `com.canonical.dbusmenu`（纯 libdbus，
**不依赖 GTK**）；macOS `NSStatusItem`/`NSMenu`（主线程编组）。替代 Flutter 插件 `tray_manager`，Dart 经 `SystemTray` 访问。

> **已知限制（相对 tray_manager 0.7）**：① Windows/macOS 的 `traySet*` 走 UI 线程异步编组，入队即返回 `OK`（真实失败仅落日志），Linux 返回真实码；② macOS
> `NSStatusItem.button` 每次 mouseUp 都发 action，**双击会先到一次 `TRAY_CLICK` 再到 `TRAY_DOUBLE_CLICK`**（消费方合并），图标按模板图渲染，彩色 logo 需改 `NO`；
> ③ 缺 StatusNotifierWatcher / 无会话总线（或纯 Wayland 无 SNI 托管）时 Linux 返回错误并降级。
### 3.2 字符串与元数据（零 JSON）
```c
typedef struct AplString { const char* data; size_t len; } AplString;
/* data 允许为 NULL（= 字段缺失）；UTF-8；调用期间有效，需要留存时自行拷贝 */

typedef struct AplTrackMeta {
    AplString title;        /* 必填 */
    AplString artist;       /* 多人由 Dart 以 " / " 预拼接 */
    AplString album;
    int64_t   duration_ms;  /* <0 = 未知 */
    AplString art_url;      /* http(s) URL 或本地绝对路径；NULL = 无封面 */
} AplTrackMeta;
```

**所有权**：Dart → 桥接的结构体与字符串仅在调用期间有效；桥接内部需跨调用留存（SMTC 异步 set、MPRIS 属性缓存）时**在调用内深拷贝**；桥接 → Dart 只有 POD 事件，
**永不返回需 Dart 释放的内存**。
### 3.2.1 安全文件原语（`APL_CAP_SECURE_FILE`，ABI v4）
收口 Dart `SafeFile`（`app/lib/utils/safe_file.dart`）的 TOCTOU 残余（`dart:io` 无 `O_NONBLOCK`/`O_NOFOLLOW`，类型判定与读写之间存在竞态窗口），以**原生 `open(2)`** 一次性完成「打开即校验」：

```c
/* 读普通文件；out==NULL 仅探测大小（写 *inout_len），否则读入 out（容量 *inout_len）。
   打开 O_RDONLY|O_NONBLOCK（allow_symlink==0 追加 O_NOFOLLOW），随后按**句柄** fstat
   必须是普通文件：FIFO/设备/目录/符号链接(拒绝时)/超限一律负值（O_NONBLOCK 保证 FIFO
   打开不阻塞）。输入契约同 apl_reveal_path：绝对本地路径，拒绝 URI/相对路径/设备命名空间。 */
int32_t apl_file_read(const char* path, int32_t allow_symlink, int64_t max_bytes,
                      uint8_t* out, size_t* inout_len);
/* 原子写：同目录随机唯一临时名 O_CREAT|O_EXCL|O_NOFOLLOW → 写全 → fsync → rename
   （rename 不跟随符号链接，符号链接只被替换、不被穿透）。 */
int32_t apl_file_write_atomic(const char* path, const uint8_t* data, size_t len);
```

- **缓冲所有权**：调用方提供缓冲；本模块**永不返回需 Dart 释放的内存**（两段式读：先 `out==NULL` 探测，再按大小读入）。
- **平台**：Linux/macOS 走 POSIX `open(2)`（共用 `src/safe_file_posix.h`）；Windows 走 `CreateFileW` + `FILE_FLAG_OPEN_REPARSE_POINT` + `GetFileType==FILE_TYPE_DISK` /
  `BY_HANDLE_FILE_INFORMATION` 判定，临时名 `CREATE_NEW` + `MoveFileExW` 替换。**Dart 接线**：能力位可用时注入 `NativeSafeFileBackend`（`SafeFile.backend`）；
  未注入（桥接缺失 / 非桌面 / 单测）退回纯 Dart 实现，语义不变。
### 3.3 SystemPower（三平台全覆盖）
```c
/* 防休眠抑制。
   Linux = org.freedesktop.ScreenSaver.Inhibit（会话总线直连）
   Windows = SetThreadExecutionState(ES_CONTINUOUS|ES_SYSTEM_REQUIRED)（专用常驻线程）
   macOS = NSProcessInfo beginActivity(NSActivityIdleSleepDisabled) */
int32_t apl_power_set_sleep_inhibit(int32_t on);

/* 订阅熄屏/屏保激活事件（见 3.6 APL_EVENT_SCREEN_STATE），三平台全覆盖：
   Linux = ScreenSaver ActiveChanged 信号
   Windows = PowerSettingRegisterNotification(GUID_CONSOLE_DISPLAY_STATE)
   macOS = NSWorkspace screensaverDidStart / screensDidSleep 通知 */
int32_t apl_power_set_screen_events(int32_t on);
```

> `POWER_INHIBIT` / `POWER_SCREEN_STATE` 三平台恒置位；个别桌面环境缺服务（如无 ScreenSaver 的极简 WM）**不降位图**，而是**执行时返回 `APL_ERR_BACKEND`**，由
> Dart 显式 toast 告警（§6），与「平台根本没有该能力」的 Noop 静默降级区分。
### 3.4 SystemWindow（窗口状态与控制）
```c
/* 订阅窗口最小化/失焦事件（见 3.6 APL_EVENT_WINDOW_STATE）。
   Windows = 子类化 Flutter 顶层 WndProc（WM_SIZE/WM_ACTIVATE/WM_SHOWWINDOW）
   macOS = NSApplication 活动/隐藏通知 + NSWindow 几何通知（主线程）
   Linux = GTK/GDK 统一模式（会话检测 + dlopen libgtk-3，覆盖 X11/Wayland） */
int32_t apl_window_set_events(int32_t on);
```
状态事件绑定 `flags` 位域（ABI v9：bit0 minimized / bit1 focused / bit2 maximized / bit3 fullscreen / bit4 hidden；`minimized`/`focused` 保留为兼容副本，`AplEvent` 大小
不变）。桥接可用时 `power_saver` 的聚焦状态**以桥接为准**（Windows `WM_NCACTIVATE` 在菜单/原生对话框等场景误报 blur）；桥接未置位（纯 Wayland 等）注入
`NoopSystemWindow`，**不再回退第三方窗口插件**。`minimized=false` 清除最小化残留，托盘隐藏由 `hidden` 兜底。

ABI v10 起控制面与关闭请求也由桥接承载：能力位 `APL_CAP_WINDOW_CONTROL`（`1<<16`）、事件 `APL_EVENT_WINDOW_CLOSE_REQUEST`（`u.window_close.reason`：0 =
`APL_WINDOW_CLOSE` 普通关闭，1 = `APL_WINDOW_QUIT` 如 ⌘Q）；API `apl_window_set_size / set_min_size / center / show / hide / minimize / restore / set_maximized /
set_fullscreen / set_always_on_top / set_resizable / set_decor / get_position / set_position / start_drag / start_resize / request_close / stop_events`。ABI v11 补
`apl_window_get_size`（与 `set_size` 同口径：Windows 外框、Linux/macOS 内容区）。尺寸/坐标一律逻辑像素（DIP）。

- **关闭语义**：系统关闭按钮 / `WM_CLOSE` / `delete-event` / `windowShouldClose:` / ⌘Q / 菜单退出**只投递事件**，桥接不关窗、不退出；Dart 的 `SystemWindow.closeRequests`
  按「后台常驻 / 退出 / 询问」决定 hide 或 `quitApplication`。`apl_window_request_close` 同样只投递 `reason=close`；`apl_window_stop_events` ≡
  `apl_window_set_events(0)`，退出前显式摘代理/观察者，幂等。真正关窗/退出由 Dart 完成。
- **几何持久化**：退出（`quitApplicationWith`）与关闭到托盘（`_hideToTray`）各写一次 `prefs.json` 的 `appearance.windowGeometry`（经 `get_size`/`get_position`），启动恢复；
  判定统一走 `window_geometry.dart` 的 `windowGeometryToPersist`（最大化/全屏/无尺寸 → 不写）。越界位置由原生 `set_position` 拉回最近显示器（仅**完全越界**才矫正）。
- **降级**：版本不等于 14、或纯 Wayland 且 `libgtk-3` 不可用 → 注入 `NoopSystemWindow`；`PlatformCapabilities.windowControlAvailable` 被 `window_controls.dart` 消费：
  **最小化/最大化按钮与自绘边缘热区整块不渲染**，只保留**关闭**按钮；`WindowCaptionBar` / `WindowMoveArea` 拖拽静默 no-op。
### 3.5 SystemMedia
```c
/* 注册/清除当前曲目；track=NULL 等价清除 */
int32_t apl_media_set_track(const AplTrackMeta* track);

/* 更新播放态；桥接缓存并推送到媒体会话。
   state: 0=stopped 1=playing 2=paused
   loop:  APL_MEDIA_LOOP_OFF(0)=关闭 / ONE(1)=单曲 / LIST(2)=列表
          （映射 MPRIS LoopStatus None/Track/Playlist / SMTC 不暴露则忽略）
   位置行为：playing 时用单调时钟自 position_ms 外推，供 MPRIS Position 属性读取
    （Get 即时回复）；Dart 位置事件到达即校正基准 */
int32_t apl_media_set_playback(int32_t state, int64_t position_ms,
                               double speed, double volume,
                               int32_t loop, int32_t shuffle);

/* Windows 专用：SMTC 需与顶层窗口关联（GetForWindow）。
   Dart 经 runner 补的一行导出取 HWND（见 §4.2）；非 Windows 平台忽略 */
int32_t apl_media_set_window(int64_t hwnd);
```
### 3.6 反向事件（OS → Dart）
```c
typedef enum {
    APL_EVENT_MEDIA_COMMAND = 1,  /* u.command */
    APL_EVENT_MEDIA_SEEK    = 2,  /* u.seek：rel_ms != 0 取相对，否则取 abs_ms */
    APL_EVENT_SCREEN_STATE  = 3,  /* u.screen：active */
    APL_EVENT_WINDOW_STATE  = 4,  /* u.window：flags + minimized/focused 快照 */
    APL_EVENT_BACKEND_STATE = 5,  /* u.backend：lost（后端断连，Dart 显式告警 + Noop 回落） */
    APL_EVENT_SYSTEM_ACCENT = 6,  /* 主题色变更（无载荷；收到后重读 apl_system_accent 去重） */
    APL_EVENT_SESSION_END   = 13, /* u.session_end：=1（关机/重启/注销；休眠不触发） */
    APL_EVENT_WINDOW_CLOSE_REQUEST = 14, /* u.window_close.reason */
    APL_EVENT_MEDIA_VOLUME  = 15, /* u.volume：外壳回写应用内音量 0..1 */
    APL_EVENT_MEDIA_SHUFFLE = 16, /* u.shuffle：外壳回写随机开关 */
    APL_EVENT_MEDIA_LOOP    = 17, /* u.loop：外壳回写循环模式 APL_MEDIA_LOOP_* */
} AplEventType;

typedef enum { APL_CMD_PLAY=0, APL_CMD_PAUSE, APL_CMD_TOGGLE, APL_CMD_STOP,
               APL_CMD_NEXT, APL_CMD_PREV } AplCommand;

typedef struct AplEvent {
    int32_t type;
    int32_t _pad;
    union {
        int32_t command;
        struct { int64_t rel_ms; int64_t abs_ms; } seek;
        int32_t active;                 /* SCREEN_STATE */
        struct { int32_t flags; int32_t minimized; int32_t focused; } window;
        int32_t backend_lost;           /* BACKEND_STATE：1=断连 */
        int32_t session_end;            /* SESSION_END：1=关机/重启/注销 */
        double volume;                  /* MEDIA_VOLUME */
        int32_t shuffle;                /* MEDIA_SHUFFLE */
        int32_t loop;                   /* MEDIA_LOOP */
    } u;
} AplEvent;

typedef void (*AplEventCallback)(const AplEvent* event, void* user_data);
/* event 仅作唤醒占位（指向最新事件快照）；可靠消费用 apl_poll_event 取副本；
   user_data 由 Dart 提供原样回传 */

int32_t apl_set_event_callback(AplEventCallback cb, void* user_data);
/* cb=NULL 注销。回调可能在任意 OS 线程触发（WinRT free thread / D-Bus IO 线程 /
   macOS main thread），Dart 侧必须用 NativeCallable.listener */

int32_t apl_poll_event(AplEvent* out);
/* ABI v14：取出一条待处理事件副本；1=有，0=空。线程安全、按到达顺序。 */
```

Dart 映射（`platform_bindings.dart`）：`MediaCommandEvent` / `MediaSeekEvent` / `MediaVolumeEvent` / `MediaShuffleEvent` / `MediaRepeatModeEvent` 与 `screenState` 流，
与 `system_media.dart` / `system_power.dart` 契约一一对应——**契约层与主程序完全不感知 FFI 细节**。媒体属性事件（ABI v12）来自外壳对 MPRIS
`Volume`/`Shuffle`/`LoopStatus` 的 `Properties.Set`，交 `playbackNotifier` 真正改音量/随机/循环。

**系统会话结束（`APL_CAP_SESSION_END`，ABI v8）**：`APL_EVENT_SESSION_END`（`u.session_end=1`），来源严格限定为：

| 平台 | 触发源 | 说明 |
| --- | --- | --- |
| Linux | logind `PrepareForShutdown(true)` / `SIGTERM`·`SIGHUP`·`SIGINT` | 总线提前通知关机或重启，申请有时限的 shutdown delay 锁、收尾时释放；注销（会话首进程/终端关闭走 `SIGHUP`）、终端 `Ctrl+C`（`SIGINT`）与总线不可用时按进程信号兜底 |
| Windows | `WM_ENDSESSION(wParam=TRUE)` | `WM_QUERYENDSESSION` 只立即回 `TRUE` 允许结束；清理与退出必须等到 `WM_ENDSESSION`（官方契约），避免会话被取消时误退出 |
| macOS | `NSWorkspaceWillPowerOffNotification` | 关机 / 重启 / 注销 |

**明确排除休眠 / 待机 / 锁屏 / 熄屏**：Windows `WM_POWERBROADCAST`（`PBT_APMSUSPEND`）、macOS `NSWorkspaceWillSleep` / `ScreensDidSleep`、Linux D-Bus `PrepareForSleep` 都
**不产生**本事件，进程必须继续存活（只按节能档位降频）。Dart 的 `SystemSessionHost`（`app/lib/app/system_session_host.dart`）收到后统一退出（保存播放现场 → flush
凭据队列 → 桥接收尾 → 倒计时提示 → `exit(0)`）：退出前按设置「关机 / 注销提示」（0~5 秒，默认 3，0 = 不提示）
浮一条 `ShutdownCountdownBanner` 告知用户即将退出（纯提示、不可取消，`IgnorePointer` 不抢交互），提示排在落盘之后，等待不影响数据完整性。
**不弹**关闭确认框；与用户点关闭（`WindowCloseRequestedEvent`）是两条独立路径。
### 3.7 SystemAccent（系统主题色）
```c
/* 读取 DE 主题色：0=成功并写 *r/*g/*b(0-255)；<0=不可得。
   Linux : kreadconfig6/5(kdeglobals [General] AccentColor) → gsettings 兜底
   Windows: HKCU\...\DWM\AccentColor(ABGR DWORD) → DwmGetColorizationColor
   macOS : NSColor.controlAccentColor(10.14+) → sRGB */
int32_t apl_system_accent(int32_t *r, int32_t *g, int32_t *b);

/* 订阅/取消变更事件：变更时回调 APL_EVENT_SYSTEM_ACCENT（无载荷）。
   Linux : XDG portal SettingChanged / KDE KGlobalSettings.notifyChange
   Windows: RegNotifyChangeKeyValue(DWM 键，后台线程)
   macOS : NSDistributedNotificationCenter + NSSystemColorsDidChangeNotification */
int32_t apl_system_accent_set_events(int32_t on);
```
能力位 `APL_CAP_SYSTEM_ACCENT`（1<<7）。事件只表示"可能已变"，Dart（`systemAccentProvider`，StreamProvider）重读后**按颜色去重**。
## 4. 各平台实现要点
### 4.1 Linux（libdbus 直连）
- **协议子面自研**：只实现 `org.freedesktop.ScreenSaver`（Inhibit/UnInhibit/ActiveChanged）+ 自身 MPRIS 导出；transport `$DBUS_SESSION_BUS_ADDR` → `AUTH EXTERNAL <uid hex>` →
  `BEGIN` → `Hello`，IO 线程 poll、断连重连一次；编组类型仅 `s/u/x/d/b/o/g/v/a{sv}/as`。**MPRIS2**：`org.mpris.MediaPlayer2.archoera`（冲突追加 `.instance<pid>`）+
  `/org/mpris/MediaPlayer2`，`Quit` → APL_CMD_STOP 交 Dart，Player 方法 → 事件回调，`Properties.Set` 写 `Volume`/`LoopStatus`/`Shuffle` 并回传 `APL_EVENT_MEDIA_*`，
  `Seeked` 随 Seek/SetPosition 发出，`CanGoNext/CanSeek` 首期恒真。**抑制**：`ScreenSaver.Inhibit("ArchoeraMvsync", reason)` + cookie 供 UnInhibit。
- **窗口**：dlopen libgtk-3/libgdk-3/libglib-2.0 取自身 GtkWindow，`g_main_context_invoke` 汇入 GTK 主线程 + GTK 信号（`focus-in/out-event`、`window-state-event`、
  `configure-event`、`show/hide`），gobject 缺失退回 500ms 轮询；改 UI 一律经 `g_idle_add` 编组；最小尺寸 `gtk_window_set_geometry_hints` + `GDK_HINT_MIN_SIZE`；
  状态类信号统一 `G_CONNECT_AFTER` 连接（这些信号的默认处理器负责刷新 `is-active`/`is-maximized`，普通位置读到的是上一状态；聚焦判定另与 GDK
  `GDK_WINDOW_STATE_FOCUSED` 取并，兼容个别合成器不更新 `is-active`）；
  `delete-event` 投递关闭并返回 `TRUE`；拖拽/缩放用 `button-press-event` 的同一事件时间（Wayland 需按下 serial）。GDK 已抽象 X11/Wayland → 两会话均覆盖；
  `gtk_widget_set_visible` → `gtk_window_*` → `gtk_widget_*` 回落（`gtk_window_show/hide` 属 GTK4；`gtk_window_iconify` 是 GTK3 真符号）。
### 4.2 Windows（MSVC C++/WinRT）
- **抑制/熄屏**：专用常驻线程 `SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED)`（按线程生效）；
  `PowerSettingRegisterNotification(GUID_CONSOLE_DISPLAY_STATE, DEVICE_NOTIFY_THREAD)`（0=关屏 1=开屏）→ `APL_EVENT_SCREEN_STATE`，注册失败返回 `APL_ERR_BACKEND`
  （Dart toast）。**HWND**：按窗口类名 `FLUTTER_RUNNER_WIN32_WINDOW` + 自身 PID 校验发现（`FindWindowW`），不依赖 runner 额外导出。
- **SMTC**：IO 线程 `RoInitialize(MTA)` → `RoGetActivationFactory(SystemMediaTransportControls)` → `ISystemMediaTransportControlsInterop::GetForWindow(hwnd)`；
  `SystemMediaTransportControlsDisplayUpdater` 元数据、`UpdateTimelineProperties` 进度、`ButtonPressed` 按钮；封面 `RandomAccessStreamReference.CreateFromUri`（http URL 或
  本地 `StorageFile.GetFileFromPathAsync`）+ `put_PlaybackRate`，解析在后台线程，路径经 `OutputDebugStringA`（`apl/smtc: ...`）。
- **窗口**：`SetWindowLongPtrW(GWLP_WNDPROC)` 子类化顶层窗口，消息只作触发、状态由 `IsIconic`/`IsWindowVisible`/`IsZoomed`/`GetWindowRect` 现场查询，折算后**必调原 WndProc**；
  焦点以「前台窗口属本进程」为准，并补上 `WM_ACTIVATE`/`WM_ACTIVATEAPP` 的**消息语义**（`GetForegroundWindow` 在激活消息到达时可能尚未切换，只靠查询会漏报聚焦）；
  状态位未变化时不重复推送（拖动缩放会连发大量 `WM_SIZE`）；
  `GetDpiForWindow` 做 DIP ↔ 物理像素换算、`WM_GETMINMAXINFO` 应用最小尺寸；全屏先快照样式 + `WINDOWPLACEMENT`；拖拽/缩放走 `ReleaseCapture()` + `WM_NCLBUTTONDOWN`
  （`HTCAPTION` / 8 个 `HT*` 命中码）；订阅期间拦截 `WM_CLOSE` 返回 0。
### 4.3 macOS（ObjC++）
- **抑制/熄屏**：`beginActivityWithOptions:`（`NSActivityIdleSleepDisabled`）→ 保存 token，off 时 `endActivity`；`screensaverDidStart` / `screensDidSleep`（`NSWorkspaceDidWake`
  复位）→ 主线程观察者 → `APL_EVENT_SCREEN_STATE`。**窗口状态**：前台取 `NSApplicationDidBecomeActive/ResignActive`（应用级 active 语义；不用
  `NSWindow` 的 `becomeKey`/`resignKey`——主窗口在应用仍在前台时也会因原生面板/抽屉让出 key，用它判定会把前台误判成失焦），隐藏取
  `NSApplicationDidHide/DidUnhide`（⌘H 不一定改变 `isVisible`），几何/层叠取主窗口的 `DidMiniaturize`/`DidResize`/`DidEnter|ExitFullScreen`/`DidChangeOcclusionState`
  （窗口类通知以 `object:nil` 观察，回调内按主窗口句柄过滤，面板/菜单窗口的通知不得覆盖主窗口快照）→ 事件；状态只在 AppKit 主线程回调里读，Dart 只读原子快照。
- **窗口控制**：主窗口上 `dispatch_async` 到主线程；size 用 `setContentSize`，另有 center/orderOut/miniaturize/zoom/toggleFullScreen/`level`/`setStyleMask`；位置按 `frame.origin`
  与主屏高度换算（AppKit 左下 ↔ Dart 左上）；拖拽用 `performWindowDragWithEvent:`，缩放用 `NSEvent addLocalMonitorForEventsMatchingMask` 自绘热区（按 `APL_WINDOW_EDGE_*`
  算新 frame、`contentMinSize` 夹紧、全屏不接管）；关闭拦截安装 `NSWindowDelegate` 只覆写 `windowShouldClose:`（返回 NO），其余选择器经 `forwardingTargetForSelector:`
  转发，⌘Q/菜单退出经 `method_setImplementation` 挂 `-[NSApplication terminate:]` 只投递 `WINDOW_QUIT`。
- **媒体会话**：`MPNowPlayingInfoCenter`（含 artwork，经 `NSImage` + `MPMediaItemArtwork`）+ `MPRemoteCommandCenter`（play/pause/toggle/next/prev/stop/changePlaybackPosition，
  seek 读 `positionTime`）；ObjC 调用统一经 `dispatch_async(main_queue)` 汇入主线程。

> Windows 的 `HWND` 由桥接按窗口类名 `FLUTTER_RUNNER_WIN32_WINDOW` + 自身 PID 校验发现（`FindWindowW`），macOS 的 `NSWindow*` 由
> `mainWindow` → `keyWindow` → 首个可见窗口解析；Dart 侧无需传句柄（`apl_media_set_window` 保留 ABI 槽位，当前实现忽略入参）。
## 5. 线程模型
| 线程 | 归属 | 职责 |
|---|---|---|
| Dart 主 isolate | Dart | 仅同步 `apl_*` 调用 + 收事件 |
| apl IO 线程（1 条，`apl_init` 建） | 桥接库 | Linux：D-Bus poll/编组；Windows：WinRT apartment + SMTC 事件；macOS：仅发起 `dispatch_async`（实际 ObjC 调用在系统主线程） |
| OS 回调线程 | OS | SMTC ButtonPressed / D-Bus 方法调用 / MPRemoteCommand handler——汇聚到 IO 线程或直接经 `NativeCallable.listener` 投递（事件为 POD，无竞争） |

- 回调注销线程安全：`apl_set_event_callback(NULL)` 置原子指针后即生效；`apl_shutdown`：置停机位 → 唤醒 IO 线程 → join → 释放抑制/注销媒体会话 → 幂等返回。
## 6. Dart 接线
1. `platform_capabilities.dart` 工厂：启动时 `DynamicLibrary.open`（路径解析复用 `native_lib_paths.dart` 的 native/ 布局）→ `apl_abi_version` 校验（== 14）→ `apl_capabilities` →
   有能力位则构造 `FfiSystemPower` / `FfiSystemMedia` / `FfiSystemWindow`，否则 `Noop*`（能力缺失 = 静默降级）；
2. **执行失败必须显式（2026-09-10 用户决策）**：`apl_*` 返回非 `APL_OK` / `APL_ERR_BACKEND` 或 `APL_EVENT_BACKEND_STATE(lost)` 时 Dart 实现层向上抛（`false` /
   `PlatformCapabilityException`），UI 经统一 toast/snackbar 明示。告警点：`apl_power_set_sleep_inhibit` 失败 → 即时 toast；`apl_power_set_screen_events` /
   `apl_window_set_events` 失败 → 仅 debug 日志 + 静默回落（节能是后台优化）；`BACKEND_STATE(lost)` → 媒体会话断连 toast（一次性）；
3. **power_saver.dart 瘦身**：熄屏监听与 wakelock 调用替换为 `SystemPower` 注入，窗口事件改接 `SystemWindow`，引擎事件降频协商留守；
4. **SystemMedia 绑定**：`playbackProvider` 监听 → `setTrack` + `setPlayback`；`commands` 流 → `playbackNotifier.toggle/playNext/playPrevious/stop/seek`；
5. **依赖清理**：`wakelock_plus`、`dbus` 从 pubspec 移除；第三方窗口插件已于 ABI v10 整体移除；geolocator 留给天气定位，SystemLocation 不在本期。
## 7. 分阶段实施与验收
| 阶段 | 内容 | 出口标准 |
|---|---|---|
| **P0 骨架** | 头文件 + core（init/caps/回调/事件分发）+ Dart 绑定/工厂/Noop/异常类型 + 打包布局增补 | 三平台产物构建成功；Noop 降级生效 |
| **P1 Linux Power / MPRIS** | D-Bus transport/message + Inhibit + ActiveChanged + mpris 导出 + 命令/seek 事件 + BACKEND_STATE + 失败 toast | 播放中 GNOME/KDE 不休眠；`playerctl status/metadata/next/pause/position 10+` 全通；AVRCP 切歌可用 |
| **P3 Windows** | 抑制 + 熄屏（PowerSetting）+ SMTC + 窗口状态（WndProc）+ runner 导出 | 播放中不休眠；媒体面板元数据/控制/拖进度全通 |
| **P4 macOS** | beginActivity + NSWorkspace 熄屏 + Now Playing/RemoteCommand + NSWindow 状态 | 合盖不断播（插电）；控制中心媒体卡片可控制 |
| **P5 Linux 窗口状态** | 会话检测 + GTK/GDK 统一模式（dlopen libgtk-3，X11/Wayland 皆覆盖） | 最小化/失焦事件等效；消除 Wayland 缺口 |
| **收尾** | 移除 wakelock_plus/dbus 依赖；文档状态更新 | pubspec 清理；`flutter test` 全绿 |

每阶段：`flutter analyze` + 手动验收记录回填本文档。
### 7.1 实施进度（摘要）
P0 骨架、P1/P2 Linux（libdbus 直连：休眠抑制、熄屏、MPRIS2，playerctl 全通）、P3 Windows（抑制 + 熄屏 + SMTC + WndProc）、P5 Linux 窗口（GTK/GDK 统一模式，
X11/Wayland 全覆）均已落地；P4 macOS 与窗口控制/关闭/尺寸读取（ABI v9/v10/v11）为**交叉编译通过、待真机验收**（§3.4）。Zig 期的逐项修复记录（7.2–7.10）与
窗口关闭崩溃证据归档在 [`archive/platform-native-bridge-history.md`](archive/platform-native-bridge-history.md)。
## 8. 风险与对策
| 风险 | 对策 |
|---|---|
| D-Bus 编组 bug（`a{sv}` 变体） | 类型面收敛为 9 种；编组往返单测；以 `playerctl`/`busctl` 实测对拍 |
| SMTC 需要 STA/apartment 差异 | 全部 WinRT 调用固定在 IO 线程 MTA 初始化；`GetForWindow` 在该线程执行 |
| ObjC 调用脆弱 | 仅用签名固定的少数字面；`dispatch_async` 统一主线程；macOS 真机验收 |
| D-Bus 断连（登录会话重启） | IO 线程检测 EOF → 重连一次 → 失败发 `APL_EVENT_BACKEND_STATE(lost)`（Dart toast + 回落 Noop），恢复后重试注册 |
| WndProc 子类化时序（Flutter 重建窗口/多窗口） | 子类化在 `apl_media_set_window` 时执行并保存原链；窗口销毁/重建时重传句柄；不吞消息保证零回归 |
| X11/Wayland 差异 · 熄屏误报 | GTK/GDK 统一覆盖（GTK 不可用时才不置位图）；熄屏语义定义为「显示器电源状态」，power_saver 档位判定保持宽松 |
| 双库并存体积 | 独立小库（预估 <300KB/平台），打包脚本一项拷贝；不做进 mediaengine（生命周期/职责分离） |
| FFI 回调生命周期 | `NativeCallable.listener` 持有至 `apl_set_event_callback(NULL)` + `close()`，防 isolate 退出后野回调 |
## 9. 决策记录
1. **形态 = 同进程 dylib、通信 = extern struct + C ABI**（2026-09-10 用户）：零 JSON、零子进程、`dart:ffi`；
2. **职责切分**：Dart 只调用统一接口；平台探测、转发、系统请求、事件回传全部在原生库内；范围 = Windows/Linux/macOS（Android/iOS 不在本期）；
3. **Linux 协议面自研**（2026-09-10 采纳）：避免 FFI/Dart 包双轨，仅实现 ScreenSaver + MPRIS 子面；
4. **后台播放不在本层**（facade §7.1）：托盘 + 引擎线程既有链路不动；
5. **Power 能力三平台全覆盖**：休眠抑制与熄屏检测同为必做，能力位三平台恒置位；
6. **执行失败显式告警**：能力缺失 = Noop 静默降级；调用失败（`APL_ERR_BACKEND` 等）= UI toast。影响用户可感知能力（休眠抑制、媒体会话）必须 toast；后台优化类
   （熄屏/窗口事件订阅）静默回落 + debug 日志；
7. **窗口状态检测**：`APL_CAP_WINDOW_STATE` + `SystemWindow`，Win/macOS 子类化 WndProc / NSWindow 通知；Linux 走 GTK/GDK；
8. **MPRIS `CanGoNext/CanSeek` 首期恒真**：命令落空由 Dart 忽略，省队列状态推送。
## 本地交叉验证（Linux 主机）
改完桥接后可在 Linux 主机快速验证 Windows / macOS 后端能否**编译/链接**（无需真机，不改动仓库产物）：

- Windows：`bash app/tool/verify_windows.sh`（msvc-wine + MSVC `cl`）
- macOS：`bash app/tool/verify_macos.sh [--download]`（clang 交叉 + macOS SDK）

详见 `docs/native-bridge-local-verify.md`。
