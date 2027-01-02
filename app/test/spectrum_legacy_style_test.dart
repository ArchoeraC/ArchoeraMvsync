// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 声明式频谱显示窗口：频带重采样、旧版 `legacy` 规格与响应。
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/widgets/player/spectrum_view/styles/legacy_spectrum_style.dart';
import 'package:archoera_mvsync/widgets/player/spectrum_view/styles/spectrum_band_resampler.dart';
import 'package:archoera_mvsync/widgets/player/spectrum_view/styles/spectrum_style.dart';

void main() {
  const sourceBins = 128;
  const sourceMinHz = 40.0;
  const sourceMaxHz = 16000.0;

  test('spectrum setting: legacy is whitelisted and the pref reads back after persistence', () {
    expect(spectrumStyles, contains('legacy'));
    expect(AppPrefs().spectrumStyle, defaultSpectrumStyle);
    final p = AppPrefs().copyWithSpectrumStyle('legacy');
    expect(p.spectrumStyle, 'legacy');
    final q = AppPrefs(initialData: {spectrumStyleKey: 'legacy'});
    expect(q.spectrumStyle, 'legacy');
  });

  group('legacy declarative style', () {
    test('declares an 80-2000 Hz window, skips the lowest 8 bands, +5.7 dB legacy range', () {
      final style = const LegacySpectrumStyle();
      expect(style.id, 'legacy');
      final display = style.display;
      expect(display.band.minHz, 80);
      expect(display.band.maxHz, 2000);
      expect(display.band.binsPerChannel, 128);
      expect(display.band.skipLowBins, 8);
      expect(display.band.visibleBinsPerChannel, 120);
      expect(display.response.dbOffset, 5.7);
      expect(display.response.noiseFloor, 0.04);
    });

    test('response: zero stays zero, positive values shift by dB/60 and clamp to [0,1]', () {
      const r = SpectrumResponseSpec(dbOffset: 5.7, noiseFloor: 0.04);
      expect(r.apply(0), 0);
      expect(r.apply(-1), 0);
      expect(r.apply(0.5), closeTo(0.5 + 5.7 / 60.0, 1e-12));
      expect(r.apply(0.96), 1.0);

      const gated = SpectrumResponseSpec(noiseFloor: 0.1);
      expect(gated.apply(0.05), 0);
      expect(gated.apply(0.2), closeTo(0.2, 1e-12));
    });
  });

  group('SpectrumBandResampler', () {
    const band = SpectrumBandView(
      minHz: 80,
      maxHz: 2000,
      binsPerChannel: 128,
      skipLowBins: 8,
    );

    SpectrumBandResampler make() => SpectrumBandResampler(
      sourceBins: sourceBins,
      sourceMinHz: sourceMinHz,
      sourceMaxHz: sourceMaxHz,
      band: band,
    );

    test('outputs 120 bands per channel; source bands below the display window do not leak', () {
      final r = make();
      expect(r.visibleBins, 120);
      expect(band.visibleBinsPerChannel, 120);

      final src = Float64List(sourceBins);
      final dst = Float64List(120);
      // 源最低 10 带（40–~60Hz 附近）有能量；旧版窗口从 ~98Hz 起，
      // 重采样不应把窗口外的低频泄漏进来。
      for (var i = 0; i < 10; i++) {
        src[i] = 1;
      }
      r.resample(src, dst, null);
      expect(dst.every((v) => v == 0), isTrue);

      src.fillRange(0, sourceBins, 1);
      r.resample(src, dst, null);
      expect(dst.every((v) => v == 1), isTrue);
    });

    test('the sine source band maps to the expected position in the legacy window (~1 kHz)', () {
      final r = make();
      const freq = 1000.0;
      final srcBin =
          (math.log(freq / sourceMinHz) /
                  math.log(sourceMaxHz / sourceMinHz) *
                  sourceBins)
              .floor()
              .clamp(0, sourceBins - 1);
      final src = Float64List(sourceBins)..[srcBin] = 1;
      final dst = Float64List(120);
      r.resample(src, dst, null);

      var peak = 0;
      for (var i = 1; i < dst.length; i++) {
        if (dst[i] > dst[peak]) peak = i;
      }
      final expectedOldAxis =
          math.log(freq / 80.0) / math.log(2000.0 / 80.0) * 128.0;
      final expected = (expectedOldAxis - band.skipLowBins).round();
      expect((peak - expected).abs(), lessThanOrEqualTo(2));
    });

    test('post-resample response: mute leaves the noise floor alone, active values rise together', () {
      final r = make();
      final silent = Float64List(sourceBins);
      final loud = Float64List(sourceBins)..fillRange(0, sourceBins, 0.5);
      final dst = Float64List(120);
      const response = SpectrumResponseSpec(dbOffset: 5.7, noiseFloor: 0.04);

      r.resample(silent, dst, response);
      expect(dst.every((v) => v == 0), isTrue);

      r.resample(loud, dst, response);
      final want = 0.5 + 5.7 / 60.0;
      expect(dst.every((v) => (v - want).abs() < 1e-12), isTrue);
    });
  });
}
