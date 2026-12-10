// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../album_detail_page.dart';

/// 专辑页声明：拉歌曲 + 头部元信息 + 歌曲列表主体。
mixin _AlbumDetailView
    on
        ConsumerState<StreamingAlbumDetailPage>,
        StreamingDetailStateMixin<StreamingAlbumDetailPage, List<Track>> {
  @override
  Future<List<Track>> loadDetailData(StreamingClient client) =>
      client.getAlbumSongs(widget.id);

  @override
  List<Track>? get detailSongs => detailData;

  @override
  StreamingDetailHeading get detailHeading {
    final meta = ref
        .watch(streamingProvider.select((s) => s.albums))
        .where((a) => a.id == widget.id)
        .firstOrNull;
    final songs = detailSongs;
    return StreamingDetailHeading(
      title: meta?.name ?? '',
      cover: meta?.cover,
      subtitle: [
        if (meta?.artist?.isNotEmpty == true) meta!.artist!,
        if (songs != null)
          context.l10n.streamingAlbumSongs(count: songs.length),
      ].join(' · '),
    );
  }

  @override
  Widget buildDetailBody(
    BuildContext context,
    List<Track> songs, {
    required String? playingId,
    required bool isPlaying,
  }) {
    return detailSongList(
      songs,
      key: PageStorageKey('page.streaming.album.${widget.id}'),
      playingId: playingId,
      isPlaying: isPlaying,
    );
  }
}
