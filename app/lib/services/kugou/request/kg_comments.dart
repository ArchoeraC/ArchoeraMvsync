// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kugou_request.dart';

/// ── 歌曲评论（commentsv2/getCommentWithLike，无需登录/签名） ────────

/// 评论网关
const kgCommentUrl = 'https://mcomment.kugou.com/index.php';

/// 歌曲评论固定 code（对齐安卓逆向：code=fc4be23b4e972707f36b8a828a93ba8a）
const kgCommentCode = 'fc4be23b4e972707f36b8a828a93ba8a';

/// 评论接口伪装 UA（Android COMMENT 通道）
const kgCommentUa = 'Android810-AndroidPhone-10659-14-0-COMMENT-wifi';

/// 获取歌曲评论（POST mcomment.kugou.com/index.php）。
///
/// 参数：`r=commentsv2/getCommentWithLike&code=<歌曲code>&p=<页>&pagesize=<每页>`，
/// body 为 `extdata=<歌曲hash>`。返回原始响应（list/count/current_page 等）。
Future<Map<String, dynamic>> kgComments(
  String hash, {
  int page = 1,
  int pagesize = 20,
}) async {
  final client = HttpClient();
  try {
    final query =
        'r=commentsv2/getCommentWithLike'
        '&code=$kgCommentCode'
        '&p=$page'
        '&pagesize=$pagesize'
        '&platform=android';
    final req = await client
        .postUrl(Uri.parse('$kgCommentUrl?$query'))
        .timeout(const Duration(seconds: 10));
    req.headers.set(HttpHeaders.userAgentHeader, kgCommentUa);
    req.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/x-www-form-urlencoded',
    );
    req.write('extdata=$hash');
    final res = await req.close().timeout(const Duration(seconds: 10));
    final bytes = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    if (res.statusCode != 200) {
      throw KgApiException(currentL10n().kgErrCommentHttp(status: res.statusCode));
    }
    final body = jsonDecode(utf8.decode(bytes));
    if (body is! Map<String, dynamic>) {
      throw KgApiException(currentL10n().kgErrCommentBadBody(body: '$body'));
    }
    return body;
  } finally {
    client.close(force: true);
  }
}
