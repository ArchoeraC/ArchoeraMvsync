// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// QM 专辑歌曲列表（对齐 album.ts）。
library;

import '../core/params.dart';
import '../core/request.dart';
import '../core/song_map.dart';
import '../core/types.dart';

QmModule qmAlbum = (params) async {
  final mid = params.text('mid');
  if (mid.isEmpty) return qmMissingParam('mid required');

  final data = await qmRequest<Map<String, dynamic>>(
    'music.musichallAlbum.AlbumSongList',
    'GetAlbumSongList',
    {'albumMid': mid, 'albumID': 0, 'begin': 0, 'num': 999, 'order': 2},
  );

  // 专辑列表不输出封面字段，且 `album.mid` 缺失时用请求 mid 回填。
  final songs = qmSongsFromSongList(data['songList'], albumMidFallback: mid);
  final total = data['totalNum'];
  return {
    'code': 200,
    'mid': data['albumMid'] ?? mid,
    'total': total is num ? total.toInt() : songs.length,
    'songs': songs,
  };
};
