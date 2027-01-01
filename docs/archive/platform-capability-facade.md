# 平台能力外观层（Platform Capability Facade）设计

> 状态：设计稿（2026-09-08）；落地形态已被 `docs/platform-native-bridge.md` 的**原生桥接**完全取代。主题：播放器
> 与 OS 系统能力的统一接口层（防休眠 / 媒体会话与蓝牙耳机控制 / 系统定位 / 窗口 / 托盘）；与引擎侧调度主题分开，
> 本层是 **App 侧外观**。

## 1. 原则与范围

按**能力**定义少量契约接口，每平台一个实现藏在接口后，主程序只依赖接口——即仓库既有论证
「只有最底层原生原语按平台各写 adapter，上面共享一份」。首期能力接口：

| 接口 | 契约要点 | 各平台原语 |
|---|---|---|
| **SystemPower** | `setSleepInhibit(bool)` / `Stream<bool> screenState` | Linux D-Bus（ScreenSaver/portal）· Win `SetThreadExecutionState` · macOS `NSProcessInfo` |
| **SystemMedia** | `setNowPlaying` / `clearNowPlaying` / `setPlaybackState(state,pos,speed)` / `Stream<MediaCommand> commands`（play/pause/next/prev/seek/stop + 外壳回写音量/随机/循环） | Linux MPRIS · Win SMTC · macOS `MPRemoteCommandCenter` + NowPlaying |
| **SystemLocation** | `Future<Geo?> locate()`（失败抛可回退错误） | Linux GeoClue2 · Windows Location · macOS CoreLocation（后置） |
| **SystemWindow**（2026-09-10 增，ABI v9/v10/v11 补齐） | 状态流（minimized/focused/maximized/fullscreen/hidden）+ 关闭请求流 + 尺寸/显隐/最大化/全屏/装饰/拖拽/缩放/几何读写 | Linux GTK 信号 · Windows WndProc 子类化 · macOS NSWindow 通知与 delegate |
| **SystemTray**（2026-10-02 增） | `create/setIcon/setTooltip/setVisible/setMenu/setMenuTrigger` + 事件流 | Win `Shell_NotifyIcon` · Linux `StatusNotifierItem`+`dbusmenu` · macOS `NSStatusItem`（替代 `tray_manager`） |

**边界（不属于本层）**：蓝牙 HFP/输出兼容（引擎音频层，「声音能否出来」问题）、天气数据拉取（网络服务层，
本层只给「系统坐标获取」）、App 内自定义快捷键（`app_shortcuts`）、系统占用/日志面板（模块总线）。
**蓝牙耳机的语义**：播放器不直连耳机，耳机 AVRCP → OS 媒体会话 → 统一命令派发到 `commands`。

**SystemLocation 权限门禁（SEC-30，落地前必须满足）**：① 用户显式授权（系统权限对话框或明确 UI 提示，
绝不静默采集）；② 可随时关闭；③ 仅用于天气功能本身；④ 不做二次利用（不落盘、不上传）。
未授权/已关闭/平台无能力时抛可回退错误，由天气层走「系统 → IP」回退链；禁止后台静默采集。

## 2. 降级与治理规则

1. 接口**按能力分、数量克制**，不按平台调用拆、不随单一实现的方法列表膨胀；
2. **降级分两档**：能力缺失（平台无此能力/未编译后端）→ **空实现静默降级**；执行失败（系统服务拒绝、
   断连）→ **显式告警**（接口层抛失败状态，UI 统一 toast/snackbar），绝不静默吞掉也不中断业务。
   后台优化类订阅（熄屏/窗口事件）失败仅 debug 日志回落，不打扰用户；
3. **跨层边界不破**：App 侧外观 ↔ 引擎侧（输出/总线）职责清晰；
4. 新增能力先登记接口与平台矩阵，再落实现。

## 3. 落地形态（已被原生桥接取代）

> 早期「纯 Dart + 条件导入」「插件通道」路线**已被禁止**（SEC-29）：平台能力一律走 `app/native/platform` 原生桥接
> + `dart:ffi`（`apl_*` C ABI），**禁止 Dart 直调平台 API、禁止 MethodChannel / 插件、禁止 `Process.run`**。

Dart 契约（`app/lib/services/platform/*`）保持不变，实现由「纯 Dart / 插件」替换为「FFI 绑定 + 空实现回退」：
Linux 早期计划的纯 Dart `dbus` 包 MPRIS 改为原生自研 D-Bus（避免「一半 FFI 一半 Dart 包」的裂缝）；
Windows SMTC / macOS Now Playing 同在该原生模块内实现。范围仅桌面三平台。

现状迁移结论：`power_saver.dart` 的 Linux D-Bus 逻辑搬为 `SystemPower`；`weather_api.dart` 的 `system` 定位
分支收敛为 `SystemLocation`（回退链留在天气层）；`SystemMedia` 为新增能力。`power_saver` 原混 4 职责，
仅**熄屏检测**归 `SystemPower`，窗口事件降帧归 `SystemWindow`，引擎事件降频协商留在 `power_saver`；
`setSleepInhibit` 的「仅在播放中抑制」门禁仍由调用方负责。

## 4. 实施结论（P1–P5，2026-09-10）

P1 Linux Power（休眠抑制 + 熄屏订阅经原生桥接、失败 toast）、P2 Linux MPRIS（`MediaSessionHost`、
元数据/播放态 → MPRIS、耳机按键 → `playbackNotifier`、断连 toast）、P3a Windows Power/窗口、
P3b Windows SMTC（winmd 解析 vtable + WinRT COM 直调，读回校验通过）、P4 macOS（`dlopen` + `objc_msgSend`
运行时直调，交叉编译通过）、P5 Linux 窗口（GTK/GDK 统一模式，X11/Wayland 全覆，`wakelock_plus` 兜底已移除）
均落地；P4 与窗口控制为「交叉编译通过、待真机验收」。详见 `docs/platform-native-bridge.md`。
