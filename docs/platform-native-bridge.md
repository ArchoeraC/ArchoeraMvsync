# 平台能力原生桥接（Platform Native Bridge）设计

> 状态：设计稿 · 2026-09-10（**2026-09-12 后端迁移：Zig → 平台原生 C++/ObjC++/CMake**）
> 定位：`docs/platform-capability-facade.md` §7.3/§7.4 修订的落地形态——**平台能力统一化**由
> 独立原生模块承载：Dart 只调用统一接口（`SystemPower` / `SystemMedia`），**全部平台
> 转发、系统请求与事件回传都在桥接库内完成**，Dart 侧不出现任何平台原语。
>
> **后端语言（2026-09-12 迁移）**：原 Zig 桥接（自研 D-Bus / `@cImport` 规避 / 弱符号兜底）
> 已**整体替换**为各平台官方工具链的 C++/ObjC++ 实现，构建改用 CMake：
> Windows → MSVC C++/WinRT；Linux → C++ + libdbus + dlopen GTK；macOS → ObjC++ + AppKit/
> MediaPlayer。C ABI（`apl_*`）**不变**，Dart 侧零改动。迁移动因：Zig-clang 编 C++/WinRT
> 在真机 `GetForWindow` 崩溃且难以排查；改用 MSVC 官方工具链后编译/链接/运行行为可控。
>
> 硬性约束（用户决策 2026-09-10）：
> 1. **零 JSON**：ABI 全部 extern struct + 定长字段 / UTF-8 指针+长度（对齐
>    `archive/engine-master-worker-scheduling.md` §2.3 `ZkMetaInfo`「规避 JSON」决策）；
> 2. **零子进程**：同进程动态链接库，`dart:ffi` 直调（类比 `engine_bindings.dart` 加载
>    `libarchoera_mediaengine`）；
> 3. **范围 = 桌面三平台**：Windows / Linux / macOS；Android/iOS 不在本期（后续如需另议，
>    JVM 侧 MediaSession 无法纯 dylib 承载）。

---

## 1. 架构总览

```
Dart（app/lib/services/platform/）
  system_power.dart / system_media.dart     ← 契约（已建，保持不变，主程序仅依赖这层）
  system_window.dart / system_deep_link.dart / system_tray.dart   ← 契约（窗口/协议/托盘）
  platform_capabilities.dart                ← 工厂：FFI 实现 ⇄ Noop 空实现（按能力位图）
  platform_bindings.dart                    ← dart:ffi 绑定（apl_* 符号 + NativeCallable.listener）
        │  DynamicLibrary.open('libarchoera_platform')   同进程，无子进程、无 JSON
        ▼
原生桥接库（app/native/platform/ → libarchoera_platform.{so,dylib} / archoera_platform.dll）
  core.cpp        生命周期 / 能力位图 / 事件槽 → Dart 回调（C++，共享）
  apl.cpp         apl_* C ABI 导出（C++，共享）
  backend_windows.cpp   Win32（SetThreadExecutionState/窗口子类化/单实例/主题色/托盘）+ 
                        WinRT SMTC/Toast（C++/WinRT，MSVC）
  backend_linux.cpp     仅保留 backend.h 契约的薄转发；实现按职责拆在
                        backend_linux_{core,pump,system,window,tray,deeplink}.cpp
                        （libdbus MPRIS2 + Inhibit + dlopen GTK + SNI 托盘）
  backend_macos.mm      NSProcessInfo + NSWorkspace/NSWindow + MPRemoteCommandCenter /
                        MPNowPlayingInfoCenter + NSStatusItem 托盘（ObjC++）
        ▼
OS：D-Bus 会话总线 / WinRT 媒体会话 / macOS Now Playing
```

- **正向**（Dart → OS）：`apl_power_*` / `apl_media_*` 同步调用，返回错误码；
- **反向**（OS → Dart）：媒体键 / 蓝牙 AVRCP / 熄屏事件，由桥接在 OS 回调线程接住，
  经 `AplEvent`（POD 结构体）写入原生事件环并触发 `AplEventCallback` 唤醒 Dart
  `NativeCallable.listener`；Dart 回调经 `apl_poll_event` 按到达顺序逐条取副本。
  原生侧固定容量环（256）在异步 listener 执行前不会丢事件，满时才丢最旧一条。

> **事件环（ABI v14 恢复）**：`core.cpp` 曾用单个进程级 `g_event_slot` 把
> `AplEvent*` 交给异步 listener，后一个事件（如窗口/主题变化或连按媒体键）会覆盖
> 前一个，导致蓝牙耳机 Next/Previous 随机丢失或重复。ABI v14 重新提供
> `apl_poll_event`，回调参数只作唤醒占位；Dart 侧在 `_onNativeEvent` 中循环
> poll 到空。`anyEvents` 仍保留作通用信号，但深链/会话结束/关闭请求不再依赖
> 补取，每个事件都按序送达。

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

构建：`cmake -S app/native/platform -B app/native/platform/build -DCMAKE_BUILD_TYPE=Release
&& cmake --build app/native/platform/build`，产物落 `build/out/`；各 app 构建脚本
（`build-linux.sh` / `build-macos.sh` / Flutter 的 windows/linux CMake 内嵌 target）
在打包前调用。Windows 需 C++/WinRT 头（`-DCPPWINRT_INCLUDE=` 或 vcpkg cppwinrt），
缺失时自动降级（SMTC 禁用、Toast 走 MessageBox）。

#### 契约符号的无条件性（`backend.h` ↔ 各后端）

`src/backend.h` 声明的是一组**跨平台无条件契约**：`src/apl.cpp` 无条件引用它们，
因此**每个后端源文件**都必须在**预处理深度 0** 且**直接位于 `namespace archoera`**
处给出定义。把实现写进条件编译区（如 `#ifdef ARCHOERA_WINRT`）或嵌进别的
`namespace`，只会在**链接期**炸（MSVC `LNK2019` / `undefined reference`），而且
Linux 本机与 Dart 测试都看不见——对应后端在 Linux 上根本不参与编译，`dart analyze`
/ `flutter test` 也不链接该库，只能烧掉一次全平台 CI 才发现。

- 实录（2026-10-14）：`hardenProcess()` 被插进 `#ifdef ARCHOERA_WINRT` +
  `namespace winrt_smtc`，三处契约（声明 / `apl.cpp` 引用 / 实现）只在 Windows
  链接期对不上，全平台 run 的 Windows job 因 `LNK2019` 失败。
- 守卫：`app/test/native_platform_abi_test.dart` —— 纯文本静态分析（不需任何原生
  产物，三端 `flutter test` 均可跑），逐个契约函数检查每个后端是否存在合规定义。
  改桥接后本地先跑：

  ```bash
  cd app && flutter test test/native_platform_abi_test.dart
  ```

### 平台与架构支持（2026-11-06 更新）

| 平台 | 支持架构 | 说明 |
|---|---|---|
| Windows | **x64 / Arm64** | Flutter 官方仅 x64/Arm64，**不支持 32 位 x86** → 不提供 |
| Linux | x64 / Arm64 | |
| macOS | **arm64 / x86_64** | 两架构**分别构建、分别发包**；x86_64 为维护模式，要求 macOS 14+ |

- **Windows 32 位（x86）**：Flutter 平台限制（无 32 位构建），**放弃**。
- **macOS 发行包（2026-11 起）**：每个架构同时提供
  `ArchoeraMvsync-<ver>-macos-<arm64|x64>.dmg`（拖拽安装镜像，含 `应用程序`
  快捷方式与首次打开说明）与 `.zip`（`ditto` 保留符号链接/可执行位，便携解压）。
  由 `packaging/macos/build-release.sh` 生成；未做 Developer ID 签名与公证（无付费
  证书），首次打开需右键「打开」，详见镜像内说明。不构建 universal：`native/` 下
  FFmpeg、scanner/indexer NativeAOT、Rust/Go 模块均按单架构产出，universal
  会显著增加构建复杂度，且 Flutter 已在弃用 universal。
  - 部署目标统一为 **macOS 14.0**（原生依赖 Homebrew/FFmpeg 的实际下限；
    Flutter 3.47 自身最低为 macOS 12）。
  - 上游窗口：GitHub `macos-*-intel` runner、Flutter 的 x64 支持、macOS 26
    （最后一个支持 Intel 的大版本）任一结束即进入 EOL 评估。
  - 真实 Intel Mac 上的启动/播放/扫描仍需在发版前人工冒烟。

## 3. C ABI（`include/archoera_platform.h` 草案）

### 3.1 基础约定

- 符号前缀 `apl_`；所有函数 `callconv(.C)`；错误码整型返回（跨 FFI 无异常）：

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

- **能力位图**（Dart 据此决定 FFI 实现是否接管，缺位图 → Noop 静默降级）：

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
```

协议唤醒（`APL_CAP_DEEP_LINK`，ABI v2 起）：`apl_protocol_register/unregister`
注册当前用户处理程序（免提权）、`apl_deep_link_take` 取回待处理 URI、
`apl_deep_link_forward` 次实例转发、`apl_window_activate` 置前主窗口；
接收侧发 `APL_EVENT_DEEP_LINK` 信号，Dart 收到后调用 `apl_deep_link_take`。

> **外部输入契约（SEC-31）**：deep link 接收的是**本机任意程序（含浏览器）都可触发**的
> 外部 URI，故三端后端只识别**白名单方案前缀** `archoera://`（Linux 命令行 /
> `OpenUri`、Windows `WM_COPYDATA` / argv、macOS AppleEvent 均在入队前按前缀过滤），
> 其余一律丢弃；交给 Dart 的内容仍按「只解析已知 host/path 形式、未知 host 忽略」处理。
> 该能力免提权注册，不接受任意 URL 打开/执行语义。
>
> 次实例转发失败时返回负值；`main` 据此识别「带深链的二次启动」，静默退出而不是弹
> 「应用已在运行」对话框（否则会吞掉深链动作）。首实例启动即注册 Linux `OpenUri`，
> 不依赖主题/防休眠订阅。次实例转发的传输方式：Linux 单向 D-Bus 广播信号、
> Windows 共享内存 + `PostMessage`、macOS 分布式通知；三端都只投递、不等待回复。
Windows 隐藏消息窗口只在首实例创建，第二实例转发时跳过自身 PID 的窗口，
避免 URI 回环到第二实例后随其退出丢失（2026-11-09 修复）。

文件管理器定位（`APL_CAP_REVEAL_PATH`，ABI v2 起）：`apl_reveal_path(path)`
在系统文件管理器中定位路径（文件 → 打开所在目录并选中；目录 → 打开）——
音乐库「定位文件」、隔离区「打开目录」统一走本能力，
**不再起 `xdg-open`/`explorer` 等子进程**。Linux 走 `org.freedesktop.FileManager1`
D-Bus（回退 GIO 默认应用打开所在目录）；Windows 走 `SHOpenFolderAndSelectItems` /
`ShellExecute`；macOS 走 `NSWorkspace`。

> **ABI v7（2026-11-09，破坏性）**：随浏览器打开登录回调能力的拆除，
> 删除 `apl_open_url` 与 `APL_CAP_OPEN_URL`。Dart 侧 `aplAbiVersion` 同步升到 7，
> 旧桥接库会被版本门禁拒绝。
>
> **ABI v8（2026-11-23，加法）**：新增 `APL_EVENT_SESSION_END` 与
> `APL_CAP_SESSION_END`（`1u << 15`）。Dart 侧 `aplAbiVersion` 同步升到 8。
>
> **ABI v12（2026-12-22，语义修正）**：新增 `APL_EVENT_MEDIA_VOLUME` /
> `_SHUFFLE` / `_LOOP`（Linux MPRIS `Properties.Set` 回写随机、应用内音量、循环模式，
> 经通用 ABI 交 Dart 生效）与 `APL_MEDIA_LOOP_OFF/ONE/LIST`；
> `apl_media_set_playback` 的 `loop` 参数改为 `0=off 1=one 2=list`
> （原 0=list/1=one 无法表达关闭循环）。Dart 侧 `aplAbiVersion` 同步升到 12。
>
> **ABI v14（2026-12-24，加法）**：恢复 `apl_poll_event` 原生事件环拉取
> （C++ 迁移时丢失，退回单事件槽会覆盖异步 listener 尚未读取的事件）。Dart 侧
> `aplAbiVersion` 同步升到 14；旧桥接库被版本门禁拒绝。

提权探测（`APL_CAP_ELEVATION`，ABI v6 起）：`apl_process_elevation()` **只读**返回
`APL_ELEVATION_NONE` / `ROOT` / `ADMIN`——Linux / POSIX 与 macOS 查 `geteuid() == 0`
（sudo、root 登录、setuid 均命中）；Windows 用令牌 `TokenElevation`（UAC 未提权的
管理员账户返回 `NONE`）。桥接不做任何提权/降权。提权启动门
`app/lib/app/elevation_gate.dart` 在单实例仲裁、凭据保险库与 SQLite 预加载**之前**
拦截：默认退出，用户显式选择「仍要继续」才放行；探测失败（桥接缺失 / 后端错误）
按 `NONE` 降级，不让防呆机制本身变成启动故障源。

> **输入契约（SEC-31）**：`apl_reveal_path` 只接受应用内已解析的**绝对本地路径**——
> 在 `apl.cpp` 边界拒绝 URI（`scheme://`，含 `file://`/`http://`）与相对路径
> （返回 `APL_ERR_STATE`），再由各后端要求路径**存在**。本能力只做「定位 / 打开」，
> 不执行目标（Windows 对目录 `ShellExecute "open"` 亦交 Explorer）。托盘图标路径
> 同样由 Dart 落临时文件后传入，属应用自产路径。

系统托盘（`APL_CAP_TRAY`，ABI v3 起）：`apl_tray_create(icon_path)` /
`apl_tray_destroy` / `apl_tray_set_icon` / `apl_tray_set_tooltip` /
`apl_tray_set_visible` / `apl_tray_set_menu(items,count)` /
`apl_tray_set_menu_trigger(0=左键 1=右键)`——图标以**文件路径**传入（Windows `.ico`，
其余 `.png`；Dart 侧把资源落到临时文件），菜单为**扁平**列表（`AplTrayMenuItem`，
`id==0` 分隔符、`id>0` 可点击）。点击回传事件：`APL_EVENT_TRAY_CLICK` /
`_DOUBLE_CLICK` / `_RIGHT_CLICK`、菜单项 `APL_EVENT_TRAY_MENU_COMMAND`
（`u.tray_command.id`）。实现：Windows `Shell_NotifyIconW` + 专属消息窗口线程；
Linux `org.kde.StatusNotifierItem` + `com.canonical.dbusmenu`（纯 libdbus，
**不依赖 GTK**）；macOS `NSStatusItem`/`NSMenu`（主线程编组）。该能力用于替代
Flutter 插件 `tray_manager`（其 0.6+ 引入 `nativeapi`/`cnativeapi` 依赖），
Dart 侧经 `SystemTray`（`lib/services/platform/`）统一访问。

> **行为差异 / 已知限制（相对 tray_manager 0.7）**：① Windows/macOS 的 `traySet*`
> 走 UI 线程异步编组，入队即返回 `OK`（真实失败仅落日志）；Linux 返回真实码。
> ② macOS 的 `NSStatusItem.button` 每次 mouseUp 都会发 action，**双击会先到一次
> `TRAY_CLICK` 再到 `TRAY_DOUBLE_CLICK`**（消费方按需合并）；图标按菜单栏模板图
> （template）渲染，彩色 logo 需改 `NO`。③ 缺 StatusNotifierWatcher / 无会话总线
> （或纯 Wayland 无 SNI 托管）时 Linux 返回错误并降级（不影响其它能力）。

### 3.2 字符串与元数据（零 JSON）

```c
typedef struct AplString { const char* data; size_t len; } AplString;
/* data 允许为 NULL（= 字段缺失）；UTF-8；调用期间有效，Zig 需要留存时自行拷贝 */

typedef struct AplTrackMeta {
    AplString title;        /* 必填 */
    AplString artist;       /* 多人由 Dart 以 " / " 预拼接 */
    AplString album;
    int64_t   duration_ms;  /* <0 = 未知 */
    AplString art_url;      /* http(s) URL 或本地绝对路径；NULL = 无封面 */
} AplTrackMeta;
```

**所有权**：Dart → Zig 的结构体与字符串仅在调用期间有效（Dart 侧保证存活到同步调用返回）；
Zig 内部需要跨调用留存（SMTC 异步 set、MPRIS 属性缓存）时**在调用内深拷贝**；
Zig → Dart 方向只有 POD 事件，**永不向 Dart 返回需释放的内存**。

### 3.2.1 安全文件原语（`APL_CAP_SECURE_FILE`，ABI v4 起）

收口 Dart `SafeFile`（`app/lib/utils/safe_file.dart`）记录的 TOCTOU 残余——`dart:io`
无 `O_NONBLOCK`/`O_NOFOLLOW`，类型判定与真正读写之间存在极窄竞态窗口。以**原生
`open(2)`** 一次性完成「打开即校验」：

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

- **缓冲所有权**：调用方提供缓冲；本模块**永不返回需 Dart 释放的内存**（两段式读：
  先 `out==NULL` 探测大小，再按大小分配读入）。
- **平台**：Linux/macOS 走 POSIX `open(2)`（共用 `src/safe_file_posix.h`）；Windows 走
  `CreateFileW` + `FILE_FLAG_OPEN_REPARSE_POINT` + `GetFileType==FILE_TYPE_DISK` /
  `BY_HANDLE_FILE_INFORMATION` 判定，临时名 `CREATE_NEW` + `MoveFileExW` 替换。
- **Dart 接线**：能力位可用时 `PlatformCapabilities.instance()` 注入
  `NativeSafeFileBackend`（`SafeFile.backend`）；未注入（桥接缺失 / 非桌面 / 单测）
  退回纯 Dart 实现，语义不变。免提权、零子进程。

### 3.3 SystemPower（三平台全覆盖，2026-09-10 决策）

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

> 能力位图上 `POWER_INHIBIT` / `POWER_SCREEN_STATE` 在三平台恒置位；个别桌面环境缺失
> 服务（如无 ScreenSaver 的极简 WM）不降位图，而是**执行时返回 `APL_ERR_BACKEND`**
> ——由 Dart 侧显式 toast 告警（§6 告警规则），与「平台根本没有该能力」的 Noop 静默
> 降级相区分。

### 3.4 SystemWindow（窗口状态，2026-09-10 新增）

```c
/* 订阅窗口最小化/失焦事件（见 3.6 APL_EVENT_WINDOW_STATE）。
   Windows = 子类化 Flutter 顶层 WndProc（WM_SIZE/WM_ACTIVATE）
   macOS = NSWindow DidMiniaturize/DidBecomeKey/DidResignKey 通知（主线程）
   Linux = GTK/GDK 统一模式（会话检测 + dlopen libgtk-3，覆盖 X11/Wayland） */
int32_t apl_window_set_events(int32_t on);
```

事件语义与 ABI v9 起的 `flags` 位域对齐（minimized/focused/maximized/fullscreen/hidden；
`minimized`/`focused` 保留为兼容副本）。桥接可用时 `power_saver` 的聚焦状态**以桥接
为准**（Windows 的 `WM_NCACTIVATE` 会在菜单/原生对话框/标题栏交互等场景误报 blur，
不能覆盖桥接结果）；ABI v10 起控制与关闭请求也由桥接承载，桥接未置位（纯 Wayland 等）
时注入 `NoopSystemWindow`，**不再回退第三方窗口插件**。
`minimized=false` 用于清除最小化残留（避免还原路径漏发 restore 后永久停在
0 帧档），托盘隐藏仍由独立 `hidden` 状态兜底。ABI v11 起补 `apl_window_get_size`
（与 `set_size` 同口径），用于窗口几何持久化与 macOS 自绘缩放回退。

### 3.5 SystemMedia

```c
/* 注册/清除当前曲目；track=NULL 等价清除 */
int32_t apl_media_set_track(const AplTrackMeta* track);

/* 更新播放态；Zig 缓存并推送到媒体会话。
   state: 0=stopped 1=playing 2=paused
   loop:  APL_MEDIA_LOOP_OFF(0)=关闭 / ONE(1)=单曲 / LIST(2)=列表
          （映射 MPRIS LoopStatus None/Track/Playlist / SMTC 不暴露则忽略）
   位置行为：playing 时 Zig 用单调时钟自 position_ms 外推，供 MPRIS Position
   属性读取（Get 调用即时回复）；Dart 位置事件到达即校正基准 */
int32_t apl_media_set_playback(int32_t state, int64_t position_ms,
                               double speed, double volume,
                               int32_t loop, int32_t shuffle);

/* Windows 专用：SMTC 需与顶层窗口关联（GetForWindow）。
   Dart 经 runner 补的一行导出取 HWND（见 §6.2）；非 Windows 平台忽略 */
int32_t apl_media_set_window(int64_t hwnd);
```

### 3.6 反向事件（OS → Dart）

```c
typedef enum {
    APL_EVENT_MEDIA_COMMAND = 1,  /* u.command */
    APL_EVENT_MEDIA_SEEK    = 2,  /* u.seek：rel_ms != 0 取相对，否则取 abs_ms */
    APL_EVENT_SCREEN_STATE  = 3,  /* u.screen：active */
    APL_EVENT_WINDOW_STATE  = 4,  /* u.window：minimized / focused（即时布尔快照） */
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
        struct { int32_t minimized; int32_t focused; } window;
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

Dart 侧映射（`platform_bindings.dart`）：`MediaCommandEvent` / `MediaSeekEvent` /
`MediaVolumeEvent` / `MediaShuffleEvent` / `MediaRepeatModeEvent` 与
`screenState` 流，与 `system_media.dart` / `system_power.dart` 契约一一对应——
**契约层与主程序完全不感知 FFI 细节**。其中媒体属性事件（ABI v12）来自外壳对
MPRIS `Volume` / `Shuffle` / `LoopStatus` 的 `Properties.Set`，交
`playbackNotifier` 真正改音量/随机/循环，而不是只改原生属性缓存。

**系统会话结束（`APL_CAP_SESSION_END`，ABI v8 起）**：`APL_EVENT_SESSION_END`
（`u.session_end=1`）表示 OS 即将结束当前会话，来源严格限定为：

| 平台 | 触发源 | 说明 |
| --- | --- | --- |
| Linux | logind `PrepareForShutdown(true)` / `SIGTERM` | 系统总线提前通知关机或重启，申请有时限的 shutdown delay 锁，桥接收尾时释放；注销或总线不可用时由 SIGTERM 兜底，泵线程去重派发 |
| Windows | `WM_QUERYENDSESSION` / `WM_ENDSESSION` | `WM_QUERYENDSESSION` 返回 `TRUE` 允许关机 |
| macOS | `NSWorkspaceWillPowerOffNotification` | 关机 / 重启 / 注销 |

**明确排除休眠 / 待机 / 锁屏 / 熄屏**：Windows 的 `WM_POWERBROADCAST`
（`PBT_APMSUSPEND`）、macOS 的 `NSWorkspaceWillSleep` / `ScreensDidSleep`、
Linux 的 D-Bus `PrepareForSleep` 都**不产生**本事件，进程必须继续存活（只按
节能档位降频）。Dart 侧 `SystemSessionHost`
（`app/lib/app/system_session_host.dart`）收到事件后直接走统一退出
（保存播放现场 → flush 凭据队列 → 桥接收尾 → `exit(0)`），**不弹**窗口
「关闭应用时」确认框；该事件与用户点关闭（`WindowCloseRequestedEvent`）是两条
独立路径。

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

能力位 `APL_CAP_SYSTEM_ACCENT`（1<<7）。事件只表示“可能已变”，Dart
（`systemAccentProvider`，StreamProvider）收到后重读并**按颜色去重**。

## 4. 各平台实现要点

### 4.1 Linux（自研 D-Bus，~1.5–2k 行）

- **为什么自研**：避免「一半 FFI（原生模块）+ 一半 Dart dbus 包」的裂缝；对齐内核 P2
  「最小外部依赖」哲学。协议面小：本模块只需会话总线的
  `org.freedesktop.ScreenSaver`（Inhibit/UnInhibit/ActiveChanged）+ 自身 MPRIS 导出，
  不做通用 D-Bus 库。
- **transport.zig**：`$DBUS_SESSION_BUS_ADDR` 解析（unix:path= 为主）→ connect →
  `\0 AUTH EXTERNAL <uid hex>\r\n`（getuid）→ `BEGIN` → `Hello`；此后 IO 线程
  poll（`Message` 收发），断连自动重连一次，失败置能力降级并回报。
- **message.zig**：头部（endian/type/flags/serial/length/fields）+ body 编组；
  用到的类型仅 `s / u / x / d / b / o / g / v / a{sv} / as`，覆盖 ScreenSaver 与
  MPRIS2/Player 全部属性与方法；`zig build test` 做编组↔解组往返向量。
- **MPRIS**：`org.mpris.MediaPlayer2.archoera`（被占则追加 `.instance<pid>`）+
  `/org/mpris/MediaPlayer2` 两接口；方法 `Quit`（→ APL_CMD_STOP 交 Dart 决策）与
  Player 方法（Play/Pause/PlayPause/Stop/Next/Previous/Seek/SetPosition/OpenUri）→ 事件回调；
  `Properties.Set` 可写 `Volume` / `LoopStatus` / `Shuffle`，更新缓存、推
  `PropertiesChanged` 并经 `APL_EVENT_MEDIA_VOLUME/_SHUFFLE/_LOOP` 回传 Dart
  （见 ABI v12）；`Seeked` 信号在 Seek/SetPosition 时发出；`CanGoNext/CanSeek` 等按队列状态恒真/恒假
  （首期恒真，Dart 命令落空即忽略，行为等价）。
- **休眠抑制**：`org.freedesktop.ScreenSaver.Inhibit("ArchoeraMvsync", reason)`，
  保存 cookie 供 UnInhibit；KDE/GNOME 均实现该接口（portal 依赖不再需要——
  wakelock_plus 的 Linux 路径即 portal，本实现改为直连会话总线，语义等价）。
- **窗口状态（P5，已落地）**：**会话检测 + GTK/GDK 统一模式**（`linux_window.zig`）
  ——dlopen libgtk-3/libgdk-3/libglib-2.0，取应用自身 GtkWindow，经
  `g_main_context_invoke` 汇入 GTK 主线程 + `g_timeout_add(500ms)` 轻轮询
  `gtk_window_is_active` / `gdk_window_get_state(ICONIFIED)` 折算 `{minimized, focused}`。
  GDK 已抽象 X11/Wayland → **两种会话均覆盖**，不再回退 window_manager；
  `detectSession()`（WAYLAND_DISPLAY/DISPLAY）用于能力门控与日志。

### 4.2 Windows

- **抑制**：专用常驻线程 `SetThreadExecutionState(ES_CONTINUOUS | ES_SYSTEM_REQUIRED)`
  （ES_CONTINUOUS 按线程生效，故线程常驻；off 时清除标志）。
- **SMTC**：IO 线程 `RoInitialize(MTA)` → `RoGetActivationFactory(SystemMediaTransportControls)`
  → `ISystemMediaTransportControlsInterop::GetForWindow(hwnd)`；元数据
  `SystemMediaTransportControlsDisplayUpdater`（title/artist/album/thumbnail）；
  进度 `UpdateTimelineProperties`；按钮事件 `ButtonPressed` → 事件回调。
  COM 调用全部手写 vtable（无 cppwinrt 依赖）。**封面/时间轴（已实现）**：
  `RandomAccessStreamReference.CreateFromUri`（http URL → `Windows.Foundation.Uri`
  → `put_Thumbnail`；**本地路径** → `StorageFile.GetFileFromPathAsync` 轮询等待
  → `CreateFromFile`）+ `ISystemMediaTransportControls2.UpdateTimelineProperties`
  （进度条）+ `put_PlaybackRate`（1.0/0.0 供系统外推进度）。IID 由本机 winmd 解析
  （已按 ECMA 1-based 行号修正关联并实测校验）。封面解析在**后台线程**执行
  （本地 `GetFileFromPathAsync` 可能耗时，避免阻塞 `setNowPlaying`）；关键路径
  经 `OutputDebugStringA` 输出（DebugView 可见：`apl/smtc: ...`），便于排查
  「面板不显示」。
- **HWND 获取**：`windows/runner/main.cpp` 增一行导出 `int64_t get_flutter_window()`
  （类比 audio-engine C 壳哲学，改动 <5 行）；Dart 启动时 FFI 取得并传入
  `apl_media_set_window`。兜底：未接通时 `GetForegroundWindow()` 于窗口创建后取一次。
- **熄屏检测**：`PowerSettingRegisterNotification(GUID_CONSOLE_DISPLAY_STATE,
  DEVICE_NOTIFY_THREAD)`（IO 线程注册，线程消息收 `POWERBROADCAST_SETTING`：
  0=关屏 1=开屏）→ `APL_EVENT_SCREEN_STATE`；注册失败（老系统/权限）时
  `apl_power_set_screen_events` 返回 `APL_ERR_BACKEND`（Dart toast 告警）。
- **窗口状态**：`SetWindowLongPtrW(GWLP_WNDPROC)` 子类化 Flutter 顶层窗口；
  `WM_SIZE` / `WM_ACTIVATE` / `WM_ACTIVATEAPP` / `WM_SHOWWINDOW` 仅作为
  「状态可能变化」的触发，实际状态由 `IsIconic` / `IsWindowVisible` /
  `GetForegroundWindow` 现场查询折算：同进程其它顶层窗口（原生文件对话框、
  托盘菜单宿主等）算应用前台，避免前台被误判后台降到 1 FPS；折算事件后
  **必调原 WndProc**（不吞消息，零回归）。

### 4.3 macOS

- **抑制**：`[NSProcessInfo beginActivityWithOptions:reason:]`
  （`NSActivityIdleSleepDisabled`）→ 保存 activity token，off 时 `endActivity`。
- **熄屏检测**：`NSWorkspace.sharedWorkspace` 的 `screensaverDidStartNotification` /
  `screensDidSleepNotification`（`NSWorkspaceDidWakeNotification` 复位）→
  `NSNotificationCenter` 观察者（主线程）→ `APL_EVENT_SCREEN_STATE`。
- **窗口状态**：Flutter 主 `NSWindow`（runner 导出句柄）的
  `NSWindowDidMiniaturizeNotification` / `NSWindowDidBecomeKeyNotification` /
  `NSWindowDidResignKeyNotification` 观察者 → `APL_EVENT_WINDOW_STATE`。
- **媒体会话**：`MPNowPlayingInfoCenter`（字典：title/artist/album/duration/
  elapsedTime/rate/**artwork**，封面经 `NSImage`+`MPMediaItemArtwork`）+
  `MPRemoteCommandCenter`（play/pause/toggle/next/prev/stop/**changePlaybackPosition**
  → addTarget:action: → 事件回调；seek 读 `positionTime`）。
  全部经 `dlopen` frameworks + `objc_msgSend` 函数指针直调，不引入 ObjC 源文件；
  所有 ObjC 调用经 `dispatch_async(main_queue)` 汇聚到主线程（媒体会话 API 要求）。

> Windows/macOS 的 `HWND` / `NSWindow*` 句柄统一经 runner 导出 `get_flutter_window()`
> 获取（Dart 传入 `apl_media_set_window`，窗口/媒体后端各自解释句柄类型）。

## 5. 线程模型

| 线程 | 归属 | 职责 |
|---|---|---|
| Dart 主 isolate | Dart | 仅同步 `apl_*` 调用 + 收事件 |
| apl IO 线程（1 条，`apl_init` 建） | Zig | Linux：D-Bus poll/编组；Windows：WinRT apartment + SMTC 事件；macOS：仅发起 `dispatch_async`（实际 ObjC 调用在系统主线程） |
| OS 回调线程 | OS | SMTC ButtonPressed / D-Bus 方法调用 / MPRemoteCommand handler——一律汇聚到 IO 线程或直接经 `NativeCallable.listener` 投递（事件为 POD，无竞争） |

- 回调注销线程安全：`apl_set_event_callback(NULL)` 置原子指针后即生效；
- `apl_shutdown`：置停机位 → 唤醒 IO 线程 → join → 释放抑制/注销媒体会话 → 幂等返回。

## 6. Dart 接线

1. `platform_capabilities.dart` 工厂：启动时 `DynamicLibrary.open`（路径解析复用
   `native_lib_paths.dart` 的 native/ 布局逻辑）→ `apl_abi_version` 校验 →
   `apl_capabilities` → 有能力位则构造 `FfiSystemPower` / `FfiSystemMedia` /
   `FfiSystemWindow`，否则 `Noop*`（能力缺失 = 静默降级，门禁规则不变）；
2. **失败显式告警（2026-09-10 用户决策）**：能力缺失走静默，**执行失败必须显式**——
   `apl_*` 返回非 `APL_OK` / `APL_ERR_BACKEND` 或 `APL_EVENT_BACKEND_STATE(lost)` 时，
   Dart 实现层把失败向上抛（接口方法返回 `false`/抛 `PlatformCapabilityException`），
   UI 侧经统一 toast/snackbar 明示（如「禁用系统休眠失败：桌面环境不支持」/
   「系统媒体会话已断开」）。告警点约定：
   - `apl_power_set_sleep_inhibit` 失败 → 「禁用休眠」设置项即时 toast；
   - `apl_power_set_screen_events` / `apl_window_set_events` 失败 → 仅 debug 日志
     + 静默回落（节能是后台优化，不打断用户；与抑制失败的用户感知级别不同）；
   - `APL_EVENT_BACKEND_STATE(lost)` → 媒体会话断连 toast（一次性，重连成功不 toast）；
3. **power_saver.dart 瘦身**：熄屏监听与 wakelock 调用替换为 `SystemPower` 注入；
   **窗口事件改接 `SystemWindow`**（桥接位图含 `WINDOW_STATE` 时），未置位场景
   （纯 Wayland）**回退 window_manager 监听**（既有路径保留至各平台对齐）；
   引擎事件降频协商留守（facade §7.2）；
4. **SystemMedia 绑定**（新）：`playbackProvider` 监听 → `setTrack`（title/artist/
   album/duration/cover）+ `setPlayback`（playing/position/speed/volume/loop/shuffle）；
   `commands` 流 → `playbackNotifier.toggle/playNext/playPrevious/stop/seek`；
   与托盘菜单命令同源语义（tray_integration 对齐）；
5. **依赖清理**（P1/P2 验收后）：`wakelock_plus`、`dbus` 从 pubspec 移除
   （三桌面全覆盖；第三方窗口插件已于 2026-11-26 ABI v10 整体移除——控制、关闭请求、
   拖拽/缩放都改走桥接）；geolocator 留给天气定位，SystemLocation 不在本期。

## 7. 分阶段实施与验收

| 阶段 | 内容 | 出口标准 |
|---|---|---|
| **P0 骨架** | build.zig + 头文件 + core（init/caps/回调/事件分发）+ Dart 绑定/工厂/Noop/异常类型 + 打包布局增补 | `zig build` 三平台产物；`flutter analyze` 绿；Dart 侧 Noop 降级路径生效 |
| **P1 Linux Power** | D-Bus transport/message + Inhibit + ActiveChanged + 失败 toast 接线 | 播放中 GNOME/KDE 不休眠；无 ScreenSaver 环境显式 toast；熄屏模拟触发 screenState；power_saver 行为零回归 |
| **P2 Linux MPRIS** | mpris.zig 服务导出 + 命令/seek 事件 + BACKEND_STATE | `playerctl status/metadata/next/pause/position 10+` 全通；断连 toast；耳机 AVRCP（经 desktop 会话）切歌可用 |
| **P3 Windows** | 抑制 + 熄屏（PowerSetting）+ SMTC + 窗口状态（WndProc）+ runner 导出 | 播放中不休眠；媒体面板元数据/控制/拖进度全通；最小化/失焦降帧与 window_manager 等效 |
| **P4 macOS** | beginActivity + NSWorkspace 熄屏 + Now Playing/RemoteCommand + NSWindow 状态 | 合盖不断播（插电）；控制中心媒体卡片可控制；熄屏/窗口事件与 Win 对齐 |
| **P5 Linux 窗口状态** | 会话检测 + GTK/GDK 统一模式（dlopen libgtk-3，X11/Wayland 皆覆盖） | 最小化/失焦事件与 window_manager 等效；无回退（消除 Wayland 缺口） |
| **收尾** | 移除 wakelock_plus/dbus 依赖；文档状态更新 | pubspec 清理；`flutter test` 全绿 |

每阶段：`zig build test`（编组/事件向量）+ `flutter analyze` + 手动验收记录回填本文档。

### 7.1 实施进度（摘要）

| 阶段 | 状态 | 结论 |
|---|---|---|
| P0 骨架 | ✅ | `app/native/platform` + C ABI + 三端后端 + Dart 工厂 / Noop / 失败类型 |
| P1 / P2 Linux | ✅ | 自研 D-Bus：休眠抑制、熄屏事件、MPRIS2（playerctl 全通） |
| P3 Windows | ✅ | 休眠抑制 + 熄屏 + SMTC + WndProc 窗口状态 |
| P4 macOS | ✅（交叉编译，待真机） | beginActivity + 熄屏 + Now Playing + NSWindow 状态 |
| P5 Linux 窗口 | ✅ | GTK/GDK 统一模式（X11 / Wayland 全覆） |
| 窗口控制 / 关闭 / 尺寸读取（v9 / v10 / v11） | ✅（交叉编译，待真机） | 见 §3.4 与下文「第一批 / 第二批 / 第三批落地」 |

> 2026-09-12 Zig → C++/ObjC++ 迁移后，Zig 期的逐项修复记录（7.2–7.10）归档到
> [`archive/platform-native-bridge-history.md`](archive/platform-native-bridge-history.md)；
> 当前实现以 C++ 后端为准。

## 8. 风险与对策

| 风险 | 对策 |
|---|---|
| 自研 D-Bus 编组 bug（`a{sv}` 变体） | 类型面收敛为 9 种；编组往返单测；P2 以 `playerctl`/`busctl` 实测对拍 |
| SMTC 需要 STA/apartment 差异 | 全部 WinRT 调用固定在 IO 线程 MTA 初始化；`GetForWindow` 在该线程执行 |
| objc_msgSend ABI 直调脆弱 | 仅用签名固定的少数字面（消息发送 id/SEL + 对象/整型参数）；`dispatch_async` 统一主线程；P4 真机验收 |
| D-Bus 断连（登录会话重启） | IO 线程检测 EOF → 重连一次 → 失败发 `APL_EVENT_BACKEND_STATE(lost)`（Dart toast + 回落 Noop），恢复后重试 inhibit/media 注册 |
| WndProc 子类化时序（Flutter 重建窗口/多窗口） | 子类化在 `apl_media_set_window` 时执行并保存原链；Dart 侧窗口销毁/重建时重传句柄；不吞消息保证零回归 |
| X11/Wayland 差异 | GTK/GDK 统一覆盖（GDK 抽象两会话）；GTK 不可用时才不置位图 → 回退 window_manager |
| 熄屏事件误报（Win console display state 与锁屏非严格对应） | 语义定义为「显示器电源状态」，power_saver 档位判定保持宽松（等同既有 screenOff 兜底帧率） |
| 双库并存体积 | 独立小库（预估 <300KB/平台），打包脚本一项拷贝；不做进 mediaengine（生命周期/职责分离） |
| FFI 回调生命周期 | `NativeCallable.listener` 持有至 `apl_set_event_callback(NULL)` + `close()`，防止 isolate 退出后野回调 |

## 9. 决策记录

1. **语言 = Zig、形态 = 同进程 dylib、通信 = extern struct + C ABI**（2026-09-10，
   用户）：零 JSON、零子进程、`dart:ffi`；工具链与 audio-kernel 同源，单 `build.zig`
   交叉编译三平台；
2. **职责切分**（2026-09-10，用户）：Dart 只调用统一接口；平台探测、转发、系统请求、
   事件回传全部在 Zig；
3. **范围 = Windows/Linux/macOS**（2026-09-10，用户）；Android/iOS 不在本期；
4. **Linux D-Bus 自研**（2026-09-10，建议采纳）：避免 FFI/Dart 包双轨；仅实现
   ScreenSaver + MPRIS 所需子面，不做通用库；
5. **后台播放不在本层**（facade §7.1）：托盘 + 引擎线程既有链路，不动；
6. **Power 能力三平台全覆盖**（2026-09-10，用户）：休眠抑制与熄屏检测不作为 Linux
   专属——Windows（SetThreadExecutionState + PowerSettingRegisterNotification）、
   macOS（beginActivity + NSWorkspace 通知）同为 P3/P4 必做项，能力位图三平台恒置位；
7. **执行失败显式告警**（2026-09-10，用户）：能力缺失 = Noop 静默降级；调用失败
   （`APL_ERR_BACKEND` 等）= Dart UI toast 显式警告。告警分级：影响用户可感知能力的
   （休眠抑制、媒体会话）必须 toast；后台优化类（熄屏/窗口事件订阅）静默回落 +
   debug 日志；
8. **窗口状态检测 Zig 接线**（2026-09-10，用户）：`APL_CAP_WINDOW_STATE` +
   `SystemWindow`，Win/macOS 子类化 WndProc / NSWindow 通知；Linux 走 GTK/GDK
   （会话检测 + 统一模式，X11/Wayland 皆覆盖）；
9. **MPRIS `CanGoNext/CanSeek` 首期恒真**（2026-09-10，建议采纳）：命令落空由 Dart
   忽略，省队列状态推送。

## 本地交叉验证（Linux 主机）

改完桥接后可在 Linux 主机快速验证 Windows / macOS 后端能否**编译/链接**（无需真机，
不改动仓库产物）：

- Windows：`bash app/tool/verify_windows.sh`（msvc-wine + MSVC `cl`）
- macOS：`bash app/tool/verify_macos.sh [--download]`（clang 交叉 + macOS SDK）

详见 `docs/native-bridge-local-verify.md`。

---

## 附：窗口关闭崩溃与 C++ 迁移（简史）

> 2026-11 的 macOS 关闭崩溃定位为第三方窗口插件的原生观察者生命周期问题；止损
> 与完整证据、ABI v4 迁移草案已归档到
> [`archive/platform-native-bridge-history.md`](archive/platform-native-bridge-history.md)。
> 现行契约见 §3.4；实际落地见下文 v9 / v10。

### 2026-11-26 第一批落地：窗口「监听」已迁入 C++（ABI v9）

> 范围：**只迁核心状态监听，不迁控制**。`window_manager` 仍负责 minimize/maximize/
> `isFullScreen = ...`、拖拽/缩放/位置等写入；最小化/前台/最大化/全屏/隐藏的状态
> 监听已切到桥接，桥接不可用时才回退旧路径。关闭请求与彩蛋的「最小化陷阱」仍是
> `window_manager` 事件（见文末「尚未迁」）。

- **契约**：`AplEvent.u.window` 增加 `flags`（bit0 minimized / bit1 focused /
  bit2 maximized / bit3 fullscreen / bit4 hidden），`minimized`/`focused` 保留为
  兼容副本；`AplEvent` 大小不变（仍在 16B union 内）。`kAbiVersion` 8 → 9。
- **Windows**：`emitWindow()` 现场查询 `IsIconic / IsWindowVisible / IsZoomed /
  GetWindowRect + MonitorInfo`；`WM_SIZE / WM_STYLECHANGED / WM_ACTIVATE /
  WM_SHOWWINDOW` 只作触发。跨线程同步读 `isMaximized` 的调用点已移除。
- **Linux**：`gtkwin` 由 500ms 轮询改为 GTK 信号（`focus-in/out-event`、
  `window-state-event`、`configure-event`、`show/hide`，经 dlopen
  `g_signal_connect_data`），gobject 缺失时保留轮询兜底；启动早期找不到窗口
  改为 500ms 重试（旧实现永久静默）；`setEvents(false)` 会断开信号并撤销 source。
- **macOS**：补齐 `NSWindowDidResize / DidEnterFullScreen / DidExitFullScreen /
  DidChangeOcclusionState` 通知；状态读取只在 AppKit 主线程回调里发生，Dart
  线程只读原子快照。`setEvents(false)` / `shutdown()` 显式 `removeObserver`
  （旧实现只清标志、不注销，正是第三方插件退出崩溃的同款风险）。
- **Dart**：`SystemWindowState` 增加 `maximized/fullscreen/hidden`；
  `FfiSystemWindow.setEvents` 改为引用计数（power_saver / 窗口按钮 / 全屏状态
  共用单例）；`power_saver`、`window_controls`、`window_full_screen` 已切到桥接
  事件，桥接能力缺失时才回退 `window_manager`。
- **本机验证**：Linux 平台库编译 + GTK 事件探针（maximize / hide / show 均收到
  flags 变化）；macOS arm64/x86_64 交叉编译+链接通过；Windows 后端仅源码级检查
  （本机无 msvc-wine，需 Windows CI 真机构建）。
- **尚未迁**：关闭请求（`WM_CLOSE` / `delete-event` / `windowShouldClose:`）仍在
  `window_manager`/托盘策略；彩蛋「最小化陷阱」仍监听 `WindowRestoredEvent`；
  控制类 `apl_window_*` 与 macOS ⌘Q 终止钩子仍是下一批。验收项 1
  （`rg window_manager` 零命中）本批不适用。
  > ABI v10 已补齐上述三项（见下节「第二批落地」）；本条保留为 v9 时点的记录。

### 2026-11-26 第二批落地：窗口控制 + 关闭请求（ABI v10）

> 范围：把**控制面**与**关闭请求**迁入桥接，窗口监听（ABI v9）保持不动。
> 所有尺寸 / 坐标都是逻辑像素（DIP）：Windows 后端按窗口 DPI 换算，macOS 用
> 逻辑点，Linux GTK 本就是逻辑像素；三者语义一致，Dart 可直接往返。
> `window_manager` / `nativeapi` / `cnativeapi` 依赖已在本批移除。

- **契约**：`kAbiVersion` 9 → 10。新增能力位 `APL_CAP_WINDOW_CONTROL`（bit16）
  与事件 `APL_EVENT_WINDOW_CLOSE_REQUEST`（`u.window_close.reason`：
  0 = `APL_WINDOW_CLOSE` 普通关闭；1 = `APL_WINDOW_QUIT` 明确退出，如 ⌘Q）。
  新增 API：`apl_window_set_size / set_min_size / center / show / hide /
  minimize / restore / set_maximized / set_fullscreen / set_always_on_top /
  set_resizable / set_decor / get_position / set_position / start_drag /
  start_resize / request_close / stop_events`。`apl_window_activate` 不变。
- **关闭语义**：系统关闭按钮 / `WM_CLOSE` / `delete-event` / `windowShouldClose:`
  / ⌘Q / 菜单退出都**只投递事件**，桥接不关窗、不退出；Dart 的
  `SystemWindow.closeRequests` 按「后台常驻 / 退出 / 询问」策略决定 hide 或
  `quitApplication`（落盘后 `exit(0)`）。`apl_window_request_close` 同样只投递
  `reason=close`；`apl_window_stop_events` ≡ `apl_window_set_events(0)`，退出
  前显式摘代理 / 观察者，幂等。
- **Windows**：全部作用于 Flutter 顶层窗口（`g_hwnd`，缺省 `findFlutterWindow()`）。
  尺寸 / 位置 / 最小尺寸经 `GetDpiForWindow`（动态解析，缺省 96）在 DIP ↔ 物理
  像素间换算，`WM_GETMINMAXINFO` 应用最小尺寸；居中用显示器 `rcWork`。全屏先
  快照窗口样式 + `WINDOWPLACEMENT`，切换为无标题栏/无边框并覆盖 `rcMonitor`，
  退出时原样恢复（状态事件仍靠样式 + 显示器矩形判定）。装饰：system 恢复
  caption / thickframe / sysmenu / min / max，caption 摘掉标题栏但保留可缩放
  边框（按钮由自绘标题条接管），borderless 去框但保持 `WS_OVERLAPPED` 基类
  （不改 `WS_POPUP`，避免从任务栏消失）；三档统一 `SWP_FRAMECHANGED` 刷新边框。
  拖拽/缩放走 `ReleaseCapture()` + `WM_NCLBUTTONDOWN`（`HTCAPTION` / 8 个
  `HT*` 命中码）。子类化 `wndProc` 在订阅期间拦截 `WM_CLOSE` 并返回 0；未订阅
  时交还原 WndProc，`unsubclassWindow()` / `shutdown()` 仍会恢复，无递归/双处理。
- **Linux**：dlopen GTK/GDK 补齐 resize / move / iconify / maximize / fullscreen /
  keep-above / resizable / decorated / show / hide / 几何提示 / `begin_*_drag` /
  位置 / seat-pointer / 工作区符号。所有会改 UI 的调用都经 `g_idle_add` 编组到
  GTK 主循环（与 `activateOnMain` 同因，避免 Dart FFI 线程重入 GTK）；最小尺寸用
  `gtk_window_set_geometry_hints` + `GDK_HINT_MIN_SIZE`。位置缓存为原子：`poll()`
  / `configure-event` 从 `gtk_window_get_position` 刷新，`set_position` 先乐观
  写入再排队 move，任意线程可立即读。关闭在 `connectSignals()` 里挂
  `delete-event`，处理器投递关闭请求并返回 `TRUE` 阻止默认 destroy，
  `disconnectSignals()` 一并断开；焦点/状态/show/hide 信号保持不变。拖动/缩放
  在主循环取 seat/pointer 根坐标，并用 `button-press-event` 捕获的同一 GTK 事件
  时间（Wayland 需要按下 serial；`gtk_get_current_event_time()` 在 idle 回调里
  通常已为 0，仅作兜底）调 `gtk_window_begin_move_drag` / `begin_resize_drag`
  （button 1；GdkWindowEdge 顺序与 `APL_WINDOW_EDGE_*` 一致）。
- **macOS**：控制在主窗口（`[NSApp mainWindow]` → keyWindow → 首个可见有序窗口）
  上 `dispatch_async` 到主线程；size 用 `setContentSize`，另有 center /
  makeKeyAndOrderFront / orderOut / miniaturize / deminiaturize / zoom /
  toggleFullScreen / `level`（floating ↔ normal）/ `setStyleMask`。装饰：system =
  titled+resizable+closable+miniaturizable（标题可见）；caption = 同按钮 +
  `FullSizeContentView` + 透明标题栏 + 隐藏标题；borderless = borderless+
  resizable，并置 `movable`。位置按 `frame.origin` 与主屏高度换算（AppKit 左下
  角原点 ↔ Dart 左上角原点），`set_position` 用 `setFrameOrigin`，可稳定往返。
  `start_drag` 用 `[win performWindowDragWithEvent:[NSApp currentEvent]]`；
  `start_resize` 已在 2026-11-27 补齐（同 ABI v10，无契约变化）：AppKit 没有公开的
  「开始边缘缩放」API，改为 `NSEvent addLocalMonitorForEventsMatchingMask:`
  （LeftMouseDragged / LeftMouseUp）本地事件监视器——记录起始 `mouseLocation` 与
  `window.frame`，拖动时按 `APL_WINDOW_EDGE_*`（左/右/上/下四向组合）计算新 frame 并
  `setFrame:display:`，最小尺寸用 `contentMinSize` + `frameRectForContentRect:` 折算成
  最小 frame 后夹紧；全屏（`NSWindowStyleMaskFullScreen`）期间不接管；`mouseUp` 后
  异步摘除监视器，`apl_window_set_events(0)` / `shutdown()` 显式 `stopResizeMonitor()`
  （避免监视器在引擎销毁后仍被 AppKit 回调）。坐标语义与 Windows/Linux 一致（逻辑点，
  edge 顺序同 `APL_WINDOW_EDGE_*`）。
  关闭拦截在订阅期间安装 `NSWindowDelegate` 代理：只覆写 `windowShouldClose:`
  （投递 `WINDOW_CLOSE` 并返回 NO），其余选择器经 `forwardingTargetForSelector:`
  转发原 delegate，`respondsToSelector:` 同步声明；原 delegate 允许为 nil。
  `set_events(false)` / `shutdown()` 还原 delegate 并强引用清零。⌘Q / 菜单退出
  经 `method_setImplementation` 暂时挂 `-[NSApplication terminate:]`：只投递
  `WINDOW_QUIT`、不终止；`g_terminating`（shutdown 置位）时回到保存的原 IMP，
  stop/shutdown 时恢复，重复订阅幂等。
- **Dart**：`FfiSystemWindow` 已接新 API 与关闭事件；`window_controls` 自绘标题栏
  / 缩放热区改调 `startDrag` / `startResize`；托盘关闭策略统一消费
  `WindowCloseRequest`；第三方窗口插件依赖与调用点均已移除，
  `rg "window_manager|nativeapi|cnativeapi" app/pubspec.* app/lib` 零命中。
- **本机验证**：Linux `cmake` 编译 + 链接通过（`nm -D` 抽查 18 个新
  `apl_window_*` 符号齐全，`apl_abi_version = 10`）；macOS arm64/x86_64 用
  `app/tool/verify_macos.sh` 交叉编译 + 链接通过；Windows 用
  `app/tool/verify_windows.sh`（msvc-wine + MSVC cl）编译 + 链接通过；
  `flutter test test/native_platform_abi_test.dart`（backend.h 契约符号
  无条件性守卫）通过。
- **已完成（2026-11-27 补齐，同 ABI v10，无契约变化）**：macOS `start_resize` 由本地
  事件监视器实现自绘缩放热区（见上「macOS」段），不再依赖系统边缘、不再返回
  `APL_ERR_UNSUPPORTED`；`bash app/tool/verify_macos.sh` arm64 与 x86_64 均编译 + 链接
  通过（真机热区缩放验收仍待做，见下）。Dart 的手势缩放回退保留为兜底（`startResize`
  返回 false 时才走）。
- **覆盖矩阵（2026-11-26 复核）**：

  | 能力 | ABI | Windows | Linux（GTK/GDK） | macOS | 验证级别 |
  |---|---|---|---|---|---|
  | 状态事件（min/focus/max/full/hidden） | v9 `apl_window_set_events` + `u.window.flags` | `WndProc` 子类化 | GTK 信号（取代 500ms 轮询，保留兜底） | `NSWindow` 通知 | Windows 早前 WSL 真机；本轮代码未回归真机 |
  | 显示 / 隐藏 / 最小化 / 还原 | v10 `show/hide/minimize/restore` | 全部 | 全部 | 全部 | 交叉编译 + Linux 启动 |
  | 最大化 / 全屏 | v10 `set_maximized/set_fullscreen` | 样式 + `WINDOWPLACEMENT` 快照 | maximize / fullscreen 提示 | zoom / toggleFullScreen | 交叉编译 |
  | 置顶 / 可缩放 | v10 `set_always_on_top/set_resizable` | 全部 | keep-above / resizable | `level` / `styleMask` | 交叉编译 |
  | 装饰三档 | v10 `set_decor` | system / caption / borderless | **caption 降级为无装饰**（GTK 无原生档位） | caption = FullSizeContentView + 隐藏标题 | 交叉编译 |
  | 尺寸 / 最小尺寸 / 居中 | v10 | `GetDpiForWindow` DIP↔px + `WM_GETMINMAXINFO` | `set_geometry_hints` | `setContentSize` | 交叉编译 |
  | 位置 / 尺寸读写 | v10 `get/set_position` + v11 `get_size` | DIP↔px；越界拉回 `rcWork` | 原子缓存 + idle move；越界拉回最近屏 | AppKit 左下↔左上换算 + 内容区尺寸；越界拉回 `visibleFrame` | 交叉编译（**多屏矫正未真机验证**） |
  | 标题栏拖拽 | v10 `start_drag` | `ReleaseCapture` + `WM_NCLBUTTONDOWN(HTCAPTION)` | `begin_move_drag`（Wayland 用按下 serial） | `performWindowDragWithEvent` | 交叉编译 |
  | 边缘缩放 | v10 `start_resize` | 8 个 `HT*` 命中码 | `begin_resize_drag` | `NSEvent` 本地监视器自绘热区（2026-11-27）；失败时 Dart 回退 | 交叉编译（**热区真机待验**） |
  | 关闭 / 退出请求 | v10 事件 14 | `WM_CLOSE` 只上报 | `delete-event` 返回 `TRUE` | delegate `windowShouldClose:` + `terminate:` swizzle | **仅交叉编译，需真机 ×20 验收** |
  | `request_close` / `stop_events` | v10 | 全部 | 全部 | 全部 | 交叉编译；Dart `requestClose()` **不带 reason**（原生无该入参，恒投递 `close`） |
  | 版本 / 能力位 | `apl_abi_version = 11` / `APL_CAP_WINDOW_CONTROL(1<<16)` | 置位 | `display + libgtk-3` 均可用才置位 | 置位 | `native_platform_abi_test` 常量守卫 |

- **Dart 侧接入**：`PlatformBindings.tryLoad()` 要求 `apl_abi_version == 11`（不等直接
  Noop）；工厂在 `WINDOW_STATE | WINDOW_CONTROL` 任一存在时注入 `FfiSystemWindow`。
  `FfiSystemWindow.setEvents` 是**引用计数**的（power_saver / 托盘 / 全屏 / 窗口按钮 /
  彩蛋共用单例），任一方退订不会关掉全局原生监听与关闭拦截。
- **尚未迁 / 剩余风险**：Linux 没有「仅隐藏标题栏、保留系统按钮」的 GTK
  原生档位，`caption` 降级为无装饰（窗口按钮需自绘）；真正关窗 / 退出仍由 Dart
  的 `quitApplication` → `exit(0)` 完成（桥接刻意不调用 AppKit `closeForTermination`
  或 Win32 `DestroyWindow`）。macOS 的 delegate 代理 / terminate swizzle / 新增的
  `start_resize` 仅做了交叉编译验证，仍需真机跑「关闭按钮 / ⌘Q / 托盘退出 ×20 无崩溃
  + 落盘完整」以及自绘缩放热区的运行时验收（多显示器 / 最小尺寸夹紧 / 全屏期间不接管）。
- **降级（已被 UI 消费）**：版本不等于 11、或纯 Wayland 且 `libgtk-3` 不可用 → 工厂
  注入 `NoopSystemWindow`；`PlatformCapabilities.windowControlAvailable` 被
  `window_controls.dart` 的 `windowControlAvailable` 消费：**最小化 / 最大化按钮不渲染、
  自绘边缘热区整块不渲染**（否则 8px 边缘带能命中却无法缩放，白吞点击），只保留
  **关闭**按钮（走 Dart 的关闭策略 → 托盘常驻 / 退出，不依赖窗口控制能力）；
  `WindowCaptionBar` / `WindowMoveArea` 的拖拽仍会静默 no-op（拖动失败不改布局）。
  窗口几何由 Dart 偏好持久化（`prefs.json` 的 `appearance.windowGeometry`，退出 /
  关闭到托盘时经 `get_size` / `get_position` 写入，启动恢复；最大化 / 全屏退出不写）；
  越界位置由原生 `set_position` 拉回最近的显示器，但**多屏 / 拔屏 / 分辨率变化的真机
  矩阵尚未验证**（代码只有编译级校验 + 纯几何单测）。
- **验证覆盖边界**：`native_platform_abi_test.dart`（契约符号 + ABI 常量）是纯静态
  Dart 测试，`flutter test` 会跑，但 **CI 的 `build-all.yml` 只做原生构建 + `dart analyze`，
  不跑 `flutter test`**；`app/tool/verify_macos.sh` / `verify_windows.sh` 也未接入 CI。
  因此「交叉编译通过」目前靠提交前本地脚本 + PR 清单，真机运行矩阵（关闭 / ⌘Q ×20、
  多显示器位置往返、DPI 缩放、全屏恢复）仍是待办。

### 2026-11-26 第三批：窗口几何读取（ABI v11）

> 补上 `get_position` 缺失的对称读 API：`apl_window_get_size`。纯加法，事件 / 能力位 /
> 既有符号不变；`kAbiVersion 10 → 11`（Dart 精确匹配，旧 native 直接 Noop）。

- **契约**：`int32_t apl_window_get_size(int32_t* w, int32_t* h)`；与 `set_size` 同一
  口径（Windows 外框、Linux/macOS 内容区），DIP。
- **实现**：Windows `GetWindowRect` + `pxToDip`；Linux `gtk_window_get_size` 结果在
  `poll()` / `configure-event` 刷新为原子缓存，任意线程可读（GTK 不允许跨线程调用）；
  macOS 读 `contentView.frame.size`，非主线程 `dispatch_sync` 到主队列；stub 返回
  `ERR_UNSUPPORTED`。
- **Dart**：`SystemWindow.size`（`WindowSize?`）+ `FfiSystemWindow` 绑定；Noop 返回 null。
  用途：① 退出时持久化窗口几何（`setWindowGeometry`），启动恢复；② macOS 原生
  `start_resize` 不支持时的手势缩放回退（`window_resize.dart` 纯几何 + 单测）。
- **持久化时机**：统一退出（`quitApplicationWith`）与**关闭到托盘**（`_hideToTray`，常驻进程
  可能被系统直接杀掉）各写一次；判定统一走 `window_geometry.dart` 的
  `windowGeometryToPersist`（最大化 / 全屏 / 无尺寸 → 不写），单测覆盖判定矩阵。
- **越界矫正**（同一批）：`apl_window_set_position` 三端都先看「窗口矩形是否与任一显示器
  可用区相交」——相交即原样应用（多屏 / 负坐标布局不受影响），只有**完全越界**（拔掉外接
  屏、分辨率变小、偏好来自另一套布局）才把原点拉回「中心最近」的那块屏内。Windows 用
  `MonitorFromPoint + MONITORINFO.rcWork`（物理↔DIP 换算），macOS 用
  `NSScreen.visibleFrame`，Linux 用 `gdk_screen_get_n_monitors/get_monitor_geometry`
  （符号缺失静默跳过；Wayland 的 `gtk_window_move` 本就由合成器忽略）。
- **验证**：Linux CMake 构建通过，`nm` 可见 21 个 `apl_window_*` 与 `apl_abi_version=11`；
  macOS arm64/x86_64 交叉编译 + 链接通过；**Windows 用 `verify_windows.sh` 的 zig 降级路径
  编译 + 链接 + 导出表校验通过**（21 个 `apl_window_*` 齐、含 `get_size`）；
  `native_platform_abi_test` 常量 / 符号守卫通过；`window_resize_test` / `window_geometry_test`
  覆盖几何回退与持久化判定。
- **未覆盖**：zig/mingw-w64 **不是 MSVC 验收**（WinRT/SMTC/Toast 分支未编译、无 `/permissive-`），
  Windows 严格语义仍以 CI Windows runner 为准；`msvc-wine` 缺失时脚本自动降级并在输出里
  明示。macOS 的 `dispatch_sync` 读尺寸与 Dart 手动缩放回退仍需真机确认（多显示器 / 无抖动）。
  Linux 侧的真机几何往返（GTK 窗口）在本机无法跑：无 Xvfb，且直接 `gtk_init` 连
  `DISPLAY=:0` 会阻塞（沙箱限制），因此 Linux 只做了编译级 + 纯几何单测验证。

### 2026-12-07 修复：GTK3 没有 `gtk_window_show/hide`（隐藏到托盘失效）

- **症状**：Linux「关闭到后台播放」/托盘隐藏不生效，日志出现
  `窗口隐藏失败（桥接无控制能力），保持窗口可见`；同一台机器上「最小化」正常。
- **根因**：`gtk_window_show` / `gtk_window_hide` 是 **GTK4** API，桥接 dlopen 的
  `libgtk-3.so.0` 不导出（GTK3 只有 `gtk_widget_show` / `gtk_widget_hide`，
  另加两代通吃的 `gtk_widget_set_visible`）。旧实现只解析 `gtk_window_*`，两个函数
  指针恒为 null → `apl_window_show/hide` 恒返回 `APL_ERR_UNSUPPORTED`；
  `gtk_window_iconify` 是 GTK3 真符号，所以只有「隐藏」坏掉。
- **修复**（`app/native/platform/src/backend_linux_window.cpp`）：三个符号都解析，
  `canSetVisible()` 只要求「设可见」或「显/隐成对」任一可用；`setVisibleOnMain()`
  按 `gtk_widget_set_visible` → `gtk_window_*` → `gtk_widget_*` 回落。可见性仍由
  GTK 的 `show` / `hide` 信号驱动 `g_hidden` 与 Dart 事件，**不依赖具体走哪个符号**，
  因此事件、降帧与几何落盘语义不变。
- **Wayland 不降级**：只改符号解析与可见性调用，不触碰后端选择（`detectSession()` /
  GDK 抽象仍是 X11 + Wayland 双覆盖），不引入 `GDK_BACKEND` 强制、不改 `.desktop`
  与打包脚本；拖拽 / 缩放 / 位置读取的 Wayland 语义（`gtk_window_move` 被忽略等）保持原样。
- **验证**（真 GTK3 3.24.52 运行期，非仅编译）：临时 C 程序按真实顺序
  （runner 先起 `GtkApplication` → `apl_init`）经 C ABI 连调 3 轮 `hide`/`show`：
  - 修复前：`rc=-1`（`APL_ERR_UNSUPPORTED`），窗口保持可见（与现场日志一致）；
  - 修复后：`rc=0`，`gtk_widget_get_visible` 如实翻转；
  - **`GDK_BACKEND=wayland`（wayland-0）与 `GDK_BACKEND=x11`（:0）两套会话均 PASS**。
  `nm -D libgtk-3.so.0` 复核：`gtk_window_show/hide` 缺失、
  `gtk_widget_show/hide/set_visible` 存在。桥接 CMake 构建通过，
  `native_platform_abi_test`（契约符号 + ABI 常量）通过。
- **已知关联问题**：*启动阶段 Wayland 卡死*（flutter#196529，现场报告 #306）根因已由
  上游确认并修复：`FlViewRendererSubsurface` 子表面在 `sync` 模式下与 GTK 主线程的
  `size-allocate` 争用 `frame_mutex` 形成死锁；3.50.2 起（#196945 / #197353）已修复，
  3.50.3 另含缩放修复 #198030。本仓库构建已固定 Flutter 3.50.4，且未改动后端选择或
  引入 `GDK_BACKEND` 强制；旧产物可临时用设置项 / `--x11` 规避。
