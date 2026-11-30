// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../audio_engine_process.dart';

/// 引擎事件通道（推模式接收 isolate / 回退轮询）。
///
/// 事件泵隔离线程阻塞 `wait_event(handle,...,-1)`，事件串经 SendPort 送回
/// 主 isolate 走 [_onControlLine] 分发；泵不可用时回退 50ms 轮询。命令与
/// 生命周期（start/stop）见 `engine_commands.dart`。
mixin _EngineIoMixin on _AudioEngineProcessBase, _EngineParseMixin {
  /// 轮询事件队列并分发（**回退模式**：ARCHOERA_EVENT_POLL_FALLBACK=1 或
  /// 事件泵不可用时，50ms 定时 pollEvent 排空 FIFO）。
  void _drainEvents() {
    final bindings = EngineBindings.instance;
    final ptr = Pointer<Opaque>.fromAddress(handle);
    while (true) {
      final line = bindings.pollEvent(ptr);
      if (line == null) break;
      _onControlLine(line);
    }
  }

  /// 事件泵就绪确认（推模式）：等接收 isolate 握手。失败/超时 → 回退轮询，
  /// 保证事件通道始终可用。
  Future<void> _ensureEventDelivery() async {
    final ready = _pumpReady;
    if (ready == null) return; // 回退模式 / 测试 harness，无事件泵
    try {
      await ready.future.timeout(const Duration(seconds: 5));
    } catch (_) {
      _switchToPollFallback();
    }
  }

  /// 启动接收 isolate 事件泵：隔离线程阻塞 `wait_event(handle,...,-1)`，
  /// 事件串经 SendPort 送回主 isolate 走 [_onControlLine] 分发。
  void _startEventPump() {
    final h = handle;
    if (h == 0) return;
    final port = ReceivePort();
    _eventPort = port;
    port.listen(
      _onPumpMessage,
      onError: (Object e, StackTrace _) {
        final ready = _pumpReady;
        if (ready != null && !ready.isCompleted) {
          ready.completeError(StateError('事件泵端口错误: $e'));
        }
      },
    );
    final exitPort = ReceivePort();
    _pumpExitPort = exitPort;
    _pumpExited = Completer<void>();
    unawaited(_spawnEventPump(h, port, exitPort));
  }

  Future<void> _spawnEventPump(
    int h,
    ReceivePort port,
    ReceivePort exitPort,
  ) async {
    try {
      final iso = await Isolate.spawn(
        _engineEventPumpEntry,
        <Object?>[h, port.sendPort],
        debugName: 'engine-event-pump-0x${h.toRadixString(16)}',
        onExit: exitPort.sendPort,
        onError: exitPort.sendPort,
      );
      _eventIsolate = iso;
      exitPort.listen((_) {
        // 事件泵退出：
        //   - 正常销毁路径：stop() 已置 _stopped → 忽略（接收线程已自退）；
        //   - 意外崩溃/启动失败 → 补 failed ready + 回退 50ms 轮询兜底。
        final exited = _pumpExited;
        if (exited != null && !exited.isCompleted) exited.complete();
        final ready = _pumpReady;
        if (!_stopped) {
          if (ready != null && !ready.isCompleted) {
            ready.completeError(StateError('事件泵退出'));
          }
          _switchToPollFallback();
        }
      });
    } catch (e) {
      final ready = _pumpReady;
      if (ready != null && !ready.isCompleted) {
        ready.completeError(StateError('事件泵 spawn 失败: $e'));
      }
    }
  }

  /// 事件泵首条消息（握手）后均为事件串 → 分发。
  void _onPumpMessage(Object? msg) {
    final ready = _pumpReady;
    if (ready != null && !ready.isCompleted) {
      ready.complete(); // 握手：接收 isolate 已就绪、即将阻塞 wait_event
      if (msg is int) return; // 哨兵本身不是事件
    }
    if (msg is String && !_stopped) {
      _onControlLine(msg);
    }
  }

  /// 事件泵不可用 → 关停推模式，切回旧 50ms 轮询（调试/兜底）。
  void _switchToPollFallback() {
    if (_stopped || handle == 0 || _pollTimer != null) return;
    _teardownEventPump();
    // ignore: discarded_futures
    _pollTimer = Timer.periodic(
      AudioEngineProcess._pollInterval,
      (_) => _drainEvents(),
    );
  }

  /// 关停事件泵（stop/回退时）：关闭端口、释放 isolate 引用。
  void _teardownEventPump() {
    final ready = _pumpReady;
    _pumpReady = null;
    _pumpExited = null;
    // 放行仍 await 就绪的调用方（start 收尾不悬空）
    if (ready != null && !ready.isCompleted) {
      ready.complete();
    }
    _eventPort?.close();
    _eventPort = null;
    final iso = _eventIsolate;
    _eventIsolate = null;
    _pumpExitPort?.close();
    _pumpExitPort = null;
    // 泵已死/即将自退；兜底 kill（非 native 阻塞中则立即生效）
    iso?.kill(priority: Isolate.immediate);
  }

  /// 等待接收 isolate 完全退场（stop 已 destroy，wait_event 返回 -1 自退）。
  Future<void> _awaitPumpExit() async {
    final exited = _pumpExited;
    if (exited != null) {
      try {
        await exited.future.timeout(const Duration(seconds: 2));
      } catch (_) {
        // 异常场景未及时退场：兜底 kill（已不在 native 阻塞内则立即生效）
        _eventIsolate?.kill(priority: Isolate.immediate);
      }
    }
  }
}

/// 事件泵接收 isolate 入口（Isolate.spawn 目标，须为顶层函数）。
///
/// 用 `Pointer.fromAddress` 重建句柄并阻塞在 `wait_event(handle,...,-1)`：
///   - 首条向主 isolate 发握手哨兵（[AudioEngineProcess._enginePumpHandshake]）
///     确认就绪，随后每次 `wait_event` 返回 >0 即把事件串经 [SendPort] 发回；
///   - 0（超时）/ -1（已销毁）→ 退出入口 → isolate 自行终止；
///   - 引擎事件由 C 线程入队时经条件变量唤醒，空闲零唤醒。
void _engineEventPumpEntry(List<Object?> args) {
  final handleAddr = args[0] as int;
  final SendPort toMain = args[1] as SendPort;
  // 本 isolate 独立加载动态库并绑定符号（isolate 间不共享静态态）。
  final bindings = EngineBindings.instance;
  final ptr = Pointer<Opaque>.fromAddress(handleAddr);
  toMain.send(AudioEngineProcess._enginePumpHandshake);
  final buf = calloc<Uint8>(AudioEngineProcess._eventBufCap);
  try {
    while (true) {
      final r = bindings.waitEventInto(
        ptr,
        buf,
        AudioEngineProcess._eventBufCap,
        -1,
      );
      if (r == 0 || r == -1) break;
      toMain.send(buf.cast<Utf8>().toDartString(length: r));
    }
  } finally {
    calloc.free(buf);
    // 事件泵 isolate 退出前配对本 isolate 的 open（否则引擎库永不卸载）。
    EngineBindings.release();
  }
}
