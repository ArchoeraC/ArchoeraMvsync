// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../mcp_tools.dart';

extension McpPlaybackActions on McpActions {
  // ── 播放控制 ──────────────────────────────────────────────────

  Future<Object?> play() async {
    if (!_state.playing) _player.toggle();
    return _ok();
  }

  Future<Object?> pause() async {
    if (_state.playing) _player.toggle();
    return _ok();
  }

  Future<Object?> toggle() async {
    _player.toggle();
    return _ok();
  }

  Future<Object?> stop() async {
    await _player.stop();
    return _ok();
  }

  Future<Object?> nextTrack() async {
    await _player.playNext();
    return _ok();
  }

  Future<Object?> previousTrack() async {
    await _player.playPrevious();
    return _ok();
  }

  Future<Object?> seek(int positionMs) async {
    await _player.seek(Duration(milliseconds: positionMs));
    return _ok();
  }

  Future<Object?> setVolume(double volume) async {
    await _player.setVolume(volume.clamp(0.0, 1.0));
    return {'ok': true, 'volume': volume.clamp(0.0, 1.0)};
  }

  Object? setRepeatMode(String mode) {
    if (!repeatModeCycle.contains(mode)) {
      throw McpActionException(
        'invalid_argument',
        'mode 必须是 ${repeatModeCycle.join(' / ')} 之一',
      );
    }
    _player.setRepeatMode(mode);
    return {'ok': true, 'repeatMode': mode};
  }

  Object? setShuffle(bool enabled) {
    _player.setShuffle(enabled);
    return {'ok': true, 'shuffle': enabled};
  }

  Future<Object?> setQuality(String quality) async {
    if (!audioQualityLevels.contains(quality)) {
      throw McpActionException(
        'invalid_argument',
        'quality 必须是 ${audioQualityLevels.join(' / ')} 之一',
      );
    }
    await _player.setQuality(quality);
    return {'ok': true, 'quality': quality};
  }
}
