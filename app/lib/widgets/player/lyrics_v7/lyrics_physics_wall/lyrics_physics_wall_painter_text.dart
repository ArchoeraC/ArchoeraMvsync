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
    final lineStart = g.original.timeMs;
    final pos = c.positionMs;
    final n = fr.length;
    for (var k = 0; k < n; k++) {
      final box = fr.boxes[k];
      final startAbs = lineStart + fr.startMs[k];
      final dur = fr.durationMs[k];
      final t = pos - startAbs;
      final anim = _wordAnim(k, n, fr, dur, pos - lineStart, fs);

      canvas.save();
      final cx = box.left + box.width / 2;
      final cyF = box.top + box.height / 2;
      if (anim.dx != 0 || anim.dy != 0 || anim.scale != 1.0) {
        canvas.translate(cx + anim.dx, cyF + anim.dy);
        canvas.scale(anim.scale);
        canvas.translate(-cx, -cyF);
      }
      if (t >= dur) {
        canvas.drawParagraph(fr.lit[k], Offset(box.left, box.top));
      } else if (t <= 0) {
        canvas.drawParagraph(fr.dim[k], Offset(box.left, box.top));
      } else {
        canvas.drawParagraph(fr.dim[k], Offset(box.left, box.top));
        _drawSweepLit(canvas, fr, k, box, t / dur, fs);
      }
      canvas.restore();
    }
  }

  /// 扫亮羽化：在未唱底上叠一层「已唱」，并用 x 方向线性渐变做 dstIn 遮罩。
  void _drawSweepLit(
    Canvas canvas,
    LyricsFragmentRender fr,
    int k,
    FragBox box,
    double p,
    double fs,
  ) {
    final lit = fr.lit[k];
    final rect = Rect.fromLTWH(
      box.left - 1,
      box.top - 1,
      box.width + 2,
      box.height + 2,
    );
    final width = math.max(1.0, box.width);
    final feather = (c.wordFadeWidth * fs).clamp(1.0, width * 2);
    final x0 = width * p.clamp(0.0, 1.0);
    var a = ((x0 - feather / 2) / width).clamp(0.0, 1.0);
    var b = ((x0 + feather / 2) / width).clamp(0.0, 1.0);
    if (b <= a) b = math.min(1.0, a + 1e-3);
    final shader = ui.Gradient.linear(
      Offset(box.left, box.top),
      Offset(box.left + width, box.top),
      const [Color(0xFFFFFFFF), Color(0x00FFFFFF)],
      [a, b],
    );
    canvas.saveLayer(rect, Paint());
    canvas.drawParagraph(lit, Offset(box.left, box.top));
    canvas.drawRect(
      rect,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = shader,
    );
    canvas.restore();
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
  V7BalancedGroup _balanced(int index, LyricGroup g, double maxWidth) =>
      c.balanceCache.obtain(
        index,
        v7BalanceKey(
          g,
          fontSize: c.fontSize,
          fontFamily: c.fontFamily,
          fontWeight: c.fontWeight,
          maxWidth: maxWidth,
          showTranslation: c.showTranslation,
          showRomanization: c.showRomanization,
        ),
        () => buildV7Balance(
          g,
          fontSize: c.fontSize,
          fontFamily: c.fontFamily,
          fontWeight: c.fontWeight,
          maxWidth: maxWidth,
          showTranslation: c.showTranslation,
          showRomanization: c.showRomanization,
        ),
      );

  LyricsFragmentRender? _fragRender(
    int index,
    LyricGroup g,
    double fs,
    double maxWidth,
  ) {
    final frags = g.fragments;
    if (!c.wordSweep || frags == null || frags.isEmpty) return null;
    final balanced = _balanced(index, g, maxWidth).main;
    final key = (
      balanced.text,
      c.fontFamily,
      fs,
      c.fontWeight.value,
      maxWidth,
      c.played.toARGB32(),
      _Painter._unsungAlpha,
      _Painter._litAlpha,
      c.textAlign,
    );
    return c.fragCache.obtain(
      index,
      key,
      () => buildLyricsFragmentRender(
        fragments: balanced.fragments ?? frags,
        lineText: balanced.text,
        fontFamily: c.fontFamily,
        fontSize: fs,
        weight: c.fontWeight,
        maxWidth: maxWidth,
        played: c.played,
        unsungAlpha: _Painter._unsungAlpha,
        litAlpha: _Painter._litAlpha,
        textAlign: c.textAlign,
      ),
    );
  }

  /// 整行段落（未激活 = 未唱色 × alpha × w400；激活 = 已唱色 × w600）。
  ui.Paragraph _solidParagraph(
    int index,
    LyricGroup g, {
    required bool active,
    required double alpha,
    required double fs,
    required double maxWidth,
  }) {
    final weight = active ? c.fontWeight : FontWeight.w400;
    final color = active
        ? c.played.withValues(alpha: alpha)
        : c.unplayed.withValues(alpha: alpha);
    final balanced = _balanced(index, g, maxWidth).main;
    final key = (
      balanced.text,
      c.fontFamily,
      fs,
      weight.value,
      color.toARGB32(),
      maxWidth,
      c.textAlign,
    );
    return c.cache.obtainMain(index, key, () {
      final b = ui.ParagraphBuilder(
        _Painter._pStyle(c.fontFamily, fs, weight, textAlign: c.textAlign),
      );
      b.pushStyle(_Painter._uiStyle(c.fontFamily, fs, weight, color));
      b.addText(balanced.text);
      b.pop();
      return _Painter._layout(b, maxWidth);
    });
  }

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
        canvas.translate(c.w / 2 - fr.width / 2, below);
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
        canvas.drawParagraph(sub, Offset(c.w / 2 - sub.width / 2, below));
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
        canvas.translate(c.w / 2 - fr.width / 2, below);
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
        canvas.drawParagraph(sub, Offset(c.w / 2 - sub.width / 2, below));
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
  }) {
    if (!c.wordSweep) return null;
    final frags = line.fragments;
    final text = line.text;
    // 普通行（翻译/音译同样没有字级片段）不做逐字。
    if (frags == null || frags.isEmpty || text.isEmpty) {
      return null;
    }
    final subFs = lyricTranslationFontSize(fs);
    // 与 _translationParagraph / _romajiParagraph 的激活色一致：
    // 翻译 lit 0.8 / 音译 lit 0.65，未唱取 lit × 0.4（对齐主行 0.4 比例）。
    final litAlpha = roman ? 0.65 : 0.8;
    final unsungAlpha = litAlpha * _Painter._unsungAlpha;
    final cache = roman ? c.romaFragCache : c.transFragCache;
    final key = (
      text,
      c.fontFamily,
      subFs,
      maxWidth,
      c.played.toARGB32(),
      unsungAlpha,
      litAlpha,
      c.textAlign,
    );
    return cache.obtain(
      index,
      key,
      () => buildLyricsFragmentRender(
        fragments: frags,
        lineText: text,
        fontFamily: c.fontFamily,
        fontSize: subFs,
        weight: FontWeight.w400,
        maxWidth: maxWidth,
        played: c.played,
        unsungAlpha: unsungAlpha,
        litAlpha: litAlpha,
        lineHeightEm: kLyricTranslationLineHeightEm,
        textAlign: c.textAlign,
      ),
    );
  }

  /// 音译（罗马音）小字段落（颜色含透明度，替代 saveLayer）。
  ui.Paragraph _romajiParagraph(
    int index,
    String text,
    bool active,
    double alpha,
    double fs,
    double maxWidth,
  ) {
    final color = active
        ? c.played.withValues(alpha: 0.65)
        : c.unplayed.withValues(alpha: alpha * 0.85);
    final subFs = lyricTranslationFontSize(fs);
    final key = (
      text,
      c.fontFamily,
      subFs,
      color.toARGB32(),
      maxWidth,
      c.textAlign,
    );
    return c.cache.obtainRomanization(index, key, () {
      final b = ui.ParagraphBuilder(
        _Painter._pStyle(
          c.fontFamily,
          subFs,
          FontWeight.w400,
          height: kLyricTranslationLineHeightEm,
          textAlign: c.textAlign,
        ),
      );
      b.pushStyle(
        _Painter._uiStyle(
          c.fontFamily,
          subFs,
          FontWeight.w400,
          color,
          height: kLyricTranslationLineHeightEm,
        ),
      );
      b.addText(text);
      b.pop();
      return _Painter._layout(b, maxWidth);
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
        ? c.played.withValues(alpha: 0.8)
        : c.unplayed.withValues(alpha: alpha);
    final subFs = lyricTranslationFontSize(fs);
    final key = (
      text,
      c.fontFamily,
      subFs,
      color.toARGB32(),
      maxWidth,
      c.textAlign,
    );
    return c.cache.obtainTranslation(index, key, () {
      final b = ui.ParagraphBuilder(
        _Painter._pStyle(
          c.fontFamily,
          subFs,
          FontWeight.w400,
          height: kLyricTranslationLineHeightEm,
          textAlign: c.textAlign,
        ),
      );
      b.pushStyle(
        _Painter._uiStyle(
          c.fontFamily,
          subFs,
          FontWeight.w400,
          color,
          height: kLyricTranslationLineHeightEm,
        ),
      );
      b.addText(text);
      b.pop();
      return _Painter._layout(b, maxWidth);
    })!;
  }
}
