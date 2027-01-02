// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../queue_panel.dart';

extension _QueuePanelView on QueuePanel {
  Widget _buildQueuePanel(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final queue = ref.watch(playbackProvider.select((s) => s.queue));

    final body = _buildBody(context, theme, scheme, ref, queue);
    final glass = _glass(context, child: body);
    final noAnim = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    if (style == QueuePanelStyle.slide) {
      final panel = SizedBox(width: width, child: glass);
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Align(
          alignment: Alignment.centerRight,
          child: noAnim
              ? panel
              : SlideTransition(
                  position:
                      Tween<Offset>(
                        begin: const Offset(1, 0),
                        end: Offset.zero,
                      ).animate(
                        CurvedAnimation(
                          parent: animation,
                          curve: Curves.easeOutCubic,
                          reverseCurve: Curves.easeInCubic,
                        ),
                      ),
                  child: panel,
                ),
        ),
      );
    }

    final expand = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    final fade = CurveTween(curve: const Interval(0.0, 1.0 / 3.0))
        .animate(animation);
    final panel = ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight!),
      child: glass,
    );
    return Stack(
      children: [
        Positioned(
          left: anchor!.dx,
          bottom: anchor!.dy,
          width: width,
          child: noAnim
              ? panel
              : ClipRect(
                  child: FadeTransition(
                    opacity: fade,
                    child: SizeTransition(
                      sizeFactor: expand,
                      axis: Axis.vertical,
                      alignment: Alignment.bottomCenter,
                      child: panel,
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildBody(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    WidgetRef ref,
    List<Track> queue,
  ) {
    final notifier = ref.read(playbackProvider.notifier);
    final l10n = context.l10n;
    final shuffle = ref.watch(playbackProvider.select((s) => s.shuffle));
    final repeatMode = ref.watch(playbackProvider.select((s) => s.repeatMode));
    final queueIndex = ref.watch(playbackProvider.select((s) => s.queueIndex));
    final playing = ref.watch(playbackProvider.select((s) => s.playing));

    final Widget listArea;
    if (style == QueuePanelStyle.slide) {
      listArea = Expanded(
        child: _buildList(
          context,
          queue,
          queueIndex,
          playing,
          notifier,
          scheme,
        ),
      );
    } else {
      listArea = ConstrainedBox(
        constraints: BoxConstraints(maxHeight: (maxHeight ?? 400) - 56),
        child: _buildList(
          context,
          queue,
          queueIndex,
          playing,
          notifier,
          scheme,
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _QueuePanelHeader(
          queueLength: queue.length,
          shuffle: shuffle,
          repeatMode: repeatMode,
          scheme: scheme,
          theme: theme,
          l10n: l10n,
          onToggleShuffle: notifier.toggleShuffle,
          onCycleRepeat: aprilFoolsActiveNotifier.value
              ? notifier.cycleRepeatModeReverse
              : notifier.cycleRepeatMode,
          onClear: queue.isEmpty ? null : notifier.clearQueue,
        ),
        const Divider(height: 1),
        listArea,
      ],
    );
  }

  Widget _buildList(
    BuildContext context,
    List<Track> queue,
    int queueIndex,
    bool playing,
    PlaybackNotifier notifier,
    ColorScheme scheme,
  ) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    if (queue.isEmpty) {
      return _QueuePanelEmpty(theme: theme, scheme: scheme, l10n: l10n);
    }
    return _QueueList(
      queue: queue,
      queueIndex: queueIndex,
      playing: playing,
      notifier: notifier,
      shrinkWrap: style != QueuePanelStyle.slide,
    );
  }

  Widget _glass(BuildContext context, {required Widget child}) {
    final scheme = Theme.of(context).colorScheme;
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: GlassBlur(
        sigma: 24,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: 0.66),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.28),
                blurRadius: 28,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
  }
}

/// 播放队列的可滚动列表。
///
/// 首次打开时把正在播放的曲目滚到视野中部（而不是永远从队首开始）；
/// 之后队列/索引变化不再抢滚动位置，避免打断用户浏览。
class _QueueList extends StatefulWidget {
  const _QueueList({
    required this.queue,
    required this.queueIndex,
    required this.playing,
    required this.notifier,
    required this.shrinkWrap,
  });

  final List<Track> queue;
  final int queueIndex;
  final bool playing;
  final PlaybackNotifier notifier;
  final bool shrinkWrap;

  @override
  State<_QueueList> createState() => _QueueListState();
}

class _QueueListState extends State<_QueueList> {
  /// 列表上下留白（估算行位置时要扣掉）。
  static const EdgeInsets _listPadding = EdgeInsets.symmetric(vertical: 4);

  /// 原型项：取真实 `_QueueTile` 的布局（带副标题）量出行高。
  ///
  /// 必须给 `ReorderableListView` 固定行高（`prototypeItem` / `itemExtent`）：
  /// 否则底层变高 `SliverList` 在跳到队列中段时会把**队首到目标项之间的所有项**
  /// 都构建一遍（上万首队列直接卡死一帧）；有固定行高后只构建可见项。
  static const Track _prototypeTrack = Track(
    id: '_queue_panel_prototype_',
    title: 'prototype',
    source: 'local',
    artists: [TrackArtist(name: 'artist')],
  );

  static void _noop() {}

  static final Widget _prototypeItem = _QueueTile(
    track: _prototypeTrack,
    index: 0,
    current: false,
    playing: false,
    onTap: _noop,
    onRemove: _noop,
  );

  /// 离屏原型行的 key：首帧只渲染它来量真实行高（不构建任何列表项）。
  final GlobalKey _prototypeKey = GlobalKey();

  SmoothWheelScrollController? _controller;

  /// 实测的原型行高（null = 尚未测量）。
  ///
  /// 由 `_prototypeItem` 在真实主题/密度/字号下由框架布局量得，不手算像素；
  /// `prototypeItem` 与列表项同高，所以这个值同时也是列表的精确行高。
  double? _tileExtent;

  bool _revealDone = false;
  int _revealAttempts = 0;
  int _measureAttempts = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measurePrototype());
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  /// 首帧布局后用离屏原型行量出行高，再进入列表构建。
  ///
  /// 这样列表第一次布局就用精确行高做初始偏移，既不会先构建队首再跳走，
  /// 也不依赖任何像素公式（密度 / 字号 / 字体变化都由框架实测）。
  void _measurePrototype() {
    if (!mounted || _tileExtent != null) return;
    final renderObject = _prototypeKey.currentContext?.findRenderObject();
    final height = renderObject is RenderBox && renderObject.hasSize
        ? renderObject.size.height
        : 0.0;
    if (height <= 0) {
      if (_measureAttempts++ < 3) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _measurePrototype(),
        );
      } else {
        // 测量失败也继续建列表，下面的首帧校正会按实际布局纠正位置。
        setState(() => _tileExtent = 0);
      }
      return;
    }
    setState(() => _tileExtent = height);
    WidgetsBinding.instance.addPostFrameCallback(_revealCurrentOnce);
  }

  /// 列表第一次布局的初始滚动偏移：直接把当前曲目放在视野中部。
  ///
  /// 行高来自 [prototypeItem] 的实测值，列表项等高；不依赖估算。
  double _initialScrollOffset(BoxConstraints constraints) {
    final index = widget.queueIndex;
    final count = widget.queue.length;
    final extent = _tileExtent ?? 0;
    if (count == 0 || index < 0 || index >= count || extent <= 0) return 0;
    final viewport = constraints.hasBoundedHeight
        ? constraints.maxHeight
        : MediaQuery.sizeOf(context).height;
    if (viewport <= 0) return 0;
    final contentExtent = _listPadding.vertical + count * extent;
    if (contentExtent <= viewport) return 0;
    final maxOffset = contentExtent - viewport;
    final target = _listPadding.top + (index + 0.5) * extent - viewport / 2;
    return target.clamp(0.0, maxOffset).toDouble();
  }

  /// 首帧布局后按实际行高校正一次位置（估算偏差兜底）。
  ///
  /// 有 `prototypeItem` 后所有项等高，`maxScrollExtent` 直接给出精确行高，
  /// 这里的校正跳转也只构建可见项，不会扫过中间项。
  void _revealCurrentOnce(Duration _) {
    if (_revealDone || !mounted) return;
    final controller = _controller;
    final index = widget.queueIndex;
    if (controller == null || !controller.hasClients) {
      // 首帧还没挂上列表（面板动画/重建期间）：下一帧再试，次数有上限。
      if (_revealAttempts++ < 3) {
        WidgetsBinding.instance.addPostFrameCallback(_revealCurrentOnce);
      } else {
        _revealDone = true;
      }
      return;
    }
    if (index < 0 || index >= widget.queue.length) {
      _revealDone = true;
      return;
    }
    final position = controller.position;
    if (!position.hasContentDimensions || position.maxScrollExtent <= 0) {
      // 内容未超出一屏：所有项（含当前项）已在视野里，无需滚动。
      _revealDone = true;
      return;
    }
    final count = widget.queue.length;
    final contentExtent =
        position.maxScrollExtent + position.viewportDimension;
    final avgTileExtent = (contentExtent - _listPadding.vertical) / count;
    final itemCenter = _listPadding.top + (index + 0.5) * avgTileExtent;
    final target = (itemCenter - position.viewportDimension / 2)
        .clamp(0.0, position.maxScrollExtent)
        .toDouble();
    if ((target - position.pixels).abs() > 0.5) {
      controller.jumpTo(target);
    }
    _revealDone = true;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (_tileExtent == null) {
          // 先离屏量原型行高：这一帧不构建任何队列项（避免先建队首页再跳走）。
          final width = constraints.hasBoundedWidth
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width;
          return Offstage(
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                key: _prototypeKey,
                width: width,
                child: _prototypeItem,
              ),
            ),
          );
        }
        final queue = widget.queue;
        final queueIndex = widget.queueIndex;
        final playing = widget.playing;
        final notifier = widget.notifier;
        final controller = _controller ??= SmoothWheelScrollController(
          initialScrollOffset: _initialScrollOffset(constraints),
        );
        return ReorderableListView.builder(
          scrollController: controller,
          prototypeItem: _prototypeItem,
          padding: _listPadding,
          buildDefaultDragHandles: false,
          shrinkWrap: widget.shrinkWrap,
          proxyDecorator: (child, index, animation) =>
              Material(color: Colors.transparent, child: child),
          itemCount: queue.length,
          onReorderItem: (oldIndex, newIndex) =>
              notifier.moveInQueue(oldIndex, newIndex),
          itemBuilder: (context, index) {
            final track = queue[index];
            final current = index == queueIndex;
            return _QueueTile(
              key: ValueKey('${track.source}:${track.id}:$index'),
              track: track,
              index: index,
              current: current,
              playing: current && playing,
              onTap: () => notifier.playAtIndex(index),
              onRemove: () => notifier.removeFromQueue(index),
            );
          },
        );
      },
    );
  }
}

class _QueuePanelHeader extends StatelessWidget {
  const _QueuePanelHeader({
    required this.queueLength,
    required this.shuffle,
    required this.repeatMode,
    required this.scheme,
    required this.theme,
    required this.l10n,
    required this.onToggleShuffle,
    required this.onCycleRepeat,
    required this.onClear,
  });

  final int queueLength;
  final bool shuffle;
  final String repeatMode;
  final ColorScheme scheme;
  final ThemeData theme;
  final dynamic l10n;
  final VoidCallback onToggleShuffle;
  final VoidCallback onCycleRepeat;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 6, 4),
      child: Row(
        children: [
          Icon(EtaIcons.playlist, size: 19, color: scheme.primary),
          const SizedBox(width: 8),
          Text(l10n.queueTitle, style: theme.textTheme.titleMedium),
          const SizedBox(width: 8),
          if (queueLength > 0)
            Text(
              l10n.queueTrackCount(count: queueLength),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          const Spacer(),
          IconButton(
            tooltip: shuffle ? l10n.queueShuffleOff : l10n.queueShuffle,
            onPressed: onToggleShuffle,
            visualDensity: VisualDensity.compact,
            icon: Icon(
              EtaIcons.shuffle,
              size: 19,
              color: shuffle ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ),
          IconButton(
            tooltip: switch (repeatMode) {
              'off' => l10n.queueRepeatOff,
              'list' => l10n.queueRepeatList,
              'one' => l10n.queueRepeatOne,
              _ => l10n.queueRepeatMode,
            },
            onPressed: onCycleRepeat,
            visualDensity: VisualDensity.compact,
            icon: Icon(
              repeatMode == 'one' ? EtaIcons.repeatOne : EtaIcons.repeat,
              size: 19,
              // 顺序播放（不循环）压暗，与列表/单曲的高亮区分。
              color: repeatMode == 'off'
                  ? scheme.onSurfaceVariant
                  : scheme.primary,
            ),
          ),
          IconButton(
            tooltip: l10n.queueClear,
            onPressed: onClear,
            visualDensity: VisualDensity.compact,
            icon: const Icon(EtaIcons.deleteOutline, size: 18),
          ),
          IconButton(
            tooltip: l10n.commonClose,
            onPressed: () => Navigator.of(context).pop(),
            visualDensity: VisualDensity.compact,
            icon: const Icon(EtaIcons.close, size: 18),
          ),
        ],
      ),
    );
  }
}

class _QueuePanelEmpty extends StatelessWidget {
  const _QueuePanelEmpty({
    required this.theme,
    required this.scheme,
    required this.l10n,
  });

  final ThemeData theme;
  final ColorScheme scheme;
  final dynamic l10n;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 160,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              EtaIcons.playlist,
              size: 44,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.35),
            ),
            const SizedBox(height: 10),
            Text(
              l10n.queueEmpty,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              l10n.queueEmptyHint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QueueTile extends StatelessWidget {
  const _QueueTile({
    super.key,
    required this.track,
    required this.index,
    required this.current,
    required this.playing,
    required this.onTap,
    required this.onRemove,
  });

  final Track track;
  final int index;
  final bool current;
  final bool playing;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final titleStyle = theme.textTheme.bodyMedium?.copyWith(
      color: current ? scheme.primary : scheme.onSurface,
      fontWeight: current ? FontWeight.w600 : FontWeight.w400,
    );
    final subtitle = track.subtitle.isEmpty
        ? (track.album?.name ?? '')
        : track.subtitle;

    return ListTile(
      dense: true,
      onTap: onTap,
      leading: SizedBox(
        width: 36,
        child: Center(
          child: current
              ? Icon(
                  playing ? EtaIcons.soundLine : EtaIcons.play,
                  size: 18,
                  color: scheme.primary,
                )
              : Text(
                  '${index + 1}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: index >= 999 ? 10.5 : null,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
        ),
      ),
      title: Row(
        children: [
          CoverImage(cover: track.cover, width: 30, height: 30, iconSize: 16),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track.title,
                  style: titleStyle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (track.duration > 0)
            Text(
              formatMs(track.duration),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ReorderableDragStartListener(
            index: index,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Icon(
                EtaIcons.dotsVertical,
                size: 18,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
              ),
            ),
          ),
          IconButton(
            tooltip: context.l10n.menuRemoveFromQueue,
            visualDensity: VisualDensity.compact,
            onPressed: onRemove,
            icon: Icon(
              EtaIcons.close,
              size: 16,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
          ),
        ],
      ),
    );
  }
}
