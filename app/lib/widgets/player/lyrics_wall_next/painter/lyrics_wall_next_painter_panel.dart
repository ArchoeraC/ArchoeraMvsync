// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_wall_next_painter.dart';

/// 整层档与几何辅助：面板烘焙/过渡贴图、透明度与行边界。
///
/// 方法都是同一个 [LyricsWallNextPainter] 的成员（扩展只为跨 part 拆文件），
/// 只读取 [WallFrame] 状态，不持有额外字段。
extension _WallPanelParts on LyricsWallNextPainter {
  /// 整层档（panel）：稳态走逐行烘焙贴图，过渡帧基座优先复用烘焙图。
  void _paintPanel(
    Canvas canvas,
    List<int> visible,
    Map<int, double> fades,
    double sigma,
  ) {
    final g = f.geometry!;
    final steady = _panelSteady(visible, fades);
    var baked = false;
    if (f.bakeEnabled && steady) {
      // 稳态贴图：整层高斯已在烘焙图里，每帧只剩逐行贴图 + 激活行。
      baked = true;
      for (final i in visible) {
        if (i == f.active) continue;
        final cy = _lineY(i);
        if ((fades[i] ?? 0) > 0.005) continue;
        final line = f.bake.lookup(f, i);
        if (line == null) {
          // 尚未烘焙：本帧回退逐行高斯（观感等价），由下面预取摊开。
          _drawLine(canvas, i, cy, 0, blur: sigma);
          continue;
        }
        final alpha = (_alphaFor(i) * _edgeAlphaAt(cy)).clamp(0.0, 1.0);
        if (alpha > 0.002) _drawBaked(canvas, line, cy, alpha);
      }
      _drawActiveOverlay(canvas, visible, fades, g);
      // 每帧最多烘一张（视口上下各 2 行），把成本摊到稳态帧。
      f.bake.prefetchOne(
        f: f,
        visible: visible.toSet(),
        paintBase: (cv, index) => _drawBase(
          cv,
          index,
          0.0,
          0.0,
          alphaOverride: 1.0,
          scaleOverride: f.enableScale ? 0.97 : 1.0,
        ),
      );
    } else {
      // 过渡帧：基座优先用位置无关的烘焙图（行在动但模糊外观不变），
      // 无缓存/强度动画中才回退逐行高斯；激活外观始终逐帧重绘。
      final useCache = f.bakeEnabled && f.blurStrengthSettled;
      for (final i in visible) {
        final cy = _lineY(i);
        final fade = fades[i] ?? 0;
        final line = useCache ? f.bake.lookup(f, i) : null;
        if (line == null) {
          _drawLine(canvas, i, cy, fade, blur: i == f.active ? 0 : sigma);
          continue;
        }
        final baseAlpha = (_alphaFor(i) * (1 - fade) * _edgeAlphaAt(cy)).clamp(
          0.0,
          1.0,
        );
        if (baseAlpha > 0.004) _drawBaked(canvas, line, cy, baseAlpha);
        _drawActiveLayer(canvas, i, cy, fade, edge: _edgeAlphaAt(cy));
      }
    }
    f.lastFrameBaked = baked;
  }

  void _drawActiveOverlay(
    Canvas canvas,
    List<int> visible,
    Map<int, double> fades,
    WallGeometry g,
  ) {
    for (final i in visible) {
      final cy = _lineY(i);
      _drawActiveLayer(canvas, i, cy, fades[i] ?? 0, edge: _edgeAlphaAt(cy));
    }
  }

  /// 稳态判定：无动画、失焦强度已到目标、激活外观完整、其余行已熄灭。
  ///
  /// 缩放由 fade 直接推导（非激活恒 0.97），因此无需再单独比对。
  bool _panelSteady(List<int> visible, Map<int, double> fades) {
    if (!f.staticIdle || !f.blurStrengthSettled) return false;
    if (f.active >= f.groups.length) return false;
    if (f.active >= 0 && (fades[f.active] ?? 0) < 0.995) return false;
    for (final i in visible) {
      if (i == f.active) continue;
      if ((fades[i] ?? 0) > 0.005) return false;
    }
    return true;
  }

  void _drawBaked(Canvas canvas, BakedWallLine line, double cy, double alpha) {
    canvas.drawImageRect(
      line.image,
      Rect.fromLTWH(
        0,
        0,
        line.image.width.toDouble(),
        line.image.height.toDouble(),
      ),
      Rect.fromLTRB(0, cy + line.top, math.max(1.0, f.width), cy + line.bottom),
      Paint()
        ..filterQuality = ui.FilterQuality.low
        ..color = const Color(0xFFFFFFFF).withValues(alpha: alpha),
    );
  }

  double _alphaFor(int index) {
    final isBg = index < f.groups.length && f.groups[index].isBG;
    final focus = f.active >= 0 ? f.active : f.anchor;
    var a = 1.0;
    if (!f.userScrolling) {
      final d = focus < 0 ? 99.0 : (index - focus).abs().toDouble();
      a = math
          .max(f.inactiveAlpha, 1 - (math.max(0.0, d - 1) * 0.35))
          .clamp(0.0, 1.0);
    }
    if (isBg) a *= 0.4;
    return a;
  }

  double _edgeAlphaAt(double cy) {
    if (!f.edgeFade) return 1.0;
    final viewH = f.height;
    if (viewH <= 0) return 1.0;
    return lyricsEdgeFadeAt(cy / viewH);
  }

  double _lineHeightAt(int index) =>
      index < f.geometry!.heights.length ? f.geometry!.heights[index] : 40.0;

  Rect _lineBounds(int index, double cy) {
    final h = _lineHeightAt(index);
    final pad = f.fontSize * 0.5;
    // 左右也留出余量：激活行放大会把行宽略微撑出内容区。
    return Rect.fromLTRB(
      -pad,
      cy - h / 2 - pad,
      math.max(1.0, f.width) + pad,
      cy + h / 2 + pad,
    );
  }
}
