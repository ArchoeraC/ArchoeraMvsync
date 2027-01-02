// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 外观扩展偏好与主题包测试。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/stores/appearance_presets.dart';

void main() {
  test('background refine/blend/fade/mask/artwork style defaults and clamping', () {
    final p = AppPrefs();
    expect(p.playerBgDim, 0.5);
    expect(p.playerBgBlurRadius, 45);
    expect(p.playerBgSaturation, 1.2);
    expect(p.playerBgCoverToneContrast, 0.25);
    expect(p.playerBgHybridEffect, 'titanium');
    expect(p.playerBgHybridOpacity, 0.65);
    expect(p.playerBgFadeMs, 200);
    expect(p.playerBgFadeCurve, 'ease');
    expect(p.playerBgFluidRenderer, 'mesh');
    expect(p.playerScrimPreset, 'auto');
    expect(p.playerCoverStyle, 'normal');

    final q = AppPrefs().copyWithPlayerBackground(
      type: 'hybrid',
      dim: 9,
      blurRadius: -1,
      saturation: 9,
      coverToneContrast: 9,
      hybridEffect: 'bogus',
      hybridOpacity: 9,
      fadeMs: 9999,
      fadeCurve: 'bogus',
      fluidRenderer: 'bogus',
      scrimPreset: 'strong',
      coverStyle: 'vinyl',
    );
    expect(q.playerBgType, 'hybrid');
    expect(q.playerBgDim, 0.9);
    expect(q.playerBgBlurRadius, 0);
    expect(q.playerBgSaturation, 2);
    expect(q.playerBgCoverToneContrast, 1);
    expect(q.playerBgHybridEffect, 'titanium');
    expect(q.playerBgHybridOpacity, 1);
    expect(q.playerBgFadeMs, 1000);
    expect(q.playerBgFadeCurve, 'ease');
    expect(q.playerBgFluidRenderer, 'mesh');
    expect(q.playerScrimPreset, 'strong');
    expect(q.playerCoverStyle, 'vinyl');
  });

  test('new background/spectrum/transition ids match the registry whitelist', () {
    expect(playerBgTypes, containsAll(['coverGradient', 'hybrid']));
    expect(spectrumStyles, containsAll(['mirrorBars', 'ring']));
    expect(transitionStyles, containsAll(['zoom', 'blur']));
  });

  test('palette fluid renderers round-trip and unknown ids fall back', () {
    for (final id in const ['twist', 'aurora', 'metaball', 'marbling']) {
      final p = AppPrefs().copyWithPlayerBackground(fluidRenderer: id);
      expect(p.playerBgFluidRenderer, id);
    }
    expect(
      AppPrefs().copyWithPlayerBackground(fluidRenderer: 'bogus')
          .playerBgFluidRenderer,
      'mesh',
    );
  });

  test('OLED/high contrast/density/rounded corners/window material prefs round-trip', () {
    final p = AppPrefs().copyWithThemeExtras(
      oledBlack: true,
      highContrast: true,
      windowMaterial: 'mica',
      uiDensity: 'compact',
      uiRadiusScale: 9,
    );
    expect(p.oledBlack, isTrue);
    expect(p.highContrast, isTrue);
    expect(p.windowMaterial, 'mica');
    expect(p.uiDensity, 'compact');
    expect(p.uiRadiusScale, 1.5);
  });

  test('lyrics typography theme presets', () {
    final p = AppPrefs().copyWithLyricTypography('compact');
    expect(p.lyricTypography, 'compact');
    expect(p.lyricTypographySpec.fontSizeScale, lessThan(1));
    expect(p.lyricTypographySpec.lineHeightScale, lessThan(1));
    final centered = AppPrefs().copyWithLyricTypography('centered');
    expect(centered.lyricTypographySpec.align, isNotNull);
    expect(
      AppPrefs().copyWithLyricTypography('bogus').lyricTypography,
      'default',
    );
  });

  test('the theme pack snapshot holds appearance keys only and applying ignores illegal keys', () {
    final prefs = AppPrefs(
      initialData: {
        'player.bgType': 'titanium',
        'appearance.oledBlack': true,
        'audio.volume': 0.4,
      },
    );
    final snap = snapshotAppearance(prefs);
    expect(snap['player.bgType'], 'titanium');
    expect(snap['appearance.oledBlack'], isTrue);
    expect(snap.containsKey('audio.volume'), isFalse);

    final applied = applyAppearancePresetToData(prefs.data, {
      'player.bgType': 'hybrid',
      'audio.volume': 0.9,
      'not.allowed': 1,
    });
    expect(applied['player.bgType'], 'hybrid');
    expect(applied['audio.volume'], 0.4);
    expect(applied.containsKey('not.allowed'), isFalse);
    expect(builtinAppearancePresets.length, 5);
  });
}
