// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../side_bar.dart';

extension _SideBarView on _SideBarState {
  Widget _buildSideBar(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final l10n = context.l10n;
    final prefs = ref.watch(appPrefsProvider);
    // 内容布局用 _layoutCollapsed（过渡中在不可见时切到目标态）；
    // 开关动作始终针对最新目标态。
    final collapsed = _layoutCollapsed;
    final navStyle = sidebarNavStyleFor(prefs.sidebarNavStyle);
    final indicator = buildSlidingIndicator(
      context: context,
      style: navStyle,
      color: colorScheme.primary,
      box: _indicatorBox,
    );
    // 布局完成后测量选中项位置（折叠/展开到位后指示条重新定位）
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateIndicator());

    // 折叠/展开：渐隐 → 宽度线性推进（160ms）→ 到位后渐显。
    ref.listen<bool>(appPrefsProvider.select((p) => p.sidebarCollapsed), (
      previous,
      next,
    ) {
      if (previous != next) _animateSidebarCollapse(next);
    });

    return AnimatedBuilder(
      animation: _collapseCtrl,
      child: Column(
        children: [
          // Logo（对齐 SideBarLogo.vue：点击回首页，hover 放大）
          SizedBox(
            height: 64,
            child: Center(
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                onEnter: (_) => _setLogoScale(1.05),
                onExit: (_) => _setLogoScale(1.0),
                child: Tooltip(
                  message: l10n.sidebarBackHome,
                  waitDuration: const Duration(milliseconds: 500),
                  child: SStateLayer(
                    borderRadius: BorderRadius.circular(10),
                    stateColor: colorScheme.primary,
                    excludeFromSemantics: true,
                    onTap: () => _goBranch(0),
                    child: TweenAnimationBuilder<double>(
                      duration: animDuration(
                        context,
                        const Duration(milliseconds: 150),
                      ),
                      tween: Tween(begin: _logoScale, end: _logoScale),
                      builder: (context, scale, child) =>
                          Transform.scale(scale: scale, child: child),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const AppLogo(size: 30),
                          // 折叠态不显示文字（整体渐隐时无需单独过渡）
                          if (!collapsed)
                            Padding(
                              padding: const EdgeInsets.only(left: 10),
                              child: Text(
                                'Mvsync',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.3,
                                  color: colorScheme.primary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const Divider(height: 1),
          // 导航菜单（分组）；滑动样式叠一层容器级指示条
          Expanded(
            child: Stack(
              key: _navHostKey,
              children: [
                // InkClip：把导航项 InkWell 的悬停/水波纹 ink 裁剪到导航视口内。
                InkClip(
                  child: ListView(
                    padding: EdgeInsets.symmetric(
                      horizontal: collapsed ? 10 : 10,
                      vertical: 8,
                    ),
                    children: [
                      for (final group in _navGroups(l10n)) ...[
                        if (!collapsed)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 12, 12, 5),
                            child: Text(
                              group.title,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                letterSpacing: 0.5,
                                color: colorScheme.onSurfaceVariant.withValues(
                                  alpha: 0.6,
                                ),
                              ),
                            ),
                          )
                        else
                          const SizedBox(height: 12),
                        for (final item in group.items)
                          MouseDodge(
                            child: _buildNavItem(
                              theme,
                              item,
                              collapsed,
                              navStyle,
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
                // 容器级滑动高亮指示条（由高亮样式模块构建；静态样式返回 null）
                ?indicator,
              ],
            ),
          ),
          const Divider(height: 1),
          // 折叠开关
          SizedBox(
            height: 48,
            child: IconButton(
              tooltip: collapsed ? l10n.sidebarExpand : l10n.sidebarCollapse,
              onPressed: () => ref
                  .read(appPrefsProvider.notifier)
                  .setSidebar(collapsed: !prefs.sidebarCollapsed),
              icon: Icon(
                collapsed ? EtaIcons.menu : EtaIcons.menu,
                size: 20,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
      builder: (context, child) {
        final opacity = _contentOpacity;
        return Container(
          width: _displayWidth,
          color: colorScheme.surfaceContainerLow,
          child: IgnorePointer(
            ignoring: opacity < 1,
            child: Opacity(opacity: opacity, child: child),
          ),
        );
      },
    );
  }

  Widget _buildNavItem(
    ThemeData theme,
    SideBarItemSpec item,
    bool collapsed,
    SidebarNavStyle navStyle,
  ) {
    // 位置锚点：滑动样式下容器级指示条据此定位。挂在背景容器
    // （AnimatedContainer）上，使测量结果即选中项背景本身的位置与尺寸，
    // top+10 / height-20 即可与静态模式（Positioned top:10/bottom:10）完全对齐。
    final anchor = _navKeys[item.branchIndex] ??= GlobalKey();
    return NavItemRow(
      spec: NavItemRowSpec(
        label: item.label(context.l10n),
        icon: item.icon,
        selectedIcon: item.selectedIcon,
        selected: _currentIndex == item.branchIndex,
        onTap: () => _goBranch(item.branchIndex),
        anchorKey: anchor,
      ),
      indicatorHidden: navStyle.slidingIndicator,
      collapsed: collapsed,
      labelStyle: theme.textTheme.bodyMedium,
    );
  }
}
