// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kuwo_api.dart';

/// 搜索 / 详情 / 榜单（归一为 NT 侧 [Track] / [CoverItem]）。
mixin _KuwoSearchMixin on _KuwoApiBase {
  /// 单曲搜索（`search.kuwo.cn/r.s?ft=music`，页号 0 起）。
  Future<SearchResult<Track>> searchSongs(
    String keyword, {
    int page = 0,
    int limit = 30,
  }) async {
    if (keyword.trim().isEmpty) {
      return const SearchResult(items: [], total: 0, hasMore: false);
    }
    _guardPage(page);
    final result = await kwSearchSongs(
      keyword,
      page: page,
      limit: limit.clamp(1, 100),
    );
    return SearchResult(
      items: result.items.map(kuwoSongToTrack).toList(),
      total: result.total,
      hasMore: result.hasMore,
    );
  }

  /// 专辑搜索。
  Future<SearchResult<CoverItem>> searchAlbums(
    String keyword, {
    int page = 0,
    int limit = 30,
  }) async {
    _guardPage(page);
    final result = await kwSearchAlbums(
      keyword,
      page: page,
      limit: limit.clamp(1, 100),
    );
    return SearchResult(
      items: result.items.map(_coverFromAlbum).toList(),
      total: result.total,
      hasMore: result.hasMore,
    );
  }

  /// 歌手搜索。
  Future<SearchResult<CoverItem>> searchArtists(
    String keyword, {
    int page = 0,
    int limit = 30,
  }) async {
    _guardPage(page);
    final result = await kwSearchArtists(
      keyword,
      page: page,
      limit: limit.clamp(1, 100),
    );
    return SearchResult(
      items: result.items.map(_coverFromArtist).toList(),
      total: result.total,
      hasMore: result.hasMore,
    );
  }

  /// 歌单搜索。
  Future<SearchResult<CoverItem>> searchPlaylists(
    String keyword, {
    int page = 0,
    int limit = 30,
  }) async {
    _guardPage(page);
    final result = await kwSearchPlaylists(
      keyword,
      page: page,
      limit: limit.clamp(1, 100),
    );
    return SearchResult(
      items: result.items.map(_coverFromPlaylist).toList(),
      total: result.total,
      hasMore: result.hasMore,
    );
  }

  /// 专辑曲目（分页；[page] 0 起）。
  Future<({CoverItem? meta, List<Track> tracks})> albumTracks(
    String albumId, {
    int page = 0,
    int limit = 100,
  }) async {
    final detail = await kwAlbumDetail(albumId, page: page, limit: limit);
    return (
      meta: detail.meta == null ? null : _coverFromAlbum(detail.meta!),
      tracks: detail.songs.map(kuwoSongToTrack).toList(),
    );
  }

  /// 歌手资料。
  Future<CoverItem?> artistInfo(String artistId) async {
    final info = await kwArtistInfo(artistId);
    return info == null ? null : _coverFromArtist(info);
  }

  /// 歌手曲目（页号 0 起）。
  Future<SearchResult<Track>> artistSongs(
    String artistId, {
    int page = 0,
    int limit = 100,
  }) async {
    _guardPage(page);
    final result = await kwArtistSongs(artistId, page: page, limit: limit);
    return SearchResult(
      items: result.items.map(kuwoSongToTrack).toList(),
      total: result.total,
      hasMore: result.hasMore,
    );
  }

  /// 歌单详情（元信息 + 曲目；[page] 0 起）。
  Future<({CoverItem meta, List<Track> tracks})> playlistDetail(
    String playlistId, {
    int page = 0,
    int limit = 100,
  }) async {
    final detail = await kwPlaylistDetail(
      playlistId,
      page: page,
      limit: limit,
    );
    return (
      meta: CoverItem(
        id: detail.id,
        title: detail.name,
        cover: detail.cover,
        subtitle: detail.creator,
        trackCount: detail.trackCount,
        source: kwSourceId,
      ),
      tracks: detail.songs.map(kuwoSongToTrack).toList(),
    );
  }

  /// 榜单目录（官网榜单页 SSR 数据）。
  Future<List<CoverItem>> ranks() async {
    final list = await kwRankList();
    return [
      for (final rank in list)
        CoverItem(
          id: rank.id,
          title: rank.name,
          cover: rank.cover,
          subtitle: rank.group,
          source: kwSourceId,
        ),
    ];
  }

  /// 榜单曲目（页号 0 起）。
  Future<SearchResult<Track>> rankTracks(
    String rankId, {
    int page = 0,
    int limit = 100,
  }) async {
    _guardPage(page);
    final result = await kwRankSongs(rankId, page: page, limit: limit);
    return SearchResult(
      items: result.items.map(kuwoSongToTrack).toList(),
      total: result.total,
      hasMore: result.hasMore,
    );
  }

  /// 热歌榜前 [limit] 首（首页 / 发现页用）。
  Future<List<Track>> hotSongs({int limit = 100}) async {
    final songs = await kwHotSongs(limit: limit);
    return songs.map(kuwoSongToTrack).toList();
  }

  /// 收藏的歌单（`pl.svc?op=getlikeinfo`，需登录）。
  ///
  /// 返回 `error` 非空表示失败（`USER_INVALID` = sid 失效，需重新登录）；
  /// 未登录时直接返回 `USER_INVALID`，不发请求。
  Future<KwLikedPlaylists> likedPlaylists() async {
    if (!kwLoggedIn) {
      return const KwLikedPlaylists(
        items: [],
        total: 0,
        error: 'USER_INVALID',
      );
    }
    return kwLikedPlaylists();
  }

  /// 收藏的歌单 → 封面卡片。
  Future<({List<CoverItem> items, String error})> likedPlaylistCovers() async {
    final result = await likedPlaylists();
    return (
      items: [
        for (final playlist in result.items)
          CoverItem(
            id: playlist.id,
            title: playlist.name,
            cover: playlist.cover,
            subtitle: playlist.creator,
            trackCount: playlist.trackCount,
            source: kwSourceId,
          ),
      ],
      error: result.error,
    );
  }

  /// 搜索建议（取单曲命中名去重）。
  Future<List<String>> suggest(String keyword, {int limit = 10}) =>
      kwSearchSuggest(keyword, limit: limit);
}

void _guardPage(int page) {
  if (page < 0) throw ArgumentError.value(page, 'page', '页号从 0 开始');
}

/// 协议层条目 → [Track]（宿主统一模型）。
Track kuwoSongToTrack(KwSong song) {
  final artists = song.artist
      .split('/')
      .map((name) => name.trim())
      .where((name) => name.isNotEmpty)
      .map(
        (name) => TrackArtist(
          name: name,
          id: song.artist.isNotEmpty && !song.artist.contains('/')
              ? (song.artistId.isEmpty || song.artistId == '0'
                    ? null
                    : song.artistId)
              : null,
        ),
      )
      .toList();
  final level = kwLevelFromMInfo(song.mInfo);
  return Track(
    id: song.rid,
    title: song.name,
    artists: artists,
    album: song.album.isEmpty
        ? null
        : TrackAlbum(
            id: song.albumId.isEmpty || song.albumId == '0'
                ? null
                : song.albumId,
            name: song.album,
            cover: song.cover,
          ),
    duration: song.duration * 1000,
    cover: song.cover,
    fee: song.pay ? 1 : 0,
    source: kwSourceId,
    quality: _qualityFromLevel(level),
    kuwo: KuwoTrackInfo.fromSong(song),
  );
}

/// 档位 → [TrackQuality] 占位（KW 不下发采样率 / 位深，只给码率/编码）。
TrackQuality? _qualityFromLevel(String? level) {
  switch (level) {
    case 'hi-res':
      return const TrackQuality(
        codec: 'flac',
        bitRate: 1000000,
        bitsPerSample: 24,
        sampleRate: 96000,
      );
    case 'lossless':
      return const TrackQuality(
        codec: 'flac',
        bitRate: 800000,
        bitsPerSample: 16,
        sampleRate: 44100,
      );
    case 'hq':
      return const TrackQuality(codec: 'mp3', bitRate: 320000);
    case 'sq':
      return const TrackQuality(codec: 'mp3', bitRate: 192000);
    case 'lq':
      return const TrackQuality(codec: 'mp3', bitRate: 128000);
    default:
      return null;
  }
}

CoverItem _coverFromAlbum(KwAlbum album) => CoverItem(
  id: album.id,
  title: album.name,
  cover: album.cover,
  subtitle: album.artist,
  trackCount: album.trackCount,
  source: kwSourceId,
);

CoverItem _coverFromArtist(KwArtist artist) {
  final l10n = currentL10n();
  final songs = l10n.commonTrackCount(count: artist.songCount);
  final subtitle = artist.albumCount > 0
      ? l10n.kwArtistSubtitleWithAlbums(
          songs: songs,
          albums: l10n.streamingArtistAlbums(count: artist.albumCount),
        )
      : songs;
  return CoverItem(
    id: artist.id,
    title: artist.name,
    cover: artist.cover,
    subtitle: subtitle,
    trackCount: artist.songCount,
    source: kwSourceId,
  );
}

CoverItem _coverFromPlaylist(KwPlaylist playlist) => CoverItem(
  id: playlist.id,
  title: playlist.name,
  cover: playlist.cover,
  subtitle: playlist.creator,
  trackCount: playlist.trackCount,
  source: kwSourceId,
);
