// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// indexer ABI v2 的**请求 / 响应线格式**（纯函数：不调 FFI、不碰磁盘）。
///
/// 查询 / 降级检索 / 结果装饰的请求 JSON 形状高度重合（`api` 恒定、S1 过渡期不开
/// `explain` / `highlight`），此前在 `search_index.dart` 与 `search_service/query.dart`
/// 各写一遍；本文件把它们收敛成单一来源，各入口只声明自己的差异（scope / limit /
/// total / 附加字段）。
///
/// 响应侧同理：`items → LocalSearchHit` 的容错规则、`api` 版本校验、
/// `error.message` 提取与「JSON 对象解码」约定都只在这里定义。
///
/// 本文件的符号只供 `services/search` 内部使用（无对外导出），不属于公共 API。
library;

import 'dart:convert';

import 'indexer_ffi.dart';
import 'search_models.dart';

/// 索引查询请求（`era_search_run`）：`total: none` 表示不统计命中总数
/// （分页器自己按页累加）。
String searchRequestJson({
  required String query,
  required LocalSearchScope scope,
  required int limit,
}) => jsonEncode(
  _searchEnvelope(query, scope: scope.name, limit: limit, total: 'none'),
);

/// 无索引降级检索请求（`era_search_fallback`）：与查询请求只差 scope / total
/// （只扫元数据列、需要精确命中数）。
String fallbackSearchRequestJson({required String query, required int limit}) =>
    jsonEncode(
      _searchEnvelope(
        query,
        scope: LocalSearchScope.metadata.name,
        limit: limit,
        total: 'exact',
      ),
    );

/// 查询请求的**公共信封**：`api` / `explain` / `highlight` / `snippet` 恒定，
/// `scope` / `limit` / `total` 由入口声明（两个搜索入口的唯一差异）。
Map<String, Object?> _searchEnvelope(
  String query, {
  required String scope,
  required int limit,
  required String total,
}) => {
  'api': IndexerLibrary.apiVersion,
  'query': query,
  'scope': scope,
  'limit': limit,
  'total': total,
  'explain': false,
  'highlight': false,
  'snippet': false,
};

/// 结果装饰请求（`era_search_decorate`）：按 trackId 批量补高亮 / 歌词片段。
String decorateSearchRequestJson({
  required String query,
  required List<String> trackIds,
}) => jsonEncode({
  'api': IndexerLibrary.apiVersion,
  'query': query,
  'trackIds': trackIds,
  'snippet': true,
});

/// 响应 / 进度 / 构建结果 JSON → 对象。
///
/// 非 JSON 抛 [FormatException]、非对象抛 [TypeError]：与原先各处直接
/// `jsonDecode(...) as Map<String, dynamic>` 的语义一致，由调用方决定降级方式。
Map<String, dynamic> decodeIndexerJson(String text) =>
    jsonDecode(text) as Map<String, dynamic>;

/// 响应 `api` 是否与当前 ABI 一致（缺省 / 类型不符一律视为不一致）。
bool isCurrentApiVersion(Object? api) => api == IndexerLibrary.apiVersion;

/// ABI 版本不符的报错文案（仅 `SearchIndex.search` 抛错时使用；降级入口返回 null）。
String apiMismatchMessage(Object? actual) =>
    '搜索响应 ABI 版本不符: 期望 ${IndexerLibrary.apiVersion}，实际 $actual';

/// 响应 `items` → 命中列表（按 ABI 语义**跳过**残缺项）。
///
/// `trackId` 非字符串 / `score` 非数字的项直接丢弃（旧索引器前向兼容）；
/// `items` 非列表时返回空列表（调用方按「真实空结果」处理）。
List<LocalSearchHit> parseSearchHits(Object? items) {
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
}

/// 从错误响应里取 `error.message`（ABI v2 错误 JSON）；取不到时退回原始文本，
/// 文本为空才用 [fallbackEmpty]。
///
/// 查询（`era_search_run`）与构建（`era_index_run`）的错误载荷形状相同，只有
/// 「空文本兜底文案」不同，故共享同一提取逻辑。
String responseErrorMessage(String text, String fallbackEmpty) {
  try {
    final root = jsonDecode(text);
    if (root is Map<String, dynamic>) {
      final error = root['error'];
      if (error is Map<String, dynamic>) {
        final message = error['message'];
        if (message is String && message.isNotEmpty) return message;
      }
    }
  } catch (_) {
    // 非 JSON 错误文本：走下面的兜底。
  }
  return text.isEmpty ? fallbackEmpty : text;
}
