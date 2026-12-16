// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../history_page.dart';

extension _HistoryPageView on _HistoryPageState {
  Widget _buildHistoryPage(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    // 选择性订阅（播放位置/FFT 50ms 更新不重建列表）
    final playingId = ref.watch(playbackProvider.select((s) => s.trackId));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.playing));
    final hasHistory = _entries.isNotEmpty;

    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── 标题 ─────────────────────────────────────────────
          LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final narrow = isNarrowContentWidth(width);
              final pad = narrow ? kCompactPagePadding : kRegularPagePadding;
              final titleBlock = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.sidebarHistory,
                    style: TextStyle(
                      fontSize: pageTitleFontSize(width),
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    hasHistory
                        ? l10n.commonSongCountHint(count: _entries.length)
                        : l10n.pageHistorySubtitleEmpty,
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                    ),
                  ),
                ],
              );
              final actions = <Widget>[
                if (hasHistory) ...[
                  SButton(
                    label: l10n.commonPlayAll,
                    icon: EtaIcons.play,
                    variant: SButtonVariant.primary,
                    onPressed: _playAll,
                  ),
                  const SizedBox(width: 10),
                  SButton(
                    label: l10n.commonClear,
                    icon: EtaIcons.deleteOutline,
                    variant: SButtonVariant.secondary,
                    onPressed: _confirmClear,
                  ),
                ],
              ];
              return Padding(
                padding: EdgeInsets.fromLTRB(
                  pad,
                  pageHeaderTopPadding(width),
                  pad,
                  0,
                ),
                child: narrow
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          titleBlock,
                          if (actions.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Wrap(spacing: 8, runSpacing: 8, children: actions),
                          ],
                        ],
                      )
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(child: titleBlock),
                          const SizedBox(width: 12),
                          ...actions,
                        ],
                      ),
              );
            },
          ),
          const SizedBox(height: 12),
          const Divider(height: 1),
          // ── 内容区 ───────────────────────────────────────────
          // 加载 / 空态 / 列表 交叉淡化：清空历史、载入完成都不再整块瞬切。
          Expanded(
            child: CrossFadeSwitcher(
              switchKey: _loading ? 'loading' : (hasHistory ? 'list' : 'empty'),
              child: _loading
                  ? const Center(
                      child: SizedBox(
                        width: 28,
                        height: 28,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
                    )
                  : !hasHistory
                  ? Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            EtaIcons.history,
                            size: 48,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.5,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            l10n.pageHistoryEmpty,
                            style: theme.textTheme.bodyMedium,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            l10n.pageHistoryEmptyHint,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    )
                  : SongList(
                      key: const PageStorageKey('page.history'),
                      items: _tracks,
                      playingId: playingId,
                      isPlaying: isPlaying,
                      onPlay: _playTrack,
                      onContextMenu: _onRowMenu,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
