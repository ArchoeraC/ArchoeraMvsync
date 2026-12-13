// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../prefs_player.dart';

extension PlayerDisplayPrefs on AppPrefs {
  /// 播放条时间下方显示歌词（有歌词时替代迷你频谱；默认开）。
  bool get barLyrics => data[barLyricsKey] as bool? ?? true;

  /// 播放条迷你频谱（独立于播放页频谱开关；默认开）。
  bool get barSpectrum => data[barSpectrumKey] as bool? ?? true;

  /// 播放条高级歌词（默认开）：歌词含逐字时间轴（YRC/KRC）时，
  /// 播放条迷你歌词以卡拉OK 逐字高亮显示；关闭则始终显示普通整行歌词。
  bool get barEnhancedLyrics => data[barEnhancedLyricsKey] as bool? ?? true;

  /// 播放条迷你歌词显示翻译（默认开）；全屏播放器始终显示翻译，不受此项控制。
  bool get showTranslation => data[showTranslationKey] as bool? ?? true;

  /// 歌词显示音译（罗马音；默认关）。
  bool get showRomanization => data[showRomanizationKey] as bool? ?? false;

  /// 进度条悬停提示（默认开）。
  bool get showProgressTooltip =>
      data[showProgressTooltipKey] as bool? ?? defaultShowProgressTooltip;

  /// 播放条进度样式（`track` 顶部细条 / `fill` 整条背景填充）。
  String get barProgressStyle {
    final v = data[barProgressStyleKey];
    return barProgressStyles.contains(v)
        ? v as String
        : defaultBarProgressStyle;
  }

  /// 全屏播放器进度条上方显示当前歌词（默认关）。
  bool get showProgressLyric =>
      data[showProgressLyricKey] as bool? ?? defaultShowProgressLyric;

  /// 拖动进度条吸附最近歌词行（默认关）。
  bool get snapToLyric => data[snapToLyricKey] as bool? ?? defaultSnapToLyric;

  /// 播放时间格式（非法值回退 [defaultTimeFormat]）。
  String get timeFormat {
    final v = data[timeFormatKey];
    if (timeFormats.contains(v)) return v as String;
    return defaultTimeFormat;
  }

  /// 播放条显示来源平台（默认关）。
  bool get showPlaybackSource =>
      data[showPlaybackSourceKey] as bool? ?? defaultShowPlaybackSource;

  /// 自动沉浸（默认关）。
  bool get autoImmersive =>
      data[autoImmersiveKey] as bool? ?? defaultAutoImmersive;

  /// 同步系统媒体会话（默认开）。
  bool get mediaSessionEnabled =>
      data[mediaSessionKey] as bool? ?? defaultMediaSession;

  /// 注册 `archoera://` 协议处理程序（默认关）。
  bool get registerProtocol =>
      data[registerProtocolKey] as bool? ?? defaultRegisterProtocol;

  /// 播放条歌词 / 播放条频谱 / 播放条高级歌词开关。
  AppPrefs copyWithBarDisplay({
    bool? barLyrics,
    bool? barSpectrum,
    bool? barEnhancedLyrics,
  }) => AppPrefs(
    initialData: {
      ...data,
      barLyricsKey: ?barLyrics,
      barSpectrumKey: ?barSpectrum,
      barEnhancedLyricsKey: ?barEnhancedLyrics,
    },
  );

  AppPrefs copyWithShowTranslation(bool value) =>
      AppPrefs(initialData: {...data, showTranslationKey: value});

  AppPrefs copyWithShowRomanization(bool value) =>
      AppPrefs(initialData: {...data, showRomanizationKey: value});

  /// 设置进度条 / 播放条细节（悬停提示 / 进度歌词 / 吸附 / 时间格式 / 来源 /
  /// 播放条进度样式）。
  AppPrefs copyWithProgressDisplay({
    bool? showTooltip,
    bool? showLyric,
    bool? snapToLyric,
    String? timeFormat,
    bool? showSource,
    String? barProgressStyle,
  }) => AppPrefs(
    initialData: {
      ...data,
      showProgressTooltipKey: ?showTooltip,
      showProgressLyricKey: ?showLyric,
      snapToLyricKey: ?snapToLyric,
      if (timeFormats.contains(timeFormat)) timeFormatKey: timeFormat,
      showPlaybackSourceKey: ?showSource,
      if (barProgressStyles.contains(barProgressStyle))
        barProgressStyleKey: barProgressStyle,
    },
  );

  /// 设置自动沉浸开关（默认关）。
  AppPrefs copyWithAutoImmersive(bool value) =>
      AppPrefs(initialData: {...data, autoImmersiveKey: value});

  /// 设置系统媒体会话同步开关（默认开）。
  AppPrefs copyWithMediaSession(bool value) =>
      AppPrefs(initialData: {...data, mediaSessionKey: value});

  /// 设置 archoera:// 协议注册开关（默认关）。
  AppPrefs copyWithRegisterProtocol(bool value) =>
      AppPrefs(initialData: {...data, registerProtocolKey: value});
}
