// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili 视频搜索（`/x/web-interface/wbi/search/type`）。
library;

import '../core/request.dart';
import '../core/types.dart';

/// 搜索视频。`page` 从 1 开始，`pageSize` 最大 20（B 站接口上限）。
///
/// [order] 为排序（`totalrank` 综合 / `pubdate` 最新 / `click` 播放），
/// [tids] 为分区（音乐区 `3`），[duration] 为时长档（1 十分钟内 / 2 十分钟
/// 至半小时 / 3 半小时至一小时 / 4 一小时以上）；三者为空时不参与请求。
Future<BilibiliSearchPage> bilibiliSearchVideos(
  BilibiliRequest request,
  String keyword, {
  int page = 1,
  int pageSize = 20,
  String? order,
  int? tids,
  int? duration,
}) async {
  final text = keyword.trim();
  if (text.isEmpty) {
    return BilibiliSearchPage(
      items: const [],
      total: 0,
      page: page,
      hasMore: false,
    );
  }
  final size = pageSize < 1 ? 1 : (pageSize > 20 ? 20 : pageSize);
  final params = <String, String>{
    'search_type': 'video',
    'keyword': text,
    'page': '$page',
    'page_size': '$size',
  };
  final orderText = order?.trim() ?? '';
  if (orderText.isNotEmpty) params['order'] = orderText;
  if (tids != null) params['tids'] = '$tids';
  if (duration != null) params['duration'] = '$duration';
  final root = await request.getJson(
    '/x/web-interface/wbi/search/type',
    signed: true,
    params: params,
  );
  final data = bilibiliData(root);
  final raw = data['result'];
  final rows = raw is List ? raw : const [];
  final items = <BilibiliSearchItem>[];
  final seen = <String>{};
  for (final entry in rows) {
    if (entry is! Map) continue;
    final row = Map<String, dynamic>.from(entry);
    // 混排结果（专栏 / 用户 / 番剧等）带 type 且不是 video，直接丢弃。
    final type = row['type']?.toString().trim() ?? '';
    if (type.isNotEmpty && type != 'video') continue;
    final bvid = row['bvid']?.toString() ?? '';
    if (!isBilibiliBvid(bvid)) continue;
    final title = _cleanText(row['title']);
    if (title.isEmpty) continue;
    // 同一稿件可能因分区 / 标签重复命中，保留首次出现的条目。
    if (!seen.add(bvid)) continue;
    items.add(
      BilibiliSearchItem(
        bvid: bvid,
        title: title,
        author: _cleanText(row['author']),
        cover: bilibiliHttpsUrl(row['pic']),
        durationMs: bilibiliDurationMs(row['duration']),
      ),
    );
  }

  final current = _asInt(data['page']) ?? page;
  final total = _asInt(data['numResults']) ?? items.length;
  final pages = _asInt(data['numPages']) ?? current;
  return BilibiliSearchPage(
    items: items,
    total: total,
    page: current,
    hasMore: items.isNotEmpty && current < pages,
  );
}

/// 清洗标题 / 作者：只剥 B 站高亮用的 `<em>` 标签（大小写不敏感、允许属性），
/// 再解码实体并规范化空白；正文里合法的 `<3` 之类字符必须保留。
String _cleanText(Object? raw) {
  var text = raw?.toString() ?? '';
  text = text.replaceAll(
    RegExp(r'<\s*em(?:\s[^>]*)?>|<\s*/\s*em\s*>', caseSensitive: false),
    '',
  );
  text = text
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&');
  return text.replaceAll(RegExp(r'[ \t\r\n\u00a0]+'), ' ').trim();
}

int? _asInt(Object? value) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}
