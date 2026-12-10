// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../nav_header.dart';

/// 顶栏下拉菜单的「图标 + 文案」行（登录 / 退出 / 主题 / 设置共用）。
///
/// 图标 17px、间距 10px 是本菜单的固定规格；行高由宿主菜单项决定。
class _NavMenuRow extends StatelessWidget {
  const _NavMenuRow({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [Icon(icon, size: 17), const SizedBox(width: 10), Text(label)],
    );
  }
}

/// 顶栏下拉菜单的操作项（[height] 默认 36；主题 / 设置等主菜单项用 40）。
PopupMenuEntry<String> _navMenuAction({
  required String value,
  required IconData icon,
  required String label,
  double height = 36,
}) {
  return PopupMenuItem<String>(
    value: value,
    height: height,
    child: _NavMenuRow(icon: icon, label: label),
  );
}

/// 搜索面板内的行内加载指示（热搜分区的「加载中」行）。
class _SearchLoadingRow extends StatelessWidget {
  const _SearchLoadingRow();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
    );
  }
}
