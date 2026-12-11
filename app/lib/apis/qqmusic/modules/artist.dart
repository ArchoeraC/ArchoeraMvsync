// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// QM 歌手详情、热门歌曲与专辑（对齐 artist.ts）。
library;

import '../core/params.dart';
import '../core/request.dart';
import '../core/song_map.dart';
import '../core/types.dart';

/// 歌手 `songInfo` 可能只有 `name`（无 `title`），补一层兜底。
const _songConfig = QmSongMapConfig(nameKeys: ['title', 'name']);

QmModule qmArtist = (params) async {
  final mid = params.text('mid');
  if (mid.isEmpty) return qmMissingParam('mid required');
  final offset = params.number('offset');
  final limit = params.number('limit', 50);
  final includeAlbums = params['includeAlbums'] != false;

  final songsFuture = qmRequest<Map<String, dynamic>>(
    'musichall.song_list_server',
    'GetSingerSongList',
    {'singerMid': mid, 'order': 1, 'begin': offset, 'num': limit},
    session: false,
  );
  final albumsFuture = includeAlbums
      ? qmRequest<Map<String, dynamic>>(
          'music.web_singer_info_svr',
          'get_singer_album',
          {
            'singermid': mid,
            'order': 'time',
            'begin': 0,
            'num': 200,
            'exstatus': 1,
          },
          session: false,
        )
      : Future.value(<String, dynamic>{'list': const [], 'total': 0});

  final results = await Future.wait([songsFuture, albumsFuture]);
  final songsData = results[0];
  final albumsData = results[1];

  // 歌手热门歌曲与专辑列表同构于专辑接口的 `songList`。
  final songs = qmSongsFromSongList(songsData['songList'], config: _songConfig);

  final albumList = (albumsData['list'] as List?) ?? const [];
  final albums = albumList
      .whereType<Map>()
      .map(
        (a) => <String, dynamic>{
          'id': a['album_mid'] ?? '',
          'name': a['album_name'] ?? '',
          'artist': a['singer_name'] ?? '',
          'trackCount': _nestedCount(a),
          'publishTime': a['pub_time'],
        },
      )
      .toList();

  final totalNum = songsData['totalNum'];
  final albumTotal = albumsData['total'];
  return {
    'code': 200,
    'artist': {
      'mid': songsData['singerMid'] ?? mid,
      'name': albums.isNotEmpty ? albums.first['artist'] ?? '' : '',
      'songCount': totalNum is num ? totalNum.toInt() : songs.length,
      'albumCount': albumTotal is num ? albumTotal.toInt() : albums.length,
    },
    'songs': songs,
    'albums': albums,
  };
};

int _nestedCount(Map a) {
  final latest = a['latest_song'];
  if (latest is Map) {
    final count = latest['song_count'];
    if (count is num) return count.toInt();
  }
  return 0;
}
