// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../playback_notifier.dart';

/// 初始状态构造与状态广播：build 建立播放现场持久化监听，[_log] 把日志
/// 快照写回 state（诊断镜像 stdout）。
mixin _PlaybackNotifierState
    on _PlaybackNotifierBase, _PlaybackNotifierLoading {
  @override
  PlaybackState build() {
    ref.onDispose(() {
      // 退出前同步落盘「关闭前最后一次」现场（同步写，进程销毁也能保住）。
      // 注意：此时不能经 ref 读其它 provider（Riverpod dispose 生命周期禁读，
      // 会抛断言）；会话记忆开关改用 build 期缓存的 [_sessionMemoryEnabled]。
      _autoResumeInFlight = false;
      _retryableSnapshot = null;
      _persistSession();
      _volumeApplyTimer?.cancel();
      _transitionTimer?.cancel();
      for (final s in _engineSubs) {
        s.cancel();
      }
      _engineSubs.clear();
      _sinkFailureCtrl.close();
      // ignore: discarded_futures
      unawaited(_stopEngine());
    });
    // 播放现场自动持久化：结构字段（曲目/队列/模式/音质/播放态）变化即落盘，
    // 播放中位置每 5s 节流写盘一次（保底恢复进度，避免 10Hz 位置事件刷盘）。
    listenSelf((prev, next) {
      if (prev == null) {
        _persistSession();
        return;
      }
      if (prev.source != next.source ||
          prev.trackId != next.trackId ||
          !identical(prev.queue, next.queue) ||
          prev.queueIndex != next.queueIndex ||
          prev.repeatMode != next.repeatMode ||
          prev.shuffle != next.shuffle ||
          prev.quality != next.quality ||
          prev.playing != next.playing) {
        _persistSession();
        return;
      }
      final posMs = next.position.inMilliseconds;
      if (_lastPersistPosMs < 0 || posMs - _lastPersistPosMs >= 5000) {
        _persistSession();
      }
    });
    // 偏好变化时同步会话记忆缓存，无需重启引擎。
    _sessionMemoryEnabled = ref.read(appPrefsProvider).sessionMemory;
    ref.listen(appPrefsProvider, (_, next) {
      _sessionMemoryEnabled = next.sessionMemory;
      _syncSpectrumPush();
    });
    // 初始音量 = 用户偏好（后续 setVolume 同步 prefs 与引擎）。
    return PlaybackState(volume: ref.read(appPrefsProvider).volume);
  }

  @override
  void _log(String line) {
    final ts = DateTime.now().toString().substring(11, 19);
    // 复用有界缓冲：头插最新一条，超过 200 条截尾。与旧实现
    // `['$ts $line', ...logs]` + removeRange(200, …) 的内容/顺序完全一致，
    // 但不再每次新建整表，削减日志路径的分配 churn。
    _logBuffer.insert(0, '$ts $line');
    if (_logBuffer.length > 200) {
      _logBuffer.removeRange(200, _logBuffer.length);
    }
    state = state.copyWith(logs: _logBuffer);
    // 诊断：镜像到 stdout（ARCHOERA_AUTOPLAY=1 时）
    if (_autoPlayLog) {
      stdout.writeln('[app:log] $ts $line');
    }
  }
}
