// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili 视频详情 / 分P（`/x/web-interface/view`）。
library;

import '../core/parse.dart';
import '../core/request.dart';
import '../core/types.dart';

Future<BilibiliVideoDetail> bilibiliVideoDetail(
  BilibiliRequest request,
  String bvid,
) async {
  if (!isBilibiliBvid(bvid)) {
    throw bilibiliInvalidRequest('Invalid Bilibili video id.');
  }
  final root = await request.getJson(
    '/x/web-interface/view',
    params: {'bvid': bvid},
  );
  final data = bilibiliData(root);
  final actualBvid = data['bvid']?.toString() ?? bvid;
  if (!isBilibiliBvid(actualBvid)) {
    throw const BilibiliApiException(
      'Bilibili returned an invalid video id.',
      kind: BilibiliErrorKind.invalidResponse,
    );
  }
  final title = bilibiliHtmlText(data['title']);
  if (title.isEmpty) {
    throw const BilibiliApiException(
      'Bilibili video has no title.',
      kind: BilibiliErrorKind.invalidResponse,
    );
  }
  final owner = data['owner'];
  final author = owner is Map ? bilibiliHtmlText(owner['name']) : '';
  var parts = _parseParts(data['pages']);
  // 少数接口不返回 pages（旧稿件 / 合集）：改用官方分P列表接口兜底。
  if (parts.isEmpty) {
    parts = await _fetchParts(request, actualBvid);
  }
  // 分P列表也拿不到时，用顶层 cid 构造唯一分段。
  if (parts.isEmpty) {
    final cid = bilibiliInt(data['cid']);
    if (cid != null && cid > 0) {
      parts = [
        BilibiliPart(
          cid: cid,
          page: 1,
          title: title,
          durationMs: bilibiliDurationMs(data['duration']),
        ),
      ];
    }
  }
  if (parts.isEmpty) {
    throw const BilibiliApiException(
      'This Bilibili video has no playable parts.',
      kind: BilibiliErrorKind.unavailable,
    );
  }

  return BilibiliVideoDetail(
    aid: bilibiliInt(data['aid']) ?? 0,
    bvid: actualBvid,
    title: title,
    owner: author,
    cover: bilibiliHttpsUrl(data['pic']),
    durationMs: bilibiliDurationMs(data['duration']),
    parts: parts,
  );
}

/// `pages` 缺失时的分P兜底：`GET /x/player/pagelist`（无需 WBI 签名）。
///
/// 该接口的 `data` 是数组而非对象，不能走 [bilibiliData]；业务码非零
/// 或网络异常都按「拿不到分P」处理，由调用方退回顶层 cid，不向播放页抛错。
Future<List<BilibiliPart>> _fetchParts(
  BilibiliRequest request,
  String bvid,
) async {
  try {
    final root = await request.getJson(
      '/x/player/pagelist',
      params: {'bvid': bvid},
    );
    if (bilibiliInt(root['code']) != 0) return const [];
    return _parseParts(root['data']);
  } on Exception {
    return const [];
  }
}

/// 把 `pages` / pagelist 的数组统一解析为分P（纯函数）。
List<BilibiliPart> _parseParts(Object? raw) {
  final parts = <BilibiliPart>[];
  for (final row in bilibiliRows(raw)) {
    final part = _parsePart(row, parts.length + 1);
    if (part != null) parts.add(part);
  }
  return parts;
}

/// 单条分P；缺少合法 cid 时返回 null。[fallbackPage] 用于 `page` 缺失。
BilibiliPart? _parsePart(Map<String, dynamic> row, int fallbackPage) {
  final cid = bilibiliInt(row['cid']);
  if (cid == null || cid <= 0) return null;
  final pageNo = bilibiliInt(row['page']) ?? fallbackPage;
  final partTitle = bilibiliHtmlText(row['part']);
  return BilibiliPart(
    cid: cid,
    page: pageNo,
    title: partTitle.isEmpty ? 'P$pageNo' : partTitle,
    durationMs: bilibiliDurationMs(row['duration']),
  );
}
