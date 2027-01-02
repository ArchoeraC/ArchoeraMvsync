// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 歌词偏好测试：高亮跟随全局主题色开关。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';

void main() {
  group('lyricEngine', () {
    test('three modes: default / lyrics wall / AMLL', () {
      expect(AppPrefs().lyricEngine, 'legacy');
      expect(
        AppPrefs(initialData: {lyricEngineKey: 'wall'}).lyricEngine,
        'wall',
      );
      expect(
        AppPrefs(initialData: {lyricEngineKey: 'amll'}).lyricEngine,
        'amll',
      );
    });

    test('invalid values fall back to default', () {
      expect(
        AppPrefs(initialData: {lyricEngineKey: 'unknown'}).lyricEngine,
        'legacy',
      );
    });
  });

  group('lyricFollowAccent', () {
    test('off by default', () {
      expect(AppPrefs().lyricFollowAccent, isFalse);
    });

    test('can be enabled without affecting the stored hand-tuned highlight color', () {
      final base = AppPrefs().copyWithLyricStyle(playedColor: 0xFF112233);
      expect(base.lyricPlayedColor, 0xFF112233);

      final on = base.copyWithLyricStyle(followAccent: true);
      expect(on.lyricFollowAccent, isTrue);
      // 手动颜色仍保留，关闭开关后即可恢复。
      expect(on.lyricPlayedColor, 0xFF112233);

      final off = on.copyWithLyricStyle(followAccent: false);
      expect(off.lyricFollowAccent, isFalse);
    });
  });

  group('amllBlurQuality (blur tier)', () {
    test('auto by default (automatic, with a frame budget fallback)', () {
      expect(AppPrefs().amllBlurQuality, 'auto');
    });

    test('all four tiers round-trip through storage', () {
      for (final q in amllBlurQualities) {
        expect(AppPrefs().copyWithAmll(blurQuality: q).amllBlurQuality, q);
      }
    });

    test('invalid / unknown values fall back to auto without persisting junk', () {
      expect(
        AppPrefs(initialData: {amllBlurQualityKey: 'bogus'}).amllBlurQuality,
        'auto',
      );
      expect(
        AppPrefs().copyWithAmll(blurQuality: 'bogus').amllBlurQuality,
        'auto',
      );
    });

    test('legacy amll.enableBlur=false migrates to off and the new key wins', () {
      expect(
        AppPrefs(initialData: {amllEnableBlurKey: false}).amllBlurQuality,
        'off',
      );
      expect(
        AppPrefs(initialData: {amllEnableBlurKey: true}).amllBlurQuality,
        'auto',
      );
      // 新键存在时忽略旧键（老用户改过设置也不受影响）。
      expect(
        AppPrefs(
          initialData: {
            amllEnableBlurKey: false,
            amllBlurQualityKey: 'quality',
          },
        ).amllBlurQuality,
        'quality',
      );
    });
  });

  group('AMLL DB online TTML lyrics preference', () {
    test('off by default with the default server template', () {
      final p = AppPrefs();
      expect(p.lyricEnableOnlineTtml, isFalse);
      expect(p.lyricAmllDbServer, defaultAmllDbServer);
    });

    test('the switch and the server template round-trip through storage', () {
      final p = AppPrefs().copyWithLyricTtml(
        enable: true,
        server: 'https://x/%p/%s.ttml',
      );
      expect(p.lyricEnableOnlineTtml, isTrue);
      expect(p.lyricAmllDbServer, 'https://x/%p/%s.ttml');
      expect(p.copyWithLyricTtml(enable: false).lyricEnableOnlineTtml, isFalse);
    });

    test('an invalid template (missing %p/%s or empty) falls back to default without persisting junk', () {
      expect(
        AppPrefs(initialData: {lyricAmllDbServerKey: 'https://x/%s.ttml'})
            .lyricAmllDbServer,
        defaultAmllDbServer,
      );
      expect(
        AppPrefs(initialData: {lyricAmllDbServerKey: '   '}).lyricAmllDbServer,
        defaultAmllDbServer,
      );
      expect(
        AppPrefs().copyWithLyricTtml(server: 'nope').lyricAmllDbServer,
        defaultAmllDbServer,
      );
    });
  });

  group('word-level duet mixing switch', () {
    test('on by default, can be turned off and written back', () {
      expect(AppPrefs().lyricDuetMix, isTrue);
      final off = AppPrefs().copyWithLyricDuetMix(false);
      expect(off.lyricDuetMix, isFalse);
      expect(off.data[lyricDuetMixKey], isFalse);
      expect(off.copyWithLyricDuetMix(true).lyricDuetMix, isTrue);
    });
  });
}
