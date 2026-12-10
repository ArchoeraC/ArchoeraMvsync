// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili 视频搜索（`/x/web-interface/wbi/search/type`）。
library;

import '../core/parse.dart';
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
  final items = <BilibiliSearchItem>[];
  final seen = <String>{};
  for (final row in bilibiliRows(data['result'])) {
    // 混排结果（专栏 / 用户 / 番剧等）带 type 且不是 video，直接丢弃。
    final type = row['type']?.toString().trim() ?? '';
    if (type.isNotEmpty && type != 'video') continue;
    final bvid = row['bvid']?.toString() ?? '';
    if (!isBilibiliBvid(bvid)) continue;
    final title = bilibiliHighlightText(row['title']);
    if (title.isEmpty) continue;
    // 同一稿件可能因分区 / 标签重复命中，保留首次出现的条目。
    if (!seen.add(bvid)) continue;
    items.add(
      BilibiliSearchItem(
        bvid: bvid,
        title: title,
        author: bilibiliHighlightText(row['author']),
        cover: bilibiliHttpsUrl(row['pic']),
        durationMs: bilibiliDurationMs(row['duration']),
      ),
    );
  }

  final current = bilibiliInt(data['page']) ?? page;
  final total = bilibiliInt(data['numResults']) ?? items.length;
  final pages = bilibiliInt(data['numPages']) ?? current;
  return BilibiliSearchPage(
    items: items,
    total: total,
    page: current,
    hasMore: items.isNotEmpty && current < pages,
  );
}
