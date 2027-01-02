// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 流沙背景偏好读写测试。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';

void main() {
  group('quicksand background prefs', () {
    test('defaults align with upstream TitaniumRendererOptions', () {
      final prefs = AppPrefs();
      expect(prefs.playerBgTitaniumPaletteAlgorithm, 'auto');
      expect(prefs.playerBgTitaniumGrain, 0.7);
      expect(prefs.playerBgTitaniumSparkle, 0.75);
      expect(prefs.playerBgTitaniumSheen, 0.5);
      expect(prefs.playerBgTitaniumMetalness, 0.35);
      expect(prefs.playerBgTitaniumCrestShiftMs, 2000);
      expect(prefs.playerBgTitaniumDithering, isTrue);
    });

    test('the titanium type is accepted', () {
      final prefs = AppPrefs().copyWithPlayerBackground(type: 'titanium');
      expect(prefs.playerBgType, 'titanium');
    });

    test('copyWithPlayerBackground reads and writes quicksand params', () {
      final prefs = AppPrefs().copyWithPlayerBackground(
        type: 'titanium',
        titaniumPaletteAlgorithm: 'octtree',
        titaniumGrain: 0.2,
        titaniumSparkle: 0.9,
        titaniumSheen: 0.4,
        titaniumMetalness: 0.8,
        titaniumCrestShiftMs: 4200,
        titaniumDithering: false,
      );
      expect(prefs.playerBgTitaniumPaletteAlgorithm, 'octtree');
      expect(prefs.playerBgTitaniumGrain, 0.2);
      expect(prefs.playerBgTitaniumSparkle, 0.9);
      expect(prefs.playerBgTitaniumSheen, 0.4);
      expect(prefs.playerBgTitaniumMetalness, 0.8);
      expect(prefs.playerBgTitaniumCrestShiftMs, 4200);
      expect(prefs.playerBgTitaniumDithering, isFalse);
    });

    test('quicksand params converge in range and illegal algorithms fall back', () {
      final high = AppPrefs().copyWithPlayerBackground(
        titaniumGrain: 9,
        titaniumSparkle: -2,
        titaniumSheen: 3,
        titaniumMetalness: -1,
        titaniumCrestShiftMs: 99999,
        titaniumPaletteAlgorithm: 'bogus',
      );
      expect(high.playerBgTitaniumGrain, 1);
      expect(high.playerBgTitaniumSparkle, 0);
      expect(high.playerBgTitaniumSheen, 1);
      expect(high.playerBgTitaniumMetalness, 0);
      expect(high.playerBgTitaniumCrestShiftMs, 6000);
      expect(high.playerBgTitaniumPaletteAlgorithm, 'auto');

      final low = AppPrefs().copyWithPlayerBackground(titaniumCrestShiftMs: 1);
      expect(low.playerBgTitaniumCrestShiftMs, 300);
    });
  });
}
