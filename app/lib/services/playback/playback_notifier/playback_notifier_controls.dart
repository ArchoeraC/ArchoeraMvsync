// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../playback_notifier.dart';

/// 播放控制：音量（含拖动预览 / 弹窗 duck）/ 输出设备 / seek / 停止 /
/// 播放暂停切换 / 事件间隔协商。
mixin _PlaybackNotifierControls
    on _PlaybackNotifierBase, _PlaybackNotifierLoading {
  /// 设置播放音量（0~1 收敛）：立即同步引擎（当前会话）与偏好（落盘）。
  ///
  /// 用于**确定操作**（静音切换、快捷键、滑条拖动结束）；拖动过程请用
  /// [previewVolume]（实时预览不落盘、引擎命令节流合并）。
  Future<void> setVolume(double value) async {
    final v = value.clamp(0.0, 1.0);
    _volumeApplyTimer?.cancel();
    ref.read(appPrefsProvider.notifier).setVolume(v);
    state = state.copyWith(volume: v);
    // ignore: discarded_futures
    await _engine?.setVolume(v);
  }

  /// 音量滑条拖动中的实时预览：只更新 UI state，引擎命令 80ms 节流
  /// 合并（拖动中音量实时可闻，但不产生命令风暴）；不写 prefs——
  /// 拖动结束（onChangeEnd）走 [setVolume] 落盘最终值。
  ///
  /// 语义保证「调整音量不破坏性影响引擎的播放」：拖动期间引擎只收到
  /// 低频 set_volume，且 prefs 只在松开时保存一次。
  void previewVolume(double value) {
    final v = value.clamp(0.0, 1.0);
    state = state.copyWith(volume: v);
    _volumeApplyTimer?.cancel();
    _volumeApplyTimer = Timer(const Duration(milliseconds: 80), () {
      _volumeApplyTimer = null;
      // ignore: discarded_futures
      unawaited(_engine?.setVolume(v));
    });
  }

  /// 退出确认弹窗出现：引擎音量平滑降至当前一半（小巧思；不落盘）。
  ///
  /// 只渐变**引擎**音量，不更新 `state.volume`——UI 音量滑条保持显示
  /// 用户原音量，不被 duck 的临时降半「明显看出被修改」。
  Future<void> duckVolume() async {
    if (_duckBaseVolume != null) return;
    final base = state.volume;
    _duckBaseVolume = base;
    await _fadeVolume(from: base, to: base / 2);
  }

  /// 退出确认弹窗关闭：引擎音量平滑回升到 duck 前的用户音量（不落盘）。
  /// 同样只动引擎，UI 音量滑条从头到尾显示用户原音量。
  Future<void> restoreVolume() async {
    final base = _duckBaseVolume;
    if (base == null) return;
    _duckBaseVolume = null;
    await _fadeVolume(from: base / 2, to: base);
  }

  /// 输出设备切换失败流（err 文本；见 [_sinkFailureCtrl]）。
  Stream<String> get sinkFailures => _sinkFailureCtrl.stream;

  /// 把输出设备偏好下发到当前引擎会话（`set_sink`，id 空串 = 系统默认）。
  ///
  /// 无会话时忽略——偏好已落盘，下次会话创建后由 [_startSession] 读取
  /// 自动补发（重启后亦保持）。
  Future<void> applyOutputSink(String sinkId) async {
    final engine = _engine;
    if (engine == null) return;
    await engine.sendCommand('set_sink', {'id': sinkId});
    // 新设备格式与旧 ring 不一致时，引擎会在已播放位置**重建管线**（见
    // mediaengine_switch_sink → mediaengine_stream_rebuild），运行时效果随旧
    // 管线丢失；与 seek 同理重放一次，保证换设备后音色/归一化音量不变。
    unawaited(applyAudioEffects());
  }

  // ── 会话记忆（关闭前最后一次现场：队列 + 位置 + 模式）───────────────

  /// seek：miniaudio 本地 seek（完整 WAV 已就绪，无需重启引擎重转码）。
  ///
  /// [offset] 为**绝对位置**（进度条/快捷键语义）；恢复续播会话（偏移 > 0）
  /// 时引擎 WAV 仅含 offset 之后的音频，命令需换算为 WAV 相对位置。
  ///
  /// 目标早于会话起始偏移时（如记忆恢复后把进度条往回拖），当前 WAV 不含
  /// 更早的音频，本地 seek 会卡在恢复点（回到 offset 处，音频无法后退）。
  /// 此时从目标位置重启引擎会话重新转码，恢复后可自由前后拖动。
  Future<void> seek(Duration offset) async {
    final engine = _engine;
    final src = state.source;
    if (engine == null || src == null) return;
    try {
      final targetMs = offset.inMilliseconds;
      if (targetMs < _sessionOffsetMs) {
        _log(
          'seek target earlier than session offset, restarting engine to retranscode: '
          '${targetMs}ms < ${_sessionOffsetMs}ms',
        );
        final wasPlaying = state.playing;
        _pendingPauseAfterReady = !wasPlaying;
        state = state.copyWith(buffering: true);
        final passthrough = ref.read(appPrefsProvider).passthrough;
        await _startSession(
          src,
          headers: engineHeadersForTrack(state.track),
          offsetMs: math.max(0, targetMs),
          bitrate: qualityBitrate[state.quality] ?? 128000,
          passthrough: passthrough,
        );
        // _startSession 已置 position = 新偏移，EngineReady/Playing 回填时长
        return;
      }
      final relMs = targetMs - _sessionOffsetMs;
      await engine.seek(Duration(milliseconds: relMs));
      // 流式会话的 seek 在引擎内**重建管线**（新管线按初始 cfg 建立）：运行时
      // 下发的 EQ / PEQ / 低频 / 限幅 / 响度归一化 / 变速只作用于旧管线实例，
      // 会随旧管线销毁而失效。命令 FIFO 按序处理，这里紧跟 seek 重放一次即可
      // 落到新管线——否则拖进度条后音色、音量（响度归一化）与起播时不一致，
      // 播放速度也会被悄悄还原成 1.0。
      unawaited(applyAudioEffects());
      // 立即回填绝对位置（引擎 seek 后首帧位置事件前，UI 不闪回 0:00）
      state = state.copyWith(position: offset);
      _log('seek ok: ${targetMs}ms');
    } catch (e) {
      _pendingPauseAfterReady = false;
      _log('seek failed: $e');
      rethrow;
    }
  }

  /// 停止（停引擎；播放器随引擎终止）。
  @override
  Future<void> stop() async {
    // 作废排队/在途的 load（含内存源整首下载完成后不再续播；见 loading.load 的
    // gen 校验）。注意 stop 后仍会经用户再触发 load，gen 单调递增无副作用。
    _loadGen++;
    _sessionOffsetMs = 0;
    _pendingPauseAfterReady = false;
    // 用户主动停止：快照保护解除（paused 可落盘，覆盖自动续播现场）
    _autoResumeInFlight = false;
    _retryableSnapshot = null;
    await _stopEngine();
    // 显式停止（无后续会话）：释放本 isolate 对引擎库的会话引用，令 mediaengine
    // 在所有 isolate 引用归零后真正卸载（播放中/切歌不释放，避免 unmap 引擎线程）。
    // M7：若池正处于空闲温存（warm_info armed），延迟到池被 reap/不再 armed 后
    // 再释放，避免 dlclose 卸载仍在运行池线程的库代码；新播放开始会取消延迟。
    EraWarmKeeper.instance.requestReleaseLibrary();
    state = state.copyWith(
      source: null,
      title: null,
      subtitle: null,
      trackId: null,
      track: null,
      sessionId: null,
      playing: false,
      position: Duration.zero,
      fft: null,
      buffering: false,
      transitioning: false,
    );
    _log('stopped');
  }

  /// 降频协商（engine-event-push-plan §4.1）：按节能档位向引擎请求位置事件
  /// 间隔（normal 50 / minimized 500 / unfocused+screenOff 1000）。引擎未
  /// 就绪时忽略——转码期协商被 C 侧记录，播放器启动即应用。
  /// 恢复前台（≤50ms）时顺带拉一次 get_status 精确对齐位置/歌词。
  Future<void> setEngineEventInterval(int intervalMs) {
    final engine = _engine;
    if (engine == null) return Future.value();
    if (intervalMs <= 50) {
      // ignore: discarded_futures
      unawaited(engine.requestStatus());
    }
    return engine.setEventInterval(intervalMs);
  }

  /// 播放/暂停切换（引擎 stdin 命令；音量/EQ 引擎参数化后续接入）。
  ///
  /// 恢复的暂停态会话（引擎未运行但有当前曲）点播放时，从保存位置续播。
  void toggle() {
    final engine = _engine;
    if (engine == null) {
      final track = state.currentQueueTrack;
      if (track == null || state.playing) return;
      // 曲尾边界：位置已到/越过整曲末尾（如睡眠定时在曲尾停住）→ 从头重放，
      // 否则会从末尾续播、瞬间再次结束。
      var offsetMs = state.position.inMilliseconds;
      final durMs = state.duration.inMilliseconds;
      if (durMs > 0 && offsetMs >= durMs) offsetMs = 0;
      _log('resume from saved position: ${track.title} @${offsetMs}ms');
      // ignore: discarded_futures
      unawaited(_resumeFrom(track, offsetMs: offsetMs));
      return;
    }
    if (state.playing) {
      engine.pause();
      state = state.copyWith(playing: false);
    } else {
      engine.play();
      state = state.copyWith(playing: true);
    }
    _syncSpectrumPush();
  }

  /// 睡眠定时「播完当前曲再暂停」开关（见 [_stopAtTrackEnd]）。
  ///
  /// 置位后，当前曲自然播放到末尾时 [PlaybackNotifier] 会停在原地并递增
  /// [PlaybackState.trackEndStopCount]，**不**自动切下一曲。用户手动切歌
  /// （[playNext] / [playAt]）不经过该路径。
  bool get stopAtTrackEnd => _stopAtTrackEnd;
  set stopAtTrackEnd(bool value) => _stopAtTrackEnd = value;

  /// 显式暂停（睡眠定时 / 系统事件调用）。
  ///
  /// 与 [toggle] 的关键区别：**不依赖当前状态取反**——定时触发瞬间若正处于
  /// 切歌 / 缓冲过渡（`playing` 恰为 false），`toggle` 会把「本应暂停」变成
  /// 恢复播放，导致定时形同虚设。已在暂停态则无事发生（幂等）。
  void pause() {
    if (!state.playing) return;
    _engine?.pause();
    state = state.copyWith(playing: false, buffering: false);
    _syncSpectrumPush();
  }
}
