// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 导航项行：侧边栏导航与设置分类导航共用的声明式组件。
///
/// 两处导航的结构完全一致——选中态背景 + 左侧静态指示条 + 图标 + 文案 +
/// 悬浮态，差别只在视觉参数（图标尺寸 / 文案样式 / 动效时长 / 前导留白）与
/// 折叠语义。这里把「结构」收敛成一份实现，调用方只给数据与差异参数，
/// 避免同一套 Row / Stack / AnimatedContainer 组装在两处各写一遍。
library;

import 'package:material_ui/material_ui.dart';

import '../common/anim.dart';

/// 导航项的内容规格（不含视觉参数）。
class NavItemRowSpec {
  const NavItemRowSpec({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.selectedIcon,
    this.anchorKey,
  });

  /// 文案（已本地化）。
  final String label;

  /// 未选中态图标。
  final IconData icon;

  /// 选中态图标；null 表示两态同图标。
  final IconData? selectedIcon;

  /// 是否选中（驱动背景 / 文字色 / 静态指示条）。
  final bool selected;

  /// 点击回调。
  final VoidCallback onTap;

  /// 位置锚点（滑动指示条测量用，见 `measureSlidingIndicatorBox`）。
  final GlobalKey? anchorKey;
}

/// 导航项行：选中背景 + 项内静态指示条 + 图标 + 文案。
///
/// [indicatorHidden] 为 true（滑动高亮样式）时隐藏项内静态指示条，改由容器级
/// 指示条接管；[collapsed] 为 true 时只留居中图标（侧边栏折叠态）。
class NavItemRow extends StatelessWidget {
  const NavItemRow({
    super.key,
    required this.spec,
    required this.indicatorHidden,
    this.collapsed = false,
    this.iconSize = 19,
    this.leadingPadding = 12,
    this.labelGap = 12,
    this.labelStyle,
    this.duration = const Duration(milliseconds: 180),
    this.indicatorCurve = Curves.easeOut,
  });

  final NavItemRowSpec spec;

  /// 是否由容器级滑动指示条接管高亮（项内指示条隐藏）。
  final bool indicatorHidden;

  /// 折叠态：只留居中图标（不占文字宽度）。
  final bool collapsed;

  /// 图标边长。
  final double iconSize;

  /// 行首留白（图标左缘 x 坐标）。
  final double leadingPadding;

  /// 图标与文案间距。
  final double labelGap;

  /// 文案基础样式；null 用 `textTheme.bodyMedium`。
  final TextStyle? labelStyle;

  /// 背景 / 指示条过渡时长。
  final Duration duration;

  /// 项内静态指示条的过渡曲线（两侧沿用各自原值：侧边栏 easeOut、
  /// 设置分类 linear）。
  final Curve indicatorCurve;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final selected = spec.selected;
    final foreground = selected ? colorScheme.primary : colorScheme.onSurface;
    final style = (labelStyle ?? theme.textTheme.bodyMedium)?.copyWith(
      color: foreground,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: AnimatedContainer(
        key: spec.anchorKey,
        duration: animDuration(context, duration),
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: selected
              ? colorScheme.primary.withValues(alpha: 0.10)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            hoverColor: selected
                ? Colors.transparent
                : colorScheme.onSurface.withValues(alpha: 0.05),
            onTap: spec.onTap,
            child: SizedBox(
              height: 40,
              // 内容行需垂直居中：Stack 默认 topStart 对齐会把内容行顶到容器
              // 顶部（指示条用 Positioned 不受影响）
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // 左侧选中指示条（静态样式）；滑动样式交给容器级指示条
                  Positioned(
                    left: 0,
                    top: 10,
                    bottom: 10,
                    child: AnimatedContainer(
                      duration: animDuration(context, duration),
                      curve: indicatorCurve,
                      width: 3,
                      decoration: BoxDecoration(
                        color: !indicatorHidden && selected
                            ? colorScheme.primary
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  // 内容行：折叠时只留图标并居中（否则透明文字仍占宽，会把
                  // 图标挤到边缘）
                  Row(
                    mainAxisAlignment: collapsed
                        ? MainAxisAlignment.center
                        : MainAxisAlignment.start,
                    children: [
                      if (!collapsed) SizedBox(width: leadingPadding),
                      Icon(
                        selected ? (spec.selectedIcon ?? spec.icon) : spec.icon,
                        size: iconSize,
                        color: foreground,
                      ),
                      if (!collapsed)
                        Expanded(
                          child: Padding(
                            padding: EdgeInsets.only(left: labelGap),
                            child: Text(
                              spec.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: style,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
