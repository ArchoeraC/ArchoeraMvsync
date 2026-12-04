// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_physics_wall.dart';

/// 单行烘焙结果（共用类型别名，绘制层保持既有签名）。
typedef _BakedLine = LyricsBakedLine;

/// 整层档（panel）稳态「静态层逐行烘焙」（渲染专项 D2a）。
///
/// 适配层只负责把 [_PaintCtx] / [_Painter] 映射到共用 [LyricsBakeCache]；
/// 烘焙管线（物理分辨率栅格 → 1/4 降采样 → blur(σ·k)）由共用实现维护。
/// 缓存与位置无关，换行/滚动不会使缓存失效，只对新进入视口的行补烘。
class _WallBake {
  final LyricsBakeCache _cache = LyricsBakeCache();

  /// 累计烘焙行数（诊断/测试：换行不应使其大幅增长）。
  int get bakedCount => _cache.bakedCount;

  /// 当前缓存的烘焙图数量（诊断/测试）。
  int get cachedCount => _cache.cachedCount;

  /// 内容/样式键：**不含** y、激活行、淡入权重、可见集合。
  Object _keyOf(_PaintCtx c) => (
    groups: identityHashCode(c.groups),
    w: c.w,
    fontSize: c.fontSize,
    fontFamily: c.fontFamily,
    weight: c.fontWeight.value,
    played: c.played.toARGB32(),
    unplayed: c.unplayed.toARGB32(),
    inactiveAlpha: c.inactiveAlpha,
    textAlign: c.textAlign,
    showTranslation: c.showTranslation,
    showRomanization: c.showRomanization,
    sigma: kPanelBlurSigma * c.blurStrength.clamp(0.0, 1.0),
    scale: c.enableScale ? 0.97 : 1.0,
    dpr: c.dpr,
  );

  /// 取某行的烘焙图（**只查不烘**）。
  ///
  /// 缺失时返回 null，调用方回退逐行高斯（观感等价）并交给
  /// [prefetchOne] 在后续稳态帧分摊烘焙。
  _BakedLine? lookup(_PaintCtx c, int index) =>
      _cache.lookup(_keyOf(c), index);

  /// 稳态帧预取：为可见范围附近尚未烘焙的行烘**一张**（每帧最多一张）。
  bool prefetchOne(_Painter painter, _PaintCtx c, Set<int> visible) {
    final scale = c.enableScale ? 0.97 : 1.0;
    return _cache.prefetchOne(
      styleKey: _keyOf(c),
      visible: visible,
      lineCount: c.groups.length,
      width: c.w,
      fontSize: c.fontSize,
      sigma: kPanelBlurSigma * c.blurStrength.clamp(0.0, 1.0),
      devicePixelRatio: c.dpr,
      boundsOf: (index) {
        final base = painter._lineBounds(index, 0.0);
        return (top: base.top, bottom: base.bottom);
      },
      paintLine: (canvas, index) => painter._drawBase(
        canvas,
        index,
        0.0,
        0.0,
        alphaOverride: 1.0,
        scaleOverride: scale,
      ),
    );
  }

  /// 只保留可见行及其上下各 2 行的烘焙图（常驻内存 O(视口)，与歌长无关）。
  void pruneTo(Set<int> visible) => _cache.pruneTo(visible);

  /// 释放全部烘焙图。
  void dispose() => _cache.dispose();
}
