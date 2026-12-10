// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Kugou 歌词匹配（对齐 apis/common/lyric/kugou.ts）。
///
/// 两个入口：
/// - [kgGetLyricByPlatformId] 按 hash 直取（kugou 的主键是 hash，不是数字 id；
///   单 hash 无 name/duration，服务端命中率低，建议走 getByQuery）
/// - [kgGetLyricByQuery] search → pickBestCandidate → 单次请求拿歌词
///
/// 返回只带原生格式文本（krc / lrc + 翻译 / 罗马音），不做解析，交给渲染端。
library;

import '../../services/netease/track.dart';
import '../kugou/api.dart';
import 'match.dart';
import 'parse_common.dart';
import 'types.dart';

/// Kugou lyric 接口强依赖 hash + name + duration 三者：
/// 只有 hash 时服务端 candidates 基本为空，必须把 name/duration 一并传过去。
Future<LyricMatchResult?> _fetchLyric({
  required String hash,
  String? name,
  int? durationMs,
  bool preferRich = true,
}) => fetchLyricOnce(
  platform: 'kugou',
  id: hash,
  preferRich: preferRich,
  logScope: '[lyric:kugou] fetchLyric($hash)',
  request: (logScope) async {
    final body = await kgCall('lyric', {
      'hash': hash,
      'name': name ?? '',
      'duration': durationMs != null ? (durationMs / 1000).round() : 0,
    });
    return parseLyricPayload(
      body,
      logScope: logScope,
      richKey: 'krc',
      richFormat: 'krc',
      // KRC 的翻译 / 罗马音同样是标准 LRC 文本（与主歌词格式无关）。
      romajiFormat: 'lrc',
    );
  },
);

/// 按 Kugou hash 直取（只有 hash 时用；精度受限）
Future<LyricMatchResult?> kgGetLyricByPlatformId(
  String hash, {
  bool preferRich = true,
}) => _fetchLyric(hash: hash, preferRich: preferRich);

/// 按 Track 元数据模糊搜索：search → 挑最佳 → 单次请求歌词
Future<LyricMatchResult?> kgGetLyricByQuery(
  Track track, {
  bool preferRich = true,
}) {
  return fetchMatchedLyric(
    platform: 'kugou',
    track: track,
    idOf: (extra) => extra['hash'] ?? '',
    byId: (hash, extra) => _fetchLyric(
      hash: hash,
      name: _nonEmpty(extra['name']) ?? track.title,
      durationMs: int.tryParse(extra['duration'] ?? '') ?? track.duration,
      preferRich: preferRich,
    ),
    search: (keyword) => searchLyricCandidates(
      platform: 'kugou',
      keyword: keyword,
      songsRequest: () async => lyricSongsOf(
        await kgCall('search', {'keywords': keyword, 'limit': 25}),
      ),
      extraOf: (song) => {
        'hash': song['hash']?.toString() ?? '',
        'name': song['name']?.toString() ?? '',
        'duration': '${song['duration'] ?? ''}',
      },
    ),
    logMatch: lyricMatchLogger('kugou'),
  );
}

String? _nonEmpty(String? s) => (s == null || s.isEmpty) ? null : s;
