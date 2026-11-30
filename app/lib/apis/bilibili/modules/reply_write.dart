// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili 评论写操作：发表 / 楼中楼回复、点赞 / 取消、删除。
///
/// 全部要求网页登录态（`SESSDATA` + `bili_jct`），`csrf` 作为表单字段提交；
/// 三个端点（`/x/v2/reply/add`、`/action`、`/del`）都不走 WBI 签名，与官方
/// Web 端一致。业务码仍由 [bilibiliData] 统一分类（登录 / 风控 / 限流）。
///
/// 协议参考：官方 Web 端表单字段；本目录为独立 Dart 实现，未复制上游源码。
library;

import '../core/request.dart';

/// 单条评论最大字符数（官方 Web 端限制）。
const kBilibiliCommentMaxLength = 1000;

/// 发表评论 / 楼中楼回复；返回新评论 rpid（响应缺字段时为 null）。
///
/// [root] / [parent] 传 `'0'` 即根评论；回复楼内评论时 root = 根评论 rpid、
/// parent = 被回复评论 rpid（回复顶层评论时两者相同）。
Future<String?> bilibiliSendReply(
  BilibiliRequest request, {
  required String aid,
  required String message,
  String root = '0',
  String parent = '0',
}) async {
  final oid = _positiveId(aid, 'comment target');
  final text = message.trim();
  if (text.isEmpty) {
    throw const BilibiliApiException(
      'Bilibili comment message is empty.',
      kind: BilibiliErrorKind.invalidRequest,
    );
  }
  if (text.runes.length > kBilibiliCommentMaxLength) {
    throw const BilibiliApiException(
      'Bilibili comment message is too long.',
      kind: BilibiliErrorKind.invalidRequest,
    );
  }
  final data = bilibiliData(
    await request.postForm(
      '/x/v2/reply/add',
      fields: {
        'type': '1',
        'oid': '$oid',
        'message': text,
        'root': '${_replyId(root, 'root id')}',
        'parent': '${_replyId(parent, 'parent id')}',
        'plat': '1',
        // 官方 Web 端固定携带的来源标记（风控识别用，无业务副作用）。
        'gaia_source': 'main_web',
        'statistics': '{"appId":100,"platform":5}',
        'csrf': _csrf(request),
      },
    ),
  );
  final rpid = data['rpid'] ?? data['rpid_str'];
  return rpid?.toString();
}

/// 点赞 / 取消点赞（`action=1` / `0`）。
Future<void> bilibiliSetReplyLiked(
  BilibiliRequest request, {
  required String aid,
  required String rpid,
  required bool liked,
}) async {
  final oid = _positiveId(aid, 'comment target');
  final id = _positiveId(rpid, 'comment id');
  bilibiliData(
    await request.postForm(
      '/x/v2/reply/action',
      fields: {
        'type': '1',
        'oid': '$oid',
        'rpid': '$id',
        'action': liked ? '1' : '0',
        'csrf': _csrf(request),
      },
    ),
  );
}

/// 删除自己发表的评论（服务端自行鉴权）。
Future<void> bilibiliDeleteReply(
  BilibiliRequest request, {
  required String aid,
  required String rpid,
}) async {
  final oid = _positiveId(aid, 'comment target');
  final id = _positiveId(rpid, 'comment id');
  bilibiliData(
    await request.postForm(
      '/x/v2/reply/del',
      fields: {
        'type': '1',
        'oid': '$oid',
        'rpid': '$id',
        'csrf': _csrf(request),
      },
    ),
  );
}

String _csrf(BilibiliRequest request) {
  final csrf = request.csrf;
  if (csrf == null || csrf.isEmpty || !request.canComment) {
    throw const BilibiliApiException(
      'Bilibili sign-in is required.',
      kind: BilibiliErrorKind.authRequired,
      code: -101,
    );
  }
  return csrf;
}

int _positiveId(String raw, String what) {
  final value = int.tryParse(raw.trim());
  if (value == null || value <= 0) {
    throw BilibiliApiException(
      'Invalid Bilibili $what.',
      kind: BilibiliErrorKind.invalidRequest,
    );
  }
  return value;
}

/// 回复目标 id：空串按根评论（0）处理；非法值直接拒绝，避免误发成根评论。
int _replyId(String raw, String what) {
  final text = raw.trim();
  if (text.isEmpty) return 0;
  final value = int.tryParse(text);
  if (value == null || value < 0) {
    throw BilibiliApiException(
      'Invalid Bilibili $what.',
      kind: BilibiliErrorKind.invalidRequest,
    );
  }
  return value;
}
