// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili 视频评论（读取，`/x/v2/reply/wbi/main` + 楼中楼 `/x/v2/reply/reply`）。
///
/// 公开可读，无需登录；主楼 WBI 签名 + 游标分页（`cursor.next`），
/// 楼中楼页码分页（`pn` / `ps`）。`mode=3` 热门 / `mode=2` 最新；
/// 评论区关闭时返回空页。
///
/// 发表 / 回复 / 点赞 / 删除见 `reply_write.dart`（需登录态 + CSRF）。
library;

import '../core/request.dart';
import '../core/types.dart';

Future<BilibiliCommentPage> bilibiliVideoComments(
  BilibiliRequest request, {
  required String aid,
  required bool hot,
  int next = 0,
}) async {
  final oid = int.tryParse(aid);
  if (oid == null || oid <= 0 || next < 0) {
    throw const BilibiliApiException(
      'Invalid Bilibili comment target.',
      kind: BilibiliErrorKind.invalidRequest,
    );
  }
  final root = await request.getJson(
    '/x/v2/reply/wbi/main',
    signed: true,
    params: {
      'type': '1',
      'oid': '$oid',
      'mode': hot ? '3' : '2',
      'next': '$next',
      'ps': '20',
      'plat': '1',
    },
  );
  final data = bilibiliData(root);

  final items = <BilibiliComment>[];
  final seen = <String>{};
  void appendRows(Object? raw) {
    if (raw is! List) return;
    for (final entry in raw) {
      if (entry is! Map) continue;
      final comment = _parseComment(Map<String, dynamic>.from(entry));
      if (comment == null) continue;
      if (seen.add(comment.id)) items.add(comment);
    }
  }

  // 置顶评论只在第一页返回，先展示。
  appendRows(data['top_replies']);
  appendRows(data['replies']);

  final cursor = data['cursor'];
  final total =
      _asInt(cursor is Map ? cursor['all_count'] : null) ?? items.length;
  int? nextCursor;
  if (cursor is Map && cursor['is_end'] != true) {
    final value = _asInt(cursor['next']);
    if (value != null && value > 0 && value != next) nextCursor = value;
  }
  return BilibiliCommentPage(
    list: items,
    total: total < items.length ? items.length : total,
    next: nextCursor,
  );
}

/// 楼中楼回复（页码分页，`/x/v2/reply/reply`）。
///
/// 公开可读；`pn` 从 1 开始，`ps` 上限 49（与官方 Web 端一致）。
/// 与主楼列表的游标分页不同，这里用 `data.page.{num,size,count}` 判断是否还有下一页。
Future<BilibiliReplyPage> bilibiliReplyReplies(
  BilibiliRequest request, {
  required String aid,
  required String root,
  int page = 1,
  int pageSize = 20,
}) async {
  final oid = int.tryParse(aid);
  final rootId = int.tryParse(root);
  if (oid == null || oid <= 0 || rootId == null || rootId <= 0 || page < 1) {
    throw const BilibiliApiException(
      'Invalid Bilibili reply target.',
      kind: BilibiliErrorKind.invalidRequest,
    );
  }
  final size = pageSize.clamp(1, 49);
  final data = bilibiliData(
    await request.getJson(
      '/x/v2/reply/reply',
      params: {
        'type': '1',
        'oid': '$oid',
        'root': '$rootId',
        'pn': '$page',
        'ps': '$size',
      },
    ),
  );

  final items = <BilibiliComment>[];
  final seen = <String>{};
  final rawReplies = data['replies'];
  if (rawReplies is List) {
    for (final entry in rawReplies) {
      if (entry is! Map) continue;
      final comment = _parseComment(Map<String, dynamic>.from(entry));
      if (comment == null) continue;
      if (seen.add(comment.id)) items.add(comment);
    }
  }

  final pageInfo = data['page'];
  final total =
      _asInt(pageInfo is Map ? pageInfo['count'] : null) ?? items.length;
  final num = _asInt(pageInfo is Map ? pageInfo['num'] : null) ?? page;
  final pageLen = _asInt(pageInfo is Map ? pageInfo['size'] : null) ?? size;
  final hasMore = items.isNotEmpty && num * pageLen < total;
  return BilibiliReplyPage(
    list: items,
    total: total < items.length ? items.length : total,
    page: num,
    hasMore: hasMore,
  );
}

BilibiliComment? _parseComment(Map<String, dynamic> row) {
  final id = row['rpid']?.toString() ?? row['rpid_str']?.toString() ?? '';
  if (id.isEmpty) return null;

  final member = row['member'];
  final userName = member is Map ? _cleanText(member['uname']) : '';
  if (userName.isEmpty) return null;

  final content = row['content'];
  final text = content is Map ? _cleanText(content['message']) : '';
  if (text.isEmpty) return null;
  final emotes = content is Map
      ? _parseEmotes(content)
      : const <BilibiliCommentEmote>[];
  final images = content is Map
      ? _parseImages(content)
      : const <BilibiliCommentImage>[];

  final control = row['reply_control'];
  final rawLocation = control is Map ? _cleanText(control['location']) : '';
  final location = rawLocation.replaceFirst(RegExp(r'^IP属地[：:]\s*'), '');
  final ctime = _asInt(row['ctime']);
  final mid = member is Map ? _asInt(member['mid']) : null;
  final root = _asInt(row['root']);
  final parent = _asInt(row['parent']);

  final replies = <BilibiliComment>[];
  final rawReplies = row['replies'];
  if (rawReplies is List) {
    for (final entry in rawReplies) {
      if (entry is! Map) continue;
      final reply = _parseComment(Map<String, dynamic>.from(entry));
      if (reply != null) replies.add(reply);
    }
  }

  return BilibiliComment(
    id: id,
    userName: userName,
    avatar: member is Map ? bilibiliHttpsUrl(member['avatar']) : null,
    text: text,
    location: location.isEmpty ? null : location,
    timeMs: ctime == null || ctime <= 0 ? null : ctime * 1000,
    likedCount: _asInt(row['like']) ?? 0,
    replyTotal: _asInt(row['rcount']) ?? _asInt(row['count']) ?? replies.length,
    replies: replies,
    userId: mid == null || mid <= 0 ? null : '$mid',
    liked: _asInt(row['action']) == 1,
    rootId: root == null || root <= 0 ? null : '$root',
    parentId: parent == null || parent <= 0 ? null : '$parent',
    level: _asInt(
      member is Map && member['level_info'] is Map
          ? (member['level_info'] as Map)['current_level']
          : null,
    ),
    emotes: emotes,
    images: images,
  );
}

/// 正文内联表情：`content.emote` 是「占位符 → {url}」映射。
List<BilibiliCommentEmote> _parseEmotes(Map<dynamic, dynamic> content) {
  final raw = content['emote'];
  if (raw is! Map) return const [];
  final emotes = <BilibiliCommentEmote>[];
  for (final entry in raw.entries) {
    final value = entry.value;
    final url = value is Map ? bilibiliHttpsUrl(value['url']) : null;
    if (url == null) continue;
    emotes.add(
      BilibiliCommentEmote(placeholder: entry.key.toString(), url: url),
    );
  }
  return emotes;
}

/// 评论配图：`content.pictures` 只保留能取到 https 地址的条目。
List<BilibiliCommentImage> _parseImages(Map<dynamic, dynamic> content) {
  final raw = content['pictures'];
  if (raw is! List) return const [];
  final images = <BilibiliCommentImage>[];
  for (final entry in raw) {
    if (entry is! Map) continue;
    final url = bilibiliHttpsUrl(entry['img_src']);
    if (url == null) continue;
    images.add(
      BilibiliCommentImage(
        url: url,
        width: _asInt(entry['img_width']) ?? 0,
        height: _asInt(entry['img_height']) ?? 0,
      ),
    );
  }
  return images;
}

/// 实体解码 + 去首尾空白。
///
/// B 站评论正文是纯文本（表情靠 `content.emote` 占位符），所以**不剥 HTML 标签**：
/// 以前用 `<[^>]*>` 全剥会把正文里合法的 `<3`、`<>` 之类文本吃掉。
String _cleanText(Object? raw) {
  var text = raw?.toString() ?? '';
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
