// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 对唱声部分栏布局：对齐 Apple TTML 多 agent 模型 + SPlayer-Next 的视觉规则
/// （Dart 侧独立实现）。
///
/// - 数据模型保留 TTML 原始 agent（[LyricGroup.agentId] / `agentType`）与
///   水平轨道 `vocalSide`（left / right / center）：第一个非 group 声部靠左、
///   第二个靠右、更多个人声部按声明顺序左右交替；`type="group"` 与多 agent
///   齐唱居中（不参与左右缩进）；KRC/QRC/YRC/LRC 的独立 `说话人：` 标记行经
///   `lyric_roles.dart` 与 TTML 逐行声部对齐后再归属，不按名字猜；
/// - 整首**只要出现任意右侧声部行**就启用左右分栏：左侧行靠左、右侧行靠右、
///   居中行保持居中，不再使用布局默认的居中对齐；
/// - 分栏时非背景、非居中的行在对侧让出缩进：常规 15%、窄屏（≤600px）8%，
///   避免长行横跨中线；背景人声不额外缩进但跟随主行一侧（与 SPlayer 的
///   `:not(.bg)` 一致）；
/// - 行缩放锚点逐行取对齐边，右对齐行放大不会整体漂移。
library;

import 'dart:math' as math;
import 'dart:ui' show TextAlign;

import '../../../services/lyrics/lyric_line.dart';

/// 常规分栏对侧缩进比例（SPlayer-Next `--lp-duet-indent: 15%`）。
const double kDuetIndentRatio = 0.15;

/// 窄屏分栏对侧缩进比例（SPlayer-Next `@media (max-width: 600px)` 的 8%）。
const double kDuetIndentNarrowRatio = 0.08;

/// 窄屏阈值（逻辑像素，对应 SPlayer-Next 的 600px 媒体查询）。
const double kDuetNarrowViewportPx = 600;

/// 整首歌的对唱分栏计划（不可变，切歌时重建）。
class LyricsDuetPlan {
  const LyricsDuetPlan._(this.isActive, this.mixedEnabled);

  /// 未启用对唱分栏（没有对唱行）：所有行使用默认对齐与完整宽度。
  static const LyricsDuetPlan none = LyricsDuetPlan._(false, true);

  /// 是否启用左右分栏（整首存在至少一个对唱行）。
  final bool isActive;

  /// 是否启用词级混排（设置开关；关闭时忽略片段级声部，按普通单行渲染）。
  final bool mixedEnabled;

  /// 从歌词组推导：存在任意右侧声部行或（开启时）词级混排行即启用分栏。
  factory LyricsDuetPlan.fromGroups(
    List<LyricGroup> groups, {
    bool enableMixed = true,
  }) {
    var active = false;
    for (final g in groups) {
      if (g.isDuet || (enableMixed && g.hasMixedFragmentSides)) {
        active = true;
        break;
      }
    }
    return LyricsDuetPlan._(active, enableMixed);
  }

  /// 该行最终使用的水平对齐：启用分栏时左侧靠左、右侧靠右、居中行居中；
  /// 未启用时回落到布局声明的默认 `textAlign`。
  TextAlign resolve(LyricGroup g, TextAlign fallback) {
    if (!isActive) return fallback;
    // 词级混排的主行由墙体按列绘制；译文 / 音译等整行元素居中即可。
    if (mixedEnabled && g.hasMixedFragmentSides) return TextAlign.center;
    return switch (g.vocalSide) {
      LyricVocalSide.right => TextAlign.right,
      LyricVocalSide.center => TextAlign.center,
      _ => TextAlign.left,
    };
  }

  /// 该行可用排版宽度（与 SPlayer CSS padding 等价的内容盒宽度）。
  ///
  /// 仅分栏开启且非背景、非居中行收窄；背景行 / 合唱居中行保持整行宽度。
  double lineWidth(LyricGroup g, double maxWidth, double viewportWidth) {
    if (!isActive ||
        g.isBG ||
        (mixedEnabled && g.hasMixedFragmentSides) ||
        g.vocalSide == LyricVocalSide.center) {
      return maxWidth;
    }
    final ratio = viewportWidth <= kDuetNarrowViewportPx
        ? kDuetIndentNarrowRatio
        : kDuetIndentRatio;
    return math.max(40.0, maxWidth - maxWidth * ratio);
  }

  /// 行排版盒左缘（视口坐标）：左侧行贴内容区左缘，右侧对唱行贴右缘。
  ///
  /// [paragraphWidth] 为实际段落宽度（通常等于 [lineWidth]）；若因最小宽度
  /// 钳制不同，仍在分栏内居中避免冲出分栏。
  double lineLeft({
    required LyricGroup g,
    required double viewportWidth,
    required double maxWidth,
    required double paragraphWidth,
  }) {
    final contentLeft = (viewportWidth - maxWidth) / 2;
    if (!isActive ||
        g.isBG ||
        (mixedEnabled && g.hasMixedFragmentSides) ||
        g.vocalSide == LyricVocalSide.center) {
      return contentLeft + (maxWidth - paragraphWidth) / 2;
    }
    final laneWidth = lineWidth(g, maxWidth, viewportWidth);
    final laneLeft = g.vocalSide == LyricVocalSide.right
        ? contentLeft + maxWidth - laneWidth
        : contentLeft;
    return laneLeft + (laneWidth - paragraphWidth) / 2;
  }
}

/// 行缩放（未激活 0.97 ↔ 激活 1.0）的水平锚点：左对齐固定内容区左边、
/// 右对齐固定右边、居中固定视口中心。
///
/// 对唱分栏左右两侧分别贴内容区左右缘，逐行取锚点即可避免右对齐行放大
/// 时围绕左缘整体右移。
double lyricsScaleAnchorX({
  required TextAlign align,
  required double width,
  required double contentInset,
}) {
  final maxWidth = math.max(40.0, width - contentInset);
  final left = (width - maxWidth) / 2;
  switch (align) {
    case TextAlign.left:
    case TextAlign.start:
    case TextAlign.justify:
      return left;
    case TextAlign.right:
    case TextAlign.end:
      return left + maxWidth;
    default:
      return width / 2;
  }
}
