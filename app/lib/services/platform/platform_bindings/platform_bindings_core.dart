// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// apl_* 绑定的通用层：事件信封结构体、库生命周期签名、事件分发、
// 事件流出口与结构体写入辅助。
part of '../platform_bindings.dart';

// ── 结构体镜像 ─────────────────────────────────────────────────────

final class AplStringFfi extends Struct {
  external Pointer<Uint8> data;

  @Size()
  external int len;
}

final class AplEventPayload extends Union {
  @Int32()
  external int command;

  @Int32()
  external int active;

  external AplSeekPayload seek;

  external AplWindowPayload window;

  @Int32()
  external int backendLost;

  external AplAccentPayload accent;

  external AplThemePayload theme;

  @Int32()
  external int deepLink;

  @Int32()
  external int tray;

  external AplTrayCommandPayload trayCommand;

  external AplWindowClosePayload windowClose;

  @Double()
  external double volume;

  @Int32()
  external int shuffle;

  @Int32()
  external int loop;
}

final class AplEventFfi extends Struct {
  @Int32()
  external int type;

  @Int32()
  external int pad;

  external AplEventPayload u;
}

// ── 函数签名 ───────────────────────────────────────────────────────

typedef _AplVersionC = Int32 Function();
typedef _AplInitC = Int32 Function();
typedef _AplShutdownC = Int32 Function();
typedef _AplHardenC = Int32 Function();
typedef _AplProcessElevationC = Int32 Function();
typedef _AplCapsC = Uint32 Function();
typedef _AplInstanceAcquireC = Int32 Function();
typedef _SetEventCallbackC = Int32 Function(
  Pointer<NativeFunction<AplEventCallbackC>>,
  Pointer<Void> userData,
);
typedef _AplPollEventC = Int32 Function(Pointer<AplEventFfi> out);
typedef _SetLogSinkC = Void Function(Pointer<NativeFunction<AplLogFnC>> fn);
typedef AplEventCallbackC = Void Function(
  Pointer<AplEventFfi> event,
  Pointer<Void> userData,
);
typedef AplLogFnC = Void Function(
  Int32 level,
  Pointer<Utf8> tag,
  Pointer<Utf8> message,
);
typedef _AplVersionD = int Function();
typedef _AplInitD = int Function();
typedef _AplShutdownD = int Function();
typedef _AplHardenD = int Function();
typedef _AplProcessElevationD = int Function();
typedef _AplCapsD = int Function();
typedef _AplInstanceAcquireD = int Function();
typedef _SetEventCallbackD = int Function(
  Pointer<NativeFunction<AplEventCallbackC>>,
  Pointer<Void> userData,
);
typedef _AplPollEventD = int Function(Pointer<AplEventFfi> out);
typedef _SetLogSinkD = void Function(Pointer<NativeFunction<AplLogFnC>> fn);

// ── 事件模型（通用）──────────────────────────────────────────────

/// 事件原始快照（bindings 内部从栈上指针立即取值后经流转发）。
sealed class AplNativeEvent {
  const AplNativeEvent();
}

final class AplBackendEvent extends AplNativeEvent {
  const AplBackendEvent(this.lost);
  final bool lost;
}

/// 系统会话结束（关机/重启/注销）。
///
/// **不包含**休眠/待机/锁屏/熄屏：那些状态只降频，不得退出。收到后消费方
/// 应直接走统一退出（保存现场 + flush 凭据队列），不再弹「关闭应用」确认框。
final class AplSessionEndEvent extends AplNativeEvent {
  const AplSessionEndEvent();
}

final class AplMediaVolumeEvent extends AplNativeEvent {
  const AplMediaVolumeEvent(this.volume);
  final double volume;
}

final class AplMediaShuffleEvent extends AplNativeEvent {
  const AplMediaShuffleEvent(this.enabled);
  final bool enabled;
}

final class AplMediaLoopEvent extends AplNativeEvent {
  const AplMediaLoopEvent(this.loop);
  final int loop;
}

// ── 事件分发 ──

/// 原生回调仅作「唤醒」：事件已入原生事件环，经 `apl_poll_event` 逐条取副本。
/// 不能在异步 listener 里直接解引用回调参数——它指向的静态槽位可能已被后续
/// 事件覆盖（曾导致蓝牙耳机 Next/Previous 等事件随机丢失或重复）。
void _onNativeEvent(Pointer<AplEventFfi> event, Pointer<Void> userData) {
  final b = PlatformBindings._instance;
  if (b != null) _drainEvents(b);
}

void _drainEvents(PlatformBindings b) {
  if (b._disposed) return;
  while (b._pollEvent(b._evtBuf) != 0) {
    final ref = b._evtBuf.ref;
    // 任意事件信号：deep link 等一次性事件仍由消费方从 native pending 缓冲补取。
    b._anyEventCtrl.add(null);
    switch (ref.type) {
      case aplEventMediaCommand:
        b._commandCtrl.add(
          MediaCommandEvent(_commandFromNative(ref.u.command)),
        );
      case aplEventMediaSeek:
        b._seekCtrl.add(
          AplSeekEvent(relMs: ref.u.seek.relMs, absMs: ref.u.seek.absMs),
        );
      case aplEventScreenState:
        b._screenCtrl.add(AplScreenEvent(ref.u.active != 0));
      case aplEventWindowState:
        b._windowCtrl.add(
          AplWindowEvent(
            minimized:
                ref.u.window.flags & aplWindowFlagMinimized != 0 ||
                ref.u.window.minimized != 0,
            focused:
                ref.u.window.flags & aplWindowFlagFocused != 0 ||
                ref.u.window.focused != 0,
            maximized: ref.u.window.flags & aplWindowFlagMaximized != 0,
            fullscreen: ref.u.window.flags & aplWindowFlagFullscreen != 0,
            hidden: ref.u.window.flags & aplWindowFlagHidden != 0,
          ),
        );
      case aplEventBackendState:
        b._backendCtrl.add(AplBackendEvent(ref.u.backendLost != 0));
      case aplEventSystemAccent:
        b._accentCtrl.add(
          AplAccentEvent(r: ref.u.accent.r, g: ref.u.accent.g, b: ref.u.accent.b),
        );
      case aplEventSystemTheme:
        b._themeCtrl.add(AplThemeEvent(ref.u.theme.dark != 0));
      case aplEventDeepLink:
        b._deepLinkCtrl.add(const AplDeepLinkEvent());
      case aplEventTrayClick:
        b._trayClickCtrl.add(const AplTrayClickEvent());
      case aplEventTrayDoubleClick:
        b._trayDoubleClickCtrl.add(const AplTrayDoubleClickEvent());
      case aplEventTrayRightClick:
        b._trayRightClickCtrl.add(const AplTrayRightClickEvent());
      case aplEventTrayMenuCommand:
        b._trayMenuCtrl.add(AplTrayMenuCommandEvent(ref.u.trayCommand.id));
      case aplEventSessionEnd:
        b._sessionEndCtrl.add(const AplSessionEndEvent());
      case aplEventWindowCloseRequest:
        b._windowCloseCtrl.add(AplWindowCloseEvent(ref.u.windowClose.reason));
      case aplEventMediaVolume:
        b._mediaVolumeCtrl.add(AplMediaVolumeEvent(ref.u.volume));
      case aplEventMediaShuffle:
        b._mediaShuffleCtrl.add(AplMediaShuffleEvent(ref.u.shuffle != 0));
      case aplEventMediaLoop:
        b._mediaLoopCtrl.add(AplMediaLoopEvent(ref.u.loop));
    }
  }
}

// ── 事件流 ──

extension AplEventStreams on PlatformBindings {
  Stream<MediaCommandEvent> get commandEvents => _commandCtrl.stream;
  Stream<AplSeekEvent> get seekEvents => _seekCtrl.stream;
  Stream<AplScreenEvent> get screenEvents => _screenCtrl.stream;
  Stream<AplWindowEvent> get windowEvents => _windowCtrl.stream;
  Stream<AplBackendEvent> get backendEvents => _backendCtrl.stream;
  Stream<AplAccentEvent> get accentEvents => _accentCtrl.stream;
  Stream<AplThemeEvent> get themeEvents => _themeCtrl.stream;
  Stream<AplDeepLinkEvent> get deepLinkEvents => _deepLinkCtrl.stream;

  /// 任意平台事件（只作信号，不携带数据）。
  Stream<void> get anyEvents => _anyEventCtrl.stream;
  Stream<AplTrayClickEvent> get trayClickEvents => _trayClickCtrl.stream;
  Stream<AplTrayDoubleClickEvent> get trayDoubleClickEvents =>
      _trayDoubleClickCtrl.stream;
  Stream<AplTrayRightClickEvent> get trayRightClickEvents =>
      _trayRightClickCtrl.stream;
  Stream<AplTrayMenuCommandEvent> get trayMenuEvents => _trayMenuCtrl.stream;

  /// 系统会话结束（关机/重启/注销；休眠/锁屏不会触发）。
  Stream<AplSessionEndEvent> get sessionEndEvents => _sessionEndCtrl.stream;

  /// 关闭请求（系统关闭按钮 / Alt+F4 / ⌘Q / 菜单退出）。
  Stream<AplWindowCloseEvent> get windowCloseEvents => _windowCloseCtrl.stream;

  /// 外壳回写的媒体属性（MPRIS Properties.Set 等）。
  Stream<AplMediaVolumeEvent> get mediaVolumeEvents => _mediaVolumeCtrl.stream;
  Stream<AplMediaShuffleEvent> get mediaShuffleEvents =>
      _mediaShuffleCtrl.stream;
  Stream<AplMediaLoopEvent> get mediaLoopEvents => _mediaLoopCtrl.stream;
}

// ── 进程 / 能力 ──

extension AplProcessCalls on PlatformBindings {
  /// 单实例仲裁：1=首实例；0=已有实例；<0=错误。
  /// 进程硬化：**禁 core dump**（防已解密明文随 core 落盘被同用户取走，见 SEC-48）。
  /// Linux/macOS: RLIMIT_CORE=0；Windows: 关闭 WER 崩溃转储/错误框（best-effort）。
  /// 刻意不设 PR_SET_DUMPABLE=0 / PT_DENY_ATTACH——那会打断 vault 的父进程血缘校验。
  /// release 构建生效；幂等。返回 0=成功（桥接不可用时调用方忽略）。
  int hardenProcess() => _harden();

  /// 提权探测：`aplElevationNone/Root/Admin`；<0 = 探测失败（调用方按未提权降级）。
  /// 只读，不做任何提权/降权。
  int processElevation() => _processElevation();

  int acquireInstance() => _instanceAcquire();

  int capabilities() => _caps();
}

// ── 结构体写入辅助 ──

/// 经嵌套 struct 视图写入字段（不新建 Struct；缓冲 malloc 分配，调用后释放）。
void _fillString(AplStringFfi view, String? s, List<Pointer<Uint8>> sink) {
  if (s == null || s.isEmpty) {
    view.data = nullptr;
    view.len = 0;
    return;
  }
  // toNativeUtf8：NUL 结尾 UTF-8；length = 字节数（不含 NUL）
  final native = s.toNativeUtf8(allocator: malloc);
  sink.add(native.cast<Uint8>());
  view.data = native.cast<Uint8>();
  view.len = native.length;
}

/// 本地封面（file:// 或本地路径）→ 读文件字节填入 [view]（供原生内存流）；
/// http(s) / 空 / 读取失败则置空（原生按 artUrl 处理）。
void _fillArtBytes(
  AplStringFfi view,
  String? artUrl,
  List<Pointer<Uint8>> sink,
) {
  view.data = nullptr;
  view.len = 0;
  if (artUrl == null || artUrl.isEmpty) return;
  if (artUrl.startsWith('http://') || artUrl.startsWith('https://')) return;
  final path = artUrl.startsWith('file://') ? artUrl.substring(7) : artUrl;
  try {
    final bytes = SafeFile.readBytes(path, maxBytes: 64 << 20);
    if (bytes == null || bytes.isEmpty) return;
    final buf = malloc.allocate<Uint8>(bytes.length);
    buf.asTypedList(bytes.length).setAll(0, bytes);
    sink.add(buf);
    view.data = buf;
    view.len = bytes.length;
  } catch (_) {
    // 读取失败：交给原生按 artUrl 处理
  }
}
