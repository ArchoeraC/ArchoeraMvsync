// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放页背景样式契约与只读上下文。
///
/// 背景样式按模块拆分，通过注册表接入；新增样式不再修改
/// `player_background.dart` 的渲染分支。
library;

import 'package:material_ui/material_ui.dart';

/// 水纹背景参数快照（由 `PlayerBackground` 从偏好解析）。
class RippleBackgroundConfig {
  const RippleBackgroundConfig({
    required this.speed,
    required this.animate,
    required this.useShader,
    required this.damageClippedDynamic,
    required this.renderScale,
  });

  final double speed;
  final bool animate;
  final bool useShader;
  final bool damageClippedDynamic;
  final double renderScale;
}

/// 流体背景参数快照。
class FluidBackgroundConfig {
  const FluidBackgroundConfig({
    required this.animate,
    required this.flowSpeed,
    required this.renderScale,
    required this.fps,
    required this.freezeOnPause,
    required this.beat,
    required this.renderer,
    required this.paletteAlgorithm,
  });

  final bool animate;
  final double flowSpeed;
  final double renderScale;
  final int fps;
  final bool freezeOnPause;
  final bool beat;
  final String renderer;
  final String paletteAlgorithm;
}

/// 流沙背景参数快照。
class TitaniumBackgroundConfig {
  const TitaniumBackgroundConfig({
    required this.animate,
    required this.flowSpeed,
    required this.renderScale,
    required this.fps,
    required this.freezeOnPause,
    required this.beat,
    required this.grain,
    required this.sparkle,
    required this.sheen,
    required this.metalness,
    required this.crestShiftMs,
    required this.dithering,
    required this.paletteAlgorithm,
  });

  final bool animate;
  final double flowSpeed;
  final double renderScale;
  final int fps;
  final bool freezeOnPause;
  final bool beat;
  final double grain;
  final double sparkle;
  final double sheen;
  final double metalness;
  final int crestShiftMs;
  final bool dithering;
  final String paletteAlgorithm;
}

/// 背景构建所需的只读快照。
class PlayerBackgroundContext {
  const PlayerBackgroundContext({
    required this.cover,
    required this.playing,
    required this.hasCover,
    required this.hasLyric,
    required this.gradient,
    required this.ripple,
    required this.fluid,
    required this.titanium,
    required this.blurDim,
    required this.blurRadius,
    required this.blurSaturation,
    required this.coverToneContrast,
    required this.hybridEffect,
    required this.hybridOpacity,
    required this.paletteAlgorithm,
    this.onReady,
  });

  /// 当前曲目封面地址。
  final String? cover;

  /// 是否正在播放（水纹/流体暂停行为）。
  final bool playing;

  /// 是否有可用封面；无封面时多数样式回退 [gradient]。
  final bool hasCover;

  /// 当前是否有歌词（流沙背景据此做轻微收敛）。
  final bool hasLyric;

  /// 默认主题渐变（无封面兜底，也供实现复用）。
  final Widget gradient;

  final RippleBackgroundConfig ripple;
  final FluidBackgroundConfig fluid;
  final TitaniumBackgroundConfig titanium;
  final double blurDim;
  final double blurRadius;
  final double blurSaturation;
  final double coverToneContrast;
  final String hybridEffect;
  final double hybridOpacity;
  final String paletteAlgorithm;

  /// 重效果首帧可绘制时回调（供 [PlayerBackgroundStyle.needsPreview] 的样式
  /// 通知预览层淡出）；轻量样式可忽略。
  final VoidCallback? onReady;
}

/// 一种播放页背景样式。
abstract class PlayerBackgroundStyle {
  const PlayerBackgroundStyle();

  /// 偏好里的稳定 id（须登记到 `playerBgTypes`）。
  String get id;

  /// 是否有需要异步准备的重效果（水纹 / 流体）。
  ///
  /// 为 true 时 `PlayerBackground` 会在进入播放页的路由动画期间先显示
  /// 「模糊封面缩略图」预览层，等重效果上报就绪后再淡出（对齐 SPlayer-Next
  /// `PlayerBackground.vue` 的 `.bg-blur-wrap`：流体采样就绪前先铺缩略图，
  /// 避免露出纯底色）。
  bool get needsPreview => false;

  /// 构建背景；无封面/降级由实现自行回退 [PlayerBackgroundContext.gradient]。
  Widget build(BuildContext context, PlayerBackgroundContext c);
}
