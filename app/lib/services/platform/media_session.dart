// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 系统媒体会话宿主（facade §7.3 / bridge §3.5 P2）：
/// 把 `playbackProvider` 状态同步到 OS 媒体会话（MPRIS/SMTC/Now Playing），
/// 并把 OS 派发的媒体命令（媒体键/蓝牙 AVRCP/桌面面板）转回播放控制器。
///
/// 仅依赖 `SystemMedia` 接口；桥接缺能力时为空实现，静默降级。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../stores/app_prefs.dart';
import '../../widgets/common/toast.dart';
import '../log/log.dart';
import '../playback/playback_notifier.dart';
import '../playback/playback_state.dart';
import 'platform_capabilities.dart';
import 'platform_failure.dart';
import 'system_media.dart';

/// 媒体会话宿主：挂载即开始同步；随 ProviderScope 释放。
class MediaSessionHost extends ConsumerStatefulWidget {
  const MediaSessionHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<MediaSessionHost> createState() => _MediaSessionHostState();
}

class _MediaSessionHostState extends ConsumerState<MediaSessionHost> {
  late final SystemMedia _media = ref.read(platformCapabilitiesProvider).media;
  StreamSubscription<MediaEvent>? _cmdSub;
  StreamSubscription<PlatformCapabilityFailure>? _failSub;

  String? _trackKey;
  int _lastDurationMs = 0;
  MediaPlaybackState _lastState = MediaPlaybackState.stopped;
  String? _lastSessionId;
  int _lastPosMs = 0;
  double _lastVolume = -1;
  bool? _lastShuffle;
  String? _lastRepeat;
  bool _lostToasted = false;

  /// 媒体会话同步是否启用（设置「系统媒体会话」；关闭时清空并忽略命令）。
  bool _active = false;

  @override
  void initState() {
    super.initState();
    _cmdSub = _media.commands.listen(_onCommand);
    _failSub = _media.failures.listen((f) {
      if (f.lost && !_lostToasted) {
        _lostToasted = true;
        toast(
          ref.read(l10nProvider).toastMediaSessionLost,
          type: ToastType.warning,
        );
      } else if (!f.lost) {
        Log.e('media', 'platform capability failed: $f');
      }
    });
    // 初始同步（应用启动即恢复的播放状态）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(appPrefsProvider).mediaSessionEnabled) {
        _sync(ref.read(playbackProvider));
      }
    });
  }

  @override
  void dispose() {
    _cmdSub?.cancel();
    _failSub?.cancel();
    super.dispose();
  }

  void _onCommand(MediaEvent e) {
    if (!_active) return;
    final n = ref.read(playbackProvider.notifier);
    final s = ref.read(playbackProvider);
    switch (e) {
      case MediaCommandEvent(:final command):
        switch (command) {
          case MediaCommand.play:
            if (!s.playing) n.toggle();
          case MediaCommand.pause:
            if (s.playing) n.toggle();
          case MediaCommand.toggle:
            n.toggle();
          case MediaCommand.stop:
            unawaited(n.stop());
          case MediaCommand.next:
            unawaited(n.playNext());
          case MediaCommand.previous:
            unawaited(n.playPrevious());
        }
      case MediaSeekEvent(:final offsetMs):
        unawaited(n.seek(s.position + Duration(milliseconds: offsetMs)));
      case MediaSeekToEvent(:final positionMs):
        unawaited(n.seek(Duration(milliseconds: positionMs)));
      case MediaVolumeEvent(:final volume):
        unawaited(n.setVolume(volume));
      case MediaShuffleEvent(:final enabled):
        n.setShuffle(enabled);
      case MediaRepeatModeEvent(:final mode):
        n.setRepeatMode(switch (mode) {
          MediaRepeatMode.off => 'off',
          MediaRepeatMode.list => 'list',
          MediaRepeatMode.one => 'one',
        });
    }
  }

  /// 元数据时长：引擎上报的 duration 优先；尚未就绪时回退曲目自带的时长，
  /// 避免切歌瞬间把「时长未知」推给系统（mpris:length / SMTC 时间轴缺失）。
  static int _durationMsOf(PlaybackState s) {
    if (s.duration.inMilliseconds > 0) return s.duration.inMilliseconds;
    final trackMs = s.track?.duration ?? 0;
    return trackMs > 0 ? trackMs : 0;
  }

  /// 同步曲目元数据 + 播放态；位置仅在状态/会话变化或跳变 >1.5s 时推送，
  /// 避免 50ms 位置事件反复刷 PropertiesChanged（原生侧自行外推位置）。
  void _sync(PlaybackState s) {
    final trackKey = '${s.source}|${s.title}|${s.subtitle}|${s.trackId}';
    final durationMs = _durationMsOf(s);
    final trackChanged = trackKey != _trackKey;
    // 时长常在切歌后才由引擎回填（load 先把 duration 归零），必须单独检测，
    // 否则首个 setNowPlaying 的 duration 为 null，系统侧时长永久缺失。
    if (trackChanged ||
        (s.source != null && durationMs != _lastDurationMs)) {
      _trackKey = trackKey;
      _lastDurationMs = durationMs;
      if (s.source == null) {
        unawaited(_media.clearNowPlaying());
      } else {
        unawaited(
          _media.setNowPlaying(
            NowPlayingTrack(
              title: s.title ?? s.source ?? '',
              artist: s.subtitle,
              album: s.track?.album?.name,
              durationMs: durationMs > 0 ? durationMs : null,
              artUrl: s.track?.cover ?? s.track?.album?.cover,
            ),
          ),
        );
      }
      // 切歌/时长补齐即推送一次播放态（含新位置基准：原生 set_track 会把位置重置为 0）
      _pushPlayback(s);
      return;
    }

    final state = s.playing
        ? MediaPlaybackState.playing
        : (s.sessionId == null
              ? MediaPlaybackState.stopped
              : MediaPlaybackState.paused);
    final jumped = (s.position.inMilliseconds - _lastPosMs).abs() > 1500;
    final volumeChanged = (s.volume - _lastVolume).abs() > 1e-6;
    final shuffleChanged = s.shuffle != _lastShuffle;
    final repeatChanged = s.repeatMode != _lastRepeat;
    if (state != _lastState ||
        s.sessionId != _lastSessionId ||
        jumped ||
        volumeChanged ||
        shuffleChanged ||
        repeatChanged) {
      _pushPlayback(s);
    }
  }

  static MediaRepeatMode _repeatModeOf(String mode) => switch (mode) {
    'one' => MediaRepeatMode.one,
    'off' => MediaRepeatMode.off,
    _ => MediaRepeatMode.list,
  };

  void _pushPlayback(PlaybackState s) {
    final state = s.playing
        ? MediaPlaybackState.playing
        : (s.sessionId == null
              ? MediaPlaybackState.stopped
              : MediaPlaybackState.paused);
    _lastState = state;
    _lastSessionId = s.sessionId;
    _lastPosMs = s.position.inMilliseconds;
    _lastVolume = s.volume;
    _lastShuffle = s.shuffle;
    _lastRepeat = s.repeatMode;
    unawaited(
      _media.setPlaybackState(
        state,
        positionMs: s.position.inMilliseconds,
        volume: s.volume,
        repeatMode: _repeatModeOf(s.repeatMode),
        shuffle: s.shuffle,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(
      appPrefsProvider.select((p) => p.mediaSessionEnabled),
    );
    if (enabled && !_active) {
      _active = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _sync(ref.read(playbackProvider));
      });
    } else if (!enabled && _active) {
      _active = false;
      unawaited(_media.clearNowPlaying());
      unawaited(_media.setPlaybackState(MediaPlaybackState.stopped));
    }
    if (enabled) {
      ref.listen(playbackProvider, (prev, next) => _sync(next));
    }
    return widget.child;
  }
}
