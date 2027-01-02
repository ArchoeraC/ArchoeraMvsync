// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 音频效果偏好：变调（pitch）与响度归一化（ReplayGain 口径 / 兜底增益）。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';

void main() {
  group('pitch shift prefs', () {
    test('defaults to the original key (0 semitones)', () {
      expect(AppPrefs().pitchSemitones, 0.0);
    });

    test('copyWithPitch round-trips and clamps to [-12, 12]', () {
      expect(AppPrefs().copyWithPitch(3.5).pitchSemitones, 3.5);
      expect(AppPrefs().copyWithPitch(-8).pitchSemitones, -8.0);
      expect(AppPrefs().copyWithPitch(99).pitchSemitones, pitchMaxSemitones);
      expect(AppPrefs().copyWithPitch(-99).pitchSemitones, pitchMinSemitones);
    });
  });

  group('loudness normalization prefs', () {
    test('off by default / track mode', () {
      final prefs = AppPrefs();
      expect(prefs.normalizationEnabled, isFalse);
      expect(prefs.normalizationAlbum, isFalse);
    });

    test('copyWithNormalization writes the toggle and the album mode', () {
      final prefs = AppPrefs().copyWithNormalization(true, album: true);
      expect(prefs.normalizationEnabled, isTrue);
      expect(prefs.normalizationAlbum, isTrue);
      // 仅改开关时 album 保持原值。
      expect(prefs.copyWithNormalization(false).normalizationAlbum, isTrue);
    });
  });

  group('multichannel merge prefs', () {
    test('off by default (bit-exact bypass)', () {
      expect(AppPrefs().channelMergeEnabled, isFalse);
    });

    test('copyWithChannelMerge round-trips the toggle', () {
      expect(AppPrefs().copyWithChannelMerge(true).channelMergeEnabled, isTrue);
      expect(
        AppPrefs()
            .copyWithChannelMerge(true)
            .copyWithChannelMerge(false)
            .channelMergeEnabled,
        isFalse,
      );
    });
  });

  group('chorus prefs', () {
    test('off by default / 4 copies / 20 ms', () {
      final prefs = AppPrefs();
      expect(prefs.chorusEnabled, isFalse);
      expect(prefs.chorusVoices, chorusDefaultVoices);
      expect(prefs.chorusStepMs, chorusDefaultStepMs);
    });

    test('copyWithChorus round-trips and clamps to the legal range', () {
      final prefs = AppPrefs().copyWithChorus(
        enabled: true,
        voices: 16,
        stepMs: 30,
      );
      expect(prefs.chorusEnabled, isTrue);
      expect(prefs.chorusVoices, 16);
      expect(prefs.chorusStepMs, 30.0);

      expect(
        AppPrefs().copyWithChorus(voices: 999).chorusVoices,
        chorusVoicesMax,
      );
      expect(
        AppPrefs().copyWithChorus(voices: -5).chorusVoices,
        chorusVoicesMin,
      );
      expect(
        AppPrefs().copyWithChorus(stepMs: 1).chorusStepMs,
        chorusStepMinMs,
      );
      expect(
        AppPrefs().copyWithChorus(stepMs: 9999).chorusStepMs,
        chorusStepMaxMs,
      );
      expect(AppPrefs().copyWithChorus(stepMs: 3000).chorusStepMs, 3000.0);
    });

    test('total span cap: more copies mean a smaller usable offset', () {
      expect(chorusMaxStepMsFor(1), chorusStepMaxMs);
      expect(chorusMaxStepMsFor(4), chorusStepMaxMs);
      expect(chorusMaxStepMsFor(21), 3000.0);
      expect(chorusMaxStepMsFor(22), 2857.0);
      expect(chorusMaxStepMsFor(128), 472.0);

      // 请求 128 份 × 3000ms 时收敛到 60s 跨度内。
      final prefs = AppPrefs().copyWithChorus(voices: 128, stepMs: 3000);
      expect(prefs.chorusVoices, 128);
      expect(prefs.chorusStepMs, chorusMaxStepMsFor(128));
      expect(
        prefs.chorusStepMs * (prefs.chorusVoices - 1),
        lessThanOrEqualTo(chorusMaxSpanMs),
      );

      // 仅改份数也会收敛既有错开（不留下越界组合）。
      final grown = AppPrefs()
          .copyWithChorus(voices: 4, stepMs: 3000)
          .copyWithChorus(voices: 128);
      expect(grown.chorusStepMs, chorusMaxStepMsFor(128));
    });
  });

  group('convolution reverb prefs', () {
    test('off by default / hall / wet 0.25 / pre-delay 20 ms', () {
      final prefs = AppPrefs();
      expect(prefs.reverbEnabled, isFalse);
      expect(prefs.reverbPreset, 'hall');
      expect(prefs.reverbWet, reverbWetDefault);
      expect(prefs.reverbPredelayMs, reverbPredelayDefaultMs);
      expect(prefs.reverbQuality, reverbQualityDefault);
      expect(prefs.reverbIrPath, isEmpty);
    });

    test('copyWithReverb round-trips and clamps / illegal values fall back', () {
      final prefs = AppPrefs().copyWithReverb(
        enabled: true,
        preset: 'plate',
        wet: 0.8,
        predelayMs: 35,
        quality: 'low_latency',
      );
      expect(prefs.reverbEnabled, isTrue);
      expect(prefs.reverbPreset, 'plate');
      expect(prefs.reverbWet, 0.8);
      expect(prefs.reverbPredelayMs, 35.0);
      expect(prefs.reverbQuality, 'low_latency');
      expect(prefs.reverbIrPath, isEmpty);

      expect(
        AppPrefs().copyWithReverb(wet: 9).reverbWet,
        reverbWetMax,
      );
      expect(
        AppPrefs().copyWithReverb(wet: -2).reverbWet,
        reverbWetMin,
      );
      expect(
        AppPrefs().copyWithReverb(predelayMs: 999).reverbPredelayMs,
        reverbPredelayMaxMs,
      );
      expect(
        AppPrefs().copyWithReverb(predelayMs: -5).reverbPredelayMs,
        reverbPredelayMinMs,
      );
      final bad = AppPrefs(
        initialData: {
          reverbWetKey: double.nan,
          reverbPredelayKey: double.infinity,
          reverbPresetKey: 'unknown',
          reverbQualityKey: 'turbo',
        },
      );
      expect(bad.reverbWet, reverbWetDefault);
      expect(bad.reverbPredelayMs, reverbPredelayDefaultMs);
      expect(bad.reverbPreset, 'hall');
      expect(bad.reverbQuality, reverbQualityDefault);

      // 非法档位写入被忽略（保留当前值）
      expect(
        AppPrefs().copyWithReverb(quality: 'turbo').reverbQuality,
        reverbQualityDefault,
      );
      expect(
        AppPrefs().copyWithReverb(quality: 'eco').reverbQuality,
        'eco',
      );
    });

    test('built-in presets clear the user IR path; custom keeps/writes the path', () {
      final custom = AppPrefs().copyWithReverb(
        preset: 'custom',
        irPath: '/tmp/my_ir.wav',
      );
      expect(custom.reverbPreset, 'custom');
      expect(custom.reverbIrPath, '/tmp/my_ir.wav');

      final kept = custom.copyWithReverb(wet: 0.5);
      expect(kept.reverbPreset, 'custom');
      expect(kept.reverbIrPath, '/tmp/my_ir.wav');

      final builtin = custom.copyWithReverb(preset: 'room');
      expect(builtin.reverbPreset, 'room');
      expect(builtin.reverbIrPath, isEmpty);

      final cleared = custom.copyWithReverb(irPath: '');
      expect(cleared.reverbIrPath, isEmpty);
    });
  });

  group('normalization fallback gain', () {
    test('no analysis result / non-finite -> 0', () {
      expect(normalizationGainDb(), 0.0);
      expect(normalizationGainDb(lufs: double.nan), 0.0);
      expect(normalizationGainDb(lufs: double.infinity), 0.0);
    });

    test('at the target loudness -> 0; below the target -> positive gain', () {
      expect(normalizationGainDb(lufs: normalizationTargetLufs), 0.0);
      expect(normalizationGainDb(lufs: -23), 5.0);
      expect(normalizationGainDb(lufs: -13), -5.0);
    });

    test('peak clipping guard: peak 0.5 -> gain at most +6.02 dB', () {
      // 目标 -18、曲目 -30 名义增益 +12；峰值 0.5 限制到 ~+6.02dB。
      final gain = normalizationGainDb(lufs: -30, peak: 0.5);
      expect(gain, closeTo(6.0206, 1e-3));
    });

    test('the nominal gain is not limited when the peak has headroom', () {
      // 峰值 0.2 → 峰限 ~+13.98dB，名义 +5dB 生效。
      expect(normalizationGainDb(lufs: -23, peak: 0.2), 5.0);
    });

    test('peak at full scale: any positive gain is limited to 0', () {
      expect(normalizationGainDb(lufs: -23, peak: 1.0), 0.0);
    });

    test('pathological values clamp to [-60, +24]', () {
      expect(normalizationGainDb(lufs: 100), -60.0);
      expect(normalizationGainDb(lufs: -120), 24.0);
    });
  });
}
