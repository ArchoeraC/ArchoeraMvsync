// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 歌词墙的平衡换行适配层（AMLL 物理墙与新版墙体共用）。
///
/// 复用 [balanceLyricContent]：超长行在保持自然行数的前提下重选断点，
/// 优先标点 / 空格 / 词边界，避免末行只剩一两个字。主行、译文、音译分别
/// 平衡，逐字行只在片段之间插入 `\n`，保留原有时间轴。
library;

import 'package:material_ui/material_ui.dart';

import '../../../services/lyrics/lyric_line.dart';
import 'lyrics_balance.dart';
import 'lyrics_layout.dart';

/// 一组的平衡结果（主行 + 可选译文 / 音译）。
@immutable
class LyricsBalancedGroup {
  const LyricsBalancedGroup({
    required this.main,
    this.translation,
    this.romaji,
  });

  final BalancedLyric main;
  final BalancedLyric? translation;
  final BalancedLyric? romaji;
}

/// 按歌词墙的字号 / 字重 / 宽度 / 子行开关平衡一组歌词。
LyricsBalancedGroup buildLyricsBalance(
  LyricGroup g, {
  required double fontSize,
  required String? fontFamily,
  required FontWeight fontWeight,
  required double maxWidth,
  required bool showTranslation,
  required bool showRomanization,
}) {
  final mainFs = g.isBG ? fontSize * kBgFontScale : fontSize;
  final main = balanceLyricContent(
    text: g.original.text,
    fragments: g.fragments,
    maxWidth: maxWidth,
    style: TextStyle(
      fontFamily: fontFamily,
      fontSize: mainFs,
      fontWeight: fontWeight,
      height: kLyricLineHeightEm,
    ),
    textScaler: TextScaler.noScaling,
  );

  final subStyle = TextStyle(
    fontFamily: fontFamily,
    fontSize: lyricTranslationFontSize(mainFs),
    fontWeight: FontWeight.w400,
    height: kLyricTranslationLineHeightEm,
  );
  final tr = showTranslation && (g.translation?.isNotEmpty ?? false)
      ? balanceLyricContent(
          text: g.translation!,
          fragments: g.translationFragments,
          maxWidth: maxWidth,
          style: subStyle,
          textScaler: TextScaler.noScaling,
        )
      : null;
  final ro = showRomanization && (g.romaji?.isNotEmpty ?? false)
      ? balanceLyricContent(
          text: g.romaji!,
          fragments: g.romajiFragments,
          maxWidth: maxWidth,
          style: subStyle,
          textScaler: TextScaler.noScaling,
        )
      : null;

  return LyricsBalancedGroup(main: main, translation: tr, romaji: ro);
}

/// 平衡结果的按键：内容 + 影响断点的样式参数。
Object lyricsBalanceKey(
  LyricGroup g, {
  required double fontSize,
  required String? fontFamily,
  required FontWeight fontWeight,
  required double maxWidth,
  required bool showTranslation,
  required bool showRomanization,
}) => (
  g.original.text,
  g.translation,
  g.romaji,
  g.isBG,
  g.fragments?.length,
  g.translationFragments?.length,
  g.romajiFragments?.length,
  fontSize,
  fontFamily,
  fontWeight.value,
  maxWidth,
  showTranslation,
  showRomanization,
);

class _BalanceSlot {
  Object? key;
  LyricsBalancedGroup? value;
}

class _LaneBalanceSlot {
  Object? key;
  BalancedLyric? value;
}

/// 可见窗口内的平衡结果缓存（与段落缓存同一淘汰口径）。
class LyricsBalanceCache {
  final Map<int, _BalanceSlot> _entries = <int, _BalanceSlot>{};
  final Map<(int, int), _LaneBalanceSlot> _laneEntries =
      <(int, int), _LaneBalanceSlot>{};

  LyricsBalancedGroup obtain(
    int index,
    Object key,
    LyricsBalancedGroup Function() build,
  ) {
    final slot = _entries.putIfAbsent(index, _BalanceSlot.new);
    if (slot.value != null && slot.key == key) return slot.value!;
    final value = build();
    slot.key = key;
    slot.value = value;
    return value;
  }

  /// 混排列（行索引 + 列索引）的平衡结果。
  BalancedLyric obtainLane(
    int index,
    int lane,
    Object key,
    BalancedLyric Function() build,
  ) {
    final slot = _laneEntries.putIfAbsent((index, lane), _LaneBalanceSlot.new);
    if (slot.value != null && slot.key == key) return slot.value!;
    final value = build();
    slot.key = key;
    slot.value = value;
    return value;
  }

  /// 只保留 [keep] 中的行（可见窗口）。
  void pruneTo(Set<int> keep) {
    if (_entries.isNotEmpty) {
      _entries.removeWhere((key, _) => !keep.contains(key));
    }
    if (_laneEntries.isNotEmpty) {
      _laneEntries.removeWhere((key, _) => !keep.contains(key.$1));
    }
  }

  void clear() {
    _entries.clear();
    _laneEntries.clear();
  }

  /// 当前缓存条目数（测试用）。
  int get entryCount => _entries.length + _laneEntries.length;
}
