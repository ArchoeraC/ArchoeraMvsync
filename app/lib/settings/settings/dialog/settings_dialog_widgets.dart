// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_dialog.dart';

/// 搜索命中的设置行高亮：在目标位置脉冲 [SettingsDialog] 设置的高亮框。
///
/// 只画描边 + 淡填充、不拦截指针事件；3 次脉冲后由外层清掉 [Rect] 移除。
class SettingsRowFlash extends StatelessWidget {
  const SettingsRowFlash({
    super.key,
    required this.animation,
    required this.color,
  });

  final Animation<double> animation;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        final t = animation.value.clamp(0.0, 1.0);
        // 每个周期 0 → 1 → 0；t=1 时相位归零，强度自然回到 0。
        final phase = (t * _SettingsDialogState._flashPulses) % 1.0;
        final intensity = math.sin(phase * math.pi).abs() * (1 - t * 0.2);
        return DecoratedBox(
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.10 * intensity),
            border: Border.all(
              color: color.withValues(alpha: 0.9 * intensity),
              width: 1.6,
            ),
            borderRadius: BorderRadius.circular(AppRadius.control),
          ),
        );
      },
    );
  }
}

/// 不构建滚动条（隐藏滚动条的列表仍可滚轮 / 拖拽滚动）。
class _NoScrollbarBehavior extends ScrollBehavior {
  const _NoScrollbarBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}
