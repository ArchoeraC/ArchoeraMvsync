// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放页封面样式契约与注册表（声明式布局，不在消费方维护 `switch`）。
///
/// 新增封面样式：在 `styles/` 新建模块实现 [PlayerCoverStyle]，并登记到
/// [playerCoverStyles]；偏好白名单 `playerCoverStyles` 与设置页下拉同步 id。
library;

import 'package:material_ui/material_ui.dart';

/// 封面样式只读上下文（由 [PlayerCoverBlock] 一次性传入）。
class PlayerCoverStyleContext {
  const PlayerCoverStyleContext({
    required this.size,
    required this.playing,
    required this.pulse,
    required this.beatStrength,
    required this.artwork,
    required this.animDuration,
  });

  /// 封面块基尺寸（逻辑像素）。
  final double size;

  /// 是否正在播放（驱动样式动画/播放暂停缩放）。
  final bool playing;

  /// 鼓点脉冲动画（0..1）。
  final Animation<double> pulse;

  /// 鼓点强度（0..1）。
  final double beatStrength;

  /// 纯封面图像（普通卡片形态；样式可裁剪/包裹/旋转）。
  final Widget artwork;

  /// 结合性能模式解析后的时长。
  final Duration Function(Duration) animDuration;
}

/// 封面样式的 `ring` 频谱外轮廓声明（基尺寸下的可见外壳）。
class PlayerCoverRingOutline {
  const PlayerCoverRingOutline({
    required this.size,
    required this.cornerRadius,
  });

  final Size size;
  final double cornerRadius;
}

/// 一种封面样式。
abstract class PlayerCoverStyle {
  const PlayerCoverStyle();

  /// 稳定 id（须登记到偏好白名单与注册表）。
  String get id;

  /// 该样式下封面本体是否参与播放/暂停缩放与鼓点脉冲。
  /// 黑胶/磁带外壳固定尺寸，返回 false（封面贴纸也不随节奏放大）。
  bool get beatResponsive => true;

  /// `ring` 频谱贴身环绕时，给定基尺寸 [size] 下可见外壳的轮廓声明。
  /// 默认即普通封面卡片本身（方卡）；黑胶为旋转盘面，磁带为横向外壳。
  PlayerCoverRingOutline ringOutline(double size) =>
      PlayerCoverRingOutline(size: Size(size, size), cornerRadius: 24);

  Widget build(BuildContext context, PlayerCoverStyleContext c) {
    // 兜底实现：按 beatResponsive 决定是否叠加缩放与鼓点脉冲，子类只需
    // 覆盖 [buildArtwork] 提供外壳/装饰。
    Widget art = buildArtwork(context, c);
    if (!beatResponsive) return art;
    return AnimatedScale(
      scale: c.playing ? 1.0 : 0.9,
      duration: c.animDuration(const Duration(milliseconds: 500)),
      curve: Curves.easeOutBack,
      child: _BeatPulse(
        pulse: c.pulse,
        beatStrength: c.beatStrength,
        child: art,
      ),
    );
  }

  /// 构建样式主体（子类覆盖；默认直接返回封面图像）。
  Widget buildArtwork(BuildContext context, PlayerCoverStyleContext c) =>
      c.artwork;
}

/// `normal`：默认卡片封面。
class NormalPlayerCoverStyle extends PlayerCoverStyle {
  const NormalPlayerCoverStyle();

  @override
  String get id => 'normal';
}

/// 样式共享：鼓点脉冲缩放。
class _BeatPulse extends StatelessWidget {
  const _BeatPulse({
    required this.pulse,
    required this.beatStrength,
    required this.child,
  });

  final Animation<double> pulse;
  final double beatStrength;
  final Widget child;

  double _pulseDelta(double t) {
    final peak = 0.002 + 0.022 * beatStrength;
    if (t <= 0.5) return peak * (t / 0.5);
    return peak * (1 - (t - 0.5) / 0.5);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: pulse,
      builder: (context, child) =>
          Transform.scale(scale: 1 + _pulseDelta(pulse.value), child: child),
      child: child,
    );
  }
}
