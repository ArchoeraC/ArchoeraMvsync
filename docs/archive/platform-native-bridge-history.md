# 平台原生桥接历史归档（2026-09 ～ 2026-11）

> 从 `docs/platform-native-bridge.md` 归档：Zig 期（P0–P5）逐项实施与修复记录、macOS/Windows 窗口关闭崩溃的
> 证据与 ABI 迁移草案。现行实现为 **C++/ObjC++**（当前 `kAbiVersion = 14`），契约与验收状态以主文档为准。

## 1. Zig 期结论（P0–P5，2026-09-10 全部落地）

| 阶段 | 结论 |
|---|---|
| P0 骨架 | `app/native/platform`（build.zig + `archoera_platform.h` + core 事件分发 + 三平台后端 stub）+ Dart 绑定/工厂/Noop/失败类型 + 打包接入；`zig build test` 5/5、三平台交叉编译通过 |
| P1 Linux Power | 自研 D-Bus（编组/解组 9 例 + 地址解析/AUTH EXTERNAL/Hello）；ScreenSaver Inhibit/UnInhibit + ActiveChanged 订阅 + 泵线程；`zig build test` 19/19（含真实会话总线） |
| P2 Linux MPRIS | `org.mpris.MediaPlayer2[.archoera]` 名称申请 + 方法/属性/PropertiesChanged + 位置单调外推；Dart `MediaSessionHost` 接线；`caps=31` |
| P3a Windows Power/窗口 | `SetThreadExecutionState` + `PowerSettingRegisterNotification` 熄屏 + `FindWindowW` + WndProc 子类化；WSL interop 真机冒烟通过 |
| P3b Windows SMTC | 缺 WinRT SDK 头的解法：解析本机 `Windows.Media.winmd`（ECMA-335 元数据的方法声明顺序 = vtable 槽位，IID 取自 `[Guid]`），`combase.dll` 经 `LoadLibrary`/`GetProcAddress` 解析；真机读回 `PlaybackStatus`/`IsEnabled` 校验通过 |
| P4 macOS | 无 SDK 头 → 全程 `dlopen` + `objc_msgSend` 运行时直调（不链框架），观察者/命令目标用运行时 ObjC 类；覆盖 beginActivity、熄屏通知、NSWindow 状态、Now Playing/RemoteCommand；交叉编译通过，待真机 |
| P5 Linux 窗口状态 | `dlopen` libgtk/libgdk + `g_main_context_invoke` 汇入 GTK 主线程 + 500ms 轻轮询；**X11 与 Wayland 统一覆盖**（GDK 抽象） |

Zig 期依赖清理：Dart 移除 `dbus`；三平台原生抑制齐备后移除 `wakelock_plus` 与 `WakelockSystemPower` 兜底
（桥接缺失时 `NoopSystemPower` 静默降级）。验收环境无 `org.freedesktop.ScreenSaver` 时 `Inhibit` 正确返回
`APL_ERR_BACKEND` 并由 Dart toast。

## 2. Zig 期 Windows 修复（每项均以真机/Wine 复现后定论）

- **多开实例**：改由原生命名互斥体 `Local\ArchoeraMvsync.SingleInstance` 实现（语义对齐 Linux/macOS 文件锁）；
  同时移除 Dart 兜底「桥接缺失即放行」——缺桥接改为抛 `StateError` + `exit(1)`，绝不静默多开。
- **媒体键无响应**：根因是 `apl_init()` **从未调用 `backend.init()`**（AUMID 与 macOS 远程命令注册从未执行），
  且 Zig 手写 4 槽 COM 委托跨 apartment 封送不稳。最终方案改 **C++/WinRT 标准委托**（见 §3）。
- **SMTC 委托 QI（两轮反复，结论：必须返回真正的 IMarshal）**：一律回 `S_OK` 会让 WinRT 按错位 vtable 槽调用
  `Invoke`（崩）；一律拒 `IMarshal` 则 combase 退回标准封送、仍按 9 槽布局调用 4 槽对象（也崩）。
  正解是 `CoCreateFreeThreadedMarshaler` 建自由线程封送器并包一层转发（对齐 `windows-rs`）。
- **本地封面崩溃**：`refFromFile` 用 `file://C:\...`（非标准 URI）丢给 `GetFileFromPathAsync`，且在 STA 平台线程
  用 `Sleep` 轮询异步操作阻塞消息泵。最终方案改为「Dart 读本地封面字节 → 原生按 Chromium 方案建内存流」
  （`InMemoryRandomAccessStream` → `IDataWriter` → `storeAsync` + `put_Completed`），彻底删掉同步等待。
- **系统主题色恒为空**：64 位下预定义句柄 `HKEY_CURRENT_USER` 必须为符号扩展值 `0xFFFFFFFF80000001`。
- **媒体键兜底**：WndProc 处理 `WM_APPCOMMAND`，覆盖 SMTC 非活动会话时的前台退化通路。
- **Windows 播放闪退（打包缺陷，非内核缺陷）**：`build.zig` 同时装静态库与动态库且基名相同，DLL import lib
  覆盖了静态库 → 产生对 `archoera_kernel.dll` 的加载期硬依赖，而 DLL 被装在 `zig-out/bin` 且从未进 bundle。
  修法：DLL 拷入引擎 `build\` 并 install 到 exe 根目录（Windows 加载器按 exe 目录解析），csproj 源路径
  `lib`→`bin`。Windows 静态库不含 compiler-rt，故该端走 DLL。

## 3. Zig → C++/ObjC++ 迁移结论（2026-09-12 起）

**结论**：手写 COM 委托（4 槽 + 自研 `IMarshal` 包装）即便 QI 策略正确，真机上 `add_ButtonPressed` 仍返回
`S_OK` 而不回调（事件源跨 apartment 封送）；因此 SMTC 改为 **C++/WinRT 标准委托投影**
（`app/native/platform/src/backend/win_smtc.cpp`，仅在该开关提供时编译），实现 `GetForWindow` + `DisplayUpdater`
+ `ISystemMediaTransportControls2` 时间轴/`PlaybackRate` + 内存流缩略图；`win_smtc.zig` 降为薄转发层
（正向转 `apl_smtc_win_*`，反向把按钮回调经 `core.dispatch` 交 Dart），未编译 C++ 时弱符号兜底（SMTC 静默禁用）。
配套：`apl_init()` 补调 `backend.init()`；`windows/runner/main.cpp` 在建窗前设 AppUserModelID。
判定：**Zig 期在 WinRT/ObjC 这类需要官方投影的场景不可持续，桥接主体迁移到 C++/ObjC++**，Zig 仅保留为过渡
实现；上文 §1/§2 的所有 Zig 期修复随之失效，仅作证据留存。

## 4. 窗口关闭崩溃（macOS / Windows）与窗口能力迁入桥接

**现象**：macOS 关闭窗口/退出时 `SIGSEGV`，栈顶为 `NSNotificationCenter postNotificationName:` →
`__CFNOTIFICATIONCENTER_IS_CALLING_OUT_TO_AN_OBSERVER__` → 跳到未映射地址；Windows 同类现象表现为
跨线程读窗口状态卡死或崩溃。

**根因**（第三方插件生命周期，非 Flutter bug）：`window_manager 0.7` 经 `nativeapi`/`cnativeapi` 实现，
其 macOS 后端在 `StartEventListening()` 向 `NSNotificationCenter` 注册 9 个窗口通知，观察者内部保存**原始
`Impl*` 指针**，且只有 `Impl` 析构时才 `removeObserver`。应用终止时 AppKit 关闭窗口投递通知，观察者仍指向
已释放对象 → 跳到 unmap 内存。

**止损**：关闭按钮不再调 `window.close()`（cnativeapi 直关窗路径），改由托盘统一关闭策略
（`appWindowCloseHandler`）；退出走 `quitApplication`（落盘 → 桥接收尾 → `exit(0)`），不经 AppKit 关闭链。
残余：⌘Q / 系统注销仍可能走 `terminate → closeForTermination`。

**根治 = 窗口能力迁入自研桥接**（符合「系统能力只走 C++ 桥接器」），删除 `window_manager`/`nativeapi`/
`cnativeapi`。当时的 ABI 草案为 **v4**（`apl_window_set_size/min_size/center/show/hide/minimize/set_maximized/
set_fullscreen/set_always_on_top/set_resizable/set_decor/request_close/stop_events`，事件增
`APL_EVENT_WINDOW_STATE` 与 `APL_EVENT_WINDOW_CLOSE_REQUEST`——关闭请求只上报、由 Dart 决定隐藏或退出）。
验收口径：`rg "window_manager|nativeapi|cnativeapi"` 零命中；macOS 三条退出路径各 20 次无崩溃且落盘完整；
Windows 关闭 + 快速重开 ×20 不卡死；三端状态行为一致；`flutter test` 与 ABI 守卫全绿。

**ABI 编号沿革**：v4 草案（窗口能力整体迁入的规划）→ **v9**（2026-11-26，先迁「监听」：`u.window.flags`
位域 minimized/focused/maximized/fullscreen/hidden，不改控制面）→ **v10**（同批第二批，迁控制与关闭请求：
`APL_CAP_WINDOW_CONTROL` `1<<16`、`APL_EVENT_WINDOW_CLOSE_REQUEST`、`show/hide/minimize/restore/set_maximized/
set_fullscreen/set_always_on_top/set_resizable/set_decor/start_drag/start_resize/request_close/stop_events`，
第三方窗口插件依赖本批移除）→ **v11**（补 `get_size`/`get_position`/`set_position` 几何读取）。
后续 ABI 演进（v12 媒体属性事件、v14 事件环恢复等）见 `docs/platform-native-bridge.md`。
