// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 频谱渲染时间学单测：帧间隔估计、帧间插值、攻/放按帧时长归一化。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/widgets/player/spectrum_view/spectrum_timing.dart';

void main() {
  group('spectrumInterpolationProgress', () {
    test('advances linearly with the measured interval and clamps to [0,1]', () {
      expect(spectrumInterpolationProgress(1000, 1000, 50), 0);
      expect(spectrumInterpolationProgress(1025, 1000, 50), closeTo(0.5, 1e-9));
      expect(spectrumInterpolationProgress(1050, 1000, 50), 1);
      expect(spectrumInterpolationProgress(2000, 1000, 50), 1);
      // 位置回退（seek/切歌）不产生负进度。
      expect(spectrumInterpolationProgress(900, 1000, 50), 0);
    });

    test('illegal intervals saturate directly', () {
      expect(spectrumInterpolationProgress(1000, 900, 0), 1);
      expect(spectrumInterpolationProgress(1000, 900, -1), 1);
    });
  });

  group('attack/release normalization', () {
    test('frame duration at 60 fps matches the original constant', () {
      expect(spectrumAttackFactor(spectrumFrameMs), closeTo(0.4, 1e-9));
      expect(spectrumDecayFactor(spectrumFrameMs), closeTo(0.88, 1e-9));
    });

    test('two frames equal two consecutive applications of the original coefficient', () {
      final twoFrames = spectrumFrameMs * 2;
      expect(spectrumAttackFactor(twoFrames), closeTo(1 - 0.6 * 0.6, 1e-9));
      expect(spectrumDecayFactor(twoFrames), closeTo(0.88 * 0.88, 1e-9));
    });

    test('high refresh screens get a smaller per-frame factor, dropped frames a larger one', () {
      expect(
        spectrumAttackFactor(spectrumFrameMs / 2),
        lessThan(spectrumAttackFactor(spectrumFrameMs)),
      );
      expect(
        spectrumAttackFactor(spectrumFrameMs * 2),
        greaterThan(spectrumAttackFactor(spectrumFrameMs)),
      );
      expect(
        spectrumDecayFactor(spectrumFrameMs / 2),
        greaterThan(spectrumDecayFactor(spectrumFrameMs)),
      );
    });

    test('extreme dt is clamped with no NaN or out-of-range values', () {
      expect(spectrumAttackFactor(0), 0);
      expect(spectrumAttackFactor(10000), inInclusiveRange(0, 1));
      expect(spectrumDecayFactor(0), 1);
      expect(spectrumDecayFactor(10000), inInclusiveRange(0, 1));
    });
  });

  group('updateSpectrumInterval', () {
    test('tier switches (50 -> 1000 ms) follow the measurement directly', () {
      expect(
        updateSpectrumInterval(50, 1000, configuredMs: 1000),
        closeTo(1000, 1e-9),
      );
    });

    test('small delivery jitter is EMA-smoothed', () {
      final v = updateSpectrumInterval(50, 55, configuredMs: 50);
      expect(v, greaterThan(50));
      expect(v, lessThan(55));
    });

    test('long gaps (pause/seek) fall back to the configured value', () {
      expect(
        updateSpectrumInterval(1000, 5000, configuredMs: 50),
        closeTo(50, 1e-9),
      );
      expect(
        updateSpectrumInterval(1000, 0, configuredMs: 300),
        closeTo(300, 1e-9),
      );
    });

    test('illegal config values are clamped into range', () {
      expect(
        updateSpectrumInterval(50, 0, configuredMs: 1),
        spectrumMinIntervalMs,
      );
      expect(
        updateSpectrumInterval(50, 0, configuredMs: 99999),
        spectrumMaxIntervalMs,
      );
    });
  });
}
