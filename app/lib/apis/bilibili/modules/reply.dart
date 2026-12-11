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

import '../core/parse.dart';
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
    throw bilibiliInvalidRequest('Invalid Bilibili comment target.');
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
  // 置顶评论只在第一页返回，先展示。
  items.addAll(_parseComments(data['top_replies'], seen: seen));
  items.addAll(_parseComments(data['replies'], seen: seen));

  final cursor = data['cursor'];
  final total =
      bilibiliInt(cursor is Map ? cursor['all_count'] : null) ?? items.length;
  int? nextCursor;
  if (cursor is Map && cursor['is_end'] != true) {
    final value = bilibiliInt(cursor['next']);
    if (value != null && value > 0 && value != next) nextCursor = value;
  }
  return BilibiliCommentPage(
    list: items,
    total: bilibiliTotalAtLeast(total, items.length),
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
    throw bilibiliInvalidRequest('Invalid Bilibili reply target.');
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

  final items = _parseComments(data['replies'], seen: <String>{});

  final pageInfo = data['page'];
  final total =
      bilibiliInt(pageInfo is Map ? pageInfo['count'] : null) ?? items.length;
  final num = bilibiliInt(pageInfo is Map ? pageInfo['num'] : null) ?? page;
  final pageLen =
      bilibiliInt(pageInfo is Map ? pageInfo['size'] : null) ?? size;
  final hasMore = items.isNotEmpty && num * pageLen < total;
  return BilibiliReplyPage(
    list: items,
    total: bilibiliTotalAtLeast(total, items.length),
    page: num,
    hasMore: hasMore,
  );
}

/// 评论行数组 → 评论列表；[seen] 非空时按 id 去重（保留首次出现）。
List<BilibiliComment> _parseComments(Object? raw, {Set<String>? seen}) {
  final comments = <BilibiliComment>[];
  for (final row in bilibiliRows(raw)) {
    final comment = _parseComment(row);
    if (comment == null) continue;
    if (seen != null && !seen.add(comment.id)) continue;
    comments.add(comment);
  }
  return comments;
}

BilibiliComment? _parseComment(Map<String, dynamic> row) {
  final id = row['rpid']?.toString() ?? row['rpid_str']?.toString() ?? '';
  if (id.isEmpty) return null;

  final member = row['member'];
  final userName = member is Map ? bilibiliPlainText(member['uname']) : '';
  if (userName.isEmpty) return null;

  final content = row['content'];
  final text = content is Map ? bilibiliPlainText(content['message']) : '';
  if (text.isEmpty) return null;
  final emotes = content is Map
      ? _parseEmotes(content)
      : const <BilibiliCommentEmote>[];
  final images = content is Map
      ? _parseImages(content)
      : const <BilibiliCommentImage>[];

  final control = row['reply_control'];
  final rawLocation = control is Map
      ? bilibiliPlainText(control['location'])
      : '';
  final location = rawLocation.replaceFirst(RegExp(r'^IP属地[：:]\s*'), '');
  final ctime = bilibiliInt(row['ctime']);
  final replies = _parseComments(row['replies']);

  return BilibiliComment(
    id: id,
    userName: userName,
    avatar: member is Map ? bilibiliHttpsUrl(member['avatar']) : null,
    text: text,
    location: location.isEmpty ? null : location,
    timeMs: ctime == null || ctime <= 0 ? null : ctime * 1000,
    likedCount: bilibiliInt(row['like']) ?? 0,
    replyTotal:
        bilibiliInt(row['rcount']) ??
        bilibiliInt(row['count']) ??
        replies.length,
    replies: replies,
    userId: bilibiliIdText(member is Map ? member['mid'] : null),
    liked: bilibiliInt(row['action']) == 1,
    rootId: bilibiliIdText(row['root']),
    parentId: bilibiliIdText(row['parent']),
    level: bilibiliInt(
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
        width: bilibiliInt(entry['img_width']) ?? 0,
        height: bilibiliInt(entry['img_height']) ?? 0,
      ),
    );
  }
  return images;
}
