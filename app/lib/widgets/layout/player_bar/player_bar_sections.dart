// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../player_bar.dart';

extension _PlayerBarSections on _PlayerBarState {
  Widget _buildBarContent({
    required BuildContext context,
    required ThemeData theme,
    required _PlayerBarData data,
    required bool imageMode,
    required String progressStyle,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // 窄窗 / 竖向受限窗口：先收起迷你歌词/频谱并收窄时间槽，避免右侧
        // 区块在左右等分的 Expanded 里溢出；播放/切歌保持完整。
        // 极窄（手机竖屏）再进一步收敛为单行迷你播放器：仅保留封面/曲目信息、
        // 播放/暂停、下一首与播放列表。
        final width = constraints.maxWidth;
        return _buildBarContentWithWidth(
          context: context,
          theme: theme,
          data: data,
          imageMode: imageMode,
          progressStyle: progressStyle,
          compact: width < 760,
          narrow: width < 560,
        );
      },
    );
  }

  Widget _buildBarContentWithWidth({
    required BuildContext context,
    required ThemeData theme,
    required _PlayerBarData data,
    required bool imageMode,
    required String progressStyle,
    required bool compact,
    required bool narrow,
  }) {
    final mainRow = SizedBox(
      height: kPlayerBarMainRowHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: narrow
            ? _buildNarrowRow(context: context, theme: theme, data: data)
            : Row(
                children: [
                  _buildLeftSection(context: context, theme: theme, data: data),
                  _buildCenterControls(context: context, data: data),
                  _buildRightSection(
                    context: context,
                    theme: theme,
                    data: data,
                    compact: compact,
                  ),
                ],
              ),
      ),
    );

    // 整条填充样式：去掉顶部细进度条，整条播放条背景即进度；seek 由
    // BarSeekArea 铺到整条（空白处点按/拖动），按钮等控件的手势优先。
    if (progressStyle == 'fill') {
      return BarSeekArea(
        enabled: data.hasSource,
        onDragChanged: _setDragMs,
        onSeekEnd: (_) => _clearDragMs(),
        child: Stack(
          children: [
            // 进度每 50ms 更新：填充单独重绘，不带动整条内容重绘。
            Positioned.fill(
              child: RepaintBoundary(
                child: BarProgressFill(dragMs: _dragMs, imageMode: imageMode),
              ),
            ),
            mainRow,
          ],
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: kPlayerBarProgressHeight,
          // 进度每 50ms 更新：独立重绘层，避免带动整条播放条重绘
          child: RepaintBoundary(
            child: PlaybackProgressSlider(
              dragMs: _dragMs,
              buffering: data.buffering,
              enabled: data.hasSource,
              onDragChanged: _setDragMs,
              onSeekEnd: (_) => _clearDragMs(),
            ),
          ),
        ),
        mainRow,
      ],
    );
  }

  Widget _buildLeftSection({
    required BuildContext context,
    required ThemeData theme,
    required _PlayerBarData data,
  }) {
    return Expanded(
      child: _buildLeftContent(context: context, theme: theme, data: data),
    );
  }

  /// 极窄播放条：左侧封面/曲目信息 + 播放/下一首/队列。
  Widget _buildNarrowRow({
    required BuildContext context,
    required ThemeData theme,
    required _PlayerBarData data,
  }) {
    final l10n = context.l10n;
    final prank = aprilFoolsActiveNotifier.value;
    return Row(
      children: [
        Expanded(
          child: _buildLeftContent(context: context, theme: theme, data: data),
        ),
        IconButton(
          tooltip: data.buffering
              ? l10n.commonLoading
              : l10n.playerBarPlayPause,
          onPressed: data.hasContent && !data.buffering
              ? data.notifier.toggle
              : null,
          icon: data.buffering
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(data.playing ? EtaIcons.pause : EtaIcons.play),
        ),
        IconButton(
          tooltip: l10n.commonNext,
          onPressed: data.hasQueue
              ? (prank ? data.notifier.playPrevious : data.notifier.playNext)
              : null,
          icon: const Icon(EtaIcons.skipForward),
        ),
        Builder(
          builder: (btnCtx) => IconButton(
            tooltip: l10n.playerBarPlaylist,
            onPressed: data.hasQueue
                ? () => QueuePanel.show(
                    context,
                    style: QueuePanelStyle.popup,
                    anchor: _anchorOf(btnCtx),
                  )
                : null,
            icon: const Icon(EtaIcons.playlist),
          ),
        ),
      ],
    );
  }

  Widget _buildLeftContent({
    required BuildContext context,
    required ThemeData theme,
    required _PlayerBarData data,
  }) {
    final l10n = context.l10n;
    final showSource = ref.watch(
      appPrefsProvider.select((p) => p.showPlaybackSource),
    );
    final sourceLabel = _sourceLabel(context, data.track?.source);
    return Row(
      children: [
        Tooltip(
          message: l10n.playerBarOpenPlayer,
          // 封面异步加载完成/悬停动效：独立重绘层
          child: RepaintBoundary(
            child: _BarCover(
              cover: data.track?.cover,
              onTap: data.hasContent ? openPlayerPage : null,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      data.title ?? l10n.playerBarUntitled,
                      style: theme.textTheme.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (showSource && sourceLabel != null) ...[
                    const SizedBox(width: 6),
                    _SourceBadge(label: sourceLabel),
                  ],
                ],
              ),
              const SizedBox(height: 2),
              Text(
                data.hasContent
                    ? (data.buffering
                          ? l10n.playerBarBuffering
                          : (data.subtitle ?? ''))
                    : l10n.playerBarIdleHint,
                style: theme.textTheme.bodySmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 播放来源显示名（仅在线平台；本地/流媒体返回 null 不显示角标）。
  String? _sourceLabel(BuildContext context, String? source) {
    if (source == null) return null;
    final sp = sourcePlatform(source);
    return sp.collections == null ? null : sp.label(context.l10n);
  }

  Widget _buildCenterControls({
    required BuildContext context,
    required _PlayerBarData data,
  }) {
    final l10n = context.l10n;
    // 奇怪的特效：上一首 / 下一首按钮互换（仅 UI 处理层，内部自动续播不受影响）。
    final prank = aprilFoolsActiveNotifier.value;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: l10n.commonPrevious,
          onPressed: data.hasQueue
              ? (prank ? data.notifier.playNext : data.notifier.playPrevious)
              : null,
          icon: const Icon(EtaIcons.skipPrevious),
        ),
        IconButton(
          tooltip: data.buffering
              ? l10n.commonLoading
              : l10n.playerBarPlayPause,
          onPressed: data.hasContent && !data.buffering
              ? data.notifier.toggle
              : null,
          icon: data.buffering
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(data.playing ? EtaIcons.pause : EtaIcons.play),
        ),
        IconButton(
          tooltip: l10n.commonNext,
          onPressed: data.hasQueue
              ? (prank ? data.notifier.playPrevious : data.notifier.playNext)
              : null,
          icon: const Icon(EtaIcons.skipForward),
        ),
      ],
    );
  }

  Widget _buildRightSection({
    required BuildContext context,
    required ThemeData theme,
    required _PlayerBarData data,
    required bool compact,
  }) {
    final l10n = context.l10n;
    return Expanded(
      child: Align(
        alignment: Alignment.centerRight,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: compact ? 84 : 150,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  // 播放时间每 50ms 更新：独立重绘层
                  RepaintBoundary(
                    child: Consumer(
                      builder: (context, ref, _) {
                        final s = ref.watch(
                          playbackProvider.select(
                            (s) => (pos: s.position, dur: s.duration),
                          ),
                        );
                        final mode = ref.watch(
                          appPrefsProvider.select((p) => p.timeFormat),
                        );
                        return Text(
                          formatTimeLabel(s.pos, s.dur, mode),
                          style: theme.textTheme.bodySmall,
                        );
                      },
                    ),
                  ),
                  // 迷你歌词/频谱逐帧刷新：独立重绘层。两者都不可用时收起为
                  // 零高度，让上方「时间」在播放条内垂直居中（AnimatedSize 过渡）。
                  if (!compact)
                    AnimatedSize(
                      duration: animDuration(
                        context,
                        const Duration(milliseconds: 300),
                      ),
                      curve: Curves.easeOutCubic,
                      alignment: Alignment.topCenter,
                      child: const _BarInfoSlot(),
                    ),
                ],
              ),
            ),
            const HoverVolumeSlider(sliderWidth: 72),
            Builder(
              builder: (btnCtx) => IconButton(
                tooltip: l10n.playerBarPlaylist,
                onPressed: data.hasQueue
                    ? () => QueuePanel.show(
                        context,
                        style: QueuePanelStyle.popup,
                        anchor: _anchorOf(btnCtx),
                      )
                    : null,
                icon: const Icon(EtaIcons.playlist),
              ),
            ),
            if (data.track != null && sourceSupportsLike(data.track!.source))
              _BarLikeButton(track: data.track!),
          ],
        ),
      ),
    );
  }

  /// 播放条底板：毛玻璃（图片背景时）+ 面板底色 + SafeArea。
  ///
  /// [elevation] / [shape] / [clipBehavior] / [safeAreaTop] 由形态决定：
  /// 悬浮胶囊自绘圆角边（antiAlias 裁剪、顶部不进安全区），停靠条用
  /// elevation 8 与整条安全区。
  Widget _barSurface({
    required bool imageMode,
    required AppChromeColors chrome,
    required Widget bar,
    bool bakedBlur = false,
    double elevation = 0,
    ShapeBorder? shape,
    Clip clipBehavior = Clip.none,
    bool safeAreaTop = true,
    bool safeAreaBottom = true,
  }) {
    return _glass(
      imageMode,
      backdropIsBakedBlur: bakedBlur,
      child: Material(
        color: chrome.playerBarBackground,
        elevation: elevation,
        shape: shape,
        clipBehavior: clipBehavior,
        child: SafeArea(top: safeAreaTop, bottom: safeAreaBottom, child: bar),
      ),
    );
  }

  Widget _buildFloatingPlayerBar({
    required ThemeData theme,
    required AppChromeColors chrome,
    required bool imageMode,
    required Widget bar,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 14),
      child: Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(30),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.35),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(30),
              child: _barSurface(
                imageMode: imageMode,
                chrome: chrome,
                bar: bar,
                clipBehavior: Clip.antiAlias,
                safeAreaTop: false,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(30),
                  side: BorderSide(
                    color: theme.colorScheme.primary.withValues(alpha: 0.12),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDockedPlayerBar({
    required AppChromeColors chrome,
    required bool imageMode,
    required Widget bar,
    bool safeAreaBottom = true,
  }) {
    // 停靠模式：内容层底部已让位（`PlayerBarDockInset`，高度即
    // `kDockedPlayerBarHeight`），条背后只有壳层的预烘焙模糊壁纸，
    // 无动态内容穿过 → 共享背景那次模糊（D3）。
    return _barSurface(
      imageMode: imageMode,
      chrome: chrome,
      bar: bar,
      bakedBlur: true,
      elevation: 8,
      safeAreaBottom: safeAreaBottom,
    );
  }
}
