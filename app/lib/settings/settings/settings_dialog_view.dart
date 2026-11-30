// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../settings_dialog.dart';

extension _SettingsDialogView on _SettingsDialogState {
  Widget _buildSettingsDialog(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final window = MediaQuery.sizeOf(context);
    final navStyle = sidebarNavStyleFor(
      ref.watch(appPrefsProvider).sidebarNavStyle,
    );
    final indicator = _buildCategoryIndicator(context, navStyle, scheme);
    final devMode = ref.watch(appPrefsProvider).developerMode;
    final downloadModule = ref.watch(appPrefsProvider).downloadModuleEnabled;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _updateCategoryIndicator(),
    );
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.dialog),
        side: BorderSide(color: scheme.outline.withValues(alpha: 0.5)),
      ),
      clipBehavior: Clip.antiAlias,
      child: GlassDialogSurface(
        radius: BorderRadius.circular(AppRadius.dialog),
        color: scheme.surfaceContainerHighest,
        child: SizedBox(
          width: (window.width * 0.8).clamp(640.0, 960.0),
          height: (window.height * 0.84).clamp(480.0, 660.0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildCategorySidebar(
                scheme,
                l10n,
                navStyle,
                indicator,
                devMode,
                downloadModule,
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
                  // Stack 作为搜索跳转高亮的坐标参照系（_contentHostKey）。
                  child: _buildContentHost(scheme, l10n),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 按当前导航样式决定是否浮出滑动指示条（未测量到目标时为 null）。
  Widget? _buildCategoryIndicator(
    BuildContext context,
    SidebarNavStyle navStyle,
    ColorScheme scheme,
  ) {
    if (!(navStyle.slidingIndicator && _catIndicatorReady)) return null;
    return navStyle.buildContainerIndicator(
      context: context,
      color: scheme.primary,
      left: _catIndicatorLeft,
      top: _catIndicatorTop,
      height: _catIndicatorHeight,
    );
  }

  /// 左侧分类导航：标题栏 + 分类列表 + 滑动指示条。
  Widget _buildCategorySidebar(
    ColorScheme scheme,
    AppLocalizations l10n,
    SidebarNavStyle navStyle,
    Widget? indicator,
    bool devMode,
    bool downloadModule,
  ) {
    return SizedBox(
      width: 210,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.settingsTitle,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: l10n.commonClose,
                  iconSize: 18,
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(EtaIcons.close, color: scheme.onSurfaceVariant),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              l10n.appName,
              style: TextStyle(
                fontSize: 12,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
            ),
            const SizedBox(height: 18),
            Expanded(
              child: Stack(
                key: _catHostKey,
                children: [
                  // 隐藏侧栏滚动条（保留滚轮 / 拖拽滚动）。
                  ScrollConfiguration(
                    behavior: const _NoScrollbarBehavior(),
                    child: InkClip(
                      child: ListView(
                        controller: _catScrollCtrl,
                        padding: EdgeInsets.zero,
                        // 每项恒为 40 高 + 上下各 1.5 的 padding。
                        itemExtent: 43,
                        children: [
                          for (final cat in SettingsCategory.values)
                            if (cat.visible(devMode, downloadModule))
                              _buildCategoryItem(scheme, cat, l10n, navStyle),
                        ],
                      ),
                    ),
                  ),
                  ?indicator,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 右侧内容区（搜索框 + 交叉淡化内容 + 搜索跳转高亮层）。
  Widget _buildContentHost(ColorScheme scheme, AppLocalizations l10n) {
    return Stack(
      key: _contentHostKey,
      fit: StackFit.expand,
      children: [
        _buildContent(scheme, l10n),
        if (_flashRect != null)
          Positioned.fromRect(
            rect: _flashRect!,
            child: IgnorePointer(
              child: SettingsRowFlash(
                animation: _flashCtrl,
                color: scheme.primary,
              ),
            ),
          ),
      ],
    );
  }

  /// 内容区相位：搜索结果 / 具体分类。作为交叉淡化的切换身份。
  ///
  /// 只区分「搜索态」与「分类」，不含分类内滚动位置或查询词：
  /// 关键词每敲一个字都重建列表，给这种高频输入加淡入只会拖慢手感。
  String get _contentPhase =>
      _query.trim().isNotEmpty ? 'search' : 'category:${_category.name}';

  Widget _buildContent(ColorScheme scheme, AppLocalizations l10n) {
    final phase = _contentPhase;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 搜索框留在过渡之外：交叉淡化期间新旧两层若各持一个 TextField，
        // 输入焦点与已选文本会在切换瞬间丢失。
        _buildSearchField(scheme, l10n),
        const SizedBox(height: 14),
        Expanded(
          child: CrossFadeSwitcher(
            switchKey: phase,
            child: phase == 'search'
                ? _buildSearchResults(scheme, l10n)
                : _buildCategoryBody(scheme, l10n, phase),
          ),
        ),
      ],
    );
  }
}
