// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 单曲详情（对齐 song_info.ts）
library;

import '../core/request.dart';
import '../core/song_map.dart';
import '../core/types.dart';

QmModule qmSongInfo = (params) async {
  final mid = params['mid'];
  final data = await qmRequest<Map<String, dynamic>>(
    'music.pf_song_detail_svr',
    'get_song_detail_yqq',
    {'song_type': 0, 'song_mid': mid},
  );

  final track = data['track_info'];
  if (track is! Map) return {'code': 404, 'message': 'song not found'};

  // 详情只输出基础字段，另附原始 `file`（音质档位由上层自行判断）。
  return {
    'code': 200,
    'song': <String, dynamic>{
      ...qmMapSong(track, config: QmSongMapConfig.brief),
      'file': track['file'],
    },
  };
};
