// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../playlist_detail_page.dart';

/// 歌单页声明：拉歌曲 + 头部元信息 + 歌曲列表主体。
mixin _PlaylistDetailView
    on
        ConsumerState<StreamingPlaylistDetailPage>,
        StreamingDetailStateMixin<StreamingPlaylistDetailPage, List<Track>> {
  @override
  Future<List<Track>> loadDetailData(StreamingClient client) =>
      client.getPlaylistSongs(widget.id);

  @override
  List<Track>? get detailSongs => detailData;

  @override
  StreamingDetailHeading get detailHeading {
    final meta = ref
        .watch(streamingProvider.select((s) => s.playlists))
        .where((p) => p.id == widget.id)
        .firstOrNull;
    final songs = detailSongs;
    return StreamingDetailHeading(
      title: meta?.name ?? '',
      cover: meta?.cover,
      subtitle: [
        if (meta?.owner?.isNotEmpty == true) meta!.owner!,
        if (songs != null)
          context.l10n.streamingPlaylistSongs(count: songs.length),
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
      key: PageStorageKey('page.streaming.playlist.${widget.id}'),
      playingId: playingId,
      isPlaying: isPlaying,
    );
  }
}
