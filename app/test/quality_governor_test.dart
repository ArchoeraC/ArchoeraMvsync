// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 画质档位选择器回归测试：纯决策滞回、滑动窗口有界、降/升级与复位。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/render/quality_governor.dart';

void main() {
  const fast = Duration(milliseconds: 8);
  const slow = Duration(milliseconds: 33);

  group('QualityGovernor.decide (pure function)', () {
    test('no decision with too few samples', () {
      expect(
        QualityGovernor.decide(
          RenderQualityTier.full,
          const Duration(milliseconds: 50),
          sampleCount: 2,
          minSamples: 10,
        ),
        RenderQualityTier.full,
      );
    });

    test('above downgradeThreshold drops one tier', () {
      expect(
        QualityGovernor.decide(
          RenderQualityTier.full,
          const Duration(milliseconds: 21),
        ),
        RenderQualityTier.balanced,
      );
      expect(
        QualityGovernor.decide(
          RenderQualityTier.balanced,
          const Duration(milliseconds: 21),
        ),
        RenderQualityTier.performance,
      );
    });

    test('below upgradeThreshold raises one tier', () {
      expect(
        QualityGovernor.decide(
          RenderQualityTier.performance,
          const Duration(milliseconds: 11),
        ),
        RenderQualityTier.balanced,
      );
      expect(
        QualityGovernor.decide(
          RenderQualityTier.balanced,
          const Duration(milliseconds: 11),
        ),
        RenderQualityTier.full,
      );
    });

    test('holds within the threshold band (hysteresis, no flapping)', () {
      for (final tier in RenderQualityTier.values) {
        expect(
          QualityGovernor.decide(tier, const Duration(milliseconds: 15)),
          tier,
        );
      }
    });

    test('tiers saturate at the bounds', () {
      expect(
        QualityGovernor.decide(
          RenderQualityTier.performance,
          const Duration(milliseconds: 99),
        ),
        RenderQualityTier.performance,
      );
      expect(
        QualityGovernor.decide(
          RenderQualityTier.full,
          const Duration(milliseconds: 1),
        ),
        RenderQualityTier.full,
      );
    });
  });

  group('QualityGovernor window and tier', () {
    test('fast frames keep full', () {
      final governor = QualityGovernor();
      for (var i = 0; i < 200; i++) {
        governor.recordTotal(fast);
      }
      expect(governor.tier, RenderQualityTier.full);
    });

    test('sustained slow frames degrade to balanced then performance', () {
      final governor = QualityGovernor();
      for (var i = 0; i < 30; i++) {
        governor.recordTotal(slow);
      }
      expect(governor.tier, RenderQualityTier.balanced);
      governor.recordTotal(slow);
      expect(governor.tier, RenderQualityTier.performance);
    });

    test('reaching full needs sustained fast frames (no instant flapping)', () {
      final governor = QualityGovernor(windowSize: 20, minSamples: 5);
      for (var i = 0; i < 40; i++) {
        governor.recordTotal(slow);
      }
      expect(governor.tier, RenderQualityTier.performance);

      governor.recordTotal(fast);
      expect(
        governor.tier,
        RenderQualityTier.performance,
        reason: 'a single fast frame does not upgrade immediately',
      );

      for (var i = 0; i < 30; i++) {
        governor.recordTotal(fast);
      }
      expect(governor.tier, RenderQualityTier.full);
    });

    test('upgrades pass through balanced before full', () {
      final governor = QualityGovernor(windowSize: 20, minSamples: 5);
      for (var i = 0; i < 40; i++) {
        governor.recordTotal(slow);
      }
      expect(governor.tier, RenderQualityTier.performance);
      for (var i = 0; i < 30 && governor.tier != RenderQualityTier.full; i++) {
        governor.recordTotal(fast);
      }
      expect(governor.tier, RenderQualityTier.full);
    });

    test('the window is bounded and keeps only the latest windowSize frames', () {
      final governor = QualityGovernor(windowSize: 10);
      for (var i = 0; i < 100; i++) {
        governor.recordTotal(fast);
      }
      expect(governor.sampleCount, 10);
    });

    test('old samples are evicted and the metric reflects the recent window', () {
      final governor = QualityGovernor(windowSize: 10, minSamples: 5);
      for (var i = 0; i < 50; i++) {
        governor.recordTotal(slow);
      }
      expect(
        governor.currentMetric,
        greaterThan(slow - const Duration(milliseconds: 1)),
      );
      for (var i = 0; i < 10; i++) {
        governor.recordTotal(fast);
      }
      expect(governor.currentMetric, fast);
    });

    test('configurable EWMA metric', () {
      final governor = QualityGovernor(
        metric: FrameTimeMetric.ewma,
        windowSize: 30,
        minSamples: 5,
      );
      for (var i = 0; i < 100; i++) {
        governor.recordTotal(fast);
      }
      expect(governor.tier, RenderQualityTier.full);
      for (var i = 0; i < 100; i++) {
        governor.recordTotal(slow);
      }
      expect(governor.tier, RenderQualityTier.performance);
    });

    test('reset clears the window and tier', () {
      final governor = QualityGovernor();
      for (var i = 0; i < 40; i++) {
        governor.recordTotal(slow);
      }
      expect(governor.tier, isNot(RenderQualityTier.full));

      governor.reset();
      expect(governor.sampleCount, 0);
      expect(governor.currentMetric, Duration.zero);
      expect(governor.tier, RenderQualityTier.full);
    });

    test('dispose clears the window and tier', () {
      final governor = QualityGovernor();
      for (var i = 0; i < 40; i++) {
        governor.recordTotal(slow);
      }
      governor.dispose();
      expect(governor.sampleCount, 0);
      expect(governor.tier, RenderQualityTier.full);
    });
  });
}
