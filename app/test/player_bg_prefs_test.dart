// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放页背景偏好读写测试。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';

void main() {
  group('player page background preference', () {
    test('gradient by default with speed 3', () {
      final prefs = AppPrefs();
      expect(prefs.playerBgType, defaultPlayerBgType);
      expect(prefs.playerBgType, 'gradient');
      expect(prefs.playerBgRippleSpeed, defaultPlayerBgRippleSpeed);
    });

    test('copyWithPlayerBackground round-trips', () {
      final prefs = AppPrefs().copyWithPlayerBackground(
        type: 'solid',
        rippleSpeed: 5,
      );
      expect(prefs.playerBgType, 'solid');
      expect(prefs.playerBgRippleSpeed, 5);
    });

    test('an illegal type is not persisted (falls back to default) and speed is clamped to 1-6', () {
      final prefs = AppPrefs().copyWithPlayerBackground(
        type: 'bogus',
        rippleSpeed: 99,
      );
      expect(prefs.playerBgType, 'gradient');
      expect(prefs.playerBgRippleSpeed, 6);

      final low = AppPrefs().copyWithPlayerBackground(rippleSpeed: -3);
      expect(low.playerBgRippleSpeed, 1);
    });

    test('adaptive quality is on by default and copyWith round-trips', () {
      final prefs = AppPrefs();
      expect(prefs.adaptiveRenderQuality, defaultAdaptiveRenderQuality);
      expect(prefs.adaptiveRenderQuality, isTrue);
      expect(
        AppPrefs().copyWithAdaptiveRenderQuality(false).adaptiveRenderQuality,
        isFalse,
      );
    });
  });
}
