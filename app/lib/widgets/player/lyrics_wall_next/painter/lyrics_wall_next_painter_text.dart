// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_wall_next_painter.dart';

/// 文本层：段落缓存构建（主行/译文/音译）。
///
/// 方法都是同一个 [LyricsWallNextPainter] 的成员（扩展只为跨 part 拆文件），
/// 只读取 [WallFrame] 状态，不持有额外字段。
extension _WallTextParts on LyricsWallNextPainter {
  /// 当前行的平衡换行结果（主行 / 译文 / 音译共享，可见窗口缓存）。
  V7BalancedGroup _balanced(int index, LyricGroup group, double maxWidth) =>
      f.balanceCache.obtain(
        index,
        v7BalanceKey(
          group,
          fontSize: f.fontSize,
          fontFamily: f.fontFamily,
          fontWeight: f.fontWeight,
          maxWidth: maxWidth,
          showTranslation: f.showTranslation,
          showRomanization: f.showRomanization,
        ),
        () => buildV7Balance(
          group,
          fontSize: f.fontSize,
          fontFamily: f.fontFamily,
          fontWeight: f.fontWeight,
          maxWidth: maxWidth,
          showTranslation: f.showTranslation,
          showRomanization: f.showRomanization,
        ),
      );

  LyricsFragmentRender? _fragRender(
    int index,
    LyricGroup group,
    double fs,
    double maxWidth,
  ) {
    final frags = group.fragments;
    if (!f.wordSweep || frags == null || frags.isEmpty) return null;
    final balanced = _balanced(index, group, maxWidth).main;
    final key = (
      balanced.text,
      f.fontFamily,
      fs,
      f.fontWeight.value,
      maxWidth,
      f.played.toARGB32(),
      LyricsWallNextPainter._unsungAlpha,
      LyricsWallNextPainter._litAlpha,
      f.textAlign,
    );
    return f.fragCache.obtain(
      index,
      key,
      () => buildLyricsFragmentRender(
        fragments: balanced.fragments ?? frags,
        lineText: balanced.text,
        fontFamily: f.fontFamily,
        fontSize: fs,
        weight: f.fontWeight,
        maxWidth: maxWidth,
        played: f.played,
        unsungAlpha: LyricsWallNextPainter._unsungAlpha,
        litAlpha: LyricsWallNextPainter._litAlpha,
        textAlign: f.textAlign,
      ),
    );
  }

  ui.Paragraph _solidParagraph(
    int index,
    LyricGroup group, {
    required bool active,
    required double alpha,
    required double fs,
    required double maxWidth,
  }) {
    final weight = active ? f.fontWeight : FontWeight.w400;
    final color = active
        ? f.played.withValues(alpha: alpha)
        : f.unplayed.withValues(alpha: alpha);
    final balanced = _balanced(index, group, maxWidth).main;
    final key = (
      balanced.text,
      f.fontFamily,
      fs,
      weight.value,
      color.toARGB32(),
      maxWidth,
      f.textAlign,
    );
    return f.cache.obtainMain(index, key, () {
      final b = ui.ParagraphBuilder(
        LyricsWallNextPainter._pStyle(
          f.fontFamily,
          fs,
          weight,
          textAlign: f.textAlign,
        ),
      );
      b.pushStyle(
        LyricsWallNextPainter._uiStyle(f.fontFamily, fs, weight, color),
      );
      b.addText(balanced.text);
      b.pop();
      return LyricsWallNextPainter._layout(b, maxWidth);
    });
  }

  ui.Paragraph _romajiParagraph(
    int index,
    String text,
    bool active,
    double alpha,
    double fs,
    double maxWidth,
  ) {
    final color = active
        ? f.played.withValues(alpha: 0.65)
        : f.unplayed.withValues(alpha: alpha * 0.85);
    final subFs = lyricTranslationFontSize(fs);
    final key = (
      text,
      f.fontFamily,
      subFs,
      color.toARGB32(),
      maxWidth,
      f.textAlign,
    );
    return f.cache.obtainRomanization(index, key, () {
      final b = ui.ParagraphBuilder(
        LyricsWallNextPainter._pStyle(
          f.fontFamily,
          subFs,
          FontWeight.w400,
          height: kLyricTranslationLineHeightEm,
          textAlign: f.textAlign,
        ),
      );
      b.pushStyle(
        LyricsWallNextPainter._uiStyle(
          f.fontFamily,
          subFs,
          FontWeight.w400,
          color,
          height: kLyricTranslationLineHeightEm,
        ),
      );
      b.addText(text);
      b.pop();
      return LyricsWallNextPainter._layout(b, maxWidth);
    })!;
  }

  ui.Paragraph _translationParagraph(
    int index,
    String text,
    bool active,
    double alpha,
    double fs,
    double maxWidth,
  ) {
    final color = active
        ? f.played.withValues(alpha: 0.8)
        : f.unplayed.withValues(alpha: alpha);
    final subFs = lyricTranslationFontSize(fs);
    final key = (
      text,
      f.fontFamily,
      subFs,
      color.toARGB32(),
      maxWidth,
      f.textAlign,
    );
    return f.cache.obtainTranslation(index, key, () {
      final b = ui.ParagraphBuilder(
        LyricsWallNextPainter._pStyle(
          f.fontFamily,
          subFs,
          FontWeight.w400,
          height: kLyricTranslationLineHeightEm,
          textAlign: f.textAlign,
        ),
      );
      b.pushStyle(
        LyricsWallNextPainter._uiStyle(
          f.fontFamily,
          subFs,
          FontWeight.w400,
          color,
          height: kLyricTranslationLineHeightEm,
        ),
      );
      b.addText(text);
      b.pop();
      return LyricsWallNextPainter._layout(b, maxWidth);
    })!;
  }
}
