// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 滑动指示条的测量与构建（侧边栏导航 / 设置分类导航共用）。
///
/// 两处导航各持一份「导航项锚点 + 容器锚点」，测量逻辑与指示条构建完全
/// 相同：这里收敛成一份，调用方只保存最近一次的测量结果。
library;

import 'package:material_ui/material_ui.dart';

import 'sidebar_nav_style.dart';

/// 滑动指示条的测量结果（选中项背景在导航容器坐标系中的位置）。
class SlidingIndicatorBox {
  const SlidingIndicatorBox({
    required this.left,
    required this.top,
    required this.height,
  });

  final double left;
  final double top;
  final double height;

  @override
  bool operator ==(Object other) =>
      other is SlidingIndicatorBox &&
      other.left == left &&
      other.top == top &&
      other.height == height;

  @override
  int get hashCode => Object.hash(left, top, height);
}

/// 测量 [itemKey] 在 [hostKey] 坐标系中的位置。
///
/// 返回 null 的两种情况：
///  - 锚点未挂载 / 未布局（首帧、折叠过渡中）——调用方保持原状；
///  - 位置与 [previous] 完全相同——调用方据此跳过 setState，避免
///    rebuild → 再测量的死循环。
SlidingIndicatorBox? measureSlidingIndicatorBox({
  required GlobalKey hostKey,
  required GlobalKey? itemKey,
  SlidingIndicatorBox? previous,
}) {
  final hostCtx = hostKey.currentContext;
  final itemCtx = itemKey?.currentContext;
  if (hostCtx == null || itemCtx == null || !itemCtx.mounted) return null;
  final hostBox = hostCtx.findRenderObject() as RenderBox?;
  final itemBox = itemCtx.findRenderObject() as RenderBox?;
  if (hostBox == null || itemBox == null) return null;
  final pos = itemBox.localToGlobal(Offset.zero, ancestor: hostBox);
  final box = SlidingIndicatorBox(
    left: pos.dx,
    top: pos.dy,
    height: itemBox.size.height,
  );
  return box == previous ? null : box;
}

/// 按导航样式构建容器级指示条；静态样式或尚未测量（[box] 为 null）时返回 null。
Widget? buildSlidingIndicator({
  required BuildContext context,
  required SidebarNavStyle style,
  required Color color,
  required SlidingIndicatorBox? box,
}) {
  if (!style.slidingIndicator || box == null) return null;
  return style.buildContainerIndicator(
    context: context,
    color: color,
    left: box.left,
    top: box.top,
    height: box.height,
  );
}
