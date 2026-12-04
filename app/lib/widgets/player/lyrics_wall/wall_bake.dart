// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 墙引擎的烘焙适配层：把 [WallFrame] 映射到共用
/// [LyricsBakeCache]（缓存键、行 bounds、基座绘制回调）。
library;

import 'dart:ui' as ui;

import '../lyrics_shared/lyrics_bake_cache.dart';
import 'wall_frame.dart';
import 'wall_tuning.dart';

/// 一行烘焙结果（共用类型别名，绘制层保持既有签名）。
typedef BakedWallLine = LyricsBakedLine;

/// 烘焙一行的基座绘制回调：在已缩放/平移的画布上画第 [index] 行。
typedef WallBakeBasePainter = void Function(ui.Canvas canvas, int index);

/// 逐行烘焙缓存。
class WallBake {
  final LyricsBakeCache _cache = LyricsBakeCache();

  /// 累计烘焙行数（诊断：换行不应使其大幅增长）。
  int get bakedCount => _cache.bakedCount;

  /// 当前缓存的烘焙图数量。
  int get cachedCount => _cache.cachedCount;

  /// 内容/样式键：**不含** y、激活行、淡入权重、可见集合。
  Object _keyOf(WallFrame f) => (
    groups: identityHashCode(f.groups),
    w: f.width,
    fontSize: f.fontSize,
    fontFamily: f.fontFamily,
    weight: f.fontWeight.value,
    played: f.played.toARGB32(),
    unplayed: f.unplayed.toARGB32(),
    inactiveAlpha: f.inactiveAlpha,
    textAlign: f.textAlign,
    showTranslation: f.showTranslation,
    showRomanization: f.showRomanization,
    sigma: kWallPanelBlurSigma * f.blurStrength.clamp(0.0, 1.0),
    scale: f.enableScale ? 0.97 : 1.0,
    dpr: f.dpr,
  );

  /// 取某行的烘焙图（**只查不烘**）。
  BakedWallLine? lookup(WallFrame f, int index) =>
      _cache.lookup(_keyOf(f), index);

  /// 稳态帧预取：为可见范围上下各 2 行中尚未烘焙的行烘一张。
  bool prefetchOne({
    required WallFrame f,
    required Set<int> visible,
    required WallBakeBasePainter paintBase,
  }) {
    final geometry = f.geometry;
    if (geometry == null) return false;
    final pad = f.fontSize * 0.5;
    return _cache.prefetchOne(
      styleKey: _keyOf(f),
      visible: visible,
      lineCount: f.groups.length,
      width: f.width,
      fontSize: f.fontSize,
      sigma: kWallPanelBlurSigma * f.blurStrength.clamp(0.0, 1.0),
      devicePixelRatio: f.dpr,
      boundsOf: (index) => (
        top: -geometry.heights[index] / 2 - pad,
        bottom: geometry.heights[index] / 2 + pad,
      ),
      paintLine: paintBase,
    );
  }

  /// 只保留可见行及其上下各 2 行的烘焙图（常驻内存 O(视口)）。
  void pruneTo(Set<int> visible) => _cache.pruneTo(visible);

  /// 释放全部烘焙图。
  void dispose() => _cache.dispose();
}
