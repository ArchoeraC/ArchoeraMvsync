// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../audio_engine_process.dart';

/// 引擎控制命令与会话收尾（play/pause/seek/volume/sink/无缝切换）。
///
/// 命令一律经 [sendCommand] 入引擎命令 FIFO（主 isolate 短调用）；[stop]
/// 负责 destroy 与事件泵/会话目录收尾。
mixin _EngineCommandsMixin on _AudioEngineProcessBase, _EngineIoMixin {
  /// 发送控制命令（JSON 行 → 引擎命令 FIFO，主 isolate 短调用）。
  Future<void> sendCommand(String type, Map<String, dynamic> fields) async {
    if (_stopped) return;
    final ptr = Pointer<Opaque>.fromAddress(handle);
    EngineBindings.instance.command(ptr, jsonEncode({'type': type, ...fields}));
  }

  /// 播放控制快捷命令（行协议，见 mediaengine_lib.c handle_command）。
  Future<void> play() => sendCommand('play', {});
  Future<void> pause() => sendCommand('pause', {});
  Future<void> seek(Duration position) =>
      sendCommand('seek', {'position_ms': position.inMilliseconds});
  Future<void> setVolume(double gain) =>
      sendCommand('set_volume', {'gain': gain});

  /// 降频协商：请求位置事件间隔（ms，normal 50 / minimized 500 / unfocused
  /// 1000）。C 侧以 `event_interval` 回执确认实际生效值（以回执为准，
  /// 不假设切换已生效）；恢复前台后主动发 [requestStatus] 精确对齐位置。
  Future<void> setEventInterval(int intervalMs) =>
      sendCommand('set_event_interval', {'interval_ms': intervalMs});

  /// 拉取一次精确播放位置（恢复前台时进度/歌词立即对齐）。
  Future<void> requestStatus() => sendCommand('get_status', {});

  /// 无缝音质切换：**同一会话内**预打开新源并预解码到暂存缓冲（当前源不受影响）。
  /// 就绪以 [EngineSourceReady] 事件通知，失败以 [EngineSourceError] 通知。
  Future<void> prepareSource(String url) =>
      sendCommand('prepare_source', {'url': url});

  /// 无缝音质切换：在旧源解码游标处把暂存源接管为当前源并丢弃旧源
  /// （环形缓冲已有旧 PCM 兜底，无需停/重启播放器）。完成以
  /// [EngineSourceSwitched] 通知。
  Future<void> commitSource() => sendCommand('commit_source', {});

  /// 停止：destroy（join 引擎线程；唤醒事件泵自退）→ 收尾事件泵 → 清理
  /// 会话目录与本地通道。
  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    // 放行 pending started/done：stop 由新 load 抢占触发（缓冲中切歌）时，
    // 旧会话 `_startSession` 的 `await engine.started` 立即返回（gen 校验
    // 发现被取代而收尾），不再挂等 ready/曲尾 done 阻塞加载链。注意放行
    // 发生在 destroy/join 之前——engine 线程慢退出（如阻塞网络 IO）不阻塞
    // Dart 侧切歌，只留后台线程回收。
    if (!_startedCompleter.isCompleted) {
      _startedCompleter.complete();
    }
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }

    if (handle != 0) {
      final h = handle;
      // 与 [start] 的 create 共用生命周期闸门：destroy 必须与下一次 create
      // 串行，否则输出后端全局 context 会被并发关闭/打开（data-loop 崩溃）。
      await AudioEngineProcess._nativeGate.run(
        () => Isolate.run<void>(() {
          // destroy join 引擎线程（最长数百 ms），后台 isolate 避免阻塞 UI；
          // 内部唤醒阻塞中的 wait_event → 接收 isolate 收到 -1 自行退出。
          try {
            EngineBindings.instance.destroy(Pointer<Opaque>.fromAddress(h));
          } finally {
            EngineBindings.release(); // 配对本 isolate 的 open
          }
        }),
      );
      // M7：引擎线程已结束（C 侧 pool_end_ex(1) 可能武装空闲温存）→ 若
      // warm_info 显示 armed，挂单个一次性定时器到剩余时间，到点驱动回收。
      // 未开启温存/池已停时为空操作（默认行为不变）。
      try {
        EraWarmKeeper.instance.onEngineStopped();
      } catch (_) {
        // 温存挂载失败不得影响会话收尾。
      }
      // 事件泵自退（已收 -1）：有界等其完全退场，避免停用后还有事件串在途
      await _awaitPumpExit();
    }
    _teardownEventPump();
    try {
      sockDir.deleteSync(recursive: true);
    } catch (_) {}
    await _eventsCtrl.close();
  }
}
