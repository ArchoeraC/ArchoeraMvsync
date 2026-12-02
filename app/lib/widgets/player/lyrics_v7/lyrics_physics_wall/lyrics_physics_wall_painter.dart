// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_physics_wall.dart';

class _Painter extends CustomPainter {
  _Painter(this.c, Listenable repaint) : super(repaint: repaint);
  final _PaintCtx c;

  /// 该行是否拥有**真实字级时间轴**（YRC/QRC/KRC/ESLyric/TTML 等）。
  ///
  /// 普通逐行 LRC（含翻译/音译）不产生字级片段，因此不做逐字：
  /// 主行与子行都整行切换点亮，避免「一个字一个字亮」的假动画。
  static bool _hasRealWordTiming(List<LyricFragment>? frags) =>
      frags != null && frags.isNotEmpty;

  /// 文本可用宽度左右各留的边距（px）。
  static const double _widthPad = 24;

  /// 激活行未唱部分的透明度（对齐 AMLL `--dark-mask-alpha`）。
  static const double _unsungAlpha = 0.4;

  /// 轻量档伪散焦：把非激活行「放大 4% + 低透明」再画一遍（零离屏层、零高斯）。
  static const double _liteGhostScale = 1.04;
  static const double _liteGhostAlpha = 0.35;

  /// 激活行已唱部分的透明度（对齐 AMLL `--bright-mask-alpha`）。
  static const double _litAlpha = 1.0;

  @override
  void paint(Canvas canvas, Size size) {
    // 防御性取交集：y/heights/groups 任一失配（如换歌瞬间）都按最短绘制，
    // 避免越界崩溃。正常路径三者长度一致。
    final n = math.min(c.y.length, math.min(c.groups.length, c.heights.length));
    if (n == 0) return;
    final viewH = c.h > 0 ? c.h : size.height;
    final visible = <int>{};
    final keepFrag = <int>{};
    final fades = <int, double>{};
    final staticLines = <int>[];
    final hideBoundary = c.active >= 0 ? c.active : (c.anchor + 1);
    for (var i = 0; i < n; i++) {
      final cy = c.y[i];
      final half = c.heights[i] / 2;
      if (cy + half < 0 || cy - half > viewH) continue;
      if (c.hidePassed && hideBoundary > 0 && i < hideBoundary) continue;
      visible.add(i);
      final fade = i < c.fade.length ? c.fade[i] : 0.0;
      // 淡出中的上一激活行仍需逐字渲染数据（否则会从扫亮态「啪」地变灰）。
      if (fade > 0.02) keepFrag.add(i);
      fades[i] = fade;
      // 烘焙候选：可见且非激活（fade==0）——稳态时全部可见行除激活行外都在此。
      if (i != c.active && fade <= 0.005) staticLines.add(i);
    }
    if (c.blurMode == LyricsBlurMode.panel && c.blurStrength > 0.02) {
      // 整层档：稳态贴图 / 过渡帧的图层顺序见 _paintPanel。
      _paintPanel(canvas, visible, fades, staticLines);
    } else {
      _paintLines(canvas, visible, fades);
    }
    // 只缓存可见窗口 → 常驻内存 O(视口)，与歌长无关（§3.4）。
    c.cache.pruneTo(visible);
    c.fragCache.pruneTo(keepFrag);
    c.transFragCache.pruneTo(keepFrag);
    c.romaFragCache.pruneTo(keepFrag);
    c.balanceCache.pruneTo(visible);
    c.bake.pruneTo(visible);
  }

  /// 段落/文本样式：行高必须与 `computeLineHeights` 的实测一致，
  /// 否则布局行高与实际渲染不符（间距会漂）。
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
  bool shouldRepaint(_Painter old) => false;
}

class _Repaint extends ChangeNotifier {
  void notify() => notifyListeners();
}
