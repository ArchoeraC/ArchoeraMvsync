// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../app_prefs.dart';

mixin _AppPrefsSpectrumActions on Notifier<AppPrefs> {
  /// 设置频谱可视化开关。
  void setSpectrumEnabled(bool value) {
    state = state.copyWithSpectrum(enable: value);
    state.save();
  }

  /// 设置频谱峰值保持线（默认关）。
  void setSpectrumPeakHold(bool value) {
    state = state.copyWithSpectrumPeakHold(value);
    state.save();
  }

  /// 设置频谱自动增益（AGC）。
  void setSpectrumAgc(bool value) {
    state = state.copyWithSpectrumEnhance(agc: value);
    state.save();
  }

  /// 设置频谱小信号提亮（γ）。
  void setSpectrumGamma(bool value) {
    state = state.copyWithSpectrumEnhance(gamma: value);
    state.save();
  }

  /// 设置频谱高频倾斜。
  void setSpectrumTilt(bool value) {
    state = state.copyWithSpectrumEnhance(tilt: value);
    state.save();
  }

  /// 设置 γ 数值（关闭时仍保留）。
  void setSpectrumGammaValue(double value) {
    state = state.copyWithSpectrumEnhance(gammaValue: value);
    state.save();
  }

  /// 设置高频倾斜数值（关闭时仍保留）。
  void setSpectrumTiltValue(double value) {
    state = state.copyWithSpectrumEnhance(tiltValue: value);
    state.save();
  }

  /// 设置封面跟随节拍缩放开关。
  void setCoverBeatScale(bool value) {
    state = state.copyWithCoverBeatScale(value);
    state.save();
  }

  /// 设置频谱柱宽（1~12）。
  void setSpectrumBarWidth(int value) {
    state = state.copyWithSpectrum(barWidth: value);
    state.save();
  }

  /// 设置频谱可视化样式（bars / wave / waveUp）。
  void setSpectrumStyle(String value) {
    state = state.copyWithSpectrumStyle(value);
    state.save();
  }

  /// 设置反向频谱（默认关）。
  void setReverseSpectrum(bool value) {
    state = state.copyWithReverseSpectrum(value);
    state.save();
  }
}
