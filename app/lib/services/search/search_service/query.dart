// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../search_service.dart';

/// 查询组：索引检索、无索引降级检索、结果装饰与索引选取。
///
/// 依赖 [_SearchBuild] 的 [ensureIndex]（按需构建），故在类上须排在 build 组之后。
mixin _SearchQuery on _SearchServiceCore, _SearchBuild {
  /// 搜索：返回命中的 `trackId`（已按相关度排序）；未开启 / 未就绪 / 失败
  /// 一律返回 null，调用方回退 `LIKE`。空关键字同样返回 null（等于原列表）。
  ///
  /// 索引就绪时直接用只读连接查询（不排队）；**构建门被占用时不排队阻塞**，
  /// 直接返回 null 回退 `LIKE`（构建完成后再次搜索即命中）；其余情况经
  /// [ensureIndex] 走构建门。任何异常都降级返回 null，**绝不抛到 UI**。
  ///
  /// [scope] 取 `all` / `metadata` / `lyrics`，直接映射为请求 JSON 的 `scope`。
  ///
  /// 服务端默认 `default@1` 方案已启用兜底（渐进趟 / 容错 / 跨语言），行为与旧
  /// `fuzzy: true` 一致；Dart 不再传 `fuzzy` / `minExact` / `offset` 等废弃字段。
  /// 失败仍降级返回 null，不抛到 UI。
  Future<List<LocalSearchHit>?> search(
    String query, {
    LocalSearchScope scope = LocalSearchScope.all,
    int limit = 200,
  }) async {
    // 总开关关闭：仍尝试 C# 参数化 LIKE 降级（T2.11 决定，接受加载原生库），
    // 失败再返回 null 让调用方回退既有 LIKE。分页器在关闭态本就不会走到这里，
    // 故生产路径仍保持零成本。
    if (!enabled) return await searchFallback(query, limit: limit);
    final keyword = query.trim();
    if (keyword.isEmpty) return null;
    try {
      final index = await _resolveIndexForSearch();
      // 索引未就绪（构建中 / 构建失败 / 版本不符）：走 C# 参数化 LIKE 降级（T2.12），
      // 而不是回 Dart 拼 SQL；本次降级失败才返回 null 让调用方走既有 LIKE。
      if (index == null) return await searchFallback(keyword, limit: limit);
      final started = QueryLogger.enabled ? DateTime.now() : null;
      // 计数器是累加值：记录前先取快照，查询后再求差，才能得到**本次**实际趟次。
      final before = index.passCounts;
      final hits = index.search(keyword, scope: scope, limit: limit);
      if (started != null) {
        _recordQuery(
          keyword,
          hits,
          index.passCounts - before,
          started,
          scope == LocalSearchScope.metadata,
        );
      }
      return hits;
    } catch (err) {
      Log.w('search', '本地索引搜索失败，回退 LIKE: $err');
      _status = LocalSearchStatus.error('$err');
      return null;
    }
  }

  /// 无索引时的降级检索（`era_search_fallback`，T2.12）：由 C# 只读 `library.db`，
  /// 参数化 LIKE + 字段权重（title > artist > album），Dart 不再拼 SQL。
  ///
  /// - 空关键字 / 原生模块不可用 / 库不存在 → 返回 null；
  /// - 返回 null 表示调用方应回退既有 Dart LIKE；空列表是**真实空结果**。
  ///
  /// 不检查总开关（T2.11）：开关关闭时也允许显式调用本方法（会加载原生库），
  /// 是否调用由上层决定。
  ///
  /// 任何异常都降级返回 null，绝不抛到 UI。
  Future<List<LocalSearchHit>?> searchFallback(
    String query, {
    int limit = 200,
  }) async {
    if (_disposed) return null;
    final keyword = query.trim();
    if (keyword.isEmpty) return null;
    final lib = _ensureLib();
    if (lib == null) return null;
    final libraryDb =
        SearchService.debugLibraryDbPathOverride ??
        LibraryScanner.defaultDbPath();
    if (!File(libraryDb).existsSync()) return null;
    try {
      final request = jsonEncode({
        'api': IndexerLibrary.apiVersion,
        'query': keyword,
        'scope': 'metadata',
        'limit': limit,
        'total': 'exact',
        'explain': false,
        'highlight': false,
        'snippet': false,
      });
      final (code, text) = lib.fallbackSearch(libraryDb, request);
      if (code != 0) {
        Log.w('search', '降级检索失败（code=$code），回退 Dart LIKE: $text');
        return null;
      }
      final root = jsonDecode(text) as Map<String, dynamic>;
      if (root['api'] != IndexerLibrary.apiVersion) return null;
      final items = root['items'];
      if (items is! List) return const [];
      final hits = <LocalSearchHit>[];
      for (final raw in items) {
        if (raw is! Map<String, dynamic>) continue;
        final trackId = raw['trackId'];
        final score = raw['score'];
        if (trackId is! String || score is! num) continue;
        hits.add(
          LocalSearchHit(
            trackId: trackId,
            score: score.toDouble(),
            pass: LocalSearchPass.fromName(raw['pass']),
          ),
        );
      }
      return hits;
    } catch (err) {
      Log.w('search', '降级检索异常，回退 Dart LIKE: $err');
      return null;
    }
  }

  /// 记录一次查询（**只在本机、仅日志落盘开启时**；T2-7 助词容错矩阵的数据来源）。
  ///
  /// 失败一律吞掉：查询日志是诊断增强，绝不阻断搜索主路径。
  void _recordQuery(
    String keyword,
    List<LocalSearchHit>? hits,
    PassCounts passes,
    DateTime started,
    bool metadataOnly,
  ) {
    try {
      if (!shouldLogQuery(keyword)) return;
      QueryLogger.record(
        QueryLogEntry(
          query: keyword,
          hitCount: hits?.length ?? 0,
          passes: passesOf(passes),
          elapsedMs: DateTime.now().difference(started).inMilliseconds,
          metadataOnly: metadataOnly,
        ),
      );
    } catch (err) {
      Log.d('search', '查询日志写入失败（已忽略）: $err');
    }
  }

  /// 按 trackId 批量补高亮 / 歌词片段（`era_search_decorate`，T2.11）。
  ///
  /// 由分页器在载入一页（≤300 行）后调用：只读 `library.db`，不重跑排名。
  /// 返回 null 表示装饰不可用（模块 / 库缺失或调用失败），调用方保持无高亮。
  /// 片段已按「元数据已命中不展示片段」过滤（与旧 Dart 行为一致）。
  Future<SearchDecorations?> decorate(
    String query,
    List<String> trackIds,
  ) async {
    if (_disposed) return null;
    final keyword = query.trim();
    if (keyword.isEmpty || trackIds.isEmpty) return null;
    final lib = _ensureLib();
    if (lib == null) return null;
    final libraryDb =
        SearchService.debugLibraryDbPathOverride ??
        LibraryScanner.defaultDbPath();
    if (!File(libraryDb).existsSync()) return null;
    try {
      final request = jsonEncode({
        'api': IndexerLibrary.apiVersion,
        'query': keyword,
        'trackIds': trackIds,
        'snippet': true,
      });
      final (code, text) = lib.decorateSearch(libraryDb, request);
      if (code != 0) {
        Log.w('search', '结果装饰失败（code=$code），保持无高亮: $text');
        return null;
      }
      final root = jsonDecode(text) as Map<String, dynamic>;
      if (root['api'] != IndexerLibrary.apiVersion) return null;

      final highlights = <String, LocalTrackHighlight>{};
      final rawHighlights = root['highlights'];
      if (rawHighlights is Map) {
        for (final entry in rawHighlights.entries) {
          final id = entry.key;
          if (id is! String) continue;
          final parsed = LocalTrackHighlight.tryParse(entry.value);
          if (parsed != null) highlights[id] = parsed;
        }
      }

      final snippets = <String, String>{};
      final rawSnippets = root['snippets'];
      if (rawSnippets is Map) {
        for (final entry in rawSnippets.entries) {
          final id = entry.key;
          if (id is! String) continue;
          final parsed = LocalLyricSnippet.tryParse(entry.value);
          if (parsed == null) continue;
          final highlight = highlights[id];
          if (highlight != null && highlight.hasMetadataMatch) continue;
          snippets[id] = parsed.text;
        }
      }
      return SearchDecorations(highlights: highlights, snippets: snippets);
    } catch (err) {
      Log.w('search', '结果装饰异常，保持无高亮: $err');
      return null;
    }
  }

  /// 搜索侧的索引选取：就绪即用；构建门占用（构建 / 重开 / 删除进行中）则
  /// **不排队**，返回 null 由调用方回退 `LIKE`；否则按需构建。
  Future<SearchIndex?> _resolveIndexForSearch() {
    if (_disposed) return Future<SearchIndex?>.value();
    final current = _index;
    if (current != null && current.available) {
      return Future<SearchIndex?>.value(current);
    }
    if (_gateBusy) return Future<SearchIndex?>.value();
    return ensureIndex();
  }
}
