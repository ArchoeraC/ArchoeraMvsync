// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../artist_detail_page.dart';

/// 歌手页声明：并发拉专辑与歌曲 + 头部元信息 + 专辑网格 / 歌曲双段主体。
mixin _ArtistDetailView
    on
        ConsumerState<StreamingArtistDetailPage>,
        StreamingDetailStateMixin<
          StreamingArtistDetailPage,
          _ArtistDetailData
        > {
  /// 页面纵向滚动控制器：滚轮 / 触控板带与列表一致的弹簧跟随。
  final ScrollController _scroll = SmoothWheelScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Future<_ArtistDetailData> loadDetailData(StreamingClient client) async {
    // 两个请求并发（与 Future.wait 同语义：等待全部结束，错误原样抛出）。
    final results = await Future.wait([
      client.getArtistAlbums(widget.id),
      client.getArtistSongs(widget.id),
    ]);
    return (
      albums: results[0] as List<StreamingAlbum>,
      songs: results[1] as List<Track>,
    );
  }

  @override
  List<Track>? get detailSongs => detailData?.songs;

  @override
  StreamingDetailHeading get detailHeading {
    final meta = ref
        .watch(streamingProvider.select((s) => s.artists))
        .where((a) => a.id == widget.id)
        .firstOrNull;
    final albums = detailData?.albums;
    return StreamingDetailHeading(
      title: meta?.name ?? '',
      cover: meta?.avatar,
      circle: true,
      subtitle: albums != null
          ? context.l10n.streamingArtistAlbums(count: albums.length)
          : '',
    );
  }

  void _openAlbumDetail(CoverItem item) {
    context.push('/streaming/album/${Uri.encodeComponent(item.id)}');
  }

  @override
  Widget buildDetailBody(
    BuildContext context,
    _ArtistDetailData data, {
    required String? playingId,
    required bool isPlaying,
  }) {
    final l10n = context.l10n;
    return SingleChildScrollView(
      key: PageStorageKey('page.streaming.artist.${widget.id}'),
      controller: _scroll,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (data.albums.isNotEmpty) ...[
            DetailSectionTitle(title: l10n.streamingTabsAlbums),
            CoverGrid(
              items: [
                for (final a in data.albums)
                  CoverItem(
                    id: a.id,
                    title: a.name,
                    cover: a.cover,
                    subtitle: a.artist ?? '',
                    trackCount: a.trackCount ?? 0,
                  ),
              ],
              onTap: _openAlbumDetail,
            ),
          ],
          if (data.songs.isNotEmpty) ...[
            DetailSectionTitle(title: l10n.streamingTabsSongs),
            detailSongList(
              data.songs,
              playingId: playingId,
              isPlaying: isPlaying,
            ),
          ],
        ],
      ),
    );
  }
}
