// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../cover_grid.dart';

/// 封面网格（专辑 / 歌手 / 歌单共用，对齐原项目 CoverList）。
///
/// 供搜索页、主页、歌单详情等复用：[CoverCard] 可单独用于横向列表。
class CoverGrid extends ConsumerWidget {
  const CoverGrid({
    super.key,
    required this.items,
    required this.onTap,
    this.onPlay,
    this.loading = false,
    this.hasMore = false,
    this.onReachBottom,
    this.maxCrossAxisExtent = 180,
    this.childAspectRatio = 0.78,
    this.radius,
    this.artist = false,
    this.showSource = false,
    this.shrinkWrap = false,
    this.physics,
  });

  final List<CoverItem> items;
  final ValueChanged<CoverItem> onTap;
  final ValueChanged<CoverItem>? onPlay;
  final bool loading;
  final bool hasMore;
  final VoidCallback? onReachBottom;
  final double maxCrossAxisExtent;
  final double childAspectRatio;

  /// null = 跟随外观设置里的「封面圆角」。
  final double? radius;
  final bool artist;
  final bool showSource;
  final bool shrinkWrap;
  final ScrollPhysics? physics;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (items.isEmpty && !loading) {
      return const SizedBox.shrink();
    }
    final double r =
        radius ?? ref.watch(appPrefsProvider.select((p) => p.coverRadius));
    final grid = InkClip(
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 手机竖屏：收窄网格外边距与间距，让两列封面在 320–430dp 宽下
          // 仍能完整展示并保持与页头对齐。
          final phone = isPhoneWidth(constraints.maxWidth);
          final edge = phone ? kCompactPagePadding : 20.0;
          final spacing = phone ? 12.0 : 16.0;
          return GridView.builder(
            shrinkWrap: shrinkWrap,
            physics: physics,
            padding: EdgeInsets.all(edge),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: maxCrossAxisExtent,
              mainAxisSpacing: spacing,
              crossAxisSpacing: spacing,
              childAspectRatio: childAspectRatio,
            ),
            itemCount: items.length + (loading || hasMore ? 1 : 0),
            itemBuilder: (context, index) {
              if (index == items.length) {
                return const Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                );
              }
              final item = items[index];
              return CoverCard(
                item: item,
                radius: r,
                artist: artist,
                showSource: showSource,
                onTap: () => onTap(item),
                onPlay: onPlay == null ? null : () => onPlay!(item),
              );
            },
          );
        },
      ),
    );
    if (onReachBottom == null) return grid;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.extentAfter < 400) onReachBottom!();
        return false;
      },
      child: grid,
    );
  }
}

/// 横向封面走带（主页区段：推荐歌单 / 新碟 / 热门歌手）。
class CoverRail extends ConsumerStatefulWidget {
  const CoverRail({
    super.key,
    required this.items,
    required this.onTap,
    this.onPlay,
    this.cardWidth = 140,
    this.height = 178,
    this.loading = false,
    this.radius,
    this.artist = false,
    this.horizontalPadding = 20,
    this.gap = 14,
  });

  final List<CoverItem> items;
  final ValueChanged<CoverItem> onTap;
  final ValueChanged<CoverItem>? onPlay;
  final double cardWidth;
  final double height;
  final bool loading;

  /// 走带左右内边距（首页在手机上与页面内边距对齐，实现贴边横向滚动）。
  final double horizontalPadding;

  /// 卡片间距。
  final double gap;

  /// null = 跟随外观设置里的「封面圆角」。
  final double? radius;
  final bool artist;

  @override
  ConsumerState<CoverRail> createState() => _CoverRailState();
}

class _CoverRailState extends ConsumerState<CoverRail> {
  /// 横向滚轮 / 触控板滚动与纵向列表同一套弹簧跟随；触摸拖拽、键盘滚动
  /// 不经过 `pointerScroll`，行为与原生一致。
  final ScrollController _scroll = SmoothWheelScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final loading = widget.loading;
    if (items.isEmpty && !loading) {
      return const SizedBox.shrink();
    }
    final double r =
        widget.radius ??
        ref.watch(appPrefsProvider.select((p) => p.coverRadius));
    return SizedBox(
      height: widget.height,
      child: InkClip(
        child: ListView.builder(
          controller: _scroll,
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.symmetric(horizontal: widget.horizontalPadding),
          itemCount: items.length + (loading ? 1 : 0),
          // 固定宽度虚拟化：卡片槽宽恒为 cardWidth + gap（尾项无间隔），
          // 走带按 O(index) 定位，仅构建可见卡片；间隔并入槽内右侧留白，
          // 与原先 separated 的间隔几何一致。
          itemExtentBuilder: (index, _) {
            if (index == items.length) return 40;
            return index == items.length - 1 && !loading
                ? widget.cardWidth
                : widget.cardWidth + widget.gap;
          },
          itemBuilder: (context, index) {
            if (index == items.length) {
              return const SizedBox(
                width: 40,
                child: Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              );
            }
            final item = items[index];
            final card = SizedBox(
              width: widget.cardWidth,
              child: CoverCard(
                item: item,
                radius: r,
                artist: widget.artist,
                onTap: () => widget.onTap(item),
                onPlay: widget.onPlay == null
                    ? null
                    : () => widget.onPlay!(item),
              ),
            );
            if (index == items.length - 1 && !loading) return card;
            return Padding(
              padding: EdgeInsets.only(right: widget.gap),
              child: card,
            );
          },
        ),
      ),
    );
  }
}

/// 封面卡片（对齐原项目 CoverList item）。
class CoverCard extends StatelessWidget {
  const CoverCard({
    super.key,
    required this.item,
    this.onTap,
    this.onPlay,
    this.radius = 10,
    this.subtitleOverride,
    this.artist = false,
    this.showSource = false,
  });

  final CoverItem item;
  final VoidCallback? onTap;
  final VoidCallback? onPlay;
  final double radius;
  final String? subtitleOverride;
  final bool artist;
  final bool showSource;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final placeholder = Container(
      color: theme.colorScheme.primaryContainer.withValues(alpha: 0.5),
      child: Icon(
        artist ? EtaIcons.user : EtaIcons.music,
        size: 40,
        color: theme.colorScheme.primary,
      ),
    );
    final subtitle =
        subtitleOverride ??
        (item.subtitle.isEmpty
            ? (item.trackCount > 0
                  ? l10n.commonTrackCount(count: item.trackCount)
                  : '')
            : item.subtitle);
    final radiusBorder = BorderRadius.circular(radius);
    final Widget card = SStateLayer(
      enabled: onTap != null,
      onTap: onTap,
      borderRadius: radiusBorder,
      hoverColor: theme.colorScheme.onSurface.withValues(alpha: 0.04),
      pressedColor: theme.colorScheme.onSurface.withValues(alpha: 0.08),
      excludeFromSemantics: true,
      child: Column(
        crossAxisAlignment: artist
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: [
          Expanded(
            child: artist
                ? ClipOval(
                    child: _coverBody(
                      item,
                      placeholder,
                      theme,
                      onTap,
                      showSource: showSource,
                    ),
                  )
                : ClipRRect(
                    borderRadius: radiusBorder,
                    child: _coverBody(
                      item,
                      placeholder,
                      theme,
                      onTap,
                      showSource: showSource,
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          Text(
            item.title,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w500,
            ),
            textAlign: artist ? TextAlign.center : null,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: artist ? TextAlign.center : null,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
    return MouseDodge(child: card);
  }

  Widget _coverBody(
    CoverItem item,
    Widget placeholder,
    ThemeData theme,
    VoidCallback? onTap, {
    bool showSource = false,
  }) {
    return AspectRatio(
      aspectRatio: 1,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 占位常驻底层：像素层解码首帧到达后淡入覆盖（见 cover_image.dart）。
          placeholder,
          CoverArt(
            cover: item.cover,
            // 统一走 coverImageProvider：保比例降采样 + 协议相对 URL 补全。
            decodeWidth: 320,
            decodeHeight: 320,
          ),
          if (onTap != null)
            Positioned.fill(
              child: _HoverOverlay(
                visible: artist,
                icon: artist ? EtaIcons.user : EtaIcons.play,
                color: theme.colorScheme.primary,
                childColor: Colors.white,
                onPlay: artist ? null : onPlay,
              ),
            ),
          if (showSource)
            Positioned(
              left: 6,
              top: 6,
              child: _CoverSourceTag(source: item.source),
            ),
        ],
      ),
    );
  }
}

class _CoverSourceTag extends StatelessWidget {
  const _CoverSourceTag({required this.source});

  final String source;

  @override
  Widget build(BuildContext context) {
    final sp = sourcePlatform(source);
    final label = sp.badgeLabel;
    if (label.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: sp.badgeColor,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 9,
          height: 1,
          color: Colors.white,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _HoverOverlay extends StatefulWidget {
  const _HoverOverlay({
    required this.visible,
    required this.icon,
    required this.color,
    required this.childColor,
    this.onPlay,
  });

  final bool visible;
  final IconData icon;
  final Color color;
  final Color childColor;
  final VoidCallback? onPlay;

  @override
  State<_HoverOverlay> createState() => _HoverOverlayState();
}

class _HoverOverlayState extends State<_HoverOverlay> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    if (!widget.visible) {
      return MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedOpacity(
          opacity: _hovered ? 1 : 0,
          duration: animDuration(context, const Duration(milliseconds: 200)),
          child: IgnorePointer(ignoring: !_hovered, child: _playButton()),
        ),
      );
    }
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedOpacity(
        opacity: _hovered ? 1 : 0,
        duration: animDuration(context, const Duration(milliseconds: 200)),
        child: Container(
          color: Colors.black.withValues(alpha: _hovered ? 0.35 : 0),
          alignment: Alignment.center,
          child: Icon(widget.icon, size: 40, color: Colors.white),
        ),
      ),
    );
  }

  Widget _playButton() {
    final circle = Container(
      width: 34,
      height: 34,
      margin: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: widget.color.withValues(alpha: 0.85),
        shape: BoxShape.circle,
      ),
      child: Icon(widget.icon, size: 20, color: widget.childColor),
    );
    final button = widget.onPlay == null
        ? circle
        : SStateLayer(
            onTap: widget.onPlay,
            borderRadius: BorderRadius.circular(34),
            stateColor: Colors.white,
            hoverColor: Colors.white.withValues(alpha: 0.12),
            pressedColor: Colors.white.withValues(alpha: 0.22),
            focusColor: Colors.white.withValues(alpha: 0.14),
            excludeFromSemantics: true,
            child: circle,
          );
    return Align(alignment: Alignment.bottomRight, child: button);
  }
}
