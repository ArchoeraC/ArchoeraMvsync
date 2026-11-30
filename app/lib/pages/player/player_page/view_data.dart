// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../player_page.dart';

/// 播放页单次 build 内读取的偏好与播放状态快照。
///
/// 由 [_PlayerPageView._readViewData] 统一 `ref.watch` 后分发给各构建方法，
/// 避免每个片段各自订阅（同一帧内重复 watch 同一 provider 没有必要）。
class _PlayerPageViewData {
  _PlayerPageViewData({
    required this.theme,
    required this.colorScheme,
    required this.l10n,
    required this.notifier,
    required this.hasSource,
    required this.current,
    required this.title,
    required this.subtitle,
    required this.quality,
    required this.qualityLevels,
    required this.buffering,
    required this.playing,
    required this.shuffle,
    required this.repeatMode,
    required this.hasQueue,
    required this.hasContent,
    required this.canLike,
    required this.canComment,
    required this.liked,
    required this.prefs,
    required this.layout,
    required this.showLyrics,
    required this.transitionStyle,
    required this.coverLyricRatio,
    required this.autoCenterCover,
    required this.autoImmersive,
    required this.pageSize,
    required this.fullscreenCoverWidth,
    required this.coverKey,
    required this.contentMounted,
    required this.hasLyrics,
    required this.chromeOpacity,
  });

  final ThemeData theme;
  final ColorScheme colorScheme;
  final AppLocalizations l10n;
  final PlaybackNotifier notifier;
  final bool hasSource;
  final Track? current;
  final String title;
  final String subtitle;
  final String quality;
  final List<String> qualityLevels;
  final bool buffering;
  final bool playing;
  final bool shuffle;
  final String repeatMode;
  final bool hasQueue;
  final bool hasContent;
  final bool canLike;
  final bool canComment;
  final bool liked;
  final AppPrefs prefs;
  final PlayerLayout layout;
  final bool showLyrics;
  final String transitionStyle;
  final double coverLyricRatio;
  final bool autoCenterCover;
  final bool autoImmersive;
  final Size pageSize;
  final double fullscreenCoverWidth;
  final String coverKey;
  final bool contentMounted;
  final bool hasLyrics;
  final double chromeOpacity;
}
