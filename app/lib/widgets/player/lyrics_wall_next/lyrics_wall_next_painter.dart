// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 歌词墙渲染层：只读取 [WallFrame]，不做任何时间/运动决策。
///
/// 失焦路径：
/// - [WallBlurMode.panel]：所有非激活行合成到**一个**离屏层统一高斯；
/// - [WallBlurMode.perLine]：逐行离屏（最贴 AMLL 的半径梯度，最贵）；
/// - [WallBlurMode.lite]：放大 4% + 低透明重绘，零高斯；
/// - [WallBlurMode.off]：只剩透明度景深。
///
/// 逐字扫亮只给正在扫过的那一个词开羽化遮罩，稳态每帧离屏层数 ≤ 2。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../../services/lyrics/lyric_line.dart';
import '../lyrics_edge_fade.dart' show lyricsEdgeFadeAt;
import '../lyrics_v7/lyrics_balance_cache.dart';
import '../lyrics_v7/lyrics_fragment_render.dart';
import '../lyrics_v7/lyrics_layout.dart';
import '../lyrics_v7/lyrics_word_anim.dart';
import '../lyrics_view/lyrics_balance.dart';
import 'wall_bake.dart';
import 'wall_frame.dart';
import 'wall_geometry.dart';
import 'wall_tuning.dart';

part 'painter/lyrics_wall_next_painter_panel.dart';
part 'painter/lyrics_wall_next_painter_lines.dart';
part 'painter/lyrics_wall_next_painter_fragments.dart';
part 'painter/lyrics_wall_next_painter_text.dart';

class LyricsWallNextPainter extends CustomPainter {
  LyricsWallNextPainter(this.f, Listenable repaint) : super(repaint: repaint);

  final WallFrame f;

  static const double _widthPad = 24;
  static const double _unsungAlpha = 0.4;
  static const double _liteGhostScale = 1.04;
  static const double _liteGhostAlpha = 0.35;
  static const double _litAlpha = 1.0;

  /// 行中心 y：逐行弹簧位置 + 激活行的挤压偏移（仅绘制层）。
  double _lineY(int index) => f.yAt(index) + f.visuals.pushOffsetAt(index);

  @override
  void paint(Canvas canvas, Size size) {
    final g = f.geometry;
    if (g == null || f.groups.isEmpty || g.length == 0) return;

    final n = math.min(f.groups.length, g.length);
    final viewH = f.height > 0 ? f.height : size.height;
    final start = f.winStart.clamp(0, n);
    final end = f.winEnd.clamp(start, n);
    if (end <= start) return;

    final visible = <int>[];
    final keepFrag = <int>{};
    final fades = <int, double>{};
    final hideBoundary = f.active >= 0 ? f.active : (f.anchor + 1);

    for (var i = start; i < end; i++) {
      final cy = _lineY(i);
      final half = g.heights[i] / 2;
      if (cy + half < 0 || cy - half > viewH) continue;
      if (f.hidePassed && hideBoundary > 0 && i < hideBoundary) continue;
      final fade = f.visuals.fadeAt(i);
      if (fade > 0.02) keepFrag.add(i);
      visible.add(i);
      fades[i] = fade;
    }
    if (visible.isEmpty) {
      f.cache.pruneTo(const {});
      f.fragCache.pruneTo(const {});
      f.transFragCache.pruneTo(const {});
      f.romaFragCache.pruneTo(const {});
      f.balanceCache.pruneTo(const {});
      f.bake.pruneTo(const {});
      f.lastFrameBaked = false;
      return;
    }

    final mode = f.blurMode;
    final sigma = kWallPanelBlurSigma * f.blurStrength.clamp(0.0, 1.0);
    if (mode == WallBlurMode.panel && sigma > 0.05) {
      _paintPanel(canvas, visible, fades, sigma);
    } else {
      f.lastFrameBaked = false;
      for (final i in visible) {
        final blur = mode == WallBlurMode.perLine && i != f.active
            ? f.visuals.blurAt(i)
            : 0.0;
        _drawLine(canvas, i, _lineY(i), fades[i]!, blur: blur);
      }
    }

    final keep = visible.toSet();
    f.cache.pruneTo(keep);
    f.fragCache.pruneTo(keepFrag);
    f.transFragCache.pruneTo(keepFrag);
    f.romaFragCache.pruneTo(keepFrag);
    f.balanceCache.pruneTo(keep);
    f.bake.pruneTo(keep);
  }

  static ui.ParagraphStyle _pStyle(
    String? family,
    double fs,
    FontWeight w, {
    double height = kLyricLineHeightEm,
    ui.TextAlign textAlign = ui.TextAlign.center,
  }) => ui.ParagraphStyle(
    textAlign: textAlign,
    textDirection: ui.TextDirection.ltr,
    fontFamily: family,
    fontSize: fs,
    fontWeight: w,
    height: height,
  );

  static ui.TextStyle _uiStyle(
    String? family,
    double fs,
    FontWeight w,
    Color color, {
    double height = kLyricLineHeightEm,
    List<ui.Shadow>? shadows,
  }) => ui.TextStyle(
    color: color,
    fontFamily: family,
    fontSize: fs,
    fontWeight: w,
    height: height,
    shadows: shadows,
  );

  static ui.Paragraph _layout(ui.ParagraphBuilder b, double maxWidth) {
    final p = b.build();
    p.layout(ui.ParagraphConstraints(width: maxWidth));
    return p;
  }

  @override
  bool shouldRepaint(LyricsWallNextPainter old) => false;
}

/// 画家重绘通知器。
class WallRepaint extends ChangeNotifier {
  void notify() => notifyListeners();
}
