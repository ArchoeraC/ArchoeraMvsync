// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../app_prefs.dart';

mixin _AppPrefsLyricsActions on Notifier<AppPrefs> {
  /// 设置播放条歌词 / 播放条频谱 / 播放条高级歌词显示开关。
  void setBarDisplay({
    bool? barLyrics,
    bool? barSpectrum,
    bool? barEnhancedLyrics,
  }) {
    state = state.copyWithBarDisplay(
      barLyrics: barLyrics,
      barSpectrum: barSpectrum,
      barEnhancedLyrics: barEnhancedLyrics,
    );
    state.save();
  }

  /// 设置播放条歌词显示翻译开关（仅影响播放条迷你歌词）。
  void setShowTranslation(bool value) {
    state = state.copyWithShowTranslation(value);
    state.save();
  }

  /// 设置歌词显示音译（罗马音）开关。
  void setShowRomanization(bool value) {
    state = state.copyWithShowRomanization(value);
    state.save();
  }

  /// 设置 AMLL DB 在线 TTML 覆盖歌词（开关 / 服务端模板）。
  void setLyricTtml({bool? enable, String? server}) {
    state = state.copyWithLyricTtml(enable: enable, server: server);
    state.save();
  }

  /// 设置播放器内显示歌词。
  void setShowLyricsInPlayer(bool value) {
    state = state.copyWithLyrics(showInPlayer: value);
    state.save();
  }

  /// 设置播放器歌词样式。
  void setLyricStyle({
    double? fontSize,
    int? playedColor,
    int? unplayedColor,
    bool? followAccent,
    int? fontWeight,
  }) {
    state = state.copyWithLyricStyle(
      fontSize: fontSize,
      playedColor: playedColor,
      unplayedColor: unplayedColor,
      followAccent: followAccent,
      fontWeight: fontWeight,
    );
    state.save();
  }

  /// 设置歌词排版主题。
  void setLyricTypography(String value) {
    state = state.copyWithLyricTypography(value);
    state.save();
  }

  /// 设置歌词自适应字号（默认开；字号随窗口高度缩放）。
  void setLyricAdaptiveFontSize(bool value) {
    state = state.copyWithAdaptiveFontSize(value);
    state.save();
  }

  /// 设置词级对唱混排（同一行内左右声部分列）。
  void setLyricDuetMix(bool value) {
    state = state.copyWithLyricDuetMix(value);
    state.save();
  }

  /// 设置歌词引擎与 AMLL 歌词墙参数。
  void setLyricAmll({
    String? engine,
    double? alignFraction,
    double? inactiveAlpha,
    bool? wordSweep,
    bool? hidePassed,
    bool? enableScale,
    String? blurQuality,
    String? springPreset,
  }) {
    state = state.copyWithAmll(
      engine: engine,
      alignFraction: alignFraction,
      inactiveAlpha: inactiveAlpha,
      wordSweep: wordSweep,
      hidePassed: hidePassed,
      enableScale: enableScale,
      blurQuality: blurQuality,
      springPreset: springPreset,
    );
    state.save();
  }

  /// 设置歌词来源回退顺序（仅合法平台，归一化后写入）。
  void setLyricSourceOrder(List<String> order) {
    state = state.copyWithLyricSourceOrder(order);
    state.save();
  }

  /// 设置歌词格式优先级（仅合法格式，归一化后写入）。
  void setLyricFormatOrder(List<String> order) {
    state = state.copyWithLyricFormatOrder(order);
    state.save();
  }

  /// 设置歌词排除规则（启用开关 / 关键词 / 正则）。
  void setLyricExclude({
    bool? enabled,
    List<String>? keywords,
    List<String>? regexes,
  }) {
    state = state.copyWithLyricExclude(
      enabled: enabled,
      keywords: keywords,
      regexes: regexes,
    );
    state.save();
  }
}
