// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_physics_wall.dart';

/// 行绘制层：面板烘焙/过渡贴图、基础层与激活层、失焦与渐隐辅助。
///
/// 方法都是同一个 [_Painter] 的成员（扩展只为跨 part 拆文件），
/// 只读取 [_PaintCtx] 状态，不持有额外字段。
extension _PainterLayerParts on _Painter {
  /// 整层档（panel）：稳态走烘焙贴图，过渡帧走「贴图基座 + 激活层」。
  ///
  /// [staticLines] 为可见且非激活的烘焙候选行，[fades] 为可见行的激活权重。
  void _paintPanel(
    Canvas canvas,
    Set<int> visible,
    Map<int, double> fades,
    List<int> staticLines,
  ) {
    // 稳态判定：无动画、无过渡、无悬停渐变，激活外观已完整。
    final steady = _panelSteady(visible, fades);
    final baked = c.bakeEnabled && steady;
    if (baked) {
      _paintPanelBaked(canvas, staticLines, visible);
    } else {
      _paintPanelTransition(canvas, visible, fades);
    }
    if (baked) {
      // 稳态分支只贴静态行：激活外观在此统一叠回。
      for (final i in visible) {
        _drawActiveLayer(
          canvas,
          i,
          c.y[i],
          fades[i]!,
          edge: _edgeAlphaAt(i, c.y[i]),
        );
      }
    }
    c.lastFrameBaked = baked;
  }

  /// 稳态贴图：整层高斯已在烘焙图里，每帧只剩逐行贴图。
  ///
  /// 烘焙缓存与位置无关：换行/滚动只对新进入视口的行烘一张，
  /// 其余行直接复用（避免换行后首帧的全量重烘焙尖峰）。
  void _paintPanelBaked(
    Canvas canvas,
    List<int> staticLines,
    Set<int> visible,
  ) {
    for (final i in staticLines) {
      final line = c.bake.lookup(c, i);
      if (line == null) {
        // 尚未烘焙：本帧回退逐行高斯（观感等价），由下方预取摊到
        // 后续稳态帧，绝不在同一帧批量烘焙。
        _drawLine(
          canvas,
          i,
          c.y[i],
          0,
          sigmaOverride: kPanelBlurSigma * c.blurStrength,
        );
        continue;
      }
      final alpha = (_alphaFor(i) * _edgeAlphaAt(i, c.y[i])).clamp(0.0, 1.0);
      paintLyricsBakedLine(canvas, line, cy: c.y[i], width: c.w, alpha: alpha);
    }
    // 预取：每帧最多烘一张（视口上下各 2 行），把烘焙成本摊到稳态帧。
    c.bake.prefetchOne(this, c, visible);
  }

  /// 过渡帧：基座优先用位置无关的烘焙图（行在动，但模糊外观不变 →
  /// 贴图跟随 y 移动即可），无缓存/强度动画中才回退逐行高斯。
  /// 激活外观始终逐帧重绘（扫亮/上浮是真正逐帧变化的部分）。
  void _paintPanelTransition(
    Canvas canvas,
    Set<int> visible,
    Map<int, double> fades,
  ) {
    final useCache = c.bakeEnabled && c.blurStrengthSettled;
    for (final i in visible) {
      final fade = fades[i]!;
      final line = useCache ? c.bake.lookup(c, i) : null;
      if (line == null) {
        _drawLine(
          canvas,
          i,
          c.y[i],
          fade,
          sigmaOverride: i == c.active ? 0 : kPanelBlurSigma * c.blurStrength,
        );
        continue;
      }
      // 基座 = 烘焙图 × 实际 alpha ×（1 − fade）：与 _drawBase 的
      // 交叉淡化同语义（高斯/透明度对 alpha 线性）。
      final baseAlpha = _alphaFor(i) * (1 - fade) * _edgeAlphaAt(i, c.y[i]);
      if (baseAlpha > 0.004) {
        canvas.drawImageRect(
          line.image,
          Rect.fromLTWH(
            0,
            0,
            line.image.width.toDouble(),
            line.image.height.toDouble(),
          ),
          Rect.fromLTRB(
            0,
            c.y[i] + line.top,
            math.max(1.0, c.w),
            c.y[i] + line.bottom,
          ),
          Paint()
            ..filterQuality = ui.FilterQuality.low
            ..color = const Color(0xFFFFFFFF)
                .withValues(alpha: baseAlpha.clamp(0.0, 1.0)),
        );
      }
      _drawActiveLayer(canvas, i, c.y[i], fade, edge: _edgeAlphaAt(i, c.y[i]));
    }
  }

  /// 非整层档（逐行/轻量/关闭）：逐行绘制，失焦由 [_drawLine] 决定。
  void _paintLines(Canvas canvas, Set<int> visible, Map<int, double> fades) {
    c.lastFrameBaked = false;
    for (final i in visible) {
      _drawLine(canvas, i, c.y[i], fades[i]!);
    }
  }

  /// 整层档稳态判定：全部满足才允许使用/重建烘焙图——
  /// 1. 无动画（弹簧/过渡/浏览由状态层的 `moving` 汇总）；
  /// 2. 整层失焦强度已到目标（悬停/切档渐变结束）；
  /// 3. 激活行外观完整（fade == 1），其余可见行 fade == 0；
  /// 4. 缩放已落到终值（激活 1.0 / 非激活 0.97）。
  ///
  /// blur[]（逐行半径）只影响逐行档，不参与整层稳态判定。
  bool _panelSteady(Set<int> visible, Map<int, double> fades) {
    if (!c.staticIdle || !c.blurStrengthSettled) return false;
    if (c.active >= c.groups.length) return false;
    if (c.active >= 0 && (fades[c.active] ?? 0) < 0.995) return false;
    final scaleTarget = c.enableScale ? 0.97 : 1.0;
    for (final i in visible) {
      if (i == c.active) continue;
      if ((fades[i] ?? 0) > 0.005) return false;
      if ((c.scale[i] - scaleTarget).abs() > 1e-4) return false;
    }
    return true;
  }

  /// 非激活行透明度：距「焦点行」（激活行，间奏时为锚点行）的距离渐淡，
  /// 下限为 [_PaintCtx.inactiveAlpha]。背景人声行再乘 0.4
  /// （对齐 AMLL `.lyricBgLine` opacity .4）。
  double _alphaFor(int i) {
    final isBg = i < c.groups.length && c.groups[i].isBG;
    final focus = c.active >= 0 ? c.active : c.anchor;
    return lyricsInactiveRowAlpha(
      index: i,
      focus: focus,
      inactiveAlpha: c.inactiveAlpha,
      userScrolling: c.userScrolling,
      isBackground: isBg,
    );
  }

  /// 当前行失焦等级（px，= AMLL 的 `blur()` 参数 = 高斯 σ）。
  ///
  /// 只有逐行档才逐行取值；整层档稳态由烘焙图承载失焦、过渡帧统一取
  /// `kPanelBlurSigma × 强度`（见 [_drawLine] 的 `sigmaOverride`），
  /// 关闭/降级档恒为 0。
  double _blurFor(int i) {
    if (c.blurMode != LyricsBlurMode.perLine) return 0;
    if (i >= c.blur.length) return 0;
    return c.blur[i];
  }

  /// 当前缩放（激活 1.0，非激活 0.97）。
  double _scaleFor(int i) => i < c.scale.length ? c.scale[i] : 1.0;

  /// 行中心处的上下渐隐保留量（[AmllPhysicsWall.edgeFade] 关闭时恒为 1）。
  ///
  /// 逐行模式把外层 `ShaderMask` 的面积级离屏层换成「绘制时乘 alpha」：
  /// 零离屏层、零额外纹理，代价是阶梯式淡出（行中心取样）。与
  /// [lyricsEdgeFadeAt] 同一曲线，保证两种实现的观感可比。
  double _edgeAlphaAt(int index, double cy) {
    final half = _lineHeightAt(index) / 2;
    return lyricsRowEdgeAlpha(
      top: cy - half,
      bottom: cy + half,
      viewHeight: c.h,
      edgeFade: c.edgeFade,
    );
  }

  /// 离屏层范围：以 [cy] 为行块中心（主行 + 译文/音译同属一个行块），
  /// 上下各取半个完整行高，避免子行底部被裁掉。
  Rect _lineBounds(int index, double cy) {
    final h = _lineHeightAt(index);
    final pad = c.fontSize * 0.5;
    // 行块 = 主行 + 译文/音译，`cy` 是**整块**中心（与 computeCenters /
    // AMLL wrapper 一致），绘制与离屏层都用 ±h/2，不能只按主行高度算。
    return Rect.fromLTRB(
      0,
      cy - h / 2 - pad,
      math.max(1.0, c.w),
      cy + h / 2 + pad,
    );
  }

  /// 该行的完整行块高度（含译文/音译）；越界时给一个保守值。
  double _lineHeightAt(int index) =>
      index < c.heights.length ? c.heights[index] : 40.0;

  /// 激活行注意：`index` 所在行决定缩放水平锚点（对唱行左右对齐）。
  void _scaleRow(Canvas canvas, int index, double cy, double scale) {
    final anchorX = _scaleAnchorX(index);
    canvas.translate(anchorX, cy);
    canvas.scale(scale);
    canvas.translate(-anchorX, -cy);
  }

  /// 逐行档：一行一个离屏高斯（最贴 AMLL 的半径梯度，层数 ≈ 可见行数）。
  ///
  /// [sigmaOverride] 非空时覆盖该行的失焦半径（整层档过渡帧用：全部非激活行
  /// 统一取整层目标 σ，与稳态烘焙观感一致；激活行传 0 保持清晰）。
  void _drawLine(
    Canvas canvas,
    int index,
    double cy,
    double fade, {
    double? sigmaOverride,
  }) {
    final blur = sigmaOverride ?? _blurFor(index);
    final blurLayer = blur > 0.05;
    if (blurLayer) {
      // 失焦用离屏高斯：Flutter 无法给 drawParagraph 直接加 ImageFilter，
      // 只能对整行开层。σ 直接取 AMLL 的 blur 参数（= σ，不折半）。
      canvas.saveLayer(
        _lineBounds(index, cy),
        Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
      );
    }
    _drawBase(canvas, index, cy, fade, edge: _edgeAlphaAt(index, cy));
    _drawActiveLayer(canvas, index, cy, fade, edge: _edgeAlphaAt(index, cy));
    if (blurLayer) canvas.restore();
  }

  /// 基础层：非激活外观（未唱色）。`fade → 1` 时完全被激活外观盖住，可跳过。
  ///
  /// `fade` 在 (0,1) 之间时给基础层乘 `(1-fade)`，与激活层的 `fade` 加权形成
  /// 真正的交叉淡化（否则两层叠加会在过渡中段整体偏亮）。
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
    final g = c.groups[index];
    final fs = g.isBG ? c.fontSize * kBgFontScale : c.fontSize;
    final maxWidth = _maxWidthFor(index);
    final alpha = (alphaOverride ?? _alphaFor(index)) * edge;
    if (alpha <= 0.002) return;
    final scale = scaleOverride ?? _scaleFor(index);
    if (_mixedSlots(g, maxWidth) != null) {
      final h = _lineHeightAt(index);
      final crossfade = fade > 0.005;
      if (crossfade) {
        canvas.saveLayer(
          _lineBounds(index, cy),
          Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: 1 - fade),
        );
      }
      final mainH = _drawMixedBaseLanes(
        canvas,
        index,
        g,
        cy,
        h,
        fs,
        maxWidth,
        alpha,
        scale,
      );
      if (c.blurMode == LyricsBlurMode.lite && c.blurStrength > 0.02) {
        _drawMixedBaseLanes(
          canvas,
          index,
          g,
          cy,
          h,
          fs,
          maxWidth,
          alpha * _Painter._liteGhostAlpha * c.blurStrength,
          scale * _Painter._liteGhostScale,
        );
      }
      _drawSubLines(
        canvas,
        index,
        g,
        cy - h / 2 + mainH,
        active: false,
        alpha: alpha,
        fs: fs,
        maxWidth: maxWidth,
      );
      if (crossfade) canvas.restore();
      return;
    }
    final base = _solidParagraph(
      index,
      g,
      active: false,
      alpha: alpha,
      fs: fs,
      maxWidth: maxWidth,
    );
    final crossfade = fade > 0.005;
    if (crossfade) {
      canvas.saveLayer(
        _lineBounds(index, cy),
        Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: 1 - fade),
      );
    }
    // 主行按**整块**顶部对齐：cy 是整块中心，整块高度含译文/音译。
    // 若仍按主行自身高度居中，子行会整体探出预留槽位，压到下一行（尤其
    // 0.4× 行距的辅词行）。
    final h = _lineHeightAt(index);
    canvas.save();
    _scaleRow(canvas, index, cy, scale);
    canvas.translate(_lineLeft(index, base.width), cy - h / 2);
    canvas.drawParagraph(base, Offset.zero);
    canvas.restore();
    // 轻量档：不跑高斯，用一次放大 + 低透明重绘近似散焦（强度随悬停/切档平滑）。
    if (c.blurMode == LyricsBlurMode.lite && c.blurStrength > 0.02) {
      final ghost = _solidParagraph(
        index,
        g,
        active: false,
        alpha: alpha * _Painter._liteGhostAlpha * c.blurStrength,
        fs: fs,
        maxWidth: maxWidth,
      );
      canvas.save();
      _scaleRow(canvas, index, cy, scale * _Painter._liteGhostScale);
      canvas.translate(_lineLeft(index, ghost.width), cy - h / 2);
      canvas.drawParagraph(ghost, Offset.zero);
      canvas.restore();
    }
    _drawSubLines(
      canvas,
      index,
      g,
      cy - h / 2 + base.height,
      active: false,
      alpha: alpha,
      fs: fs,
      maxWidth: maxWidth,
    );
    if (crossfade) canvas.restore();
  }

  /// 激活外观层：整层按 `fade` 调节透明度，实现「点亮/熄灭」交叉淡化。
  ///
  /// [edge] 为上下渐隐保留量（逐行渐隐模式），直接折进本层透明度。
  void _drawActiveLayer(
    Canvas canvas,
    int index,
    double cy,
    double fade, {
    double edge = 1.0,
  }) {
    final a = (fade * edge).clamp(0.0, 1.0);
    if (a <= 0.005) return;
    final g = c.groups[index];
    final fs = g.isBG ? c.fontSize * kBgFontScale : c.fontSize;
    final maxWidth = _maxWidthFor(index);
    if (a >= 0.995) {
      // 外观完整时 alpha=1 的 saveLayer 是纯开销：裁剪语义用 clipRect 保留
      // （边界与原离屏层一致），内容直接绘制。
      canvas.save();
      canvas.clipRect(_lineBounds(index, cy));
      _drawActive(canvas, index, g, cy, _scaleFor(index), fs, maxWidth);
      canvas.restore();
      return;
    }
    canvas.saveLayer(
      _lineBounds(index, cy),
      Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: a),
    );
    _drawActive(canvas, index, g, cy, _scaleFor(index), fs, maxWidth);
    canvas.restore();
  }

  /// 激活外观（已唱色 + 扫亮遮罩 + 逐词上浮/强调）。
  void _drawActive(
    Canvas canvas,
    int index,
    LyricGroup g,
    double cy,
    double scale,
    double fs,
    double maxWidth,
  ) {
    final h = _lineHeightAt(index);
    if (_mixedSlots(g, maxWidth) != null) {
      final mainH = _drawMixedActiveLanes(
        canvas,
        index,
        g,
        cy,
        h,
        fs,
        maxWidth,
        scale,
      );
      _drawSubLines(
        canvas,
        index,
        g,
        cy - h / 2 + mainH,
        active: true,
        alpha: 1,
        fs: fs,
        maxWidth: maxWidth,
      );
      return;
    }
    final fr = _fragRender(index, g, fs, maxWidth);
    if (fr != null) {
      canvas.save();
      _scaleRow(canvas, index, cy, scale);
      canvas.translate(_lineLeft(index, fr.width), cy - h / 2);
      _drawFragments(canvas, g, fr, fs, maxWidth);
      canvas.restore();
      _drawSubLines(
        canvas,
        index,
        g,
        cy - h / 2 + fr.height,
        active: true,
        alpha: 1,
        fs: fs,
        maxWidth: maxWidth,
      );
      return;
    }
    final main = _solidParagraph(
      index,
      g,
      active: true,
      alpha: 1,
      fs: fs,
      maxWidth: maxWidth,
    );
    canvas.save();
    _scaleRow(canvas, index, cy, scale);
    canvas.translate(_lineLeft(index, main.width), cy - h / 2);
    canvas.drawParagraph(main, Offset.zero);
    canvas.restore();
    _drawSubLines(
      canvas,
      index,
      g,
      cy - h / 2 + main.height,
      active: true,
      alpha: 1,
      fs: fs,
      maxWidth: maxWidth,
    );
  }
}
