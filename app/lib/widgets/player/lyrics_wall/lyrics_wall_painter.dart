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
import '../lyrics_shared/lyrics_balance_cache.dart';
import '../lyrics_shared/lyrics_bake_cache.dart';
import '../lyrics_shared/lyrics_duet.dart';
import '../lyrics_shared/lyrics_fragment_render.dart';
import '../lyrics_shared/lyrics_fragment_paint.dart';
import '../lyrics_shared/lyrics_layout.dart';
import '../lyrics_shared/lyrics_mixed.dart';
import '../lyrics_shared/lyrics_line_text.dart';
import '../lyrics_shared/lyrics_balance.dart';
import '../lyrics_shared/lyrics_row_visual.dart';
import 'wall_bake.dart';
import 'wall_frame.dart';
import 'wall_geometry.dart';
import 'wall_tuning.dart';

part 'painter/lyrics_wall_painter_panel.dart';
part 'painter/lyrics_wall_painter_lines.dart';
part 'painter/lyrics_wall_painter_fragments.dart';
part 'painter/lyrics_wall_painter_text.dart';

class LyricsWallPainter extends CustomPainter {
  LyricsWallPainter(this.f, Listenable repaint) : super(repaint: repaint);

  final WallFrame f;

  static const double _liteGhostScale = 1.04;
  static const double _liteGhostAlpha = 0.35;

  /// 第 [index] 行的最终水平对齐：对唱分栏优先，其余用布局默认对齐。
  TextAlign _alignFor(int index) => index >= 0 && index < f.groups.length
      ? f.duet.resolve(f.groups[index], f.textAlign)
      : f.textAlign;

  /// 单行最大放大倍数（聚焦/激活峰值）。
  double get _maxLineScale => kWallMaxLineScale;

  /// 该行可用排版宽度（对唱分栏时对侧缩进，并按聚焦放大倍数预留宽度）。
  double _maxWidthFor(int index) {
    final base = math.max(kWallMinContentWidth, f.width - kWallContentInset);
    final width = index < 0 || index >= f.groups.length
        ? base
        : f.duet.lineWidth(f.groups[index], base, f.width);
    final scale = _maxLineScale;
    return scale == 1.0 ? width : width / scale;
  }

  /// 该行排版盒左缘（视口坐标）。
  ///
  /// 按对齐方式贴内容区左/右缘或视口中心：缩放锚点就在同一侧/中心，
  /// 预留过缩放的排版盒放大后正好落在原始内容区内。
  double _lineLeft(int index, double paragraphWidth) {
    final base = math.max(kWallMinContentWidth, f.width - kWallContentInset);
    final contentLeft = (f.width - base) / 2;
    final align = _alignFor(index);
    return switch (align) {
      TextAlign.left || TextAlign.start || TextAlign.justify => contentLeft,
      TextAlign.right || TextAlign.end => contentLeft + base - paragraphWidth,
      _ => f.width / 2 - paragraphWidth / 2,
    };
  }

  /// 行中心 y：只使用整墙运动层的位置，不额外推开相邻行。
  double _lineY(int index) => f.yAt(index);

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

  @override
  bool shouldRepaint(LyricsWallPainter old) => false;
}

/// 画家重绘通知器。
class WallRepaint extends ChangeNotifier {
  void notify() => notifyListeners();
}
