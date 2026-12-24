// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../prefs_player.dart';

extension PlayerSpectrumPrefs on AppPrefs {
  bool get enableSpectrum =>
      data[enableSpectrumKey] as bool? ?? defaultEnableSpectrum;

  /// 频谱峰值保持线（默认关）。
  bool get spectrumPeakHold =>
      data[spectrumPeakHoldKey] as bool? ?? defaultSpectrumPeakHold;

  /// 频谱自动增益（AGC，默认关）。
  bool get spectrumAgc => data[spectrumAgcKey] as bool? ?? defaultSpectrumAgc;

  /// 频谱小信号提亮（γ，默认关）。
  bool get spectrumGamma =>
      data[spectrumGammaKey] as bool? ?? defaultSpectrumGamma;

  /// 频谱高频倾斜（默认关）。
  bool get spectrumTilt =>
      data[spectrumTiltKey] as bool? ?? defaultSpectrumTilt;

  /// γ 数值（关闭时仍保留，供下次开启使用）。
  double get spectrumGammaValue {
    final v = data[spectrumGammaValueKey] as num?;
    if (v == null) return defaultSpectrumGammaValue;
    return v
        .toDouble()
        .clamp(minSpectrumGammaValue, maxSpectrumGammaValue)
        .toDouble();
  }

  /// 高频倾斜数值（dB/oct，关闭时仍保留）。
  double get spectrumTiltValue {
    final v = data[spectrumTiltValueKey] as num?;
    if (v == null) return defaultSpectrumTiltValue;
    return v
        .toDouble()
        .clamp(minSpectrumTiltValue, maxSpectrumTiltValue)
        .toDouble();
  }

  /// 封面跟随节拍缩放（鼓点脉冲；性能模式下视为关闭）。
  bool get coverBeatScale =>
      data[coverBeatScaleKey] as bool? ?? defaultCoverBeatScale;

  int get spectrumBarWidth {
    final v = data[spectrumBarWidthKey] as num?;
    if (v == null) return defaultSpectrumBarWidth;
    return v.round().clamp(1, 12);
  }

  /// 频谱可视化样式（'bars' / 'legacy' / 'wave' / 'waveUp' /
  /// 'mirrorBars' / 'ring'；非法值回退默认 bars）。
  String get spectrumStyle {
    final v = data[spectrumStyleKey];
    if (spectrumStyles.contains(v)) return v as String;
    return defaultSpectrumStyle;
  }

  /// 反向频谱（默认关）。
  bool get reverseSpectrum =>
      data[reverseSpectrumKey] as bool? ?? defaultReverseSpectrum;

  AppPrefs copyWithSpectrum({bool? enable, int? barWidth}) => AppPrefs(
    initialData: {
      ...data,
      enableSpectrumKey: ?enable,
      spectrumBarWidthKey: ?barWidth?.clamp(1, 12),
    },
  );

  /// 设置频谱峰值保持线开关。
  AppPrefs copyWithSpectrumPeakHold(bool value) =>
      AppPrefs(initialData: {...data, spectrumPeakHoldKey: value});

  /// 设置频谱增强开关与数值（AGC / γ / 高频倾斜）。
  AppPrefs copyWithSpectrumEnhance({
    bool? agc,
    bool? gamma,
    bool? tilt,
    double? gammaValue,
    double? tiltValue,
  }) => AppPrefs(
    initialData: {
      ...data,
      spectrumAgcKey: ?agc,
      spectrumGammaKey: ?gamma,
      spectrumTiltKey: ?tilt,
      spectrumGammaValueKey: ?gammaValue
          ?.clamp(minSpectrumGammaValue, maxSpectrumGammaValue)
          .toDouble(),
      spectrumTiltValueKey: ?tiltValue
          ?.clamp(minSpectrumTiltValue, maxSpectrumTiltValue)
          .toDouble(),
    },
  );

  /// 设置频谱可视化样式（非法值不写入，getter 回退默认 bars）。
  AppPrefs copyWithSpectrumStyle(String value) => AppPrefs(
    initialData: {
      ...data,
      if (spectrumStyles.contains(value)) spectrumStyleKey: value,
    },
  );

  AppPrefs copyWithCoverBeatScale(bool value) =>
      AppPrefs(initialData: {...data, coverBeatScaleKey: value});

  /// 设置反向频谱开关（默认关）。
  AppPrefs copyWithReverseSpectrum(bool value) =>
      AppPrefs(initialData: {...data, reverseSpectrumKey: value});
}
