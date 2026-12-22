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
    textAlign: _alignFor(index),
  );

  /// 词级混排的列槽位（null = 普通单列行 / 设置关闭混排）。
  List<LyricMixedLaneSlot>? _mixedSlots(LyricGroup group, double maxWidth) =>
      f.duet.mixedEnabled ? mixedLaneSlotsFor(group, maxWidth) : null;

  BalancedLyric _mixedBalanced(
    int index,
    int lane,
    LyricMixedLaneSlot slot,
    double fs,
  ) => obtainLyricsMixedLaneBalanced(
    f.balanceCache,
    index,
    lane,
    slot,
    fontSize: fs,
    fontFamily: f.fontFamily,
    fontWeight: f.fontWeight,
  );

  ui.Paragraph _mixedParagraph(
    int index,
    int lane,
    LyricMixedLaneSlot slot,
    BalancedLyric balanced, {
    required bool active,
    required double alpha,
    required double fs,
  }) => buildLyricsMixedLaneParagraph(
    f.cache,
    index,
    lane,
    balanced,
    active: active,
    alpha: alpha,
    fontSize: fs,
    fontFamily: f.fontFamily,
    fontWeight: f.fontWeight,
    played: f.played,
    unplayed: f.unplayed,
    maxWidth: slot.width,
    textAlign: slot.align,
  );

  LyricsFragmentRender? _mixedFragRender(
    int index,
    int lane,
    LyricMixedLaneSlot slot,
    BalancedLyric balanced,
    double fs,
  ) => obtainLyricsMixedLaneFragments(
    f.fragCache,
    index,
    lane,
    slot,
    balanced,
    wordSweep: f.wordSweep,
    fontSize: fs,
    fontFamily: f.fontFamily,
    fontWeight: f.fontWeight,
    played: f.played,
    maxWidth: slot.width,
    textAlign: slot.align,
  );

  /// 混排行基础层（调用方已应用行缩放）。
  double _drawMixedBaseLanesRaw(
    Canvas canvas,
    int index,
    LyricGroup group,
    double cy,
    double h,
    double fs,
    double maxWidth,
    double alpha,
  ) {
    final slots = _mixedSlots(group, maxWidth);
    if (slots == null) return 0;
    final originX = _lineLeft(index, maxWidth);
    final top = cy - h / 2;
    var maxH = 0.0;
    for (var k = 0; k < slots.length; k++) {
      final slot = slots[k];
      final balanced = _mixedBalanced(index, k, slot, fs);
      final p = _mixedParagraph(
        index,
        k,
        slot,
        balanced,
        active: false,
        alpha: alpha,
        fs: fs,
      );
      canvas.save();
      canvas.translate(originX + slot.left, top);
      canvas.drawParagraph(p, Offset.zero);
      canvas.restore();
      if (p.height > maxH) maxH = p.height;
    }
    return maxH;
  }

  /// 混排行激活层（调用方已应用行缩放）。
  double _drawMixedActiveLanesRaw(
    Canvas canvas,
    int index,
    LyricGroup group,
    double cy,
    double h,
    double fs,
    double maxWidth,
  ) {
    final slots = _mixedSlots(group, maxWidth);
    if (slots == null) return 0;
    final balancedList = <BalancedLyric>[];
    final frList = <LyricsFragmentRender?>[];
    for (var k = 0; k < slots.length; k++) {
      final slot = slots[k];
      final balanced = _mixedBalanced(index, k, slot, fs);
      balancedList.add(balanced);
      frList.add(_mixedFragRender(index, k, slot, balanced, fs));
    }
    final useFragments = frList.every((fr) => fr != null);
    final originX = _lineLeft(index, maxWidth);
    final top = cy - h / 2;
    var maxH = 0.0;
    for (var k = 0; k < slots.length; k++) {
      final slot = slots[k];
      canvas.save();
      canvas.translate(originX + slot.left, top);
      if (useFragments) {
        final fr = frList[k]!;
        _drawFragments(canvas, group, fr, fs, maxWidth);
        if (fr.height > maxH) maxH = fr.height;
      } else {
        final p = _mixedParagraph(
          index,
          k,
          slot,
          balancedList[k],
          active: true,
          alpha: 1,
          fs: fs,
        );
        canvas.drawParagraph(p, Offset.zero);
        if (p.height > maxH) maxH = p.height;
      }
      canvas.restore();
    }
    return maxH;
  }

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
    textAlign: _alignFor(index),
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
    textAlign: _alignFor(index),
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
    textAlign: _alignFor(index),
  );
}
