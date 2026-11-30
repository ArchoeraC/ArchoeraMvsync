// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../nav_header.dart';

/// 搜索下拉面板（内联，非弹窗；对齐原版 NavSearch 的搜索历史/热搜/建议）。
///
/// 视觉：与播放条队列面板同款毛玻璃（blur24 + 半透明表面 + 细描边 +
/// 投影）；嵌入式定位，顶边紧贴搜索框底边、顶部圆角归零。
class _SearchDropdown extends ConsumerWidget {
  const _SearchDropdown({
    required this.width,
    required this.query,
    required this.panelCtrl,
    required this.hot,
    required this.hotLoading,
    required this.kugouHot,
    required this.kugouHotLoading,
    required this.suggest,
    required this.suggestLoading,
    required this.onSearch,
    required this.onRemove,
    required this.onClear,
    required this.onPickSong,
    required this.onPickAlbum,
    required this.onPickArtist,
    required this.onPickPlaylist,
  });

  final double width;
  final String query;
  final Animation<double> panelCtrl;
  final List<HotSearchItem> hot;
  final bool hotLoading;
  final List<HotSearchItem> kugouHot;
  final bool kugouHotLoading;
  final SuggestData suggest;
  final bool suggestLoading;
  final ValueChanged<String> onSearch;
  final ValueChanged<String> onRemove;
  final VoidCallback onClear;
  final ValueChanged<SuggestSongItem> onPickSong;
  final ValueChanged<SuggestSimpleItem> onPickAlbum;
  final ValueChanged<SuggestSimpleItem> onPickArtist;
  final ValueChanged<SuggestSimpleItem> onPickPlaylist;

  static const double _radius = 16;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final history = ref.watch(appPrefsProvider).searchHistory;

    final body = query.isNotEmpty
        ? _buildSuggestBody(context, scheme)
        : _buildExploreBody(context, scheme, history);

    final expand = CurvedAnimation(
      parent: panelCtrl,
      curve: Curves.linearToEaseOut,
      reverseCurve: Curves.easeInCubic,
    );
    final fade = CurveTween(curve: const Interval(0.0, 0.45))
        .animate(panelCtrl);

    final panel = ClipRRect(
      borderRadius: const BorderRadius.vertical(
        bottom: Radius.circular(_radius),
      ),
      child: GlassBlur(
        sigma: 24,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: 0.66),
            border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.28),
                blurRadius: 28,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Material(
            type: MaterialType.transparency,
            child: SizedBox(
              width: width,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: (MediaQuery.sizeOf(context).height - 120).clamp(
                    200.0,
                    460.0,
                  ),
                ),
                child: SmoothWheelScrollScope(
                  builder: (context, controller) => ScrollConfiguration(
                    behavior: ScrollConfiguration.of(context)
                        .copyWith(scrollbars: false),
                    child: SingleChildScrollView(
                      controller: controller,
                      child: body,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    return SizedBox(
      width: width,
      child: ClipRect(
        child: FadeTransition(
          opacity: fade,
          child: SizeTransition(
            sizeFactor: expand,
            axis: Axis.vertical,
            alignment: Alignment.topCenter,
            child: panel,
          ),
        ),
      ),
    );
  }

  Widget _buildExploreBody(
    BuildContext context,
    ColorScheme scheme,
    List<String> history,
  ) {
    final l10n = context.l10n;
    final children = <Widget>[];

    if (history.isNotEmpty) {
      children.add(
        _SearchHistorySection(
          history: history,
          onSearch: onSearch,
          onRemove: onRemove,
          onClear: onClear,
        ),
      );
    }

    if (hotLoading) {
      children.add(
        _SearchSectionTitle(
          icon: EtaIcons.fireOutline,
          title: l10n.searchHot,
          bottom: 10,
        ),
      );
      children.add(
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    } else if (hot.isNotEmpty) {
      children.add(
        _SearchSectionTitle(icon: EtaIcons.fireOutline, title: l10n.searchHot),
      );
      for (var i = 0; i < hot.length && i < 20; i++) {
        children.add(
          _HotSearchTile(item: hot[i], index: i, onSearch: onSearch),
        );
      }
      children.add(const SizedBox(height: 6));
    }

    final kugouHotTitle = '${l10n.brandKugou} · ${l10n.searchHot}';
    if (kugouHotLoading) {
      children.add(
        _SearchSectionTitle(
          icon: EtaIcons.fireOutline,
          title: kugouHotTitle,
          bottom: 10,
        ),
      );
      children.add(
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    } else if (kugouHot.isNotEmpty) {
      children.add(
        _SearchSectionTitle(icon: EtaIcons.fireOutline, title: kugouHotTitle),
      );
      for (var i = 0; i < kugouHot.length && i < 20; i++) {
        children.add(
          _HotSearchTile(item: kugouHot[i], index: i, onSearch: onSearch),
        );
      }
      children.add(const SizedBox(height: 6));
    }

    if (children.isEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          child: Row(
            children: [
              Icon(EtaIcons.history, size: 15, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Text(
                l10n.searchHistoryEmpty,
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _buildSuggestBody(BuildContext context, ColorScheme scheme) {
    final l10n = context.l10n;
    final children = <Widget>[
      InkWell(
        onTap: () => onSearch(query),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(EtaIcons.search2, size: 16, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.searchQuick(query: query),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              Icon(
                EtaIcons.cornerUpLeft,
                size: 14,
                color: scheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    ];

    if (suggestLoading) {
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Text(
                l10n.pageSearching,
                style: TextStyle(
                  fontSize: 12.5,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      if (suggest.songs.isNotEmpty) {
        children.add(
          _SearchSectionTitle(
            icon: EtaIcons.musicOutline,
            title: l10n.commonSongs,
          ),
        );
        for (final song in suggest.songs) {
          children.add(
            _SuggestSongRow(song: song, onTap: () => onPickSong(song)),
          );
        }
      }
      if (suggest.artists.isNotEmpty) {
        children.add(
          _SearchSectionTitle(
            icon: EtaIcons.userOutline,
            title: l10n.commonArtists,
          ),
        );
        for (final artist in suggest.artists) {
          children.add(
            _SuggestSimpleRow(
              item: artist,
              icon: EtaIcons.userOutline,
              onPickArtist: onPickArtist,
              onPickAlbum: onPickAlbum,
              onPickPlaylist: onPickPlaylist,
            ),
          );
        }
      }
      if (suggest.albums.isNotEmpty) {
        children.add(
          _SearchSectionTitle(
            icon: EtaIcons.albumOutline,
            title: l10n.commonAlbums,
          ),
        );
        for (final album in suggest.albums) {
          children.add(
            _SuggestSimpleRow(
              item: album,
              icon: EtaIcons.albumOutline,
              onPickArtist: onPickArtist,
              onPickAlbum: onPickAlbum,
              onPickPlaylist: onPickPlaylist,
            ),
          );
        }
      }
      if (suggest.playlists.isNotEmpty) {
        children.add(
          _SearchSectionTitle(
            icon: EtaIcons.playlistOutline,
            title: l10n.commonPlaylists,
          ),
        );
        for (final playlist in suggest.playlists) {
          children.add(
            _SuggestSimpleRow(
              item: playlist,
              icon: EtaIcons.playlistOutline,
              onPickArtist: onPickArtist,
              onPickAlbum: onPickAlbum,
              onPickPlaylist: onPickPlaylist,
            ),
          );
        }
      }
      if (suggest.isEmpty) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Text(
              l10n.pageSearchEmpty,
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
          ),
        );
      }
      children.add(const SizedBox(height: 6));
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }
}
