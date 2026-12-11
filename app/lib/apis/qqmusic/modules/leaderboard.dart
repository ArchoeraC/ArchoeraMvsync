// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 排行榜（对齐 leaderboard.ts）
library;

import '../core/config.dart';
import '../core/params.dart';
import '../core/request.dart';
import '../core/song_map.dart';
import '../core/types.dart';

/// 榜单只取基础字段（无 `artists` / 音质 / 封面），与历史输出一致。
const _songConfig = QmSongMapConfig.brief;

QmModule qmLeaderboard = (params) async {
  final topid = params['topid'];
  final period = params['period'] ?? '';
  final limit = params.number('limit', 50);
  final offset = params.number('offset');

  final data = await qmRequest<Map<String, dynamic>>(
    'musicToplist.ToplistInfoServer',
    'GetDetail',
    {'topid': topid, 'num': limit, 'offset': offset, 'period': period},
  );

  final list = (data['songInfoList'] as List?) ?? const [];
  final songs = list
      .map((item) {
        final song = (item as Map)['songInfo'];
        if (song is! Map) return null;
        return qmMapSong(song, config: _songConfig);
      })
      .whereType<Map<String, dynamic>>()
      .toList();

  return {
    'code': 200,
    'title': data['title'] ?? '',
    'subTitle': data['titleDetail'] ?? '',
    'updateTime': data['updateTime'] ?? '',
    'cover': qmNormalizeCover(data['headPicUrl']?.toString()),
    'songs': songs,
  };
};
