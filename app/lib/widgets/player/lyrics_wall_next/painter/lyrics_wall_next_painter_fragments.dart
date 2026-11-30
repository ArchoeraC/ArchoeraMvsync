// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_wall_next_painter.dart';

/// 逐字扫亮与译文/音译小字：扫亮羽化、词动画与副行绘制。
///
/// 方法都是同一个 [LyricsWallNextPainter] 的成员（扩展只为跨 part 拆文件），
/// 只读取 [WallFrame] 状态，不持有额外字段。
extension _WallFragmentParts on LyricsWallNextPainter {
  void _drawFragments(
    Canvas canvas,
    LyricGroup group,
    LyricsFragmentRender fr,
    double fs,
    double maxWidth, {
    double lineHeightEm = kLyricLineHeightEm,
  }) {
    final lineStart = group.original.timeMs;
    final pos = f.positionMs;
    for (var k = 0; k < fr.length; k++) {
      final box = fr.boxes[k];
      final startAbs = lineStart + fr.startMs[k];
      final dur = fr.durationMs[k];
      final t = pos - startAbs;
      final anim = _wordAnim(k, fr, dur, pos - lineStart, fs);

      canvas.save();
      final cx = box.left + box.width / 2;
      final cy = box.top + box.height / 2;
      if (anim.dx != 0 || anim.dy != 0 || anim.scale != 1.0) {
        canvas.translate(cx + anim.dx, cy + anim.dy);
        canvas.scale(anim.scale);
        canvas.translate(-cx, -cy);
      }
      if (t >= dur) {
        canvas.drawParagraph(fr.lit[k], Offset(box.left, box.top));
      } else if (t <= 0) {
        canvas.drawParagraph(fr.dim[k], Offset(box.left, box.top));
      } else {
        canvas.drawParagraph(fr.dim[k], Offset(box.left, box.top));
        _drawSweepLit(canvas, fr, k, box, t / dur);
      }
      canvas.restore();
    }
  }

  void _drawSweepLit(
    Canvas canvas,
    LyricsFragmentRender fr,
    int k,
    FragBox box,
    double p,
  ) {
    final lit = fr.lit[k];
    final rect = Rect.fromLTWH(
      box.left - 1,
      box.top - 1,
      box.width + 2,
      box.height + 2,
    );
    final width = math.max(1.0, box.width);
    final feather = (f.wordFadeWidth * f.fontSize).clamp(1.0, width * 2);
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

  WordAnim _wordAnim(
    int k,
    LyricsFragmentRender fr,
    int dur,
    int lineRelMs,
    double fs,
  ) => resolveWordAnim(
    text: fr.texts[k],
    index: k,
    count: fr.length,
    relStartMs: fr.startMs[k],
    durationMs: dur,
    lineRelMs: lineRelMs,
    fontSize: fs,
  );

  void _drawSubLines(
    Canvas canvas,
    int index,
    LyricGroup group,
    double mainBottom, {
    required bool active,
    required double alpha,
    required double fs,
    required double maxWidth,
  }) {
    var below = mainBottom;
    final subFs = lyricTranslationFontSize(fs);
    final tr = group.translation;
    if (f.showTranslation && tr != null && tr.isNotEmpty) {
      final fr = active
          ? _subFragRender(
              index,
              group,
              roman: false,
              fs: fs,
              maxWidth: maxWidth,
            )
          : null;
      if (fr != null) {
        canvas.save();
        canvas.translate(f.width / 2 - fr.width / 2, below);
        _drawFragments(
          canvas,
          group,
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
          tr,
          active,
          alpha,
          fs,
          maxWidth,
        );
        canvas.drawParagraph(sub, Offset(f.width / 2 - sub.width / 2, below));
        below += sub.height;
      }
    }
    final ro = group.romaji;
    if (f.showRomanization && ro != null && ro.isNotEmpty) {
      final fr = active
          ? _subFragRender(
              index,
              group,
              roman: true,
              fs: fs,
              maxWidth: maxWidth,
            )
          : null;
      if (fr != null) {
        canvas.save();
        canvas.translate(f.width / 2 - fr.width / 2, below);
        _drawFragments(
          canvas,
          group,
          fr,
          subFs,
          maxWidth,
          lineHeightEm: kLyricTranslationLineHeightEm,
        );
        canvas.restore();
        below += fr.height;
      } else {
        final sub = _romajiParagraph(index, ro, active, alpha, fs, maxWidth);
        canvas.drawParagraph(sub, Offset(f.width / 2 - sub.width / 2, below));
        below += sub.height;
      }
    }
  }

  LyricsFragmentRender? _subFragRender(
    int index,
    LyricGroup group, {
    required bool roman,
    required double fs,
    required double maxWidth,
  }) {
    if (!f.wordSweep) return null;
    final frags = roman ? group.romajiFragments : group.translationFragments;
    final text = roman ? group.romaji : group.translation;
    if (frags == null || frags.isEmpty || text == null || text.isEmpty) {
      return null;
    }
    final subFs = lyricTranslationFontSize(fs);
    final litAlpha = roman ? 0.65 : 0.8;
    final unsungAlpha = litAlpha * LyricsWallNextPainter._unsungAlpha;
    final cache = roman ? f.romaFragCache : f.transFragCache;
    final key = (
      text,
      f.fontFamily,
      subFs,
      maxWidth,
      f.played.toARGB32(),
      unsungAlpha,
      litAlpha,
      f.textAlign,
    );
    return cache.obtain(
      index,
      key,
      () => buildLyricsFragmentRender(
        fragments: frags,
        lineText: text,
        fontFamily: f.fontFamily,
        fontSize: subFs,
        weight: FontWeight.w400,
        maxWidth: maxWidth,
        played: f.played,
        unsungAlpha: unsungAlpha,
        litAlpha: litAlpha,
        lineHeightEm: kLyricTranslationLineHeightEm,
        textAlign: f.textAlign,
      ),
    );
  }
}
