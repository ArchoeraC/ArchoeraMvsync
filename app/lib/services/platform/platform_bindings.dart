// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// libarchoera_platform 的 dart:ffi 绑定（apl_* C ABI）。
///
/// 本文件是 Dart 与 Zig 的唯一边界：结构体镜像 include/archoera_platform.h，
/// 事件经 NativeCallable.listener 从任意 OS 线程直达 Dart（bridge §3.6）；
/// 语义翻译（命令枚举、失败流、能力门禁）在 ffi_* 实现与工厂，本层不承载。
///
/// 加载路径复用 [NativeLibPaths]（ARCHOERA_PLATFORM_BRIDGE 环境变量 /
/// native/ 布局 / dev zig-out 候选）。
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:ffi/ffi.dart';

import '../log/log.dart';
import '../native_integrity.dart';
import '../native_lib_paths.dart';
import 'system_media.dart';
import '../../utils/safe_file.dart';

part 'platform_bindings/platform_bindings_core.dart';
part 'platform_bindings/platform_bindings_window.dart';
part 'platform_bindings/platform_bindings_theme.dart';
part 'platform_bindings/platform_bindings_media.dart';
part 'platform_bindings/platform_bindings_tray.dart';
part 'platform_bindings/platform_bindings_files.dart';
part 'platform_bindings/platform_bindings_deeplink.dart';

// ── 常量（对齐 archoera_platform.h）───────────────────────────────

const int aplOk = 0;
const int aplErrUnsupported = -1;
const int aplErrBackend = -2;
const int aplErrState = -3;

const int aplCapPowerInhibit = 1 << 0;
const int aplCapPowerScreenState = 1 << 1;
const int aplCapMediaSession = 1 << 2;
const int aplCapMediaSeek = 1 << 3;
const int aplCapMediaArtwork = 1 << 4;
const int aplCapWindowState = 1 << 5;
const int aplCapAppInstance = 1 << 6;
const int aplCapSystemAccent = 1 << 7;
const int aplCapSystemTheme = 1 << 8;
const int aplCapDeepLink = 1 << 9;
const int aplCapRevealPath = 1 << 10;
const int aplCapTray = 1 << 11;
const int aplCapSecureFile = 1 << 12;
// 1 << 13 保留：原 aplCapOpenUrl（ABI v7 移除，勿复用）。
const int aplCapElevation = 1 << 14;
const int aplCapSessionEnd = 1 << 15;

/// 窗口控制 API（尺寸/显隐/最大化/全屏/装饰/拖拽/关闭请求）。
const int aplCapWindowControl = 1 << 16;

/// 提权探测结果（对齐 `APL_ELEVATION_*`）。
const int aplElevationNone = 0;
const int aplElevationRoot = 1;
const int aplElevationAdmin = 2;

const int aplEventMediaCommand = 1;
const int aplEventMediaSeek = 2;
const int aplEventScreenState = 3;
const int aplEventWindowState = 4;
const int aplEventBackendState = 5;
const int aplEventSystemAccent = 6;
const int aplEventSystemTheme = 7;
const int aplEventDeepLink = 8;
const int aplEventTrayClick = 9;
const int aplEventTrayDoubleClick = 10;
const int aplEventTrayRightClick = 11;
const int aplEventTrayMenuCommand = 12;
const int aplEventSessionEnd = 13;
const int aplEventWindowCloseRequest = 14;
const int aplEventMediaVolume = 15;
const int aplEventMediaShuffle = 16;
const int aplEventMediaLoop = 17;

/// 循环模式（对齐 `APL_MEDIA_LOOP_*`，映射 MPRIS LoopStatus None/Track/Playlist）。
const int aplMediaLoopOff = 0;
const int aplMediaLoopOne = 1;
const int aplMediaLoopList = 2;

/// 契约版本 14：恢复 `apl_poll_event` 事件环拉取（回调仅唤醒；媒体键/蓝牙
/// Next、Previous 等事件不再被后续事件覆盖）。
/// 契约版本 13：新增 `apl_window_set_material`（窗口材质）与
/// `APL_WINDOW_MATERIAL_*`。
/// 契约版本 12：新增 `APL_EVENT_MEDIA_VOLUME` / `_SHUFFLE` / `_LOOP`
/// （外壳回写随机/应用内音量/循环模式）与 `APL_MEDIA_LOOP_*`；
/// `apl_media_set_playback` 的 `loop` 参数改为 0=off 1=one 2=list。
/// 契约版本 11：新增 `apl_window_get_size`（窗口逻辑尺寸读取，与 set_size 同口径）；
/// 纯加法，事件 / 能力位 / 既有符号不变。
/// 契约版本 10：新增窗口控制 API（`apl_window_*`，能力位
/// `APL_CAP_WINDOW_CONTROL`）与 `APL_EVENT_WINDOW_CLOSE_REQUEST` 关闭请求事件；
/// Dart 侧窗口控制不再经第三方窗口插件。
/// 版本 9：窗口状态 `u.window` 增加 `flags`（最小化/前台/最大化/全屏/隐藏），
/// 三端改为原生事件驱动，Dart 不再用第三方插件监听窗口状态。
/// 版本 8：新增 `APL_EVENT_SESSION_END` / `APL_CAP_SESSION_END`（系统关机/注销事件）。
/// 版本 7：移除 `apl_open_url` / `APL_CAP_OPEN_URL`（破坏性 ABI 变更）。
const int aplAbiVersion = 14;

/// 窗口状态 flags（对齐 `APL_WINDOW_FLAG_*`）。
const int aplWindowFlagMinimized = 1 << 0;
const int aplWindowFlagFocused = 1 << 1;
const int aplWindowFlagMaximized = 1 << 2;
const int aplWindowFlagFullscreen = 1 << 3;
const int aplWindowFlagHidden = 1 << 4;

/// 关闭请求原因（对齐 `APL_WINDOW_CLOSE` / `APL_WINDOW_QUIT`）。
const int aplWindowClose = 0;
const int aplWindowQuit = 1;

/// 装饰模式（对齐 `APL_WINDOW_DECOR_*`）。
const int aplWindowDecorSystem = 0;
const int aplWindowDecorCaption = 1;
const int aplWindowDecorBorderless = 2;
const int aplWindowMaterialNone = 0;
const int aplWindowMaterialMica = 1;
const int aplWindowMaterialAcrylic = 2;

/// 缩放热区（对齐 `APL_WINDOW_EDGE_*`，顺序与 Dart `WindowResizeEdge` 一致）。
const int aplWindowEdgeTopLeft = 0;
const int aplWindowEdgeTop = 1;
const int aplWindowEdgeTopRight = 2;
const int aplWindowEdgeLeft = 3;
const int aplWindowEdgeRight = 4;
const int aplWindowEdgeBottomLeft = 5;
const int aplWindowEdgeBottom = 6;
const int aplWindowEdgeBottomRight = 7;

// ── 绑定 ───────────────────────────────────────────────────────────

/// libarchoera_platform 绑定（进程级单例，[tryLoad] 失败返回 null → Noop）。
class PlatformBindings {
  PlatformBindings._(DynamicLibrary lib)
    : _version = lib.lookupFunction<_AplVersionC, _AplVersionD>(
        'apl_abi_version',
      ),
      _init = lib.lookupFunction<_AplInitC, _AplInitD>('apl_init'),
      _shutdown = lib.lookupFunction<_AplShutdownC, _AplShutdownD>(
        'apl_shutdown',
      ),
      _harden = lib.lookupFunction<_AplHardenC, _AplHardenD>(
        'apl_harden_process',
      ),
      _processElevation = lib
          .lookupFunction<_AplProcessElevationC, _AplProcessElevationD>(
            'apl_process_elevation',
          ),
      _caps = lib.lookupFunction<_AplCapsC, _AplCapsD>('apl_capabilities'),
      _powerInhibit = lib.lookupFunction<_AplPowerInhibitC, _AplPowerInhibitD>(
        'apl_power_set_sleep_inhibit',
      ),
      _powerScreen = lib.lookupFunction<_AplPowerScreenC, _AplPowerScreenD>(
        'apl_power_set_screen_events',
      ),
      _windowEvents = lib.lookupFunction<_AplWindowEventsC, _AplWindowEventsD>(
        'apl_window_set_events',
      ),
      _instanceAcquire = lib
          .lookupFunction<_AplInstanceAcquireC, _AplInstanceAcquireD>(
            'apl_instance_acquire',
          ),
      _notify = lib.lookupFunction<_AplNotifyC, _AplNotifyD>('apl_notify'),
      _revealPath = lib.lookupFunction<_AplRevealPathC, _AplRevealPathD>(
        'apl_reveal_path',
      ),
      _systemAccent = lib.lookupFunction<_AplSystemAccentC, _AplSystemAccentD>(
        'apl_system_accent',
      ),
      _systemAccentSetEvents = lib
          .lookupFunction<
            _AplSystemAccentSetEventsC,
            _AplSystemAccentSetEventsD
          >('apl_system_accent_set_events'),
      _systemThemeSetEvents = lib
          .lookupFunction<_AplSystemThemeSetEventsC, _AplSystemThemeSetEventsD>(
            'apl_system_theme_set_events',
          ),
      _mediaTrack = lib.lookupFunction<_AplMediaTrackC, _AplMediaTrackD>(
        'apl_media_set_track',
      ),
      _mediaPlayback = lib
          .lookupFunction<_AplMediaPlaybackC, _AplMediaPlaybackD>(
            'apl_media_set_playback',
          ),
      _mediaWindow = lib.lookupFunction<_AplMediaWindowC, _AplMediaWindowD>(
        'apl_media_set_window',
      ),
      _protocolRegister = lib
          .lookupFunction<_AplProtocolRegisterC, _AplProtocolRegisterD>(
            'apl_protocol_register',
          ),
      _protocolUnregister = lib
          .lookupFunction<_AplProtocolUnregisterC, _AplProtocolUnregisterD>(
            'apl_protocol_unregister',
          ),
      _deepLinkTakeFn = lib
          .lookupFunction<_AplDeepLinkTakeC, _AplDeepLinkTakeD>(
            'apl_deep_link_take',
          ),
      _deepLinkForwardFn = lib
          .lookupFunction<_AplDeepLinkForwardC, _AplDeepLinkForwardD>(
            'apl_deep_link_forward',
          ),
      _windowActivateFn = lib
          .lookupFunction<_AplWindowActivateC, _AplWindowActivateD>(
            'apl_window_activate',
          ),
      _windowSetSizeFn = lib
          .lookupFunction<_AplWindowSetSizeC, _AplWindowSetSizeD>(
            'apl_window_set_size',
          ),
      _windowSetMinSizeFn = lib
          .lookupFunction<_AplWindowSetMinSizeC, _AplWindowSetMinSizeD>(
            'apl_window_set_min_size',
          ),
      _windowCenterFn = lib
          .lookupFunction<_AplWindowCenterC, _AplWindowCenterD>(
            'apl_window_center',
          ),
      _windowShowFn = lib.lookupFunction<_AplWindowShowC, _AplWindowShowD>(
        'apl_window_show',
      ),
      _windowHideFn = lib.lookupFunction<_AplWindowHideC, _AplWindowHideD>(
        'apl_window_hide',
      ),
      _windowMinimizeFn = lib
          .lookupFunction<_AplWindowMinimizeC, _AplWindowMinimizeD>(
            'apl_window_minimize',
          ),
      _windowRestoreFn = lib
          .lookupFunction<_AplWindowRestoreC, _AplWindowRestoreD>(
            'apl_window_restore',
          ),
      _windowSetMaximizedFn = lib
          .lookupFunction<_AplWindowSetMaximizedC, _AplWindowSetMaximizedD>(
            'apl_window_set_maximized',
          ),
      _windowSetFullscreenFn = lib
          .lookupFunction<_AplWindowSetFullscreenC, _AplWindowSetFullscreenD>(
            'apl_window_set_fullscreen',
          ),
      _windowSetAlwaysOnTopFn = lib
          .lookupFunction<_AplWindowSetAlwaysOnTopC, _AplWindowSetAlwaysOnTopD>(
            'apl_window_set_always_on_top',
          ),
      _windowSetResizableFn = lib
          .lookupFunction<_AplWindowSetResizableC, _AplWindowSetResizableD>(
            'apl_window_set_resizable',
          ),
      _windowSetDecorFn = lib
          .lookupFunction<_AplWindowSetDecorC, _AplWindowSetDecorD>(
            'apl_window_set_decor',
          ),
      _windowSetMaterialFn = lib
          .lookupFunction<_AplWindowSetMaterialC, _AplWindowSetMaterialD>(
            'apl_window_set_material',
          ),
      _windowGetPositionFn = lib
          .lookupFunction<_AplWindowGetPositionC, _AplWindowGetPositionD>(
            'apl_window_get_position',
          ),
      _windowSetPositionFn = lib
          .lookupFunction<_AplWindowSetPositionC, _AplWindowSetPositionD>(
            'apl_window_set_position',
          ),
      _windowGetSizeFn = lib
          .lookupFunction<_AplWindowGetSizeC, _AplWindowGetSizeD>(
            'apl_window_get_size',
          ),
      _windowStartDragFn = lib
          .lookupFunction<_AplWindowStartDragC, _AplWindowStartDragD>(
            'apl_window_start_drag',
          ),
      _windowStartResizeFn = lib
          .lookupFunction<_AplWindowStartResizeC, _AplWindowStartResizeD>(
            'apl_window_start_resize',
          ),
      _windowRequestCloseFn = lib
          .lookupFunction<_AplWindowRequestCloseC, _AplWindowRequestCloseD>(
            'apl_window_request_close',
          ),
      _windowStopEventsFn = lib
          .lookupFunction<_AplWindowStopEventsC, _AplWindowStopEventsD>(
            'apl_window_stop_events',
          ),
      _trayCreateFn = lib.lookupFunction<_AplTrayCreateC, _AplTrayCreateD>(
        'apl_tray_create',
      ),
      _trayDestroyFn = lib.lookupFunction<_AplTrayDestroyC, _AplTrayDestroyD>(
        'apl_tray_destroy',
      ),
      _traySetIconFn = lib.lookupFunction<_AplTraySetIconC, _AplTraySetIconD>(
        'apl_tray_set_icon',
      ),
      _traySetTooltipFn = lib
          .lookupFunction<_AplTraySetTooltipC, _AplTraySetTooltipD>(
            'apl_tray_set_tooltip',
          ),
      _traySetVisibleFn = lib
          .lookupFunction<_AplTraySetVisibleC, _AplTraySetVisibleD>(
            'apl_tray_set_visible',
          ),
      _traySetMenuFn = lib.lookupFunction<_AplTraySetMenuC, _AplTraySetMenuD>(
        'apl_tray_set_menu',
      ),
      _traySetMenuTriggerFn = lib
          .lookupFunction<_AplTraySetMenuTriggerC, _AplTraySetMenuTriggerD>(
            'apl_tray_set_menu_trigger',
          ),
      _fileRead = lib.lookupFunction<_AplFileReadC, _AplFileReadD>(
        'apl_file_read',
      ),
      _fileWriteAtomic = lib
          .lookupFunction<_AplFileWriteAtomicC, _AplFileWriteAtomicD>(
            'apl_file_write_atomic',
          ),
      _setCallback = lib.lookupFunction<_SetEventCallbackC, _SetEventCallbackD>(
        'apl_set_event_callback',
      ),
      _pollEvent = lib.lookupFunction<_AplPollEventC, _AplPollEventD>(
        'apl_poll_event',
      ),
      _setLogSink = lib.lookupFunction<_SetLogSinkC, _SetLogSinkD>(
        'apl_set_log_sink',
      ) {
    // 事件回调：listener 可从任意 OS 线程触发，事件按到达序进入 Dart 端口
    _eventCallable = NativeCallable<AplEventCallbackC>.listener(_onNativeEvent);
    _setCallback(_eventCallable.nativeFunction, nullptr);
  }

  static PlatformBindings? _instance;

  late final NativeCallable<AplEventCallbackC> _eventCallable;

  bool _disposed = false;

  final _AplVersionD _version;
  final _AplInitD _init;
  final _AplShutdownD _shutdown;
  final _AplHardenD _harden;
  final _AplProcessElevationD _processElevation;
  final _AplCapsD _caps;
  final _AplPowerInhibitD _powerInhibit;
  final _AplPowerScreenD _powerScreen;
  final _AplWindowEventsD _windowEvents;
  final _AplInstanceAcquireD _instanceAcquire;
  final _AplNotifyD _notify;
  final _AplRevealPathD _revealPath;
  final _AplSystemAccentD _systemAccent;
  final _AplSystemAccentSetEventsD _systemAccentSetEvents;
  final _AplSystemThemeSetEventsD _systemThemeSetEvents;
  final _AplMediaTrackD _mediaTrack;
  final _AplMediaPlaybackD _mediaPlayback;
  final _AplMediaWindowD _mediaWindow;
  final _AplProtocolRegisterD _protocolRegister;
  final _AplProtocolUnregisterD _protocolUnregister;
  final _AplDeepLinkTakeD _deepLinkTakeFn;
  final _AplDeepLinkForwardD _deepLinkForwardFn;
  final _AplWindowActivateD _windowActivateFn;
  final _AplWindowSetSizeD _windowSetSizeFn;
  final _AplWindowSetMinSizeD _windowSetMinSizeFn;
  final _AplWindowCenterD _windowCenterFn;
  final _AplWindowShowD _windowShowFn;
  final _AplWindowHideD _windowHideFn;
  final _AplWindowMinimizeD _windowMinimizeFn;
  final _AplWindowRestoreD _windowRestoreFn;
  final _AplWindowSetMaximizedD _windowSetMaximizedFn;
  final _AplWindowSetFullscreenD _windowSetFullscreenFn;
  final _AplWindowSetAlwaysOnTopD _windowSetAlwaysOnTopFn;
  final _AplWindowSetResizableD _windowSetResizableFn;
  final _AplWindowSetDecorD _windowSetDecorFn;
  final _AplWindowSetMaterialD _windowSetMaterialFn;
  final _AplWindowGetPositionD _windowGetPositionFn;
  final _AplWindowSetPositionD _windowSetPositionFn;
  final _AplWindowGetSizeD _windowGetSizeFn;
  final _AplWindowStartDragD _windowStartDragFn;
  final _AplWindowStartResizeD _windowStartResizeFn;
  final _AplWindowRequestCloseD _windowRequestCloseFn;
  final _AplWindowStopEventsD _windowStopEventsFn;
  final _AplTrayCreateD _trayCreateFn;
  final _AplTrayDestroyD _trayDestroyFn;
  final _AplTraySetIconD _traySetIconFn;
  final _AplTraySetTooltipD _traySetTooltipFn;
  final _AplTraySetVisibleD _traySetVisibleFn;
  final _AplTraySetMenuD _traySetMenuFn;
  final _AplTraySetMenuTriggerD _traySetMenuTriggerFn;
  final _AplFileReadD _fileRead;
  final _AplFileWriteAtomicD _fileWriteAtomic;
  final _SetEventCallbackD _setCallback;
  final _AplPollEventD _pollEvent;
  final _SetLogSinkD _setLogSink;
  final Pointer<AplEventFfi> _evtBuf = calloc<AplEventFfi>();

  // 四类事件广播流（ffi_* 实现订阅转译）
  final _commandCtrl = StreamController<MediaCommandEvent>.broadcast();
  final _seekCtrl = StreamController<AplSeekEvent>.broadcast();
  final _screenCtrl = StreamController<AplScreenEvent>.broadcast();
  final _windowCtrl = StreamController<AplWindowEvent>.broadcast();
  final _backendCtrl = StreamController<AplBackendEvent>.broadcast();
  final _accentCtrl = StreamController<AplAccentEvent>.broadcast();
  final _themeCtrl = StreamController<AplThemeEvent>.broadcast();
  final _deepLinkCtrl = StreamController<AplDeepLinkEvent>.broadcast();
  // 任意事件信号：供「事件槽可能被后续事件覆盖」时机会性补取深链等一次性事件。
  final _anyEventCtrl = StreamController<void>.broadcast();
  final _trayClickCtrl = StreamController<AplTrayClickEvent>.broadcast();
  final _trayDoubleClickCtrl =
      StreamController<AplTrayDoubleClickEvent>.broadcast();
  final _trayRightClickCtrl =
      StreamController<AplTrayRightClickEvent>.broadcast();
  final _trayMenuCtrl = StreamController<AplTrayMenuCommandEvent>.broadcast();
  final _sessionEndCtrl = StreamController<AplSessionEndEvent>.broadcast();
  final _windowCloseCtrl = StreamController<AplWindowCloseEvent>.broadcast();
  final _mediaVolumeCtrl = StreamController<AplMediaVolumeEvent>.broadcast();
  final _mediaShuffleCtrl = StreamController<AplMediaShuffleEvent>.broadcast();
  final _mediaLoopCtrl = StreamController<AplMediaLoopEvent>.broadcast();

  /// ABI v11：逻辑尺寸（与 `windowSetSize` 同口径）。
  int windowGetSize(Pointer<Int32> w, Pointer<Int32> h) =>
      _windowGetSizeFn(w, h);

  /// 尝试加载并 init；任何一步失败返回 null（Dart 侧走 Noop）。
  static PlatformBindings? tryLoad() {
    if (_instance != null) return _instance;
    final path = NativeLibPaths.resolve(NativeModule.platformBridge);
    if (path == null) return null;
    try {
      NativeIntegrity.verifyOrThrow(path);
      final lib = DynamicLibrary.open(path);
      final b = PlatformBindings._(lib);
      if (b._version() != aplAbiVersion) return null; // 契约版本不符 → Noop
      if (b._init() != aplOk) return null;
      // 进程硬化（尽早）：**禁 core**，阻断「同用户 SIGSEGV 产 core → 读 core 取明文凭据」
      // 这条绕过 vault 的路径（SEC-48）。同用户读内存属已声明的 L2 残余（SEC-25）。
      b.hardenProcess();
      // 注入统一日志 sink：桥接内部诊断走 libarchoera_log（格式/落盘统一）。
      final sink = Log.nativeWritePointer;
      if (sink != null) {
        b._setLogSink(sink.cast<NativeFunction<AplLogFnC>>());
      }
      _instance = b;
      return b;
    } catch (_) {
      return null;
    }
  }

  /// 释放事件回调 + 关闭原生后端（停 inhibit 线程 / 关单实例互斥体 /
  /// SMTC deinit 释放 WinRT 对象）；幂等。须在进程退出前调用（COM 仍初始化）。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _shutdown();
    _setCallback(nullptr, nullptr);
    _eventCallable.close();
    _commandCtrl.close();
    _seekCtrl.close();
    _screenCtrl.close();
    _windowCtrl.close();
    _backendCtrl.close();
    _deepLinkCtrl.close();
    _anyEventCtrl.close();
    _trayClickCtrl.close();
    _trayDoubleClickCtrl.close();
    _trayRightClickCtrl.close();
    _trayMenuCtrl.close();
    _sessionEndCtrl.close();
    _windowCloseCtrl.close();
    _mediaVolumeCtrl.close();
    _mediaShuffleCtrl.close();
    _mediaLoopCtrl.close();
    calloc.free(_evtBuf);
    _instance = null;
  }
}
