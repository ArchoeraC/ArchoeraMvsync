// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 歌词（`newlyric.lrc`）：独立解码路径，不走通用歌词匹配管线。
///
/// 酷我歌词按 rid 直取，接口本身就是「逐字 + 行级」双格式，无需先搜索候选，
/// 因此这里只提供「按 rid 取」与「按歌名+歌手搜索后取」两个入口。
library;

import '../core/config.dart';
import '../core/lyric.dart';
import '../core/request.dart';
import 'search.dart';

/// 按 rid 取歌词；无歌词 / 解码失败返回 null。
Future<KwLyricResult?> kwLyricByRid(
  String rid, {
  bool preferRich = true,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final raw = await kwHttpGetBytes(
    '$kwLyricUrl?${kwNewLyricQuery(rid, lyricx: true)}',
    timeout: timeout,
  );
  var result = kwDecodeLyric(raw, lyricx: true);
  if (result == null || result.isEmpty) {
    // 逐字接口无内容时回退行级接口（部分老曲目只有行级歌词）。
    final plain = await kwHttpGetBytes(
      '$kwLyricUrl?${kwNewLyricQuery(rid, lyricx: false)}',
      timeout: timeout,
    );
    result = kwDecodeLyric(plain, lyricx: false);
  }
  if (result == null || result.isEmpty) return null;
  return preferRich ? result : KwLyricResult(lrc: result.lrc, rich: result.lrc);
}

/// 搜索后取歌词：优先 rid 精确 + 歌名/歌手归一命中，否则取首个结果。
Future<KwLyricResult?> kwLyricByQuery(
  String title, {
  String? artist,
  int? durationMs,
  String? rid,
  bool preferRich = true,
}) async {
  if (rid != null && rid.isNotEmpty) {
    final direct = await kwLyricByRid(rid, preferRich: preferRich);
    if (direct != null) return direct;
  }
  final keyword = [title, if (artist != null && artist.isNotEmpty) artist]
      .join(' ')
      .trim();
  if (keyword.isEmpty) return null;
  final page = await kwSearchSongs(keyword, page: 0, limit: 10);
  if (page.items.isEmpty) return null;
  final targetTitle = _norm(title);
  final targetArtist = _norm(artist);
  KwSong? best;
  for (final song in page.items) {
    if (_norm(song.name) != targetTitle) continue;
    if (targetArtist.isNotEmpty && !_norm(song.artist).contains(targetArtist)) {
      continue;
    }
    best = song;
    break;
  }
  best ??= page.items.first;
  return kwLyricByRid(best.rid, preferRich: preferRich);
}

String _norm(String? text) =>
    (text ?? '').toLowerCase().replaceAll(RegExp(r'[\s\-_()（）\[\]【】]'), '');
