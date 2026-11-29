// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili 收藏夹（只读）：
/// - 文件夹列表：`/x/v3/fav/folder/created/list`；
/// - 文件夹内容：`/x/v3/fav/resource/list`（`medias[]`，仅视频 `type=2`）。
///
/// 只做 BL 资料库的「收藏」页，不涉及「我喜欢」；文件夹与内容都需要登录，
/// `mid` 由门面从当前账号资料补齐。解析函数保持纯函数，便于本地夹具测试。
library;

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../core/request.dart';
import '../core/types.dart';

/// 文件夹列表（一页最多 50 个）。
///
/// [collected] 为 true 时读「我收藏的」文件夹
/// （`/x/v3/fav/folder/collected/list`），否则读「我创建的」
/// （`/x/v3/fav/folder/created/list`）。
Future<BilibiliTrackPage<BilibiliFavFolder>> bilibiliFavoriteFolders(
  BilibiliRequest request, {
  required String mid,
  int page = 1,
  int pageSize = 50,
  bool collected = false,
}) async {
  final uid = int.tryParse(mid);
  if (uid == null || uid <= 0 || page < 1) {
    throw const BilibiliApiException(
      'Invalid Bilibili favorite target.',
      kind: BilibiliErrorKind.invalidRequest,
    );
  }
  final size = pageSize.clamp(1, 50);
  final root = await request.getJson(
    collected
        ? '/x/v3/fav/folder/collected/list'
        : '/x/v3/fav/folder/created/list',
    params: {'up_mid': '$uid', 'pn': '$page', 'ps': '$size', 'platform': 'web'},
  );
  return parseBilibiliFavoriteFolders(
    bilibiliData(root),
    page: page,
    pageSize: size,
  );
}

/// 文件夹内容（一页最多 20 条；服务端上限 20）。
Future<BilibiliTrackPage<BilibiliSearchItem>> bilibiliFavoriteVideos(
  BilibiliRequest request, {
  required String mediaId,
  int page = 1,
  int pageSize = 20,
}) async {
  final id = int.tryParse(mediaId);
  if (id == null || id <= 0 || page < 1) {
    throw const BilibiliApiException(
      'Invalid Bilibili favorite folder.',
      kind: BilibiliErrorKind.invalidRequest,
    );
  }
  final size = pageSize.clamp(1, 20);
  final root = await request.getJson(
    '/x/v3/fav/resource/list',
    params: {
      'media_id': '$id',
      'pn': '$page',
      'ps': '$size',
      'platform': 'web',
    },
  );
  return parseBilibiliFavoriteVideos(
    bilibiliData(root),
    page: page,
    pageSize: size,
  );
}

@visibleForTesting
BilibiliTrackPage<BilibiliFavFolder> parseBilibiliFavoriteFolders(
  Map<String, dynamic> data, {
  required int page,
  int pageSize = 50,
}) {
  final raw = data['list'];
  final rows = raw is List ? raw : const [];
  final items = <BilibiliFavFolder>[];
  for (final entry in rows) {
    if (entry is! Map) continue;
    final row = Map<String, dynamic>.from(entry);
    final id = _asInt(row['id']);
    final title = _cleanText(row['title']);
    if (id == null || id <= 0 || title.isEmpty) continue;
    items.add(
      BilibiliFavFolder(
        id: '$id',
        title: title,
        cover: bilibiliHttpsUrl(row['cover']),
        count: _asInt(row['media_count']) ?? 0,
      ),
    );
  }
  return BilibiliTrackPage(
    items: items,
    nextCursor: _nextCursor(
      data,
      page: page,
      pageSize: pageSize,
      count: items.length,
    ),
  );
}

@visibleForTesting
BilibiliTrackPage<BilibiliSearchItem> parseBilibiliFavoriteVideos(
  Map<String, dynamic> data, {
  required int page,
  int pageSize = 20,
}) {
  final raw = data['medias'];
  final rows = raw is List ? raw : const [];
  final items = <BilibiliSearchItem>[];
  for (final entry in rows) {
    if (entry is! Map) continue;
    final row = Map<String, dynamic>.from(entry);
    // 资料库里只收视频（type=2）；失效 / 私密条目的 attr 非 0。
    if ((_asInt(row['type']) ?? 0) != 2) continue;
    if ((_asInt(row['attr']) ?? 0) != 0) continue;
    final bvid = (row['bvid'] ?? row['bv_id'])?.toString() ?? '';
    if (!isBilibiliBvid(bvid)) continue;
    final title = _cleanText(row['title']);
    if (title.isEmpty) continue;
    final upper = row['upper'];
    final cid = _asInt(row['cid']);
    items.add(
      BilibiliSearchItem(
        bvid: bvid,
        title: title,
        author: upper is Map ? _cleanText(upper['name']) : '',
        cover: bilibiliHttpsUrl(row['cover']),
        durationMs: bilibiliDurationMs(row['duration']),
        cid: cid != null && cid > 0 ? '$cid' : null,
      ),
    );
  }
  return BilibiliTrackPage(
    items: items,
    nextCursor: _nextCursor(
      data,
      page: page,
      pageSize: pageSize,
      count: items.length,
    ),
  );
}

String? _nextCursor(
  Map<String, dynamic> data, {
  required int page,
  required int pageSize,
  required int count,
}) {
  final hasMore = data['has_more'];
  final more = hasMore is bool ? hasMore : count >= pageSize;
  return more ? '${page + 1}' : null;
}

String _cleanText(Object? raw) {
  var text = raw?.toString() ?? '';
  text = text.replaceAll(RegExp(r'<[^>]*>'), '');
  text = text
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&');
  return text.trim();
}

int? _asInt(Object? value) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}
