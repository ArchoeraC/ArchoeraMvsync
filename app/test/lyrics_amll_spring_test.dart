// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Spring1D 弹簧引擎 + lyrics_amll 布局工具的单元测试。
///
/// 弹簧断言覆盖：临界/过阻尼（含 soft）单调收敛、delayMs 延迟队列
/// （未到期返回原值/到期向 target）、hardSet 立即到位、
/// 默认欠阻尼参数下 300ms 内基本收敛。
/// 布局断言覆盖：行高实测（主行 + 翻译小字）与自然中心累计。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_shared/lyrics_layout.dart';
import 'package:archoera_mvsync/utils/spring.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Spring1D', () {
    test('overdamped/soft branch converges monotonically to target without overshoot', () {
      for (final params in <SpringParams>[
        const SpringParams(damping: 60), // 60 > 2·√(90·0.9) = 18 → 过阻尼
        const SpringParams(soft: true),
      ]) {
        final s = Spring1D(params: params);
        s.hardSet(0);
        s.setTarget(100);

        var prev = s.current;
        var monotonic = true;
        var overshoot = false;
        double? arrivedAt;
        var t = 0.0;
        while (t < 2.5) {
          s.update(0.01);
          t += 0.01;
          if (s.current < prev) monotonic = false;
          if (s.current > 100) overshoot = true;
          prev = s.current;
          arrivedAt ??= s.arrived() ? t : null;
        }

        expect(monotonic, isTrue, reason: 'the non-oscillating branch should approach target monotonically frame by frame');
        expect(overshoot, isFalse, reason: 'should not overshoot target');
        expect(arrivedAt, isNotNull, reason: 'should settle within 2.5 s');
        expect(s.current, closeTo(100, 1e-4));
      }
    });

    test('holds the value before delayMs expires and moves toward target afterwards', () {
      final s = Spring1D();
      s.hardSet(0);
      s.setTarget(100, delayMs: 200);

      // 前 100ms：延迟未过，位置保持原值 0
      for (var i = 0; i < 10; i++) {
        s.update(0.01);
      }
      expect(s.delayMs, closeTo(100, 1e-6));
      expect(s.current, closeTo(0, 1e-9));
      expect(s.arrived(), isFalse);

      // 到 190ms 仍保持原值
      for (var i = 0; i < 9; i++) {
        s.update(0.01);
      }
      expect(s.current, closeTo(0, 1e-9));

      // 第 200ms 恰好到期：开始向 target 运动
      s.update(0.01);
      expect(s.current, greaterThan(0));
      expect(s.current, lessThan(100));
      expect(s.delayMs, 0);
      expect(s.targetPosition, 100);

      // 给足时间后收敛到 target
      var t = 0.21;
      while (t < 2.5) {
        s.update(0.01);
        t += 0.01;
      }
      expect(s.arrived(), isTrue);
      expect(s.current, closeTo(100, 1e-4));
    });

    test('hardSet snaps immediately and does not drift on later updates', () {
      final s = Spring1D();
      s.setTarget(50);
      s.update(0.02); // 先动一下
      expect(s.current, greaterThan(0));
      expect(s.arrived(), isFalse);

      s.hardSet(123.5);
      expect(s.current, 123.5);
      expect(s.targetPosition, 123.5);
      expect(s.velocity, 0);
      expect(s.delayMs, 0);
      expect(s.arrived(), isTrue);

      s.update(0.05);
      s.update(0.02);
      expect(s.current, 123.5);
    });

    test('setTarget after park does not inherit pre-park velocity (seeking into view does not overshoot)', () {
      final s = Spring1D();
      s.hardSet(0);
      s.setTarget(1000);
      for (var i = 0; i < 8; i++) {
        s.update(0.01); // 加速
      }
      // 运行中改目标：本次求解器的初速度即当前高速（模拟拖动中断/换行打断）。
      s.setTarget(900);
      for (var i = 0; i < 3; i++) {
        s.update(0.01);
      }
      expect(s.velocity, greaterThan(100), reason: 'precondition: moving fast before parking');

      s.park(500); // 视口外的行停驻
      s.setTarget(400); // 重新入窗，目标在当前下方
      var maxY = s.current;
      for (var i = 0; i < 150; i++) {
        s.update(0.004);
        if (s.current > maxY) maxY = s.current;
      }
      // 停驻态初速度应为 0：从 500 向 400 只应下行（轻微过冲也不该上冲）。
      expect(maxY, lessThan(505), reason: 'pre-park upward velocity should not be injected into the new motion');
      expect(s.current, closeTo(400, 1.0));
    });

    test('default params (underdamped) settle within 300 ms (error < 1)', () {
      // 默认 mass0.9/damping15/stiffness90 阻尼比 ≈ 0.83，轻微欠阻尼。
      // 小位移（6px）下 300ms 的解析误差约 0.7px，满足 < 1 收敛判据。
      final s = Spring1D();
      s.hardSet(0);
      s.setTarget(6);
      for (var i = 0; i < 75; i++) {
        s.update(0.004); // 合计 300ms
      }
      expect((s.targetPosition - s.current).abs(), lessThan(1.0));
      expect(s.current, greaterThan(4), reason: 'should have covered most of the distance');
      expect(s.current, lessThan(6.5), reason: 'slight underdamping should not overshoot noticeably');
    });
  });

  group('lyrics_layout', () {
    final groups = <LyricGroup>[
      const LyricGroup(original: LyricLine(timeMs: 0, text: '晴天')),
      LyricGroup(
        original: const LyricLine(timeMs: 0, text: '故事的小黄花'),
        translation: 'The little yellow flowers',
      ),
      const LyricGroup(original: LyricLine(timeMs: 0, text: '从出生那年就飘着')),
    ];
    const fontSize = 20.0;
    const maxWidth = 400.0;

    test('computeLineHeights accumulates main line and smaller translation', () {
      final heights = computeLineHeights(
        groups,
        fontSize: fontSize,
        maxWidth: maxWidth,
      );
      // 主行行高 = fontSize × kLyricLineHeightEm（对齐 CSS line-height:1.2）；
      // 带翻译组 = 主行 + fontSize×0.3 + max(10, fontSize×0.5)×1.5。
      final mainH = fontSize * kLyricLineHeightEm;
      final subH =
          (fontSize * kLyricTranslationFontScale < kLyricTranslationMinPx
              ? kLyricTranslationMinPx
              : fontSize * kLyricTranslationFontScale) *
          kLyricTranslationLineHeightEm;
      expect(heights, hasLength(3));
      expect(heights[0], closeTo(mainH, 0.01));
      expect(heights[1], closeTo(mainH + subH, 0.01));
      expect(heights[2], closeTo(mainH, 0.01));

      final noTrans = computeLineHeights(
        groups,
        fontSize: fontSize,
        maxWidth: maxWidth,
        showTranslation: false,
      );
      expect(noTrans[1], closeTo(mainH, 0.01));
    });

    test('translation of a background vocal line counts toward line height (avoids overlapping the next line)', () {
      final bg = <LyricGroup>[
        const LyricGroup(
          original: LyricLine(timeMs: 0, text: '和声'),
          isBG: true,
          translation: 'harmony',
        ),
      ];
      final bgFs = fontSize * kBgFontScale;
      final subFs = lyricTranslationFontSize(bgFs);
      final subH = subFs * kLyricTranslationLineHeightEm;
      final h = computeLineHeights(
        bg,
        fontSize: fontSize,
        maxWidth: maxWidth,
      ).single;
      expect(h, closeTo(bgFs * kLyricLineHeightEm + subH, 0.5));
      final withoutTranslation = computeLineHeights(
        const [
          LyricGroup(original: LyricLine(timeMs: 0, text: '和声'), isBG: true),
        ],
        fontSize: fontSize,
        maxWidth: maxWidth,
      ).single;
      expect(h, greaterThan(withoutTranslation));
    });

    test('computeCenters accumulates half height + gap + half height', () {
      const heights = <double>[20, 34];
      const gap = 8.0;
      final centers = computeCenters(heights, gapPx: gap);
      expect(centers[0], 10); // h0/2
      expect(centers[1], closeTo(20 + gap + 17, 1e-9)); // h0 + gap + h1/2
    });

    test('long line wraps and counts as multiple lines in the height (no single-line ellipsis)', () {
      // Ahem 测试字体每字 1em：字号 20、可用宽 100 → 每行 5 字。
      const fs = 20.0;
      const maxW = 100.0;
      final long = <LyricGroup>[
        const LyricGroup(original: LyricLine(timeMs: 0, text: '一二三四五六七八九十')),
      ];
      final h = computeLineHeights(long, fontSize: fs, maxWidth: maxW);
      expect(h.single, greaterThan(fs * 1.5), reason: '10 characters / 5 per line = 2 lines');
      expect(h.single, closeTo(fs * 2 * kLyricLineHeightEm, 1.0));

      // 短行仍是单行高。
      final short = <LyricGroup>[
        const LyricGroup(original: LyricLine(timeMs: 0, text: '你好')),
      ];
      final hs = computeLineHeights(short, fontSize: fs, maxWidth: maxW);
      expect(hs.single, closeTo(fs * kLyricLineHeightEm, 0.01));
    });

    test('empty input returns an empty list', () {
      expect(
        computeLineHeights(const [], fontSize: 20, maxWidth: 400),
        isEmpty,
      );
      expect(computeCenters(const []), isEmpty);
    });
  });
}
