// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 集中歌词引擎：来源顺序回退 + 统一解码。
///
/// 取代此前散落在 `lyrics_provider` 的平台 `switch`：引擎持有全部
/// [LyricSource]，按「本平台优先 → 用户来源顺序」逐个尝试，命中即解码返回。
/// 本地 / 流媒体等非在线源只用自己的源，不做在线回退。
library;

import '../../../apis/lyric/ttml.dart';
import '../../../apis/lyric/types.dart';
import '../../../apis/lyric/utils.dart';
import '../../../apis/runtime.dart';
import '../../netease/track.dart';
import '../../source/source_platform.dart';
import '../lyric_line.dart';
import '../lyric_roles.dart';
import '../ttml_parser.dart';
import 'lyric_decoder.dart';
import 'lyric_source.dart';

/// TTML 覆盖等待预算：超时先用平台歌词，抓取在后台继续（成功即写缓存）。
const int kTtmlOverlayBudgetMs = 4000;

/// 对唱声部元数据（TTML `ttm:agent`）等待预算：带说话人标记的平台歌词才抓，
/// 超时先按平台歌词展示（不阻塞播放），抓取继续写缓存。
const int kTtmlRoleBudgetMs = 4000;

class LyricsEngine {
  LyricsEngine(List<LyricSource> sources)
    : _byId = {for (final s in sources) s.id: s};

  final Map<String, LyricSource> _byId;

  /// 按「本平台优先 → 用户来源顺序」排出候选来源。
  ///
  /// 非在线源（local / streaming）只返回自身；没有专属歌词源的在线平台
  /// （如 B 站视频）按用户来源顺序用其它平台补全；未知来源同样如此。
  List<LyricSource> orderedSources(
    String trackSource,
    List<String> sourceOrder,
  ) {
    final own = _byId[trackSource];
    if (own != null && !own.online) return [own];
    final ids = sourceOrder.isEmpty ? _byId.keys : sourceOrder;
    final out = <LyricSource>[?own];
    for (final id in ids) {
      if (id == trackSource) continue;
      final source = _byId[id];
      if (source != null && source.online) out.add(source);
    }
    return out;
  }

  /// 解析当前曲目的歌词组；全部来源无结果时返回空列表。
  ///
  /// [enableTtmlOverlay] 为真时优先返回 AMLL DB TTML 覆盖（对齐 AMLL 把
  /// `ttml` 排在格式优先级首位）；TTML 抓取与平台歌词请求**并行**发起
  /// （平台源的 prefetch 会复用同一 inflight Future），并在
  /// [kTtmlOverlayBudgetMs] 内等待——超时先用平台歌词，抓取在后台继续。
  Future<List<LyricGroup>> resolve(
    Track track, {
    String? trackId,
    required List<String> sourceOrder,
    required bool preferRich,
    bool enableTtmlOverlay = false,
    String preferredLang = 'zh-CN',
  }) async {
    final overlay = enableTtmlOverlay ? _fetchTtmlText(track, trackId) : null;

    var platform = const <LyricGroup>[];
    for (final source in orderedSources(track.source, sourceOrder)) {
      LyricMatchResult? match;
      try {
        match = await source.fetch(
          LyricRequest(track: track, trackId: trackId, preferRich: preferRich),
        );
      } catch (_) {
        // 单来源失败不阻塞回退（与旧逐平台实现一致）。
        continue;
      }
      if (match == null) continue;
      final groups = decodeLyricGroups(
        match,
        plainTextFallback: source.plainTextFallback,
      );
      if (groups.isNotEmpty) {
        platform = groups;
        break;
      }
    }

    if (overlay != null) {
      String? ttml;
      try {
        ttml = await overlay.timeout(
          const Duration(milliseconds: kTtmlOverlayBudgetMs),
          onTimeout: () => null,
        );
      } catch (_) {
        ttml = null;
      }
      if (ttml != null && ttml.trim().isNotEmpty) {
        final groups = parseTtmlLyrics(ttml, preferredLang: preferredLang);
        if (groups.isNotEmpty) return groups;
      }
    }
    // 平台歌词带独立 `说话人：` 行时，用 TTML `ttm:agent` 的真实声部做
    // 行对齐校准（不按名字猜），再回填平台歌词的 isDuet。
    if (platform.isNotEmpty && hasSpeakerMarkers(platform)) {
      var roleLines = const <LyricGroup>[];
      try {
        final roleFuture = _fetchRoleTtmlDocument(
          track,
          trackId,
          sourceOrder,
          preferredLang,
        );
        final roleDoc = await roleFuture.timeout(
          const Duration(milliseconds: kTtmlRoleBudgetMs),
          onTimeout: () => null,
        );
        roleLines = roleDoc?.groups ?? const <LyricGroup>[];
      } catch (_) {
        // 声部元数据失败保持平台歌词默认布局，不阻塞歌词展示。
      }
      return applyDuetRoles(platform, roleLines);
    }
    return platform;
  }

  /// 取对唱声部校准用的 TTML 文档（不覆盖平台歌词，缓存与 overlay 共用）。
  ///
  /// 先试当前平台直取；不支持 / 未命中 / 元数据校验不通过时按来源顺序借
  /// QQ / NetEase 的歌词匹配拿到跨源 id，再查 AMLL DB（`qq-lyrics/<mid>` /
  /// `ncm-lyrics/<id>`）。命中后按 `amll:meta` 的 `musicName` / `artists`
  /// 与曲目元数据做保守校验，拒绝搜错版本造成的错位声部；并把元数据里的
  /// 跨平台 id（`ncmMusicId` / `qqMusicId`）回写同一份 TTML 缓存，便于后续
  /// 直取命中。
  Future<TtmlDocument?> _fetchRoleTtmlDocument(
    Track track,
    String? trackId,
    List<String> sourceOrder,
    String preferredLang,
  ) async {
    final ownSp = sourcePlatform(track.source);
    if (ownSp.supportsTtml) {
      final ids = ownSp.ttmlCandidateIds(track, trackId);
      if (ids.isNotEmpty) {
        try {
          final doc = await _fetchVerifiedRoleDoc(
            track,
            track.source,
            ids,
            ownSp.ttmlPath,
            preferredLang,
          );
          if (doc != null) return doc;
        } catch (_) {}
      }
    }
    for (final source in orderedSources(track.source, sourceOrder)) {
      if (source.id != 'qqmusic' && source.id != 'netease') continue;
      final sp = sourcePlatform(source.id);
      if (!sp.supportsTtml) continue;
      if (track.source == source.id && ownSp.supportsTtml) continue;
      try {
        final match = await source.fetch(
          LyricRequest(track: track, preferRich: false),
        );
        if (match == null) continue;
        final ids = <String>[];
        void add(Object? v) {
          final s = v?.toString().trim() ?? '';
          if (s.isNotEmpty && !ids.contains(s)) ids.add(s);
        }

        if (source.id == 'qqmusic') {
          add(match.extra?['mid']);
          add(match.extra?['id']);
        } else {
          add(match.extra?['id']);
        }
        if (ids.isEmpty) continue;
        final doc = await _fetchVerifiedRoleDoc(
          track,
          source.id,
          ids,
          sp.ttmlPath,
          preferredLang,
        );
        if (doc != null) return doc;
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  /// 抓取 + 解析 + `amll:meta` 校验 + 跨平台缓存别名。
  Future<TtmlDocument?> _fetchVerifiedRoleDoc(
    Track track,
    String platform,
    List<String> ids,
    String path,
    String preferredLang,
  ) async {
    final text = await fetchTTMLRoles(platform, ids, path: path);
    if (text == null || text.trim().isEmpty) return null;
    final doc = parseTtmlDocument(text, preferredLang: preferredLang);
    if (doc.groups.isEmpty) return null;
    if (!_ttmlMatchesTrack(doc, track)) return null;
    _cacheTtmlAliases(doc, text);
    return doc;
  }

  void _cacheTtmlAliases(TtmlDocument doc, String text) {
    final cache = getRuntime().lyricTtmlCache;
    final ncm = doc.metaValue('ncmMusicId');
    if (ncm != null) cache.set('netease', ncm, text);
    final qq = doc.metaValue('qqMusicId');
    if (qq != null) cache.set('qqmusic', qq, text);
  }

  /// 发起 AMLL DB TTML 抓取；平台不支持 / 无候选 id 时返回 null（不请求）。
  ///
  /// 候选 id 与平台歌词预热保持一致：netease → 数字 id；qqmusic → mid（若有）
  /// 再回落数字 id（AMLL DB 里两种 key 都可能存在）。
  Future<String?>? _fetchTtmlText(Track track, String? trackId) {
    final platform = track.source;
    final sp = sourcePlatform(platform);
    if (!sp.supportsTtml) return null;
    final ids = sp.ttmlCandidateIds(track, trackId);
    if (ids.isEmpty) return null;
    try {
      return fetchTTMLOverlay(platform, ids, path: sp.ttmlPath);
    } catch (_) {
      return null;
    }
  }
}

/// 用 TTML `amll:meta` 做保守的曲目身份校验。
///
/// 元数据缺失时放行（旧 TTML / 非 AMLL 来源）；同时有歌名与歌手时只要
/// 任一维度相符即放行（避免版本后缀 / 翻唱标题差异误杀），两者都不符才
/// 判定为搜错版本。只有单维度元数据时按该维度校验。
bool _ttmlMatchesTrack(TtmlDocument doc, Track track) {
  final metaTitle = doc.metaValue('musicName');
  final metaArtists = [
    for (final a in doc.meta['artists'] ?? const <String>[])
      if (normalize(a).isNotEmpty) normalize(a),
  ];
  final trackTitle = normalize(lyricSearchTitle(track));
  final hasTitle = metaTitle != null && normalize(metaTitle).isNotEmpty;
  final titleOk = !hasTitle || _textsRelated(trackTitle, normalize(metaTitle));
  final trackArtists = normalizeTrackArtists(track);
  final hasArtists = metaArtists.isNotEmpty && trackArtists.isNotEmpty;
  var artistOk = !hasArtists;
  if (hasArtists) {
    for (final t in trackArtists) {
      for (final m in metaArtists) {
        if (t == m ||
            (t.length >= 2 &&
                m.length >= 2 &&
                (t.contains(m) || m.contains(t)))) {
          artistOk = true;
          break;
        }
      }
      if (artistOk) break;
    }
  }
  if (hasTitle && hasArtists) return titleOk || artistOk;
  if (hasTitle) return titleOk;
  if (hasArtists) return artistOk;
  return true;
}

/// 歌名关系：包含，或较短标题的 60% 以上字符按序出现（处理「余春娇与张志明」
/// 对「春娇与志明」这类夹字版本）。
bool _textsRelated(String a, String b) {
  if (a.isEmpty || b.isEmpty) return false;
  if (a.contains(b) || b.contains(a)) return true;
  final shorter = a.length <= b.length ? a : b;
  final longer = a.length <= b.length ? b : a;
  if (shorter.length < 2) return false;
  return _lcsLength(shorter, longer) / shorter.length >= 0.6;
}

int _lcsLength(String a, String b) {
  var prev = List<int>.filled(b.length + 1, 0);
  var cur = List<int>.filled(b.length + 1, 0);
  for (var i = 1; i <= a.length; i++) {
    cur[0] = 0;
    final ac = a.codeUnitAt(i - 1);
    for (var j = 1; j <= b.length; j++) {
      cur[j] = ac == b.codeUnitAt(j - 1)
          ? prev[j - 1] + 1
          : (prev[j] >= cur[j - 1] ? prev[j] : cur[j - 1]);
    }
    final tmp = prev;
    prev = cur;
    cur = tmp;
  }
  return prev[b.length];
}
