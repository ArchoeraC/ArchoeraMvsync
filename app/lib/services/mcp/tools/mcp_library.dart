// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../mcp_tools.dart';

extension McpLibraryActions on McpActions {
  List<Map<String, Object?>> listSources() {
    final l10n = _ref.read(l10nProvider);
    return [
      for (final p in sourcePlatforms(_ref))
        {
          'source': p.source,
          'label': p.label(l10n),
          'loggedIn': p.loggedIn(_ref),
        },
    ];
  }

  // ── 收藏（红心） ─────────────────────────────────────────────

  Map<String, Object?> likeStatus(Map<String, dynamic> args) {
    final track = resolveTrack(args);
    final liked = _ref.read(likeControllerProvider).isLiked(track);
    return {'ref': McpTrackCache.refOf(track), 'liked': liked};
  }

  /// 将收藏状态置为 [target]（已一致则不重复请求）。
  Future<Object?> setLiked(Map<String, dynamic> args, bool target) async {
    final track = resolveTrack(args);
    final controller = _ref.read(likeControllerProvider);
    if (controller.isLiked(track) != target) {
      final ok = await controller.toggle(track);
      if (!ok) {
        throw const McpActionException('unavailable', '收藏操作失败（可能未登录或该音源不支持）');
      }
    }
    return {'ok': true, 'liked': target};
  }

  // ── 播放历史 ─────────────────────────────────────────────────

  Map<String, Object?> historyList(int limit) {
    final entries = _ref.read(historyStoreProvider).entries();
    final tracks = <Track>[];
    final out = <Map<String, Object?>>[];
    for (final entry in entries.take(limit)) {
      tracks.add(entry.track);
      out.add({...trackToJson(entry.track), 'playedAt': entry.playedAt});
    }
    _tracks.putAll(tracks);
    return {'total': entries.length, 'entries': out};
  }

  Object? historyClear() {
    _ref.read(historyStoreProvider).clear();
    return _ok();
  }

  // ── 收藏列表 ─────────────────────────────────────────────────

  /// 某音源「我喜欢的」列表（首次访问会触发加载/刷新；未登录返回空）。
  Future<Object?> listLiked({
    required String source,
    required int limit,
  }) async {
    final store = _ref.read(likedStoreProvider);
    await store.ensureLoaded(source);
    final tracks = store.tracks(source);
    _tracks.putAll(tracks);
    return {
      'source': source,
      'total': store.total(source),
      'tracks': tracks.take(limit).map(trackToJson).toList(),
    };
  }

  // ── 歌词 ─────────────────────────────────────────────────────

  /// 当前曲目的歌词行（时间轴有序；无歌词返回空数组）。
  Future<Object?> lyrics() async {
    final groups = await awaitCurrentLyrics(_ref);
    final lines = <Map<String, Object?>>[];
    for (final group in groups) {
      lines.add({
        'timeMs': group.original.timeMs,
        'text': group.original.text,
        if (group.translation != null) 'translation': group.translation,
        if (group.romaji != null) 'romaji': group.romaji,
        if (group.isBG) 'isBackground': true,
        if (group.endMs != null) 'endMs': group.endMs,
      });
    }
    return {'count': lines.length, 'lines': lines};
  }

  // ── 在线搜索 ──────────────────────────────────────────────────

  Future<Object?> searchOnline({
    required String source,
    required String query,
    required int limit,
    required int page,
  }) async {
    final platform = sourcePlatform(source);
    if (!platform.searchable) {
      throw McpActionException('unsupported', '音源 $source 不支持搜索');
    }
    if (!platform.enabled(_ref)) {
      throw McpActionException('unsupported', '音源 $source 当前未启用');
    }
    final loaded = (page - 1) * limit;
    final res = await platform.searchSongs(
      _ref,
      query,
      append: page > 1,
      loaded: loaded,
      limit: limit,
    );
    _tracks.putAll(res.items);
    return {
      'source': source,
      'query': query,
      'page': page,
      'limit': limit,
      'total': res.total,
      'hasMore': res.hasMore,
      'tracks': res.items.map(trackToJson).toList(),
    };
  }

  Future<Object?> searchAll({
    required String query,
    required int limitPerSource,
  }) async {
    final results = <Map<String, Object?>>[];
    for (final platform in sourcePlatforms(_ref)) {
      try {
        final res = await platform.searchSongs(
          _ref,
          query,
          append: false,
          loaded: 0,
          limit: limitPerSource,
        );
        _tracks.putAll(res.items);
        results.add({
          'source': platform.source,
          'total': res.total,
          'hasMore': res.hasMore,
          'tracks': res.items.map(trackToJson).toList(),
        });
      } catch (e) {
        results.add({
          'source': platform.source,
          'error': '$e',
          'tracks': const <Object?>[],
        });
      }
    }
    return {'query': query, 'results': results};
  }

  // ── 本地曲库 ──────────────────────────────────────────────────

  Map<String, Object?> librarySearch({
    String? query,
    required int limit,
    required int offset,
  }) {
    final db = _openTracksDb();
    try {
      final rows = db.listTracks(limit: limit, offset: offset, query: query);
      final total = db.countTracks(query: query);
      final tracks = rows.map(trackFromRow).toList();
      _tracks.putAll(tracks);
      return {
        'query': query,
        'total': total,
        'offset': offset,
        'limit': limit,
        'tracks': tracks.map(trackToJson).toList(),
      };
    } finally {
      db.close();
    }
  }

  Map<String, Object?> libraryRandom({required int limit}) {
    final db = _openTracksDb();
    try {
      final tracks = db.randomTracks(limit).map(trackFromRow).toList();
      _tracks.putAll(tracks);
      return {'tracks': tracks.map(trackToJson).toList()};
    } finally {
      db.close();
    }
  }

  Map<String, Object?> libraryStats() {
    final db = _openTracksDb();
    try {
      final stats = db.stats();
      return {
        'tracks': stats.count,
        'totalSizeBytes': stats.totalSize,
        'totalDurationMs': stats.totalDurationMs,
      };
    } finally {
      db.close();
    }
  }

  TracksDb _openTracksDb() {
    try {
      return TracksDb.open();
    } catch (e) {
      throw McpActionException('unavailable', '本地曲库不可用: $e');
    }
  }

  TrackRow? _localRowById(String id) {
    try {
      final db = TracksDb.open();
      try {
        return db.trackById(id);
      } finally {
        db.close();
      }
    } catch (_) {
      return null;
    }
  }
}
