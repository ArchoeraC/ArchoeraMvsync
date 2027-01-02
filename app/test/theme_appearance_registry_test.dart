// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 主题色来源 / 外观风格注册表守卫：
/// - 注册表 id 与偏好白名单必须一致，避免设置里能选到未注册项、或注册了
///   却无法持久化；
/// - 未知 id 一律回退 `default` / `solid`（旧数据/降级安全）；
/// - 来源映射与外观生效条件保持既有行为。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/app/appearance_styles/appearance_style_registry.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/stores/prefs_appearance.dart' as prefs;
import 'package:archoera_mvsync/theme/theme_sources/theme_source_registry.dart';
import 'package:archoera_mvsync/theme/theme_sources/theme_source_style.dart';

void main() {
  group('registry structure', () {
    test('theme source ids match the prefs whitelist', () {
      final ids = themeSources.map((source) => source.id).toSet();
      expect(ids, equals(prefs.themeSourceIds));
    });

    test('appearance style ids match the prefs whitelist', () {
      final ids = appearanceStyles.map((style) => style.id).toSet();
      expect(ids, equals(prefs.appearanceStyleIds));
    });

    test('theme source ids are unique', () {
      final ids = themeSources.map((source) => source.id).toList();
      expect(ids.toSet().length, ids.length);
    });

    test('appearance style ids are unique', () {
      final ids = appearanceStyles.map((style) => style.id).toList();
      expect(ids.toSet().length, ids.length);
    });

    test('an unknown theme source falls back to default', () {
      expect(themeSourceStyleFor('default').id, 'default');
      expect(themeSourceStyleFor('custom').id, 'custom');
      expect(themeSourceStyleFor('cover').id, 'cover');
      expect(themeSourceStyleFor('solid').id, 'solid');
      expect(themeSourceStyleFor('not-a-source').id, 'default');
      expect(themeSourceStyleFor('').id, 'default');
    });

    test('an unknown appearance style falls back to solid', () {
      expect(appearanceStyleFor('solid').id, 'solid');
      expect(appearanceStyleFor('image').id, 'image');
      expect(appearanceStyleFor('not-a-style').id, 'solid');
      expect(appearanceStyleFor('').id, 'solid');
    });
  });

  group('theme source mapping', () {
    const systemAccent = Color(0xFF3366CC);
    const coverAccent = Color(0xFFCC6633);
    const customAccent = Color(0xFF33CC66);
    final customPrefs = AppPrefs(
      initialData: {prefs.accentKey: customAccent.toARGB32()},
    );
    final defaultPrefs = AppPrefs();
    final context = ThemeSourceContext(
      prefs: defaultPrefs,
      systemAccent: systemAccent,
      coverAccent: coverAccent,
    );

    test('default → systemAccent', () {
      expect(
        themeSourceStyleFor('default').accentSeed(context),
        equals(systemAccent),
      );
    });

    test('custom → prefs.accentColor', () {
      expect(
        themeSourceStyleFor('custom')
            .accentSeed(ThemeSourceContext(prefs: customPrefs)),
        equals(customAccent),
      );
    });

    test('cover → coverAccent', () {
      expect(
        themeSourceStyleFor('cover').accentSeed(context),
        equals(coverAccent),
      );
    });

    test('solid -> null with solid=true', () {
      final solid = themeSourceStyleFor('solid');
      expect(solid.accentSeed(context), isNull);
      expect(solid.solid, isTrue);
      for (final id in ['default', 'custom', 'cover']) {
        expect(themeSourceStyleFor(id).solid, isFalse);
      }
    });

    test('setting visibility flags', () {
      expect(themeSourceStyleFor('custom').allowsCustomAccent, isTrue);
      expect(themeSourceStyleFor('cover').usesCoverAccent, isTrue);
      for (final id in ['default', 'solid']) {
        expect(themeSourceStyleFor(id).allowsCustomAccent, isFalse);
        expect(themeSourceStyleFor(id).usesCoverAccent, isFalse);
      }
    });

    test('only default subscribes to the system accent color', () {
      expect(themeSourceStyleFor('default').usesSystemAccent, isTrue);
      for (final id in ['custom', 'cover', 'solid']) {
        expect(themeSourceStyleFor(id).usesSystemAccent, isFalse);
      }
    });
  });

  group('appearance style', () {
    test('image uses the image background, solid does not', () {
      expect(appearanceStyleFor('image').usesImageBackground, isTrue);
      expect(appearanceStyleFor('solid').usesImageBackground, isFalse);
    });

    test('effectiveImageBackground=false without a background image', () {
      final empty = AppPrefs();
      expect(
        appearanceStyleFor('image').effectiveImageBackground(empty),
        isFalse,
      );
      expect(
        appearanceStyleFor('solid').effectiveImageBackground(empty),
        isFalse,
      );

      final withImage = AppPrefs(
        initialData: {prefs.backgroundImageKey: '/tmp/background.png'},
      );
      expect(
        appearanceStyleFor('image').effectiveImageBackground(withImage),
        isTrue,
      );
      expect(
        appearanceStyleFor('solid').effectiveImageBackground(withImage),
        isFalse,
      );
    });
  });

  group('image background prefs', () {
    AppPrefs base() => AppPrefs(
      initialData: {
        prefs.appearanceStyleKey: 'image',
        prefs.backgroundImageKey: '/tmp/bg.png',
        prefs.backgroundBlurKey: 10,
        prefs.backgroundDimKey: 0.5,
        prefs.backgroundScaleKey: 1.4,
      },
    );

    test('adjusting blur/mask/scale only keeps the chosen background image', () {
      final blurred = base().copyWithBackground(blur: 30);
      expect(blurred.backgroundImage, '/tmp/bg.png');
      expect(blurred.backgroundBlur, 30);
      expect(blurred.backgroundDim, 0.5);
      expect(blurred.backgroundScale, 1.4);
      expect(
        appearanceStyleFor(blurred.appearanceStyle)
            .effectiveImageBackground(blurred),
        isTrue,
      );

      final dimmed = base().copyWithBackground(dim: 0.7);
      expect(dimmed.backgroundImage, '/tmp/bg.png');
      expect(dimmed.backgroundDim, 0.7);

      final scaled = base().copyWithBackground(scale: 1.8);
      expect(scaled.backgroundImage, '/tmp/bg.png');
      expect(scaled.backgroundScale, 1.8);

      final untouched = base().copyWithBackground();
      expect(untouched.backgroundImage, '/tmp/bg.png');
      expect(untouched.backgroundBlur, 10);
    });

    test('the background image is removed only on an explicit clear', () {
      final cleared = base().copyWithBackground(clearImage: true);
      expect(cleared.backgroundImage, isNull);
      expect(cleared.data.containsKey(prefs.backgroundImageKey), isFalse);
      expect(
        appearanceStyleFor(cleared.appearanceStyle)
            .effectiveImageBackground(cleared),
        isFalse,
      );
    });

    test('picking a new image replaces the old path', () {
      final replaced = base().copyWithBackground(image: '/tmp/bg2.png');
      expect(replaced.backgroundImage, '/tmp/bg2.png');
    });
  });

  group('prefs whitelist', () {
    test('an illegal themeSource reads back as default and is not written', () {
      final bad = AppPrefs(initialData: {prefs.themeSourceKey: 'nope'});
      expect(bad.themeSource, 'default');
      expect(bad.copyWithThemeSource('nope').themeSource, 'default');
      expect(bad.copyWithThemeSource('cover').themeSource, 'cover');
    });

    test('an illegal appearanceStyle reads back as solid and is not written', () {
      final bad = AppPrefs(initialData: {prefs.appearanceStyleKey: 'nope'});
      expect(bad.appearanceStyle, 'solid');
      expect(bad.copyWithAppearanceStyle('nope').appearanceStyle, 'solid');
      expect(bad.copyWithAppearanceStyle('image').appearanceStyle, 'image');
    });
  });
}
