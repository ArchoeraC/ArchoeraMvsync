// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 睡眠定时偏好回归测试：预设的归一化（去重/夹取/删光）、
/// 键缺失回退默认、自定义分钟数的合法性。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';

void main() {
  group('sleepTimerPresets', () {
    test('a missing key falls back to 15/30/60/90', () {
      expect(AppPrefs().sleepTimerPresets, defaultSleepTimerPresets);
    });

    test('dedupes, clamps to 1..600, ignores illegal entries', () {
      final p = AppPrefs(
        initialData: {
          sleepTimerPresetsKey: [30, 30, 0, 999, 'x', 45.6, 600, 1],
        },
      );
      // 0→1、999→600、45.6→46、'x' 忽略、30 去重。
      expect(p.sleepTimerPresets, [30, 1, 600, 46]);
    });

    test('an empty list is valid (the user cleared all presets, no fallback to defaults)', () {
      final p = AppPrefs(initialData: {sleepTimerPresetsKey: const <int>[]});
      expect(p.sleepTimerPresets, isEmpty);
    });

    test('copyWith round-trips the list', () {
      final p = AppPrefs().copyWithSleepTimerPresets([5, 10, 20]);
      expect(p.sleepTimerPresets, [5, 10, 20]);
    });
  });

  group('sleepTimerCustomMinutes', () {
    test('returns null when unset', () {
      expect(AppPrefs().sleepTimerCustomMinutes, isNull);
    });

    test('valid values returned, out of range returns null', () {
      expect(
        AppPrefs(initialData: {sleepTimerCustomMinutesKey: 25})
            .sleepTimerCustomMinutes,
        25,
      );
      expect(
        AppPrefs(initialData: {sleepTimerCustomMinutesKey: 0})
            .sleepTimerCustomMinutes,
        isNull,
      );
      expect(
        AppPrefs(initialData: {sleepTimerCustomMinutesKey: 999})
            .sleepTimerCustomMinutes,
        isNull,
      );
    });

    test('copyWith clamps to 1..600', () {
      expect(
        AppPrefs().copyWithSleepTimerCustomMinutes(0).sleepTimerCustomMinutes,
        1,
      );
      expect(
        AppPrefs().copyWithSleepTimerCustomMinutes(999).sleepTimerCustomMinutes,
        600,
      );
    });
  });
}
