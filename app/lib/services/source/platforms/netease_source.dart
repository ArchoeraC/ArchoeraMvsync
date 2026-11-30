// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../source_platform.dart';

// ── NT ─────────────────────────────────────────────────────────────────

class _NeteaseSource extends SourcePlatform {
  @override
  String get source => 'netease';

  @override
  bool get songCacheable => true;

  @override
  String get songCacheReferer => 'https://music.163.com/';

  /// NT `song_url` 返回的是带时效签名的 CDN 直链：暂停/挂起较久后再 seek 或
  /// 恢复，引擎可能报传输失败。这里允许运行期重新解析并从原进度续播。
  @override
  bool get urlExpiryRecoverable => true;

  @override
  Future<List<Track>> fallbackCandidates(dynamic ref, Track t) async {
    final keyword = [
      t.title,
      if (t.artistNames.trim().isNotEmpty) t.artistNames.trim(),
    ].join(' ');
    return (await sourcePlatform(
      'kugou',
    ).searchSongs(ref, keyword, append: false, loaded: 0, limit: 20)).items;
  }

  @override
  String label(AppLocalizations l10n) => l10n.platformNetease;

  @override
  String get badgeLabel => '云';

  @override
  Color get badgeColor => const Color(0xFFC20C0C);

  @override
  bool get downloadable => true;

  @override
  bool get downloadRequiresLogin => true;

  @override
  bool get trackMenuLikeComment => true;

  @override
  bool get trackMenuArtistDownload => true;

  @override
  ProviderListenable<Object?>? get authSignal =>
      neteaseAuthProvider.select<Object?>((a) => a?.userId);

  @override
  bool loggedIn(dynamic ref) => ref.read(neteaseAuthProvider) != null;

  @override
  Future<void> login(BuildContext context) => showNeteaseLoginDialog(context);

  @override
  CollectionPlatform? get collections => collectionPlatform(source);

  @override
  CommentPlatform? get comments => commentPlatformFor(source);

  @override
  List<LyricSource> lyricSources(dynamic ref) => const [NeteaseLyricSource()];

  @override
  bool get supportsTtml => true;

  @override
  String get ttmlPath => 'ncm-lyrics';

  @override
  Future<SearchResult<Track>> searchSongs(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) => ref
      .read(neteaseApiProvider)
      .searchSongs(query, offset: append ? loaded : 0, limit: limit);

  @override
  Future<SearchResult<CoverItem>> searchAlbums(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) => ref
      .read(neteaseApiProvider)
      .searchAlbums(query, offset: append ? loaded : 0, limit: limit);

  @override
  Future<SearchResult<CoverItem>> searchArtists(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) => ref
      .read(neteaseApiProvider)
      .searchArtists(query, offset: append ? loaded : 0, limit: limit);

  @override
  Future<SearchResult<CoverItem>> searchPlaylists(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) => ref
      .read(neteaseApiProvider)
      .searchPlaylists(query, offset: append ? loaded : 0, limit: limit);

  @override
  Future<String?> resolvePlayUrl(
    dynamic ref,
    Track track, {
    required String quality,
    String? streamingQuality,
    void Function(String message)? log,
  }) => ref.read(neteaseApiProvider).resolvePlayUrl(track.id, quality: quality);

  @override
  void openCover(
    BuildContext context,
    dynamic ref,
    SourceSearchKind kind,
    CoverItem item,
  ) {
    switch (kind) {
      case SourceSearchKind.album:
        showNeteaseAlbumDialog(context, item);
      case SourceSearchKind.artist:
        showNeteaseArtistDialog(context, item);
      default:
        showPlaylistDetailDialog(context, item);
    }
  }

  @override
  Future<({Track track, String? url})?> resolveSuggestSong(
    dynamic ref,
    SuggestSongItem song,
  ) async {
    final NeteaseApi api = ref.read(neteaseApiProvider);
    // 建议条目只有标题/歌手（无封面）：先取详情补封面，失败回退轻量构造。
    Track? detail;
    try {
      final list = await api.songsDetailByIds([song.id]);
      if (list.isNotEmpty) detail = list.first;
    } catch (_) {
      // 详情失败不影响播放
    }
    final track =
        detail ??
        Track(
          id: song.id,
          title: song.name,
          artists: song.artist == null
              ? const <TrackArtist>[]
              : song.artist!
                    .split(' / ')
                    .map((n) => TrackArtist(name: n))
                    .toList(),
          album: song.album == null ? null : TrackAlbum(name: song.album!),
        );
    final url = await api.resolvePlayUrl(song.id);
    return (track: track, url: url);
  }
}
