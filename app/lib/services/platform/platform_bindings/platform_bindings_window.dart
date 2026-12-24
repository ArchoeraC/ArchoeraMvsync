// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// 窗口状态 / 控制与关闭请求（`apl_window_*`）。
part of '../platform_bindings.dart';

// ── 结构体 / 事件 / 函数签名 ──

final class AplWindowPayload extends Struct {
  @Int32()
  external int minimized;

  @Int32()
  external int focused;

  /// `APL_WINDOW_FLAG_*` 位图（权威值；minimized/focused 为兼容副本）。
  @Int32()
  external int flags;
}

/// 关闭请求原因（`APL_WINDOW_CLOSE` / `APL_WINDOW_QUIT`）。
final class AplWindowClosePayload extends Struct {
  @Int32()
  external int reason;
}

typedef _AplWindowEventsC = Int32 Function(Int32 on);
typedef _AplWindowActivateC = Int32 Function();
typedef _AplWindowSetSizeC = Int32 Function(Int32 w, Int32 h);
typedef _AplWindowSetMinSizeC = Int32 Function(Int32 w, Int32 h);
typedef _AplWindowCenterC = Int32 Function();
typedef _AplWindowShowC = Int32 Function();
typedef _AplWindowHideC = Int32 Function();
typedef _AplWindowMinimizeC = Int32 Function();
typedef _AplWindowRestoreC = Int32 Function();
typedef _AplWindowSetMaximizedC = Int32 Function(Int32 on);
typedef _AplWindowSetFullscreenC = Int32 Function(Int32 on);
typedef _AplWindowSetAlwaysOnTopC = Int32 Function(Int32 on);
typedef _AplWindowSetResizableC = Int32 Function(Int32 on);
typedef _AplWindowSetDecorC = Int32 Function(Int32 mode);
typedef _AplWindowSetMaterialC = Int32 Function(Int32 material);
typedef _AplWindowGetPositionC = Int32 Function(
  Pointer<Int32> x,
  Pointer<Int32> y,
);
typedef _AplWindowGetSizeC = Int32 Function(Pointer<Int32> w, Pointer<Int32> h);
typedef _AplWindowSetPositionC = Int32 Function(Int32 x, Int32 y);
typedef _AplWindowStartDragC = Int32 Function();
typedef _AplWindowStartResizeC = Int32 Function(Int32 edge);
typedef _AplWindowRequestCloseC = Int32 Function();
typedef _AplWindowStopEventsC = Int32 Function();
typedef _AplWindowEventsD = int Function(int on);
typedef _AplWindowActivateD = int Function();
typedef _AplWindowSetSizeD = int Function(int w, int h);
typedef _AplWindowSetMinSizeD = int Function(int w, int h);
typedef _AplWindowCenterD = int Function();
typedef _AplWindowShowD = int Function();
typedef _AplWindowHideD = int Function();
typedef _AplWindowMinimizeD = int Function();
typedef _AplWindowRestoreD = int Function();
typedef _AplWindowSetMaximizedD = int Function(int on);
typedef _AplWindowSetFullscreenD = int Function(int on);
typedef _AplWindowSetAlwaysOnTopD = int Function(int on);
typedef _AplWindowSetResizableD = int Function(int on);
typedef _AplWindowSetDecorD = int Function(int mode);
typedef _AplWindowSetMaterialD = int Function(int material);
typedef _AplWindowGetPositionD = int Function(
  Pointer<Int32> x,
  Pointer<Int32> y,
);
typedef _AplWindowGetSizeD = int Function(Pointer<Int32> w, Pointer<Int32> h);
typedef _AplWindowSetPositionD = int Function(int x, int y);
typedef _AplWindowStartDragD = int Function();
typedef _AplWindowStartResizeD = int Function(int edge);
typedef _AplWindowRequestCloseD = int Function();
typedef _AplWindowStopEventsD = int Function();

final class AplWindowEvent extends AplNativeEvent {
  const AplWindowEvent({
    required this.minimized,
    required this.focused,
    required this.maximized,
    required this.fullscreen,
    required this.hidden,
  });

  final bool minimized;
  final bool focused;
  final bool maximized;
  final bool fullscreen;
  final bool hidden;
}

/// 关闭请求（`APL_EVENT_WINDOW_CLOSE_REQUEST`）：桥接只上报，Dart 决定
/// 隐藏到托盘还是退出。[reason] 为 `APL_WINDOW_CLOSE` / `APL_WINDOW_QUIT`。
final class AplWindowCloseEvent extends AplNativeEvent {
  const AplWindowCloseEvent(this.reason);
  final int reason;
}

// ── 正向调用 ──

extension AplWindowCalls on PlatformBindings {
  int setWindowEvents(bool on) => _windowEvents(on ? 1 : 0);

  /// 置前/激活主窗口（<0=失败）。
  int activateWindow() => _windowActivateFn();

  // ── 窗口控制（逻辑像素；未 init / 无窗口返回负值）──

  int windowSetSize(int width, int height) => _windowSetSizeFn(width, height);

  int windowSetMinSize(int width, int height) =>
      _windowSetMinSizeFn(width, height);

  int windowCenter() => _windowCenterFn();

  int windowShow() => _windowShowFn();

  int windowHide() => _windowHideFn();

  int windowMinimize() => _windowMinimizeFn();

  /// 从最小化还原（不改变最大化状态）。
  int windowRestore() => _windowRestoreFn();

  int windowSetMaximized(bool on) => _windowSetMaximizedFn(on ? 1 : 0);

  int windowSetFullscreen(bool on) => _windowSetFullscreenFn(on ? 1 : 0);

  int windowSetAlwaysOnTop(bool on) => _windowSetAlwaysOnTopFn(on ? 1 : 0);

  int windowSetResizable(bool on) => _windowSetResizableFn(on ? 1 : 0);

  /// [mode] 取 `aplWindowDecor*`。
  int windowSetDecor(int mode) => _windowSetDecorFn(mode);

  /// [material] 取 `aplWindowMaterial*`（ABI v13）。
  int windowSetMaterial(int material) => _windowSetMaterialFn(material);

  int windowGetPosition(Pointer<Int32> x, Pointer<Int32> y) =>
      _windowGetPositionFn(x, y);

  int windowSetPosition(int x, int y) => _windowSetPositionFn(x, y);

  /// 原生标题栏拖拽（鼠标按下时调用）。
  int windowStartDrag() => _windowStartDragFn();

  /// [edge] 取 `aplWindowEdge*`。
  int windowStartResize(int edge) => _windowStartResizeFn(edge);

  /// 只投递 `APL_EVENT_WINDOW_CLOSE_REQUEST`，不自行关窗 / 退出。
  int windowRequestClose() => _windowRequestCloseFn();

  /// 退出前显式摘观察者 / 还原 wndproc / 恢复原生委托（幂等）。
  int windowStopEvents() => _windowStopEventsFn();

  // `windowGetSize` 的包装留在根文件（native_platform_abi_test 文本守卫读取该签名）。
}
