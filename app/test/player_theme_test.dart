// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放页主题隔离回归：全屏播放器固定暗色前景，不随应用「浅色模式」反色。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/app/player_theme.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/stores/providers.dart';
import 'package:archoera_mvsync/theme/cover_color.dart';

class _PrefsNotifier extends AppPrefsNotifier {
  _PrefsNotifier(this.mode, {this.highContrast = false});

  final String mode;
  final bool highContrast;

  @override
  AppPrefs build() => AppPrefs()
      .copyWithThemeMode(mode)
      // custom 来源不需要系统强调色，避免单测触碰平台桥接。
      .copyWithThemeSource('custom')
      .copyWithThemeExtras(highContrast: highContrast);
}

class _NullCoverColorNotifier extends CoverColorNotifier {
  @override
  Color? build() => null;
}

ThemeData _playerTheme(String mode, {bool highContrast = false}) {
  final container = ProviderContainer(
    overrides: [
      appPrefsProvider.overrideWith(
        () => _PrefsNotifier(mode, highContrast: highContrast),
      ),
      coverColorProvider.overrideWith(_NullCoverColorNotifier.new),
      systemAccentProvider.overrideWithValue(const AsyncData<Color?>(null)),
    ],
  );
  addTearDown(container.dispose);
  return container.read(playerThemeProvider);
}

void main() {
  test('the player keeps the dark theme in light mode (foreground stays bright)', () {
    final theme = _playerTheme('light');
    expect(theme.brightness, Brightness.dark);
    expect(theme.colorScheme.brightness, Brightness.dark);
    expect(
      theme.colorScheme.onSurface.computeLuminance(),
      greaterThan(0.5),
      reason: 'the foreground must be bright to avoid an inverted look on the dark background',
    );
  });

  test('the player theme is identical in dark and light mode', () {
    final light = _playerTheme('light');
    final dark = _playerTheme('dark');
    expect(light.brightness, dark.brightness);
    expect(light.colorScheme.onSurface, dark.colorScheme.onSurface);
    expect(light.colorScheme.surface, dark.colorScheme.surface);
  });

  test('the high contrast preference reaches the player theme (no longer dropped)', () {
    final normal = _playerTheme('dark');
    final contrast = _playerTheme('dark', highContrast: true);
    // 描边/分隔线在高对比下更亮更粗，次级前景更亮。
    expect(
      contrast.colorScheme.outline.computeLuminance(),
      greaterThan(normal.colorScheme.outline.computeLuminance()),
    );
    expect(
      contrast.colorScheme.onSurfaceVariant.computeLuminance(),
      greaterThan(normal.colorScheme.onSurfaceVariant.computeLuminance()),
    );
    expect(
      contrast.dividerTheme.thickness,
      greaterThan(normal.dividerTheme.thickness!),
    );
    expect(
      contrast.colorScheme.outlineVariant,
      isNot(normal.colorScheme.outlineVariant),
      reason: 'outlineVariant opacity should also tighten with high contrast',
    );
  });

  test('high contrast: input / scrollbar / slider / progress bar themes are strengthened too', () {
    final normal = _playerTheme('dark');
    final contrast = _playerTheme('dark', highContrast: true);

    // 输入框：普垂下无描边，高对比补上描边且聚焦描边更实。
    final normalEnabled =
        normal.inputDecorationTheme.enabledBorder! as OutlineInputBorder;
    final contrastEnabled =
        contrast.inputDecorationTheme.enabledBorder! as OutlineInputBorder;
    expect(normalEnabled.borderSide.style, BorderStyle.none);
    expect(contrastEnabled.borderSide.style, BorderStyle.solid);
    expect(
      (contrast.inputDecorationTheme.focusedBorder! as OutlineInputBorder)
          .borderSide
          .width,
      greaterThan(
        (normal.inputDecorationTheme.focusedBorder! as OutlineInputBorder)
            .borderSide
            .width,
      ),
    );

    // 高对比下滚条更粗更实。
    final normalThumb = normal.scrollbarTheme.thumbColor!.resolve({})!;
    final contrastThumb = contrast.scrollbarTheme.thumbColor!.resolve({})!;
    expect(normal.scrollbarTheme.thickness!.resolve({})!, 6);
    expect(contrast.scrollbarTheme.thickness!.resolve({})!, 8);
    expect(contrastThumb.a, greaterThan(normalThumb.a));

    // 滑块轨道更粗、未播放段更清楚。
    expect(
      contrast.sliderTheme.trackHeight,
      greaterThan(normal.sliderTheme.trackHeight!),
    );
    expect(
      contrast.sliderTheme.inactiveTrackColor!.a,
      greaterThan(normal.sliderTheme.inactiveTrackColor!.a),
    );
    expect(
      contrast.progressIndicatorTheme.linearTrackColor!.a,
      greaterThan(normal.progressIndicatorTheme.linearTrackColor!.a),
    );

    // 弹窗/菜单描边更粗。
    final normalDialog = normal.dialogTheme.shape! as RoundedRectangleBorder;
    final contrastDialog =
        contrast.dialogTheme.shape! as RoundedRectangleBorder;
    expect(contrastDialog.side.width, greaterThan(normalDialog.side.width));
  });
}
