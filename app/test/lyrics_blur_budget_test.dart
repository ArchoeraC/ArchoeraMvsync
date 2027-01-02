// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 失焦「帧预算守卫」与档位解析的单元测试（纯函数，不需要 widget 环境）。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/widgets/player/lyrics_shared/lyrics_blur_budget.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_amll/lyrics_physics_wall.dart';

void main() {
  group('LyricsBlurBudget', () {
    test('no verdict before the window fills', () {
      final b = LyricsBlurBudget(windowFrames: 10, minJankFrames: 8);
      for (var i = 0; i < 9; i++) {
        expect(b.onFrame(30, uiMs: 2), isFalse);
      }
      expect(b.sampledFrames, 9);
    });

    test('degrade is only suggested once over-budget frames in the window reach the threshold', () {
      final b = LyricsBlurBudget(windowFrames: 10, minJankFrames: 8);
      var fired = false;
      // 7 帧超预算 + 3 帧正常 = 窗口满但不到阈值。
      for (var i = 0; i < 10; i++) {
        fired = b.onFrame(i < 7 ? 30 : 5, uiMs: 2) || fired;
      }
      expect(fired, isFalse, reason: 'only 7 over-budget frames (< 8)');
      expect(b.jankFrames, 7);

      // 再来 8 帧超预算（把窗口里的正常帧挤出去）→ 触发。
      for (var i = 0; i < 8 && !fired; i++) {
        fired = b.onFrame(30, uiMs: 2);
      }
      expect(fired, isTrue);
      expect(b.jankFrames, greaterThanOrEqualTo(8));
    });

    test('frames where the UI thread is also over budget are not counted (that is the UI, not the blur)', () {
      final b = LyricsBlurBudget(windowFrames: 10, minJankFrames: 6);
      for (var i = 0; i < 10; i++) {
        expect(b.onFrame(30, uiMs: 20), isFalse);
      }
      expect(b.jankFrames, 0);
    });

    test('reset clears the window', () {
      final b = LyricsBlurBudget(windowFrames: 4, minJankFrames: 4);
      for (var i = 0; i < 3; i++) {
        b.onFrame(30, uiMs: 1);
      }
      b.reset();
      expect(b.sampledFrames, 0);
      expect(b.jankFrames, 0);
    });
  });

  group('resolveLyricsBlurMode', () {
    test('auto: panel tier by default (constant layer count, weak-device friendly), disabled after degrading', () {
      expect(
        resolveLyricsBlurMode(
          quality: LyricsBlurQuality.auto,
          autoDegraded: false,
        ),
        LyricsBlurMode.panel,
      );
      expect(
        resolveLyricsBlurMode(
          quality: LyricsBlurQuality.auto,
          autoDegraded: true,
        ),
        LyricsBlurMode.off,
      );
    });

    test('fast -> panel, lite -> lightweight, quality -> per line, off -> disabled', () {
      expect(
        resolveLyricsBlurMode(
          quality: LyricsBlurQuality.fast,
          autoDegraded: false,
        ),
        LyricsBlurMode.panel,
      );
      expect(
        resolveLyricsBlurMode(
          quality: LyricsBlurQuality.lite,
          autoDegraded: false,
        ),
        LyricsBlurMode.lite,
      );
      expect(
        resolveLyricsBlurMode(
          quality: LyricsBlurQuality.quality,
          autoDegraded: false,
        ),
        LyricsBlurMode.perLine,
      );
      expect(
        resolveLyricsBlurMode(
          quality: LyricsBlurQuality.off,
          autoDegraded: false,
        ),
        LyricsBlurMode.off,
      );
    });

    test('explicit tiers skip auto downgrade (the user decides)', () {
      expect(
        resolveLyricsBlurMode(
          quality: LyricsBlurQuality.fast,
          autoDegraded: true,
        ),
        LyricsBlurMode.panel,
      );
      expect(
        resolveLyricsBlurMode(
          quality: LyricsBlurQuality.quality,
          autoDegraded: true,
        ),
        LyricsBlurMode.perLine,
      );
      expect(
        resolveLyricsBlurMode(
          quality: LyricsBlurQuality.lite,
          autoDegraded: true,
        ),
        LyricsBlurMode.lite,
      );
    });

    test('diagnostic env override wins over everything (including auto downgrade)', () {
      expect(
        resolveLyricsBlurMode(
          quality: LyricsBlurQuality.off,
          override: LyricsBlurMode.perLine,
          autoDegraded: true,
        ),
        LyricsBlurMode.perLine,
      );
    });
  });

  group('LyricsBlurQuality.parse', () {
    test('recognizes all four tiers', () {
      expect(LyricsBlurQuality.parse('auto'), LyricsBlurQuality.auto);
      expect(LyricsBlurQuality.parse('fast'), LyricsBlurQuality.fast);
      expect(LyricsBlurQuality.parse('lite'), LyricsBlurQuality.lite);
      expect(LyricsBlurQuality.parse('quality'), LyricsBlurQuality.quality);
      expect(LyricsBlurQuality.parse('off'), LyricsBlurQuality.off);
    });

    test('unknown / empty -> auto (default tier)', () {
      expect(LyricsBlurQuality.parse(null), LyricsBlurQuality.auto);
      expect(LyricsBlurQuality.parse(''), LyricsBlurQuality.auto);
      expect(LyricsBlurQuality.parse('fancy'), LyricsBlurQuality.auto);
    });
  });

  group('lyricsBlurOverrideFrom', () {
    test('recognizes three tiers and their aliases', () {
      expect(lyricsBlurOverrideFrom('perline'), LyricsBlurMode.perLine);
      expect(lyricsBlurOverrideFrom(' PER-LINE '), LyricsBlurMode.perLine);
      expect(lyricsBlurOverrideFrom('per_line'), LyricsBlurMode.perLine);
      expect(lyricsBlurOverrideFrom('panel'), LyricsBlurMode.panel);
      expect(lyricsBlurOverrideFrom('off'), LyricsBlurMode.off);
      expect(lyricsBlurOverrideFrom('none'), LyricsBlurMode.off);
      expect(lyricsBlurOverrideFrom('0'), LyricsBlurMode.off);
    });

    test('unrecognized -> null (falls back to the default tier)', () {
      expect(lyricsBlurOverrideFrom(null), isNull);
      expect(lyricsBlurOverrideFrom(''), isNull);
      expect(lyricsBlurOverrideFrom('fancy'), isNull);
    });
  });
}
