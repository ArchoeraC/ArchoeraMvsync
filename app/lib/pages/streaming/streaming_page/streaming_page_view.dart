// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../streaming_page.dart';

extension _StreamingPageView on _StreamingPageState {
  Widget _buildStreamingPage(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final state = ref.watch(streamingProvider);

    // 连接成功 → 自动拉取当前 Tab 数据
    ref.listen(streamingProvider.select((s) => s.connected), (_, connected) {
      if (connected) _fetchCurrent();
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTopBar(state, l10n, scheme),
        _buildTabBar(l10n),
        const Divider(height: 1),
        // ── 内容状态机 ────────────────────────────────────────
        Expanded(child: _buildStreamingContent(state, l10n, scheme)),
      ],
    );
  }

  /// 顶栏：标题 + 数量统计；右侧状态点 / 服务器下拉 / 刷新 / 设置。
  Widget _buildTopBar(
    StreamingState state,
    AppLocalizations l10n,
    ColorScheme scheme,
  ) {
    final controls = <Widget>[
      if (state.activeServer != null) ...[
        StreamingStatusDot(state: state, scheme: scheme),
        const SizedBox(width: 10),
        StreamingServerDropdown(state: state),
        const SizedBox(width: 8),
        SButton(
          label: '',
          icon: EtaIcons.refresh,
          variant: SButtonVariant.secondary,
          size: SButtonSize.medium,
          circle: true,
          loading: state.loading,
          onPressed: (state.connected && !state.loading)
              ? _refreshCurrent
              : null,
        ),
        const SizedBox(width: 8),
        SButton(
          label: '',
          icon: EtaIcons.settingsOutline,
          variant: SButtonVariant.secondary,
          size: SButtonSize.medium,
          circle: true,
          onPressed: _openStreamingSettings,
        ),
      ],
    ];
    // 对齐其他页面顶栏（24 左侧 / 20 顶部），避免标题相对偏上偏左
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final narrow = isNarrowContentWidth(width);
        final pad = narrow ? kCompactPagePadding : kRegularPagePadding;
        final titleText = Text(
          l10n.sidebarStreaming,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: pageTitleFontSize(width),
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        );
        final titleRow = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: titleText),
            if (state.activeServer != null) ...[
              const SizedBox(width: 12),
              StreamingCountLabel(index: _tab.index, state: state, l10n: l10n),
            ],
          ],
        );
        return Padding(
          padding: EdgeInsets.fromLTRB(
            pad,
            pageHeaderTopPadding(width),
            pad,
            10,
          ),
          child: narrow
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(alignment: Alignment.centerLeft, child: titleRow),
                    if (controls.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(children: controls),
                        ),
                      ),
                    ],
                  ],
                )
              : Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(child: titleText),
                          if (state.activeServer != null) ...[
                            const SizedBox(width: 12),
                            StreamingCountLabel(
                              index: _tab.index,
                              state: state,
                              l10n: l10n,
                            ),
                          ],
                        ],
                      ),
                    ),
                    ...controls,
                  ],
                ),
        );
      },
    );
  }

  /// Tab 栏：歌曲 / 专辑 / 歌手 / 歌单。
  Widget _buildTabBar(AppLocalizations l10n) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final pad = isNarrowContentWidth(constraints.maxWidth)
            ? kCompactPagePadding
            : kRegularPagePadding;
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: pad),
          child: TabBar(
            controller: _tab,
            // TabAlignment.start 仅对可滚动 TabBar 有效：必须 isScrollable，
            // 否则指示条偏移与标签不一致（对「歌单」高亮定位错误）。
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              for (final label in [
                l10n.streamingTabsSongs,
                l10n.streamingTabsAlbums,
                l10n.streamingTabsArtists,
                l10n.streamingTabsPlaylists,
              ])
                Tab(text: label),
            ],
          ),
        );
      },
    );
  }

  Widget _buildStreamingContent(
    StreamingState state,
    AppLocalizations l10n,
    ColorScheme scheme,
  ) {
    // 未配置任何服务器
    if (state.servers.isEmpty) {
      return StreamingEmptyState(
        icon: EtaIcons.serverOutline,
        title: l10n.streamingEmptyNoServer,
        subtitle: l10n.streamingEmptyAddHint,
        buttonLabel: l10n.streamingEmptyGoToSettings,
        onButton: _openStreamingSettings,
      );
    }
    // 已配置但未连接
    if (!state.connected) {
      return StreamingEmptyState(
        icon: EtaIcons.unlink,
        title: l10n.streamingEmptyNotConnected,
        subtitle:
            state.connectionError ??
            state.activeServer?.name ??
            l10n.streamingServerDisconnected,
        subtitleError: state.connectionError != null,
        buttonLabel: l10n.streamingServerConnect,
        buttonLoading: state.connecting,
        onButton: _connectStreaming,
      );
    }
    // 已连接：四个 Tab 内容（IndexedStack 保留滚动位置）
    return IndexedStack(
      index: _tab.index,
      children: const [
        StreamingSongsTab(),
        StreamingAlbumsTab(),
        StreamingArtistsTab(),
        StreamingPlaylistsTab(),
      ],
    );
  }
}
