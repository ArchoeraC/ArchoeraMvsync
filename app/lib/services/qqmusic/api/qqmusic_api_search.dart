// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../qqmusic_api.dart';

/// 搜索（对齐 Search.vue 四分类）。
mixin _QqSearchMixin on _QqMusicApiBase {
  /// 搜索单曲（桌面签名协议，`musics.fcg` + `zzcSign`）。
  ///
  /// `comm.ct=19` 下发完整音质字段（`size_hires`/`size_new`/`size_dolby`/
  /// `size_dts`/`hires_*`），归一为 [Track]。
  Future<SearchResult<Track>> searchSongs(
    String keyword, {
    int page = 1,
    int limit = 30,
  }) async {
    if (keyword.trim().isEmpty) {
      return const SearchResult(items: [], total: 0, hasMore: false);
    }
    return _guard(() async {
      final body = await qmCall('search', {
        'keywords': keyword,
        'page': page,
        'limit': limit,
        'type': 0,
      });
      final songs = _extractList(body, 'songs');
      final items = songs.map(_toTrack).toList();
      final total = _extractTotal(body);
      return SearchResult(
        items: items,
        total: total,
        hasMore: page * limit < total,
      );
    });
  }

  /// 搜索专辑（桌面签名协议，type=2）。
  Future<SearchResult<CoverItem>> searchAlbums(
    String keyword, {
    int page = 1,
    int limit = 30,
  }) async {
    return _guard(() async {
      final body = await qmCall('search', {
        'keywords': keyword,
        'page': page,
        'limit': limit,
        'type': 2,
      });
      final raw = _extractList(body, 'albums');
      final total = _extractTotal(body);
      return SearchResult<CoverItem>(
        items: raw.map(_coverFromQq).toList(),
        total: total,
        hasMore: page * limit < total,
      );
    });
  }

  /// 搜索歌手（桌面签名协议，type=1）。
  ///
  /// 歌手单页上限较严（`num_per_page>40` 服务端返回空，见 search.dart），
  /// 这里同步收敛请求量，避免收到服务端空页。
  Future<SearchResult<CoverItem>> searchArtists(
    String keyword, {
    int page = 1,
    int limit = 30,
  }) async {
    final requestLimit = limit.clamp(1, 30);
    return _guard(() async {
      final body = await qmCall('search', {
        'keywords': keyword,
        'page': page,
        'limit': requestLimit,
        'type': 1,
      });
      final raw = _extractList(body, 'artists');
      final total = _extractTotal(body);
      return SearchResult<CoverItem>(
        items: raw
            .map(
              (a) => CoverItem(
                id: a['id']?.toString() ?? '',
                title: a['name']?.toString() ?? '',
                cover: a['cover']?.toString(),
                subtitle: a['songCount'] != null && a['albumCount'] != null
                    ? currentL10n().kwArtistSubtitleWithAlbums(
                        songs: currentL10n().commonTrackCount(
                          count: (a['songCount'] as num?)?.toInt() ?? 0,
                        ),
                        albums: currentL10n().streamingArtistAlbums(
                          count: (a['albumCount'] as num?)?.toInt() ?? 0,
                        ),
                      )
                    : '',
                trackCount: (a['songCount'] as num?)?.toInt() ?? 0,
                source: 'qqmusic',
              ),
            )
            .toList(),
        total: total,
        hasMore: (page - 1) * requestLimit + raw.length < total,
      );
    });
  }

  /// 搜索歌单（桌面签名协议，type=3）。
  Future<SearchResult<CoverItem>> searchPlaylists(
    String keyword, {
    int page = 1,
    int limit = 30,
  }) async {
    return _guard(() async {
      final body = await qmCall('search', {
        'keywords': keyword,
        'page': page,
        'limit': limit,
        'type': 3,
      });
      final raw = _extractList(body, 'playlists');
      final total = _extractTotal(body);
      return SearchResult<CoverItem>(
        items: raw
            .map(
              (p) => CoverItem(
                id: p['id']?.toString() ?? '',
                title: p['name']?.toString() ?? '',
                cover: p['cover']?.toString(),
                subtitle: p['creator']?.toString() ?? '',
                trackCount: (p['trackCount'] as num?)?.toInt() ?? 0,
                source: 'qqmusic',
              ),
            )
            .toList(),
        total: total,
        hasMore: page * limit < total,
      );
    });
  }
}

/// QM 搜索条目 → [CoverItem]（专辑）。
CoverItem _coverFromQq(Map<String, dynamic> a) => CoverItem(
  id: a['id']?.toString() ?? '',
  title: a['name']?.toString() ?? '',
  cover: a['cover']?.toString(),
  subtitle: a['artist']?.toString() ?? '',
  trackCount: (a['trackCount'] as num?)?.toInt() ?? 0,
  source: 'qqmusic',
);
