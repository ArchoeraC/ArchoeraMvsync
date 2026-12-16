// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../nav_header.dart';

/// 顶栏右侧工具组：天气 + 账号头像 + 菜单。
///
/// 自动隐藏窗口按钮时**整组**右移，填补按钮让出的空间（按钮仍保留占位，
/// 只做透明度/平移，不触发重新布局）。天气必须留在这组里，否则右侧会露出
/// 它和被移走的头像之间的空洞。
class _NavHeaderRightCluster extends StatelessWidget {
  const _NavHeaderRightCluster({required this.shift, this.compact = false});

  /// 右移距离（窗口按钮隐藏时为按钮组占位宽度，否则 0）。
  final double shift;

  /// 窄宽/竖屏：收起天气，给搜索框与窗口按钮留空间。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: animDuration(context, const Duration(milliseconds: 200)),
      curve: Curves.easeOutCubic,
      transform: Matrix4.translationValues(shift, 0, 0),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 微型天气（头像左侧；默认关闭，见设置 → 外观 → 天气）
          if (!compact) ...[
            const _WeatherMini(),
            // 与账号菜单保持间距（避免组件过小且贴太近）
            const SizedBox(width: 12),
          ],
          // 账号（多平台：NT / KG / QM 占位）
          _AccountsMenu(compact: compact),
          const SizedBox(width: 4),
          const _NavHeaderActionsMenu(),
        ],
      ),
    );
  }
}
