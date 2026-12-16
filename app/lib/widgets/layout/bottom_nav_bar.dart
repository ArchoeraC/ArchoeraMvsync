// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../stores/app_prefs.dart';
import '../common/anim.dart';
import 'side_bar/side_bar_item_spec.dart';

/// 底部导航栏主体行高度（不含底部安全区）。
const double kBottomNavBarHeight = 58;

/// 每个导航项的最小宽度：低于此宽度时改为横向滚动，避免文案被压扁。
const double _kBottomNavItemMinWidth = 64;

/// 竖屏 / 紧凑壳的底部导航栏。
///
/// 导航项复用侧边栏的目录、排序、隐藏与下载模块开关（[buildSideBarGroups]），
/// 仅把展示形态换成底部图标 + 文案；选中态走主色与柔和 pill 背景。
class BottomNavBar extends ConsumerWidget {
  const BottomNavBar({
    super.key,
    required this.currentIndex,
    required this.onSelect,
  });

  /// 当前分支 index。
  final int currentIndex;

  /// 切换分支回调（参数为 `SideBarItemSpec.branchIndex`）。
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final prefs = ref.watch(appPrefsProvider);
    final items = <SideBarItemSpec>[];
    for (final group in buildSideBarGroups(
      l10n: l10n,
      order: prefs.sidebarOrder,
      hidden: prefs.sidebarHiddenKeys,
      downloadModuleEnabled: prefs.downloadModuleEnabled,
    )) {
      items.addAll(group.items);
    }
    return Material(
      color: scheme.surfaceContainerLow,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Divider(height: 1),
          SafeArea(
            top: false,
            child: SizedBox(
              height: kBottomNavBarHeight,
              child: items.isEmpty
                  ? const SizedBox.shrink()
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final itemWidgets = <Widget>[
                          for (final item in items)
                            _BottomNavItem(
                              label: item.label(l10n),
                              icon: item.icon,
                              selectedIcon: item.selectedIcon,
                              selected: item.branchIndex == currentIndex,
                              onTap: () => onSelect(item.branchIndex),
                            ),
                        ];
                        if (constraints.maxWidth >=
                            items.length * _kBottomNavItemMinWidth) {
                          return Row(
                            children: [
                              for (final item in itemWidgets)
                                Expanded(child: item),
                            ],
                          );
                        }
                        return SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final item in itemWidgets)
                                SizedBox(
                                  width: _kBottomNavItemMinWidth + 8,
                                  child: item,
                                ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BottomNavItem extends StatelessWidget {
  const _BottomNavItem({
    required this.label,
    required this.icon,
    required this.selectedIcon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final IconData selectedIcon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = selected ? scheme.primary : scheme.onSurfaceVariant;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AnimatedContainer(
                  duration: animDuration(
                    context,
                    const Duration(milliseconds: 180),
                  ),
                  curve: Curves.easeOut,
                  width: 44,
                  height: 26,
                  decoration: BoxDecoration(
                    color: selected
                        ? scheme.primary.withValues(alpha: 0.12)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(
                    selected ? selectedIcon : icon,
                    size: 20,
                    color: foreground,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.2,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: foreground,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
