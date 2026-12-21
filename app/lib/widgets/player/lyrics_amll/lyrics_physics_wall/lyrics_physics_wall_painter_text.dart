// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_physics_wall.dart';

/// 文本层：逐字扫亮、段落构建与译文/音译小字绘制。
///
/// 方法都是同一个 [_Painter] 的成员（扩展只为跨 part 拆文件），
/// 只读取 [_PaintCtx] 状态，不持有额外字段。
extension _PainterTextParts on _Painter {
  /// 逐字绘制：未唱 → 未唱变体；已唱 → 已唱变体；正在扫过 → 未唱打底 +
  /// 羽化遮罩裁切的已唱（对齐 AMLL 的渐变蒙版扫亮）。
  void _drawFragments(
    Canvas canvas,
    LyricGroup g,
    LyricsFragmentRender fr,
    double fs,
    double maxWidth, {
    double lineHeightEm = kLyricLineHeightEm,
  }) {
    final n = fr.length;
    paintLyricsFragments(
      canvas,
      fr,
      lineStartMs: g.original.timeMs,
      positionMs: c.positionMs,
      featherPx: c.wordFadeWidth * fs,
      transform: (k, dur, lineRelMs) {
        final anim = _wordAnim(k, n, fr, dur, lineRelMs, fs);
        return (dx: anim.dx, dy: anim.dy, scale: anim.scale);
      },
    );
  }

  /// 单个字/词的每帧动画参数（对齐 AMLL float + emphasize）。
  WordAnim _wordAnim(
    int k,
    int n,
    LyricsFragmentRender fr,
    int dur,
    int tRel,
    double fs,
  ) => resolveWordAnim(
    text: fr.texts[k],
    index: k,
    count: n,
    relStartMs: fr.startMs[k],
    durationMs: dur,
    lineRelMs: tRel,
    fontSize: fs,
  );

  /// 当前组的平衡换行结果（可见窗口缓存；主行 / 译文 / 音译共享）。
  LyricsBalancedGroup _balanced(int index, LyricGroup g, double maxWidth) =>
      obtainLyricsBalancedGroup(
        c.balanceCache,
        index,
        g,
        fontSize: c.fontSize,
        fontFamily: c.fontFamily,
        fontWeight: c.fontWeight,
        maxWidth: maxWidth,
        showTranslation: c.showTranslation,
        showRomanization: c.showRomanization,
      );

  LyricsFragmentRender? _fragRender(
    int index,
    LyricGroup g,
    double fs,
    double maxWidth,
  ) => obtainLyricsLineFragments(
    c.fragCache,
    index,
    g,
    _balanced(index, g, maxWidth),
    wordSweep: c.wordSweep,
    fontSize: fs,
    fontFamily: c.fontFamily,
    fontWeight: c.fontWeight,
    played: c.played,
    maxWidth: maxWidth,
    textAlign: _alignFor(index),
  );

  /// 词级混排的列槽位（null = 普通单列行 / 设置关闭混排）。
  List<LyricMixedLaneSlot>? _mixedSlots(LyricGroup g, double maxWidth) =>
      c.duet.mixedEnabled ? mixedLaneSlotsFor(g, maxWidth) : null;

  BalancedLyric _mixedBalanced(
    int index,
    int lane,
    LyricMixedLaneSlot slot,
    double fs,
  ) => obtainLyricsMixedLaneBalanced(
    c.balanceCache,
    index,
    lane,
    slot,
    fontSize: fs,
    fontFamily: c.fontFamily,
    fontWeight: c.fontWeight,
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
    c.cache,
    index,
    lane,
    balanced,
    active: active,
    alpha: alpha,
    fontSize: fs,
    fontFamily: c.fontFamily,
    fontWeight: c.fontWeight,
    played: c.played,
    unplayed: c.unplayed,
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
    c.fragCache,
    index,
    lane,
    slot,
    balanced,
    wordSweep: c.wordSweep,
    fontSize: fs,
    fontFamily: c.fontFamily,
    fontWeight: c.fontWeight,
    played: c.played,
    maxWidth: slot.width,
    textAlign: slot.align,
  );

  /// 混排行基础层：各列按各自声部对齐并排绘制，返回主行高度。
  double _drawMixedBaseLanes(
    Canvas canvas,
    int index,
    LyricGroup g,
    double cy,
    double h,
    double fs,
    double maxWidth,
    double alpha,
    double scale,
  ) {
    final slots = _mixedSlots(g, maxWidth);
    if (slots == null) return 0;
    canvas.save();
    _scaleRow(canvas, index, cy, scale);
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
    canvas.restore();
    return maxH;
  }

  /// 混排行激活层：有逐字时各列逐字扫亮，否则整列激活色段落。
  double _drawMixedActiveLanes(
    Canvas canvas,
    int index,
    LyricGroup g,
    double cy,
    double h,
    double fs,
    double maxWidth,
    double scale,
  ) {
    final slots = _mixedSlots(g, maxWidth);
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
    canvas.save();
    _scaleRow(canvas, index, cy, scale);
    final originX = _lineLeft(index, maxWidth);
    final top = cy - h / 2;
    var maxH = 0.0;
    for (var k = 0; k < slots.length; k++) {
      final slot = slots[k];
      canvas.save();
      canvas.translate(originX + slot.left, top);
      if (useFragments) {
        final fr = frList[k]!;
        _drawFragments(canvas, g, fr, fs, maxWidth);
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
    canvas.restore();
    return maxH;
  }

  /// 整行段落（未激活 = 未唱色 × alpha × w400；激活 = 已唱色 × 字重）。
  ui.Paragraph _solidParagraph(
    int index,
    LyricGroup g, {
    required bool active,
    required double alpha,
    required double fs,
    required double maxWidth,
  }) => buildLyricsLineParagraph(
    c.cache,
    index,
    _balanced(index, g, maxWidth),
    active: active,
    alpha: alpha,
    fontSize: fs,
    fontFamily: c.fontFamily,
    fontWeight: c.fontWeight,
    played: c.played,
    unplayed: c.unplayed,
    maxWidth: maxWidth,
    textAlign: _alignFor(index),
  );

  /// 主行下方的附属小字：**翻译在上、音译（罗马音）在下**。
  ///
  /// 对齐 AMLL `lyric-line` 子节点顺序（`lyric-line.ts`：children =
  /// [main, translation, romanization]）与 `gap: .3em`；音译直接贴主行会让
  /// 罗马注音出现在译文上方，与原设计不符。
  void _drawSubLines(
    Canvas canvas,
    int index,
    LyricGroup g,
    double mainBottom, {
    required bool active,
    required double alpha,
    required double fs,
    required double maxWidth,
  }) {
    // AMLL 的主行/译文/音译是 `.lyricLine` 内的块级兄弟，直接堆叠，不加 gap。
    final balanced = _balanced(index, g, maxWidth);
    var below = mainBottom;
    final subFs = lyricTranslationFontSize(fs);
    final tr = balanced.translation;
    if (tr != null) {
      final fr = active
          ? _subFragRender(index, tr, roman: false, fs: fs, maxWidth: maxWidth)
          : null;
      if (fr != null) {
        canvas.save();
        canvas.translate(_lineLeft(index, fr.width), below);
        _drawFragments(
          canvas,
          g,
          fr,
          subFs,
          maxWidth,
          lineHeightEm: kLyricTranslationLineHeightEm,
        );
        canvas.restore();
        below += fr.height;
      } else {
        final sub = _translationParagraph(
          index,
          tr.text,
          active,
          alpha,
          fs,
          maxWidth,
        );
        canvas.drawParagraph(sub, Offset(_lineLeft(index, sub.width), below));
        below += sub.height;
      }
    }
    final ro = balanced.romaji;
    if (ro != null) {
      final fr = active
          ? _subFragRender(index, ro, roman: true, fs: fs, maxWidth: maxWidth)
          : null;
      if (fr != null) {
        canvas.save();
        canvas.translate(_lineLeft(index, fr.width), below);
        _drawFragments(
          canvas,
          g,
          fr,
          subFs,
          maxWidth,
          lineHeightEm: kLyricTranslationLineHeightEm,
        );
        canvas.restore();
        below += fr.height;
      } else {
        final sub = _romajiParagraph(
          index,
          ro.text,
          active,
          alpha,
          fs,
          maxWidth,
        );
        canvas.drawParagraph(sub, Offset(_lineLeft(index, sub.width), below));
        below += sub.height;
      }
    }
  }

  /// 翻译 / 音译小字的逐字渲染（无片段 / 关闭逐字时返回 null 回退段落）。
  LyricsFragmentRender? _subFragRender(
    int index,
    BalancedLyric line, {
    required bool roman,
    required double fs,
    required double maxWidth,
  }) => obtainLyricsSubLineFragments(
    roman ? c.romaFragCache : c.transFragCache,
    index,
    line,
    roman: roman,
    wordSweep: c.wordSweep,
    fontSize: fs,
    fontFamily: c.fontFamily,
    played: c.played,
    maxWidth: maxWidth,
    textAlign: _alignFor(index),
  );

  /// 音译（罗马音）小字段落（颜色含透明度，替代 saveLayer）。
  ui.Paragraph _romajiParagraph(
    int index,
    String text,
    bool active,
    double alpha,
    double fs,
    double maxWidth,
  ) => buildLyricsSubLineParagraph(
    c.cache,
    index,
    text,
    roman: true,
    active: active,
    alpha: alpha,
    fontSize: fs,
    fontFamily: c.fontFamily,
    played: c.played,
    unplayed: c.unplayed,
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
    c.cache,
    index,
    text,
    roman: false,
    active: active,
    alpha: alpha,
    fontSize: fs,
    fontFamily: c.fontFamily,
    played: c.played,
    unplayed: c.unplayed,
    maxWidth: maxWidth,
    textAlign: _alignFor(index),
  );
}
