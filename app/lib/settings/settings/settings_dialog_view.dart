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
    final compact = usesCompactShell(window);
    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: compact
          ? const EdgeInsets.all(8)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.dialog),
        side: BorderSide(color: scheme.outline.withValues(alpha: 0.5)),
      ),
      clipBehavior: Clip.antiAlias,
      child: GlassDialogSurface(
        radius: BorderRadius.circular(AppRadius.dialog),
        color: scheme.surfaceContainerHighest,
        child: compact
            ? _buildCompactLayout(scheme, l10n, devMode, downloadModule, window)
            : SizedBox(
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

  /// 竖屏 / 紧凑设置弹窗：顶部横向分类条 + 内容区（无左侧分类栏）。
  Widget _buildCompactLayout(
    ColorScheme scheme,
    AppLocalizations l10n,
    bool devMode,
    bool downloadModule,
    Size window,
  ) {
    return SizedBox(
      width: (window.width - 16).clamp(0.0, double.infinity),
      height: (window.height - 16).clamp(0.0, double.infinity),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.settingsTitle,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                      Text(
                        l10n.appName,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                        ),
                      ),
                    ],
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
          ),
          _CompactCategoryBar(
            categories: [
              for (final cat in SettingsCategory.values)
                if (cat.visible(devMode, downloadModule)) cat,
            ],
            selected: _category,
            l10n: l10n,
            scheme: scheme,
            onSelected: _setCategory,
          ),
          const Divider(height: 1),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: _buildContentHost(scheme, l10n),
            ),
          ),
        ],
      ),
    );
  }

  /// 按当前导航样式决定是否浮出滑动指示条（未测量到目标时为 null）。
  Widget? _buildCategoryIndicator(
    BuildContext context,
    SidebarNavStyle navStyle,
    ColorScheme scheme,
  ) {
    return buildSlidingIndicator(
      context: context,
      style: navStyle,
      color: scheme.primary,
      box: _catIndicatorBox,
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
                              _buildCategoryItem(cat, l10n, navStyle),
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

/// 竖屏 / 紧凑设置弹窗的横向分类条。
///
/// 纯键鼠可用性：
/// - 鼠标滚轮（纵向）转为横向滚动；
/// - 溢出时两端浮出左右翻页箭头（可悬停提示并点击）；
/// - 触控板横向滑动与原生 Scrollable 行为一致；
/// - 键盘 Tab / 左右方向键在分类间移动焦点，焦点进入可视区并显示高亮。
class _CompactCategoryBar extends StatefulWidget {
  const _CompactCategoryBar({
    required this.categories,
    required this.selected,
    required this.l10n,
    required this.scheme,
    required this.onSelected,
  });

  final List<SettingsCategory> categories;
  final SettingsCategory selected;
  final AppLocalizations l10n;
  final ColorScheme scheme;
  final ValueChanged<SettingsCategory> onSelected;

  @override
  State<_CompactCategoryBar> createState() => _CompactCategoryBarState();
}

class _CompactCategoryBarState extends State<_CompactCategoryBar> {
  static const double _arrowStep = 180;

  final ScrollController _ctrl = ScrollController();
  final Map<SettingsCategory, GlobalKey> _chipKeys = {};
  bool _canLeft = false;
  bool _canRight = false;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_syncArrows);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncArrows();
      _revealSelected(animate: false);
    });
  }

  @override
  void didUpdateWidget(covariant _CompactCategoryBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final categoriesChanged =
        oldWidget.categories.join(',') != widget.categories.join(',');
    if (categoriesChanged) {
      // 可见分类增减（开发模式/下载模块切换）后布局会变，重新校正箭头与选中项。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _syncArrows();
        _revealSelected(animate: false);
      });
    } else if (oldWidget.selected != widget.selected) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _revealSelected(animate: true),
      );
    }
  }

  @override
  void dispose() {
    _ctrl.removeListener(_syncArrows);
    _ctrl.dispose();
    super.dispose();
  }

  void _syncArrows() {
    if (!mounted || !_ctrl.hasClients) return;
    final p = _ctrl.position;
    final canLeft = p.pixels > p.minScrollExtent + 0.5;
    final canRight = p.pixels < p.maxScrollExtent - 0.5;
    if (canLeft == _canLeft && canRight == _canRight) return;
    setState(() {
      _canLeft = canLeft;
      _canRight = canRight;
    });
  }

  void _scrollBy(double delta) {
    if (!_ctrl.hasClients) return;
    final p = _ctrl.position;
    final target = (p.pixels + delta)
        .clamp(p.minScrollExtent, p.maxScrollExtent)
        .toDouble();
    if (target == p.pixels) return;
    _ctrl.jumpTo(target);
  }

  void _revealSelected({required bool animate}) {
    if (!mounted) return;
    final chipContext = _chipKeys[widget.selected]?.currentContext;
    if (chipContext == null) return;
    Scrollable.ensureVisible(
      chipContext,
      alignment: 0.5,
      duration: animate ? const Duration(milliseconds: 180) : Duration.zero,
      curve: Curves.easeOutCubic,
    );
  }

  GlobalKey _keyFor(SettingsCategory cat) =>
      _chipKeys.putIfAbsent(cat, GlobalKey.new);

  @override
  Widget build(BuildContext context) {
    final scheme = widget.scheme;
    return SizedBox(
      height: 46,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Listener(
            // 横向走带默认只响应横向滚轮（触控板横滑）；桌面鼠标滚轮只有纵向
            // 分量，这里转成横向滚动，避免必须 Shift+滚轮 / 拖拽。
            onPointerSignal: (event) {
              if (event is! PointerScrollEvent) return;
              final dy = event.scrollDelta.dy;
              final dx = event.scrollDelta.dx;
              if (dy != 0 && dy.abs() >= dx.abs()) {
                _scrollBy(dy);
              }
            },
            child: ScrollConfiguration(
              behavior: const _NoScrollbarBehavior(),
              child: SingleChildScrollView(
                controller: _ctrl,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: FocusTraversalGroup(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final cat in widget.categories)
                        Padding(
                          key: _keyFor(cat),
                          padding: const EdgeInsets.only(right: 8),
                          child: _CompactCategoryChip(
                            category: cat,
                            label: cat.label(widget.l10n),
                            selected: cat == widget.selected,
                            scheme: scheme,
                            onTap: () => widget.onSelected(cat),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (_canLeft)
            Positioned(
              left: 2,
              child: _CompactCategoryArrow(
                icon: EtaIcons.leftSmall,
                tooltip: MaterialLocalizations.of(context).previousPageTooltip,
                scheme: scheme,
                onTap: () => _scrollBy(-_arrowStep),
              ),
            ),
          if (_canRight)
            Positioned(
              right: 2,
              child: _CompactCategoryArrow(
                icon: EtaIcons.rightSmall,
                tooltip: MaterialLocalizations.of(context).nextPageTooltip,
                scheme: scheme,
                onTap: () => _scrollBy(_arrowStep),
              ),
            ),
        ],
      ),
    );
  }
}

class _CompactCategoryChip extends StatelessWidget {
  const _CompactCategoryChip({
    required this.category,
    required this.label,
    required this.selected,
    required this.scheme,
    required this.onTap,
  });

  final SettingsCategory category;
  final String label;
  final bool selected;
  final ColorScheme scheme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? scheme.primary : scheme.onSurfaceVariant;
    final bg = selected
        ? scheme.primary.withValues(alpha: 0.12)
        : scheme.onSurface.withValues(alpha: 0.05);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Material(
          color: bg,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: SStateLayer(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            onTap: onTap,
            selected: selected,
            stateColor: scheme.primary,
            hoverColor: scheme.onSurface.withValues(alpha: 0.06),
            focusColor: scheme.primary.withValues(alpha: 0.22),
            semanticsButton: false,
            excludeFromSemantics: true,
            onFocusChange: (focused) {
              if (!focused) return;
              Scrollable.ensureVisible(
                context,
                alignment: 0.5,
                duration: animDuration(
                  context,
                  const Duration(milliseconds: 160),
                ),
                curve: Curves.easeOutCubic,
              );
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 34),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(category.icon, size: 15, color: fg),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: fg,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CompactCategoryArrow extends StatelessWidget {
  const _CompactCategoryArrow({
    required this.icon,
    required this.tooltip,
    required this.scheme,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final ColorScheme scheme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: scheme.surfaceContainerHigh,
        elevation: 2,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: SStateLayer(
          borderRadius: BorderRadius.circular(13),
          onTap: onTap,
          stateColor: scheme.onSurfaceVariant,
          excludeFromSemantics: true,
          child: SizedBox(
            width: 26,
            height: 26,
            child: Icon(icon, size: 16, color: scheme.onSurfaceVariant),
          ),
        ),
      ),
    );
  }
}
