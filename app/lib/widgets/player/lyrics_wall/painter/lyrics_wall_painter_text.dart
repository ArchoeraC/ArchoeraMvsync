// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_wall_painter.dart';

/// 文本层：段落缓存构建（主行/译文/音译）。
///
/// 方法都是同一个 [LyricsWallPainter] 的成员（扩展只为跨 part 拆文件），
/// 只读取 [WallFrame] 状态，不持有额外字段。
extension _WallTextParts on LyricsWallPainter {
  /// 当前行的平衡换行结果（主行 / 译文 / 音译共享，可见窗口缓存）。
  LyricsBalancedGroup _balanced(int index, LyricGroup group, double maxWidth) =>
      obtainLyricsBalancedGroup(
        f.balanceCache,
        index,
        group,
        fontSize: f.fontSize,
        fontFamily: f.fontFamily,
        fontWeight: f.fontWeight,
        maxWidth: maxWidth,
        showTranslation: f.showTranslation,
        showRomanization: f.showRomanization,
      );

  LyricsFragmentRender? _fragRender(
    int index,
    LyricGroup group,
    double fs,
    double maxWidth,
  ) => obtainLyricsLineFragments(
    f.fragCache,
    index,
    group,
    _balanced(index, group, maxWidth),
    wordSweep: f.wordSweep,
    fontSize: fs,
    fontFamily: f.fontFamily,
    fontWeight: f.fontWeight,
    played: f.played,
    maxWidth: maxWidth,
    textAlign: f.textAlign,
  );

  ui.Paragraph _solidParagraph(
    int index,
    LyricGroup group, {
    required bool active,
    required double alpha,
    required double fs,
    required double maxWidth,
  }) => buildLyricsLineParagraph(
    f.cache,
    index,
    _balanced(index, group, maxWidth),
    active: active,
    alpha: alpha,
    fontSize: fs,
    fontFamily: f.fontFamily,
    fontWeight: f.fontWeight,
    played: f.played,
    unplayed: f.unplayed,
    maxWidth: maxWidth,
    textAlign: f.textAlign,
  );

  ui.Paragraph _romajiParagraph(
    int index,
    String text,
    bool active,
    double alpha,
    double fs,
    double maxWidth,
  ) => buildLyricsSubLineParagraph(
    f.cache,
    index,
    text,
    roman: true,
    active: active,
    alpha: alpha,
    fontSize: fs,
    fontFamily: f.fontFamily,
    played: f.played,
    unplayed: f.unplayed,
    maxWidth: maxWidth,
    textAlign: f.textAlign,
  );

  ui.Paragraph _translationParagraph(
    int index,
    String text,
    bool active,
    double alpha,
    double fs,
    double maxWidth,
  ) => buildLyricsSubLineParagraph(
    f.cache,
    index,
    text,
    roman: false,
    active: active,
    alpha: alpha,
    fontSize: fs,
    fontFamily: f.fontFamily,
    played: f.played,
    unplayed: f.unplayed,
    maxWidth: maxWidth,
    textAlign: f.textAlign,
  );
}
