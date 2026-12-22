// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 墙体引擎共用的「一行文本」构建：平衡换行、整行段落、译文/音译小字、
/// 逐字渲染缓存。绘制层只负责决定样式参数与绘制位置。
library;

import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../../../services/lyrics/lyric_line.dart';
import 'lyrics_balance.dart';
import 'lyrics_balance_cache.dart';
import 'lyrics_fragment_render.dart';
import 'lyrics_layout.dart';
import 'lyrics_mixed.dart';
import 'lyrics_paragraph_cache.dart';
import 'lyrics_text_style.dart';

/// 取（或构建）一组歌词的平衡换行结果。
LyricsBalancedGroup obtainLyricsBalancedGroup(
  LyricsBalanceCache cache,
  int index,
  LyricGroup group, {
  required double fontSize,
  required String? fontFamily,
  required FontWeight fontWeight,
  required double maxWidth,
  required bool showTranslation,
  required bool showRomanization,
}) => cache.obtain(
  index,
  lyricsBalanceKey(
    group,
    fontSize: fontSize,
    fontFamily: fontFamily,
    fontWeight: fontWeight,
    maxWidth: maxWidth,
    showTranslation: showTranslation,
    showRomanization: showRomanization,
  ),
  () => buildLyricsBalance(
    group,
    fontSize: fontSize,
    fontFamily: fontFamily,
    fontWeight: fontWeight,
    maxWidth: maxWidth,
    showTranslation: showTranslation,
    showRomanization: showRomanization,
  ),
);

/// 整行段落（未激活 = 未唱色 × alpha × w400；激活 = 已唱色 × 字重）。
ui.Paragraph buildLyricsLineParagraph(
  LyricsParagraphCache cache,
  int index,
  LyricsBalancedGroup balanced, {
  required bool active,
  required double alpha,
  required double fontSize,
  required String? fontFamily,
  required FontWeight fontWeight,
  required Color played,
  required Color unplayed,
  required double maxWidth,
  required ui.TextAlign textAlign,
}) {
  final weight = active ? fontWeight : FontWeight.w400;
  final color = active
      ? played.withValues(alpha: alpha)
      : unplayed.withValues(alpha: alpha);
  final text = balanced.main.text;
  final key = (
    text,
    fontFamily,
    fontSize,
    weight.value,
    color.toARGB32(),
    maxWidth,
    textAlign,
  );
  return cache.obtainMain(index, key, () {
    final builder = ui.ParagraphBuilder(
      lyricsParagraphStyle(fontFamily, fontSize, weight, textAlign: textAlign),
    );
    builder.pushStyle(lyricsTextStyle(fontFamily, fontSize, weight, color));
    builder.addText(text);
    builder.pop();
    return layoutLyricsParagraph(builder, maxWidth);
  });
}

/// 译文 / 音译小字段落（颜色含透明度，替代 saveLayer）。
ui.Paragraph buildLyricsSubLineParagraph(
  LyricsParagraphCache cache,
  int index,
  String text, {
  required bool roman,
  required bool active,
  required double alpha,
  required double fontSize,
  required String? fontFamily,
  required Color played,
  required Color unplayed,
  required double maxWidth,
  required ui.TextAlign textAlign,
}) {
  final color = roman
      ? (active
            ? played.withValues(alpha: 0.65)
            : unplayed.withValues(alpha: alpha * 0.85))
      : (active
            ? played.withValues(alpha: 0.8)
            : unplayed.withValues(alpha: alpha));
  final subFs = lyricTranslationFontSize(fontSize);
  final key = (text, fontFamily, subFs, color.toARGB32(), maxWidth, textAlign);
  ui.Paragraph build() {
    final builder = ui.ParagraphBuilder(
      lyricsParagraphStyle(
        fontFamily,
        subFs,
        FontWeight.w400,
        height: kLyricTranslationLineHeightEm,
        textAlign: textAlign,
      ),
    );
    builder.pushStyle(
      lyricsTextStyle(
        fontFamily,
        subFs,
        FontWeight.w400,
        color,
        height: kLyricTranslationLineHeightEm,
      ),
    );
    builder.addText(text);
    builder.pop();
    return layoutLyricsParagraph(builder, maxWidth);
  }

  if (roman) {
    return cache.obtainRomanization(index, key, build)!;
  }
  return cache.obtainTranslation(index, key, build)!;
}

/// 主行逐字渲染（无片段 / 关闭逐字时返回 null）。
LyricsFragmentRender? obtainLyricsLineFragments(
  LyricsFragmentCache cache,
  int index,
  LyricGroup group,
  LyricsBalancedGroup balanced, {
  required bool wordSweep,
  required double fontSize,
  required String? fontFamily,
  required FontWeight fontWeight,
  required Color played,
  required double maxWidth,
  required ui.TextAlign textAlign,
}) {
  final fragments = group.fragments;
  if (!wordSweep || fragments == null || fragments.isEmpty) return null;
  final main = balanced.main;
  final key = (
    main.text,
    fontFamily,
    fontSize,
    fontWeight.value,
    maxWidth,
    played.toARGB32(),
    kLyricsUnsungAlpha,
    kLyricsLitAlpha,
    textAlign,
  );
  return cache.obtain(
    index,
    key,
    () => buildLyricsFragmentRender(
      fragments: main.fragments ?? fragments,
      lineText: main.text,
      fontFamily: fontFamily,
      fontSize: fontSize,
      weight: fontWeight,
      maxWidth: maxWidth,
      played: played,
      unsungAlpha: kLyricsUnsungAlpha,
      litAlpha: kLyricsLitAlpha,
      textAlign: textAlign,
    ),
  );
}

/// 译文 / 音译逐字渲染（无片段 / 关闭逐字时返回 null，回退段落）。
LyricsFragmentRender? obtainLyricsSubLineFragments(
  LyricsFragmentCache cache,
  int index,
  BalancedLyric line, {
  required bool roman,
  required bool wordSweep,
  required double fontSize,
  required String? fontFamily,
  required Color played,
  required double maxWidth,
  required ui.TextAlign textAlign,
}) {
  if (!wordSweep) return null;
  final fragments = line.fragments;
  final text = line.text;
  if (fragments == null || fragments.isEmpty || text.isEmpty) return null;
  final subFs = lyricTranslationFontSize(fontSize);
  final litAlpha = roman ? 0.65 : 0.8;
  final unsungAlpha = litAlpha * kLyricsUnsungAlpha;
  final key = (
    text,
    fontFamily,
    subFs,
    maxWidth,
    played.toARGB32(),
    unsungAlpha,
    litAlpha,
    textAlign,
  );
  return cache.obtain(
    index,
    key,
    () => buildLyricsFragmentRender(
      fragments: fragments,
      lineText: text,
      fontFamily: fontFamily,
      fontSize: subFs,
      weight: FontWeight.w400,
      maxWidth: maxWidth,
      played: played,
      unsungAlpha: unsungAlpha,
      litAlpha: litAlpha,
      lineHeightEm: kLyricTranslationLineHeightEm,
      textAlign: textAlign,
    ),
  );
}

/// 混排列的平衡换行（独立缓存槽，不占整行主行槽）。
BalancedLyric obtainLyricsMixedLaneBalanced(
  LyricsBalanceCache cache,
  int index,
  int laneIndex,
  LyricMixedLaneSlot slot, {
  required double fontSize,
  required String? fontFamily,
  required FontWeight fontWeight,
}) {
  final key = (
    slot.lane.text,
    slot.lane.fragments.length,
    slot.lane.side,
    slot.width,
    fontSize,
    fontFamily,
    fontWeight.value,
  );
  return cache.obtainLane(
    index,
    laneIndex,
    key,
    () => balanceLyricContent(
      text: slot.lane.text,
      fragments: slot.lane.fragments,
      maxWidth: slot.width,
      style: TextStyle(
        fontFamily: fontFamily,
        fontSize: fontSize,
        fontWeight: fontWeight,
        height: kLyricLineHeightEm,
      ),
      textScaler: TextScaler.noScaling,
    ),
  );
}

/// 混排列整行段落（非激活 / 激活 / 强调色，带列对齐）。
ui.Paragraph buildLyricsMixedLaneParagraph(
  LyricsParagraphCache cache,
  int index,
  int laneIndex,
  BalancedLyric balanced, {
  required bool active,
  required double alpha,
  required double fontSize,
  required String? fontFamily,
  required FontWeight fontWeight,
  required Color played,
  required Color unplayed,
  required double maxWidth,
  required ui.TextAlign textAlign,
}) {
  final weight = active ? fontWeight : FontWeight.w400;
  final color = active
      ? played.withValues(alpha: alpha)
      : unplayed.withValues(alpha: alpha);
  final text = balanced.text;
  final key = (
    text,
    fontFamily,
    fontSize,
    weight.value,
    color.toARGB32(),
    maxWidth,
    textAlign,
  );
  return cache.obtainLaneMain(index, laneIndex, key, () {
    final builder = ui.ParagraphBuilder(
      lyricsParagraphStyle(fontFamily, fontSize, weight, textAlign: textAlign),
    );
    builder.pushStyle(lyricsTextStyle(fontFamily, fontSize, weight, color));
    builder.addText(text);
    builder.pop();
    return layoutLyricsParagraph(builder, maxWidth);
  });
}

/// 混排列逐字渲染（词级换人的列内扫亮 / 上浮动画）。
LyricsFragmentRender? obtainLyricsMixedLaneFragments(
  LyricsFragmentCache cache,
  int index,
  int laneIndex,
  LyricMixedLaneSlot slot,
  BalancedLyric balanced, {
  required bool wordSweep,
  required double fontSize,
  required String? fontFamily,
  required FontWeight fontWeight,
  required Color played,
  required double maxWidth,
  required ui.TextAlign textAlign,
}) {
  final fragments = balanced.fragments ?? slot.lane.fragments;
  if (!wordSweep || fragments.isEmpty) return null;
  final key = (
    balanced.text,
    fragments.length,
    fontFamily,
    fontSize,
    fontWeight.value,
    maxWidth,
    played.toARGB32(),
    kLyricsUnsungAlpha,
    kLyricsLitAlpha,
    textAlign,
  );
  return cache.obtainLane(
    index,
    laneIndex,
    key,
    () => buildLyricsFragmentRender(
      fragments: fragments,
      lineText: balanced.text,
      fontFamily: fontFamily,
      fontSize: fontSize,
      weight: fontWeight,
      maxWidth: maxWidth,
      played: played,
      unsungAlpha: kLyricsUnsungAlpha,
      litAlpha: kLyricsLitAlpha,
      textAlign: textAlign,
    ),
  );
}
