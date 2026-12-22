// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// QQMusic 歌词匹配（对齐 apis/common/lyric/qqmusic.ts）。
///
/// 两个入口：
/// - [qmGetLyricByPlatformId] 按 QQMusic song id 直取（可选 mid 用于 AMLL TTML DB）
/// - [qmGetLyricByQuery] search → pickBestCandidate → 单次请求拿歌词
///
/// 返回只带原生格式文本（qrc / lrc + 翻译 / 罗马音），不做解析，交给渲染端。
library;

import '../../services/netease/track.dart';
import '../qqmusic/api.dart';
import 'match.dart';
import 'parse_common.dart';
import 'ttml.dart';
import 'types.dart';

/// 按 QQMusic 数字 songID 直取歌词
Future<LyricMatchResult?> qmGetLyricByPlatformId(
  String id, {
  String? mid,
  bool preferRich = true,
}) async {
  final midValue = (mid == null || mid.isEmpty) ? null : mid;
  // 立刻预热 TTML 抓取，与本接口的 lyric 调用并行
  // AMLL DB 里 QM 条目 mid / 数字 id 都可能是 key，依次试
  prefetchTTML(
    'qqmusic',
    midValue != null ? [midValue, id] : [id],
    path: 'qq-lyrics',
  );
  final result = await fetchLyricOnce(
    platform: 'qqmusic',
    id: id,
    preferRich: preferRich,
    logScope: '[lyric:qqmusic] getByPlatformId($id)',
    request: (logScope) async {
      final body = await qmCall('lyric', {'id': id});
      return parseLyricPayload(
        body,
        logScope: logScope,
        richKey: 'qrc',
        richFormat: 'qrc',
        // QM 的罗马音格式随主歌词（历史行为），故 romajiFormat 留空。
        extra: {'id': id, 'mid': ?midValue},
      );
    },
  );
  if (result == null) return null;
  if (result.extra?['id'] != null &&
      (midValue == null || result.extra?['mid'] == midValue)) {
    return result;
  }
  return LyricMatchResult(
    platform: result.platform,
    format: result.format,
    content: result.content,
    translation: result.translation,
    translationFormat: result.translationFormat,
    romaji: result.romaji,
    romajiFormat: result.romajiFormat,
    extra: {...?result.extra, 'id': id, 'mid': ?midValue},
  );
}

/// 按 Track 元数据模糊搜索：search → 挑最佳 → 单次请求歌词
Future<LyricMatchResult?> qmGetLyricByQuery(
  Track track, {
  bool preferRich = true,
}) {
  return fetchMatchedLyric(
    platform: 'qqmusic',
    track: track,
    idOf: (extra) => extra['id'] ?? '',
    byId: (id, extra) =>
        qmGetLyricByPlatformId(id, mid: extra['mid'], preferRich: preferRich),
    search: (keyword) => searchLyricCandidates(
      platform: 'qqmusic',
      keyword: keyword,
      songsRequest: () async => lyricSongsOf(
        await qmCall('search', {'keywords': keyword, 'limit': 25}),
      ),
      extraOf: (song) => {'id': '${song['id']}', 'mid': '${song['mid'] ?? ''}'},
    ),
    logMatch: lyricMatchLogger('qqmusic'),
  );
}
