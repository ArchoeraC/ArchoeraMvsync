// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放页的播放/暂停主键：主题色实心胶囊底色 + 反色字形。
///
/// 形状随播放状态变化：
/// - 暂停（[playing] = false）→ **圆角方形**（1:1，圆角 [radiusFactor] × 高，
///   与全局控件圆角体系同源的「方圆」观感）；
/// - 播放（[playing] = true）→ **横向椭圆**（1.45:1），沿水平轴展开成胶囊。
/// 圆角与宽度一起由 `_shape` 驱动（暂停 → 播放时圆角平滑过渡到半圆）。
///
/// 动效与周边空间：
/// - 尺寸变化不由隐式动画代劳（`AnimatedContainer` 会按父级约束把宽度
///   直接钳死、动画不生效），改为显式 `AnimationController` 驱动
///   `width` 与 `borderRadius`（`Tween` + 曲线），高度恒定为 [height]；
/// - 自身插槽宽度随形状同步收紧/展开（[AnimatedSize]），**不再**固定按
///   椭圆宽度占位 → 两侧「上一首/下一首」及同排控件跟随形状平滑靠近/让开；
/// - 内部 `Center` 放在 [AnimatedSize] 里，展开/收拢过程中按钮始终居中
///   → 左右留白自动对称；
/// - 性能模式（[animDuration] 归零）下直切到目标形状。
///
/// 低开销：单控制器只驱动宽度、圆角与字形切换，无离屏层。
library;

import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';
import '../common/anim.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';

class PlayPauseButton extends StatefulWidget {
  const PlayPauseButton({
    super.key,
    required this.playing,
    required this.onPressed,
    this.buffering = false,
    this.height = 36,
    this.tooltip,
  });

  /// 当前是否在播放（决定字形：播放三角 / 暂停双竖线，同时决定形状：
  /// 暂停 = 圆角方形，播放 = 横向椭圆）。
  final bool playing;

  /// 点击回调；`null` = 无内容，胶囊压成低对比的禁用态。
  final VoidCallback? onPressed;

  /// 缓冲中：底色压暗并显示进度圈，同时不接受点击。
  final bool buffering;

  /// 按钮高度（两种形状高度一致，只变宽度）；宽度见 [widthOf]。
  final double height;

  final String? tooltip;

  /// 暂停态：圆角方形（1:1），宽高相等。
  static const double squareFactor = 1.0;

  /// 暂停态圆角 / 高的比例：方圆比例，约为 `h × 0.3`（在 36 高时 ≈11px，
  /// 接近全局控件圆角 [AppRadius.control] 的观感）。
  static const double radiusFactor = 0.30;

  /// 播放态：横向椭圆（胶囊），宽 = 高 × 1.45。
  static const double ellipseFactor = 1.45;

  /// 形状展开/收拢时长（按钮宽度与自身插槽同步，周边控件跟随让位/收紧）。
  static const Duration shapeDuration = Duration(milliseconds: 220);

  /// 指定播放状态下的目标宽度。
  static double widthOf({required bool playing, required double height}) =>
      height * (playing ? ellipseFactor : squareFactor);

  /// 指定形状进度（0 = 暂停方角，1 = 播放胶囊）下的圆角半径。
  static double radiusAt(double t, double height) =>
      height * (radiusFactor + (0.5 - radiusFactor) * t);

  @override
  State<PlayPauseButton> createState() => _PlayPauseButtonState();
}

class _PlayPauseButtonState extends State<PlayPauseButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shape;

  @override
  void initState() {
    super.initState();
    _shape = AnimationController(vsync: this, value: widget.playing ? 1 : 0);
  }

  @override
  void didUpdateWidget(covariant PlayPauseButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playing == oldWidget.playing) return;
    final target = widget.playing ? 1.0 : 0.0;
    if (noAnim(context)) {
      // 性能模式：直切，不跑过渡。
      _shape.value = target;
    } else {
      _shape.animateTo(
        target,
        duration: PlayPauseButton.shapeDuration,
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  void dispose() {
    _shape.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasContent = widget.onPressed != null;
    final interactive = hasContent && !widget.buffering;

    final Color fill = !hasContent
        ? scheme.onSurface.withValues(alpha: 0.10)
        : scheme.primary.withValues(alpha: widget.buffering ? 0.35 : 1);
    final Color glyph = !hasContent
        ? scheme.onSurfaceVariant.withValues(alpha: 0.7)
        : scheme.onPrimary;

    final h = widget.height;

    /// 任意形状进度下的圆角半径：暂停态方圆角 → 播放态半圆（胶囊端头）。
    BorderRadius borderRadiusAt(double t) =>
        BorderRadius.circular(PlayPauseButton.radiusAt(t, h));

    Widget button = MouseRegion(
      cursor: interactive ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: Semantics(
        button: true,
        enabled: interactive,
        label: widget.tooltip,
        child: Material(
          color: Colors.transparent,
          child: AnimatedBuilder(
            animation: _shape,
            builder: (context, child) {
              final t = _shape.value;
              final width =
                  h * (1.0 + (PlayPauseButton.ellipseFactor - 1.0) * t);
              return InkWell(
                borderRadius: borderRadiusAt(t),
                hoverColor: glyph.withValues(alpha: interactive ? 0.12 : 0),
                splashColor: glyph.withValues(alpha: 0.16),
                onTap: interactive ? widget.onPressed : null,
                child: Container(
                  width: width,
                  height: h,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: fill,
                    borderRadius: borderRadiusAt(t),
                  ),
                  child: child,
                ),
              );
            },
            child: AnimatedSwitcher(
              duration: animDuration(
                context,
                const Duration(milliseconds: 160),
              ),
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeIn,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: ScaleTransition(scale: animation, child: child),
              ),
              child: widget.buffering
                  ? SizedBox(
                      key: const ValueKey('buffering'),
                      width: h * 0.42,
                      height: h * 0.42,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: glyph,
                      ),
                    )
                  : Icon(
                      widget.playing ? EtaIcons.pause : EtaIcons.play,
                      key: ValueKey(widget.playing),
                      // 播放三角视觉偏轻，稍稍放大一点与暂停双竖线等重。
                      size: h * (widget.playing ? 0.55 : 0.57),
                      color: glyph,
                    ),
            ),
          ),
        ),
      ),
    );
    if (widget.tooltip != null) {
      button = Tooltip(message: widget.tooltip!, child: button);
    }

    // 插槽宽度随形状收紧/展开（AnimatedSize 驱动），内部 Center 让按钮
    // 居中 → 左右留白对称，两侧控件跟随让位/靠近。
    return AnimatedSize(
      duration: animDuration(context, PlayPauseButton.shapeDuration),
      curve: Curves.easeOutCubic,
      alignment: Alignment.center,
      child: Center(widthFactor: 1, heightFactor: 1, child: button),
    );
  }
}
