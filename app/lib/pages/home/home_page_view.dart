// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../home_page.dart';

extension _HomePageView on _HomePageState {
  Widget _buildPage(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final account = ref.watch(neteaseAuthProvider);
    final coverRadius = ref.watch(appPrefsProvider).coverRadius;

    final greeting = _greetingText(l10n);
    final name = account?.nickname.isNotEmpty == true
        ? account!.nickname
        : l10n.greetingFallback;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final narrow = isNarrowContentWidth(width);
        final phone = isPhoneWidth(width);
        final pad = narrow ? kCompactPagePadding : kRegularPagePadding;
        final topPad = phone ? 14.0 : 18.0;
        final bottomPad = phone ? 20.0 : 24.0;
        final blockGap = phone ? 16.0 : 20.0;
        // 横向内边距下放到各内容块：走带（CoverRail）可贴屏幕边缘横向滚动，
        // 首尾卡片仍与标题对齐（手机竖屏常见的全宽走带布局）。
        return Scaffold(
          body: SingleChildScrollView(
            key: const PageStorageKey('page.home'),
            controller: _scroll,
            padding: EdgeInsets.only(top: topPad, bottom: bottomPad),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1400),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: pad),
                      child: _HomeHeader(
                        l10n: l10n,
                        scheme: scheme,
                        greeting: greeting,
                        name: name,
                        compact: phone,
                      ),
                    ),
                    SizedBox(height: blockGap),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: pad),
                      child: HomeSpotlightCard(onOpenDaily: _openDaily),
                    ),
                    SizedBox(height: blockGap),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: pad),
                      child: _HomeQuickActions(
                        l10n: l10n,
                        onOpenDaily: _openDaily,
                        onOpenRank: _openRank,
                        onOpenPlaylistSquare: _openPlaylistSquare,
                        onOpenArtists: _openMoreArtists,
                      ),
                    ),
                    SizedBox(height: phone ? 20 : 24),
                    // 内容四态（加载 / 错误 / 数据）统一交叉淡化，避免整页内容瞬切；
                    // 首帧直接出内容，不做入场动画（见 CrossFadeSwitcher）。
                    CrossFadeSwitcher(
                      switchKey: _contentPhase,
                      child: switch (_contentPhase) {
                        'loading' => const _HomeLoading(),
                        'error' => Padding(
                          padding: EdgeInsets.symmetric(horizontal: pad),
                          child: _HomeError(
                            theme: theme,
                            l10n: l10n,
                            error: _error,
                            onRetry: _fetchAll,
                          ),
                        ),
                        _ => _HomeSections(
                          padding: pad,
                          l10n: l10n,
                          data: _data,
                          coverRadius: coverRadius,
                          loading: _loading,
                          onOpenMorePlaylists: _openMorePlaylists,
                          onOpenMoreAlbums: _openMoreAlbums,
                          onOpenMoreArtists: _openMoreArtists,
                          onOpenPlaylist: _openPlaylist,
                          onOpenAlbum: _openAlbum,
                          onOpenArtist: _openArtist,
                          onPlayPlaylist: _playAllPlaylist,
                          onPlayAlbum: _playAllAlbum,
                        ),
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _HomeHeader extends StatelessWidget {
  const _HomeHeader({
    required this.l10n,
    required this.scheme,
    required this.greeting,
    required this.name,
    this.compact = false,
  });

  final AppLocalizations l10n;
  final ColorScheme scheme;
  final String greeting;
  final String name;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.pageHomeTitle,
          style: TextStyle(
            fontSize: compact ? 22 : 26,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.5,
            color: scheme.onSurface,
          ),
        ),
        SizedBox(height: compact ? 2 : 4),
        Text(
          l10n.pageHomeGreeting(greeting: greeting, name: name),
          style: TextStyle(
            fontSize: compact ? 12.5 : 13,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
          ),
        ),
      ],
    );
  }
}

class _HomeQuickActions extends StatelessWidget {
  const _HomeQuickActions({
    required this.l10n,
    required this.onOpenDaily,
    required this.onOpenRank,
    required this.onOpenPlaylistSquare,
    required this.onOpenArtists,
  });

  final AppLocalizations l10n;
  final VoidCallback onOpenDaily;
  final VoidCallback onOpenRank;
  final VoidCallback onOpenPlaylistSquare;
  final VoidCallback onOpenArtists;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final phone = isPhoneWidth(width);
        // 宽屏 4 列（沿用 2.3 比例）；窄宽/竖屏降为 2 列或单列，固定行高
        // 避免卡片内图标 + 文案在窄卡片下溢出。
        final columns = width >= kCompactLayoutWidth
            ? 4
            : (width >= 300 ? 2 : 1);
        final gap = phone ? 10.0 : 12.0;
        final cards = <Widget>[
          HomeActionCard(
            icon: EtaIcons.sunOutline,
            title: l10n.pageHomeDaily,
            subtitle: l10n.trackListDailyRecommendSubtitle,
            onTap: onOpenDaily,
            dense: phone,
          ),
          HomeActionCard(
            icon: EtaIcons.chartVerticalOutline,
            title: l10n.pageHomeRankTitle,
            subtitle: l10n.pageHomeRankSubtitle,
            onTap: onOpenRank,
            dense: phone,
          ),
          HomeActionCard(
            icon: EtaIcons.playlistOutline,
            title: l10n.pageHomePlaylistSquare,
            subtitle: l10n.pageHomePlaylistSquareSubtitle,
            onTap: onOpenPlaylistSquare,
            dense: phone,
          ),
          HomeActionCard(
            icon: EtaIcons.micOutline,
            title: l10n.commonArtists,
            subtitle: l10n.pageHomeArtistSubtitle,
            onTap: onOpenArtists,
            dense: phone,
          ),
        ];
        return GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: cards.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: gap,
            crossAxisSpacing: gap,
            childAspectRatio: 2.3,
            mainAxisExtent: columns >= 4 ? null : (phone ? 74 : 78),
          ),
          itemBuilder: (_, i) => cards[i],
        );
      },
    );
  }
}

class _HomeLoading extends StatelessWidget {
  const _HomeLoading();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 80),
      child: Center(
        child: SizedBox(
          width: 28,
          height: 28,
          child: CircularProgressIndicator(strokeWidth: 2.5),
        ),
      ),
    );
  }
}

class _HomeError extends StatelessWidget {
  const _HomeError({
    required this.theme,
    required this.l10n,
    required this.error,
    required this.onRetry,
  });

  final ThemeData theme;
  final AppLocalizations l10n;
  final String error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 60),
      child: Center(
        child: Column(
          children: [
            Icon(EtaIcons.cloudOutline, size: 44, color: scheme.error),
            const SizedBox(height: 10),
            Text(l10n.pageHomeLoadFailed, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 4),
            Text(
              error,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            SButton(
              label: l10n.commonRetry,
              icon: EtaIcons.refresh,
              variant: SButtonVariant.secondary,
              onPressed: onRetry,
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeSections extends StatelessWidget {
  const _HomeSections({
    required this.padding,
    required this.l10n,
    required this.data,
    required this.coverRadius,
    required this.loading,
    required this.onOpenMorePlaylists,
    required this.onOpenMoreAlbums,
    required this.onOpenMoreArtists,
    required this.onOpenPlaylist,
    required this.onOpenAlbum,
    required this.onOpenArtist,
    required this.onPlayPlaylist,
    required this.onPlayAlbum,
  });

  /// 页面横向内边距（走带贴边滚动，内部左右留同值内边距与标题对齐）。
  final double padding;
  final AppLocalizations l10n;
  final _HomeData data;
  final double coverRadius;
  final bool loading;
  final VoidCallback onOpenMorePlaylists;
  final VoidCallback onOpenMoreAlbums;
  final VoidCallback onOpenMoreArtists;
  final ValueChanged<CoverItem> onOpenPlaylist;
  final ValueChanged<CoverItem> onOpenAlbum;
  final ValueChanged<CoverItem> onOpenArtist;
  final Future<void> Function(CoverItem) onPlayPlaylist;
  final Future<void> Function(CoverItem) onPlayAlbum;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final phone = isPhoneWidth(width);
        final innerWidth = (width - padding * 2).clamp(0.0, double.infinity);
        // 手机竖屏：走带卡片按可用宽度排约 2.2 张（露出一角下一张提示可横滑），
        // 高度随卡宽等比缩放；桌面/宽屏沿用 150 × 198。
        final railGap = phone ? 12.0 : 14.0;
        final cardWidth = phone
            ? ((innerWidth - railGap) / 2.24).clamp(112.0, 160.0).toDouble()
            : 150.0;
        final railHeight = phone ? cardWidth + 48 : 198.0;
        final sectionGap = phone ? 20.0 : 26.0;

        Widget sectionTitle(
          String title,
          String subtitle,
          VoidCallback onMore,
        ) {
          return Padding(
            padding: EdgeInsets.symmetric(horizontal: padding),
            child: HomeSectionTitle(
              title: title,
              subtitle: subtitle,
              moreLabel: l10n.commonMore,
              onMore: onMore,
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            sectionTitle(
              l10n.pageHomePlaylists,
              l10n.pageHomePlaylistsSubtitle,
              onOpenMorePlaylists,
            ),
            CoverRail(
              items: data.playlists,
              onTap: onOpenPlaylist,
              onPlay: onPlayPlaylist,
              radius: coverRadius,
              cardWidth: cardWidth,
              height: railHeight,
              horizontalPadding: padding,
              gap: railGap,
              loading: loading && data.playlists.isEmpty,
            ),
            SizedBox(height: sectionGap),
            sectionTitle(
              l10n.pageHomeNewAlbums,
              l10n.pageHomeNewAlbumsSubtitle,
              onOpenMoreAlbums,
            ),
            CoverRail(
              items: data.albums,
              onTap: onOpenAlbum,
              onPlay: onPlayAlbum,
              radius: coverRadius,
              cardWidth: cardWidth,
              height: railHeight,
              horizontalPadding: padding,
              gap: railGap,
              loading: loading && data.albums.isEmpty,
            ),
            SizedBox(height: sectionGap),
            sectionTitle(
              l10n.pageHomeHotArtists,
              l10n.pageHomeHotArtistsSubtitle,
              onOpenMoreArtists,
            ),
            CoverRail(
              items: data.artists,
              onTap: onOpenArtist,
              artist: true,
              radius: coverRadius,
              cardWidth: cardWidth,
              height: railHeight,
              horizontalPadding: padding,
              gap: railGap,
              loading: loading && data.artists.isEmpty,
            ),
          ],
        );
      },
    );
  }
}
