// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../mcp_tools.dart';

extension McpPreferencesActions on McpActions {
  Map<String, Object?> appInfo() => {
    'name': 'ArchoeraMvsync',
    'version': appVersion,
    'platform': Platform.operatingSystem,
  };

  /// 偏好只读视图；[keys] 非空时仅返回其中包含的键。
  ///
  /// 敏感键（含 key/secret/token/password/cookie/credential）一律剔除，
  /// 即使调用方显式点名也不返回。
  Map<String, Object?> preferences({List<String>? keys}) {
    const sensitive = [
      'key',
      'secret',
      'token',
      'password',
      'cookie',
      'credential',
    ];
    final out = <String, Object?>{};
    _prefs.data.forEach((k, v) {
      if (keys != null && !keys.contains(k)) return;
      final lower = k.toLowerCase();
      if (sensitive.any(lower.contains)) return;
      out[k] = v;
    });
    return {'values': out};
  }

  // ── 睡眠定时（播放） ─────────────────────────────────────────

  /// 设置睡眠定时：`minutes > 0` 为倒计时；`endOfTrack` 为「播完当前曲」。
  Object? setSleepTimer({int? minutes, bool endOfTrack = false}) {
    final notifier = _ref.read(sleepTimerProvider.notifier);
    if (endOfTrack) {
      notifier.startEndOfTrack();
      return const {'ok': true, 'mode': 'endOfTrack'};
    }
    if (minutes == null || minutes <= 0) {
      throw const McpActionException(
        'invalid_argument',
        '需要 minutes > 0，或 endOfTrack = true',
      );
    }
    notifier.startDuration(Duration(minutes: minutes));
    return {'ok': true, 'mode': 'duration', 'minutes': minutes};
  }

  Object? cancelSleepTimer() {
    _ref.read(sleepTimerProvider.notifier).cancel();
    return _ok();
  }

  // ── 外观（主题） ─────────────────────────────────────────────

  Object? setThemeMode(String mode) {
    final parsed = switch (mode) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      'system' => ThemeMode.system,
      _ => null,
    };
    if (parsed == null) {
      throw const McpActionException(
        'invalid_argument',
        'mode 必须是 light / dark / system 之一',
      );
    }
    _ref.read(themeModeProvider.notifier).setMode(parsed);
    return {'ok': true, 'mode': mode};
  }
}
