// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 歌词响应解析与取词流程的跨平台共享（netease / qqmusic / kugou）。
///
/// 三个源此前各写一份「缓存命中 → 请求 → code 校验 → 选主歌词（逐字优先 /
/// 标准 LRC 优先）→ 翻译与罗马音裁剪 → 组装 [LyricMatchResult] → 写缓存」，
/// 差异只在请求函数、逐字字段名与日志前缀。这里把公共骨架收成：
///
/// - [parseLyricPayload]：响应体 → 归一载荷（纯函数；非 200 记日志并放弃）；
/// - [fetchLyricOnce]：缓存 → 请求 → 选主歌词 → 组装 → 写缓存；
/// - [lyricCandidatesFromSongs]：搜索响应 → 归一候选（纯函数）；
/// - [trimmedLyricText] / [lyricMatchLogger]：可选文本裁剪与匹配日志。
///
/// 各源专有格式仍在各自文件：QRC 解密（`apis/qqmusic/core/qrc.dart`）、
/// KRC 解密与解码（`apis/kugou/core/krc.dart`）、netease 新版 YRC
/// 归一化（`netease.dart` 的 `convertNeteaseNewYrc`）。
library;

import '../logger.dart';
import '../runtime.dart';
import 'format.dart';
import 'types.dart';

/// 一次歌词请求的归一载荷：逐字 / 标准 LRC 候选 + 可选翻译 / 罗马音 + 附加字段。
///
/// - `rich`：逐字（富）主歌词候选；`plain`：标准 LRC 主歌词候选；
/// - `translation` / `romaji`：已裁剪正文（空为 null）；
/// - `romajiFormat`：罗马音格式；null = 跟随主歌词格式；
/// - `extra`：平台附加字段（随结果写进缓存）。
typedef LyricPayload = ({
  LyricFormatCandidate rich,
  LyricFormatCandidate plain,
  String? translation,
  String? romaji,
  String? romajiFormat,
  Map<String, dynamic>? extra,
});

/// 非空裁剪：null / 空串 / 纯空白 → null，其余去掉首尾空白。
///
/// 对齐各平台原写法 `body['trans']?.toString().trim()` + 空串判定。
String? trimmedLyricText(Object? raw) {
  final text = raw?.toString().trim();
  return (text == null || text.isEmpty) ? null : text;
}

/// 响应体 → [LyricPayload]（纯函数）。
///
/// [richKey] 为该源的逐字正文键（`krc` / `qrc`），[richFormat] 为对应格式
/// 标签；标准 LRC 固定取 `lrc` 键（三端同键）。非 Map 或 `code != 200` 时
/// 按 [logScope] 记一条 warn 并返回 null——日志文案与各平台历史实现一致。
LyricPayload? parseLyricPayload(
  Object? body, {
  required String logScope,
  required String richKey,
  required String richFormat,
  String? romajiFormat,
  Map<String, dynamic>? extra,
}) {
  if (body is! Map) return null;
  if (body['code'] != 200) {
    coreLog.warn(
      '$logScope code=${body['code']}: ${body['message'] ?? 'no message'}',
    );
    return null;
  }
  return (
    rich: LyricFormatCandidate(
      content: body[richKey]?.toString(),
      format: richFormat,
      wordByWord: true,
    ),
    plain: LyricFormatCandidate(
      content: body['lrc']?.toString(),
      format: 'lrc',
    ),
    translation: trimmedLyricText(body['trans']),
    romaji: trimmedLyricText(body['roma']),
    romajiFormat: romajiFormat,
    extra: extra,
  );
}

/// 单条歌词请求的共享流程。
///
/// 缓存命中直接返回；否则 `request` 取回归一载荷 → [pickLyricFormat] 选主
/// 歌词 → 组装 [LyricMatchResult] → 写回缓存。`request` 返回 null 表示该源
/// 无可用歌词（非 200 / 结构不符）。异常统一按 [logScope] 记 warn 后返回
/// null；[logScope] 同时传给 `request`，供其转交 [parseLyricPayload]。
Future<LyricMatchResult?> fetchLyricOnce({
  required String platform,
  required String id,
  required bool preferRich,
  required String logScope,
  required Future<LyricPayload?> Function(String logScope) request,
}) async {
  final cachePlatform = lyricCachePlatform(platform, preferRich: preferRich);
  final cached = getRuntime().lyricCache.get(cachePlatform, id);
  if (cached != null) return LyricMatchResult.fromJson(cached);

  try {
    final payload = await request(logScope);
    if (payload == null) return null;
    final main = pickLyricFormat([
      payload.rich,
      payload.plain,
    ], preferRich: preferRich);
    if (main == null) return null;

    final result = LyricMatchResult(
      platform: platform,
      format: main.format,
      content: main.content,
      // 翻译 / 罗马音统一按 LRC 展示；只有翻译存在时才带格式标签。
      translation: payload.translation,
      translationFormat: payload.translation == null ? null : 'lrc',
      romaji: payload.romaji,
      romajiFormat: payload.romaji == null
          ? null
          : (payload.romajiFormat ?? main.format),
      extra: payload.extra,
    );
    getRuntime().lyricCache.set(cachePlatform, id, result.toJson());
    return result;
  } catch (err) {
    coreLog.warn('$logScope failed: $err');
    return null;
  }
}

/// 搜索响应 → 归一候选（纯函数）。
///
/// 三端 `songs` 数组同构（`name` / `artist` / `album` / `duration`）；
/// [extraOf] 生成平台主键附加字段（kugou 的 hash、QM 的 id/mid、netease 的
/// id），[artistOf] / [albumOf] 覆盖默认取值（netease 的歌手是数组、专辑是
/// 对象）。`songs` 不是 List 时与历史实现一样抛出类型错误（由调用方
/// try/catch 记日志）。
///
/// [into] 用于「解析中途抛错时保留已解析候选」的历史行为：调用方在 try 外
/// 持有列表，异常分支直接返回该列表即可（默认新建列表，保持纯函数语义）。
List<LyricCandidate<Map<String, String>>> lyricCandidatesFromSongs(
  Object? songs, {
  required Map<String, String> Function(Map<String, dynamic> song) extraOf,
  String Function(Map<String, dynamic> song)? artistOf,
  String? Function(Map<String, dynamic> song)? albumOf,
  List<LyricCandidate<Map<String, String>>>? into,
}) {
  final list = (songs as List?) ?? const [];
  final candidates = into ?? <LyricCandidate<Map<String, String>>>[];
  for (final item in list) {
    final song = (item as Map).cast<String, dynamic>();
    candidates.add(
      LyricCandidate<Map<String, String>>(
        name: song['name']?.toString() ?? '',
        artist: artistOf != null
            ? artistOf(song)
            : (song['artist']?.toString() ?? ''),
        album: albumOf != null ? albumOf(song) : song['album']?.toString(),
        duration: (song['duration'] as num?)?.toInt(),
        extra: extraOf(song),
      ),
    );
  }
  return candidates;
}

/// 搜索响应体的 `songs` 归一：`code == 200` 时取 `songs`，否则 null（视为空）。
///
/// 供 [searchLyricCandidates] 的 `songsRequest` 使用，统一 kg / QM 的
/// `body is Map && body['code'] == 200` 判定（netease 走 `res.status`，自行判定）。
Object? lyricSongsOf(Object? body) =>
    body is Map && body['code'] == 200 ? body['songs'] : null;

/// 搜索 → 归一候选的共享骨架（含异常处理与「部分候选」语义）。
///
/// [songsRequest] 负责发请求与平台级 code 校验：返回 `songs` 数组，非 200 /
/// 结构不符返回 null（视为空）。异常统一按 `[lyric:<platform>] search(...)`
/// 记 warn，并返回**已解析的部分候选**（与各平台历史实现一致）。
Future<List<LyricCandidate<Map<String, String>>>> searchLyricCandidates({
  required String platform,
  required String keyword,
  required Future<Object?> Function() songsRequest,
  required Map<String, String> Function(Map<String, dynamic> song) extraOf,
  String Function(Map<String, dynamic> song)? artistOf,
  String? Function(Map<String, dynamic> song)? albumOf,
}) async {
  final candidates = <LyricCandidate<Map<String, String>>>[];
  try {
    final songs = await songsRequest();
    if (songs != null) {
      lyricCandidatesFromSongs(
        songs,
        into: candidates,
        extraOf: extraOf,
        artistOf: artistOf,
        albumOf: albumOf,
      );
    }
  } catch (err) {
    coreLog.warn('[lyric:$platform] search("$keyword") failed: $err');
  }
  return candidates;
}

/// 模糊匹配日志：`[lyric:<platform>] fuzzy "<keyword>" → N hits, best=...`
void Function(String keyword, int hits, String? best) lyricMatchLogger(
  String platform,
) =>
    (keyword, hits, best) => coreLog.info(
      '[lyric:$platform] fuzzy "$keyword" → $hits hits, best=${best ?? 'none'}',
    );
