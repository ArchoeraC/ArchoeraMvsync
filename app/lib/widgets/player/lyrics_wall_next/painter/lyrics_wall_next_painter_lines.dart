// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_wall_next_painter.dart';

/// 行绘制层：基础外观、激活外观与逐行离屏失焦。
///
/// 方法都是同一个 [LyricsWallNextPainter] 的成员（扩展只为跨 part 拆文件），
/// 只读取 [WallFrame] 状态，不持有额外字段。
extension _WallLineParts on LyricsWallNextPainter {
  void _drawLine(
    Canvas canvas,
    int index,
    double cy,
    double fade, {
    required double blur,
  }) {
    final blurLayer = blur > 0.05;
    if (blurLayer) {
      canvas.saveLayer(
        _lineBounds(index, cy),
        Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
      );
    }
    final edge = _edgeAlphaAt(cy);
    _drawBase(canvas, index, cy, fade, edge: edge);
    _drawActiveLayer(canvas, index, cy, fade, edge: edge);
    if (blurLayer) canvas.restore();
  }

  /// 基础层：非激活外观。`fade → 1` 时完全被激活外观盖住，可跳过。
  ///
  /// [alphaOverride] / [scaleOverride] 供烘焙使用：把透明度归一为 1、缩放固定
  /// 为稳态值后栅格一次，绘制时再乘实际 alpha（高斯对 alpha 线性，等价）。
  void _drawBase(
    Canvas canvas,
    int index,
    double cy,
    double fade, {
    double? alphaOverride,
    double? scaleOverride,
    double edge = 1.0,
  }) {
    if (fade >= 0.995) return;
    final group = f.groups[index];
    final fs = group.isBG ? f.fontSize * kBgFontScale : f.fontSize;
    final maxWidth = math.max(40.0, f.width - LyricsWallNextPainter._widthPad);
    final alpha = (alphaOverride ?? _alphaFor(index)) * edge;
    if (alpha <= 0.002) return;
    final scale =
        scaleOverride ?? f.visuals.scaleAt(index, enableScale: f.enableScale);
    final base = _solidParagraph(
      index,
      group,
      active: false,
      alpha: alpha,
      fs: fs,
      maxWidth: maxWidth,
    );
    final h = _lineHeightAt(index);
    final crossfade = fade > 0.005;
    if (crossfade) {
      canvas.saveLayer(
        _lineBounds(index, cy),
        Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: 1 - fade),
      );
    }
    canvas.save();
    // 非激活层只做轻微缩小，保持居中缩放；烘焙图与位置无关，不能被
    // 「朝视口中心」的锚点影响。
    _scaleAbout(canvas, cy, h, scale, centerY: true);
    canvas.save();
    canvas.translate(f.width / 2, cy);
    canvas.translate(-base.width / 2, -h / 2);
    canvas.drawParagraph(base, Offset.zero);
    canvas.restore();
    if (f.blurMode == WallBlurMode.lite && f.blurStrength > 0.02) {
      final ghost = _solidParagraph(
        index,
        group,
        active: false,
        alpha: alpha * LyricsWallNextPainter._liteGhostAlpha * f.blurStrength,
        fs: fs,
        maxWidth: maxWidth,
      );
      canvas.save();
      canvas.translate(f.width / 2, cy);
      canvas.scale(LyricsWallNextPainter._liteGhostScale);
      canvas.translate(-ghost.width / 2, -h / 2);
      canvas.drawParagraph(ghost, Offset.zero);
      canvas.restore();
    }
    _drawSubLines(
      canvas,
      index,
      group,
      cy - h / 2 + base.height,
      active: false,
      alpha: alpha,
      fs: fs,
      maxWidth: maxWidth,
    );
    canvas.restore();
    if (crossfade) canvas.restore();
  }

  /// 以「朝向锚定位置」的方向缩放：上方的行向下长、下方的行向上长，
  /// 避免放大后从视口边缘被裁掉；锚定位置附近连续过渡到行中心，
  /// 防止激活行归位时锚点翻转造成向下跳变（见 [wallScaleAnchorY]）。
  double _scaleAnchorY(double cy, double h) =>
      wallScaleAnchorY(cy: cy, height: h, viewHeight: f.height, align: f.align);

  /// 按声明式 [WallFrame.textAlign] 选择水平锚点：左对齐固定左边、
  /// 右对齐固定右边、居中固定中心，放大时不会把整行推离相邻行。
  double _scaleAnchorX() => wallScaleAnchorX(
    align: f.textAlign,
    width: f.width,
    contentInset: LyricsWallNextPainter._widthPad,
  );

  void _scaleAbout(
    Canvas canvas,
    double cy,
    double h,
    double scale, {
    bool centerY = false,
  }) {
    final anchorX = _scaleAnchorX();
    final anchorY = centerY ? cy : _scaleAnchorY(cy, h);
    canvas.translate(anchorX, anchorY);
    canvas.scale(scale);
    canvas.translate(-anchorX, -anchorY);
  }

  void _drawActiveLayer(
    Canvas canvas,
    int index,
    double cy,
    double fade, {
    double edge = 1.0,
  }) {
    final a = (fade * edge).clamp(0.0, 1.0);
    if (a <= 0.005) return;
    final group = f.groups[index];
    final fs = group.isBG ? f.fontSize * kBgFontScale : f.fontSize;
    final maxWidth = math.max(40.0, f.width - LyricsWallNextPainter._widthPad);
    final scale = f.visuals.scaleAt(index, enableScale: f.enableScale);
    if (a >= 0.995) {
      canvas.save();
      canvas.clipRect(_lineBounds(index, cy));
      _drawActive(canvas, index, group, cy, scale, fs, maxWidth);
      canvas.restore();
      return;
    }
    canvas.saveLayer(
      _lineBounds(index, cy),
      Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: a),
    );
    _drawActive(canvas, index, group, cy, scale, fs, maxWidth);
    canvas.restore();
  }

  void _drawActive(
    Canvas canvas,
    int index,
    LyricGroup group,
    double cy,
    double scale,
    double fs,
    double maxWidth,
  ) {
    final h = _lineHeightAt(index);
    canvas.save();
    _scaleAbout(canvas, cy, h, scale);
    final fr = _fragRender(index, group, fs, maxWidth);
    if (fr != null) {
      canvas.save();
      canvas.translate(f.width / 2, cy);
      canvas.translate(-fr.width / 2, -h / 2);
      _drawFragments(canvas, group, fr, fs, maxWidth);
      canvas.restore();
      _drawSubLines(
        canvas,
        index,
        group,
        cy - h / 2 + fr.height,
        active: true,
        alpha: 1,
        fs: fs,
        maxWidth: maxWidth,
      );
      canvas.restore();
      return;
    }
    final main = _solidParagraph(
      index,
      group,
      active: true,
      alpha: 1,
      fs: fs,
      maxWidth: maxWidth,
    );
    canvas.save();
    canvas.translate(f.width / 2, cy);
    canvas.translate(-main.width / 2, -h / 2);
    canvas.drawParagraph(main, Offset.zero);
    canvas.restore();
    _drawSubLines(
      canvas,
      index,
      group,
      cy - h / 2 + main.height,
      active: true,
      alpha: 1,
      fs: fs,
      maxWidth: maxWidth,
    );
    canvas.restore();
  }
}
