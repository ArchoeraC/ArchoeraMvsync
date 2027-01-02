// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 歌单 / 排行榜 / 评论。
///
/// - 歌单详情：`nplserver.kuwo.cn/pl.svc?op=getlistinfo`（标准 JSON，`musiclist`）；
/// - 榜单目录：榜单目录页 SSR 数据里的 `bangMenu:[{name:"官方",list:[…]}]`；
/// - 榜单歌曲：`kbangserver.kuwo.cn/ksong.s`（旧版 `'JSON'`，`musiclist`）；
/// - 评论：`ncomment.kuwo.cn/com.s`（标准 JSON，`//` 注释式时间戳为秒）。
library;

import '../core/config.dart';
import '../core/parse.dart';
import '../core/request.dart';
import '../core/session.dart';
import 'search.dart';
import '../../../l10n/l10n.dart' show currentL10n;

/// 榜单条目（榜单目录）。
class KwRank {
  const KwRank({
    required this.id,
    required this.name,
    this.intro = '',
    this.cover,
    this.group = '',
    this.updateAt = '',
  });

  final String id;
  final String name;
  final String intro;
  final String? cover;

  /// 分组名（官方 / 特色 等）。
  final String group;
  final String updateAt;
}

/// 歌单详情（元信息 + 曲目）。
class KwPlaylistDetail {
  const KwPlaylistDetail({
    required this.id,
    required this.name,
    required this.songs,
    this.cover,
    this.creator = '',
    this.intro = '',
    this.trackCount = 0,
    this.playCount = 0,
  });

  final String id;
  final String name;
  final String? cover;
  final String creator;
  final String intro;
  final int trackCount;
  final int playCount;
  final List<KwSong> songs;
}

/// 歌单详情（按 `pid`，`pn`/`rn` 分页）。
///
/// 参数口径：`keyset=pl2012` + `vipver=1` 缺一不可——缺 `vipver`（或
/// `keyset`）时服务端只回 `total` 而 `musiclist` 恒为空，表现成「收藏的
/// 歌单永远没有歌」（2026-12-15 实测）。`encode=utf-8` / `src=pc_kwmusic`
/// 取客户端 `CMyPlaylistPage::_QueryMylistIntroduction` 的原样模板。
///
/// 客户端只要简介时用 `pn=0&rn=0`（不拉歌曲）；这里 `limit=0` 即同义。
Future<KwPlaylistDetail> kwPlaylistDetail(
  String playlistId, {
  int page = 0,
  int limit = 100,
  KwPlaylistDetail? previous,
}) async {
  final uid = kwUid();
  final body = await kwGetJson(
    kwBuildUrl(kwPlaylistDetailUrl, {
      'op': 'getlistinfo',
      'pid': playlistId,
      'loginuid': uid,
      'uid': uid,
      'pn': '$page',
      'rn': '$limit',
      'encode': 'utf-8',
      'keyset': 'pl2012',
      'src': 'pc_kwmusic',
      'vipver': '1',
    }),
    path: 'playlist/detail',
  );
  final songs = <KwSong>[
    if (previous != null) ...previous.songs,
  ];
  final seen = <String>{for (final s in songs) s.rid};
  for (final song in kwSongsFromBody(body)) {
    if (!seen.add(song.rid)) continue;
    songs.add(song);
  }
  final total = kwInt(body['total'] ?? body['validtotal'] ?? body['songnum']);
  return KwPlaylistDetail(
    id: playlistId,
    name: decodeKwText(body['title']).isEmpty
        ? (previous?.name ?? '')
        : decodeKwText(body['title']),
    cover: kwCover((body['pic'] ?? previous?.cover)?.toString()),
    creator: decodeKwText(body['uname']),
    intro: decodeKwText(body['info']),
    trackCount: total == 0 ? songs.length : total,
    playCount: kwInt(body['playnum']),
    songs: songs,
  );
}

// ── 收藏的歌单（`pl.svc?op=getlikeinfo`） ────────────────────────────

/// 收藏的歌单解析结果。
class KwLikedPlaylists {
  const KwLikedPlaylists({
    required this.items,
    required this.total,
    required this.error,
  });

  final List<KwPlaylist> items;

  /// 服务端 `total`（`total < 1` 表示「空但成功」）。
  final int total;

  /// 失败原因（`result != "ok"` 时服务端给的 `reason`，如 `USER_INVALID`）；
  /// 成功为空串。
  final String error;

  bool get ok => error.isEmpty;

  /// 是否登录态失效（`USER_INVALID` → 需要重新登录）。
  bool get sessionInvalid => error == 'USER_INVALID';
}

/// 收藏的歌单列表（`getlikeinfo`，**明文参数，无 DES**）。
///
/// 客户端 `FavListsFetcher`（`0x103a8eb0`）的等价请求：
///
/// ```
/// GET {favlistshost}/pl.svc?op=getlikeinfo&encode=utf-8&uid=<uid>&sid=<sid>
///     &pn=undefined&rn=1000000&type=PLAYLIST
/// ```
///
/// - `favlistshost` 默认 `http://nplserver.kuwo.cn`；
/// - `rn=1000000` 一次拉全量（客户端不分页）；
/// - 成功判定是 **`result == "ok"`**（注意与登录的 `succ` 不同）；
/// - `total < 1` 视为「空但成功」；
/// - 条目字段：`id` / `muiscnum`（**服务端拼写如此**，不是 `musicnum`）/
///   `state` / `uid` / `name` / `pic` / `uname` / `intro`。
///
/// 未登录或 sid 失效时服务端回 `{"result":"fail","reason":"USER_INVALID"}`，
/// 这里不抛异常（收藏页要区分「空」与「登录失效」）。
Future<KwLikedPlaylists> kwLikedPlaylists({
  String? uid,
  String? sid,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final body = await kwGetJson(
    kwBuildUrl(kwPlaylistDetailUrl, {
      'op': 'getlikeinfo',
      'encode': 'utf-8',
      'uid': uid ?? kwUid(),
      'sid': sid ?? kwSid(),
      // 客户端原样带 `pn=undefined`：服务端按 `rn` 一次给全量。
      'pn': 'undefined',
      'rn': '1000000',
      'type': 'PLAYLIST',
    }),
    path: 'playlist/liked',
    timeout: timeout,
  );
  final result = (body['result'] ?? '').toString();
  final list = body['abslist'];
  final items = <KwPlaylist>[];
  if (list is List) {
    for (final raw in list.whereType<Map>()) {
      final item = kwLikedPlaylistFromJson(Map<String, dynamic>.from(raw));
      if (item != null) items.add(item);
    }
  }
  final total = kwInt(body['total']);
  if (result != 'ok') {
    return KwLikedPlaylists(
      items: const [],
      total: 0,
      error: (body['reason'] ?? result).toString(),
    );
  }
  return KwLikedPlaylists(
    items: items,
    total: total == 0 ? items.length : total,
    error: '',
  );
}

/// `getlikeinfo` 的 `abslist` 条目 → [KwPlaylist]。
KwPlaylist? kwLikedPlaylistFromJson(Map<String, dynamic> raw) {
  final id = kwInt(raw['id']).toString();
  final name = decodeKwText(raw['name']);
  if (id.isEmpty || id == '0' || name.isEmpty) return null;
  return KwPlaylist(
    id: id,
    name: name,
    cover: kwCover(raw['pic']?.toString()),
    creator: decodeKwText(raw['uname']),
    // 服务端字段拼写是 `muiscnum`（文档已确认，按原样解析）。
    trackCount: kwInt(raw['muiscnum'] ?? raw['musicnum']),
    intro: decodeKwText(raw['intro']),
  );
}

/// 榜单目录（`bangMenu` 内嵌在 `rankList` 页面的 `window.__NUXT__` 里）。
Future<List<KwRank>> kwRankList() async {
  final html = await kwHttpGet(
    kwRankPageUrl,
    headers: const {'Referer': kwRankPageUrl},
    timeout: const Duration(seconds: 15),
  );
  return _parseBangMenu(html);
}

List<KwRank> _parseBangMenu(String html) {
  final start = html.indexOf('bangMenu:[');
  if (start < 0) return const [];
  final end = _matchBracket(html, html.indexOf('[', start));
  if (end < 0) return const [];
  final source = html.substring(start + 'bangMenu:'.length, end + 1);
  final out = <KwRank>[];
  // 分组：{name:"官方",list:[{…},{…}]}
  final groupRe = RegExp(r'\{name:"([^"]*)",list:\[', multiLine: true);
  for (final group in groupRe.allMatches(source)) {
    final groupName = group.group(1) ?? '';
    var pos = group.end - 1;
    while (true) {
      final open = source.indexOf('{', pos);
      if (open < 0) break;
      final close = _matchBrace(source, open);
      if (close < 0) break;
      final item = source.substring(open, close + 1);
      final rank = _parseRankItem(item, groupName);
      if (rank != null) out.add(rank);
      pos = close + 1;
    }
  }
  return out;
}

int _matchBracket(String text, int open) {
  if (open < 0) return -1;
  var depth = 0;
  for (var i = open; i < text.length; i++) {
    final c = text[i];
    if (c == '[') depth++;
    if (c == ']') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

int _matchBrace(String text, int open) {
  if (open < 0) return -1;
  var depth = 0;
  for (var i = open; i < text.length; i++) {
    final c = text[i];
    if (c == '{') depth++;
    if (c == '}') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

KwRank? _parseRankItem(String item, String group) {
  final id = RegExp(r'\bid:"(\d+)"').firstMatch(item)?.group(1) ?? '';
  final name = RegExp(r'\bname:"([^"]*)"').firstMatch(item)?.group(1) ?? '';
  if (id.isEmpty || name.isEmpty) return null;
  final intro =
      RegExp(r'\bintro:"([^"]*)"').firstMatch(item)?.group(1) ?? '';
  var pic = RegExp(r'\bpic:"([^"]*)"').firstMatch(item)?.group(1) ?? '';
  pic = pic
      .replaceAll(r'\/', '/')
      .replaceAll(r'\u002F', '/');
  return KwRank(
    id: id,
    name: name,
    group: group,
    intro: decodeKwText(intro),
    cover: kwCover(pic, 300),
  );
}

/// 榜单歌曲（分页；按榜单名次顺序返回）。
Future<KwSearchPage<KwSong>> kwRankSongs(
  String rankId, {
  int page = 0,
  int limit = 100,
}) async {
  final body = await kwGetLegacyJson(
    kwBuildUrl(kwRankSongsUrl, {
      'from': 'pc',
      'fmt': 'json',
      'pn': '$page',
      'rn': '$limit',
      'type': 'bang',
      'data': 'content',
      'id': rankId,
      'show_copyright_off': '1',
      'pcmp4': '1',
    }),
    headers: const {'Referer': kwRankPageUrl},
    path: 'rank/songs',
  );
  final items = kwSongsFromBody(body);
  final total = kwInt(body['num']);
  return KwSearchPage(
    items: items,
    total: total == 0 ? items.length : total,
    hasMore: total > (page + 1) * limit || (total == 0 && items.length >= limit),
  );
}

/// 热门单曲（热歌榜前 [limit] 首）。
Future<List<KwSong>> kwHotSongs({int limit = 100}) async {
  final page = await kwRankSongs(kwHotRankId, page: 0, limit: limit);
  return page.items;
}

// ── 评论 ─────────────────────────────────────────────────────────────

/// 单条评论。
class KwComment {
  const KwComment({
    required this.id,
    required this.userName,
    required this.text,
    this.userId = '',
    this.avatar,
    this.likedCount = 0,
    this.replyTotal = 0,
    this.timeMs,
    this.reply = const [],
  });

  final String id;
  final String userId;
  final String userName;
  final String? avatar;
  final String text;
  final int likedCount;
  final int replyTotal;

  /// 发表时间（毫秒）。
  final int? timeMs;

  /// 首条楼内回复（展示用；完整回复由 `get_reply_comment` 拉取）。
  final List<KwComment> reply;
}

/// 评论分页。
class KwCommentPage {
  const KwCommentPage({
    required this.list,
    required this.total,
    required this.page,
    required this.limit,
  });

  final List<KwComment> list;
  final int total;
  final int page;
  final int limit;

  bool get hasMore => page * limit < total && list.isNotEmpty;
}

/// 拉取评论（[hot] 为真取热门，否则最新）。
Future<KwCommentPage> kwComments(
  String sid, {
  bool hot = false,
  int page = 1,
  int limit = 20,
}) async {
  final body = await kwGetJson(
    kwBuildUrl(kwCommentUrl, {
      'f': 'web',
      'type': hot ? 'get_rec_comment' : 'get_comment',
      'aapiver': '1',
      'prod': kwCommentProd,
      'digest': '15',
      'start': '${(page - 1) * limit}',
      'msgflag': '1',
      'count': '$limit',
      'newver': '3',
      'uid': '0',
      'sid': sid,
    }),
    headers: const {
      'User-Agent': 'Dalvik/2.1.0 (Linux; U; Android 9;)',
      'Referer': 'https://www.kuwo.cn/',
    },
    path: 'comment',
  );
  final code = kwInt(body['code']);
  if (code != 200) {
    throw KwApiException(
      (body['msg'] ?? currentL10n().kwErrCommentApi(code: code)).toString(),
      path: 'comment',
    );
  }
  final raw = hot ? body['hot_comments'] : body['comments'];
  final list = <KwComment>[];
  if (raw is List) {
    for (final item in raw.whereType<Map>()) {
      final c = kwCommentFromJson(Map<String, dynamic>.from(item));
      if (c != null) list.add(c);
    }
  }
  final total = kwInt(
    hot ? body['hot_comments_counts'] : body['comments_counts'],
  );
  return KwCommentPage(
    list: list,
    total: total,
    page: page,
    limit: limit,
  );
}

/// 拉取某条评论的楼内回复。
Future<List<KwComment>> kwCommentReplies(
  String sid,
  String commentId, {
  int page = 1,
  int limit = 20,
}) async {
  final body = await kwGetJson(
    kwBuildUrl(kwCommentUrl, {
      'f': 'web',
      'type': 'get_reply_comment',
      'aapiver': '1',
      'prod': kwCommentProd,
      'digest': '15',
      'start': '${(page - 1) * limit}',
      'msgflag': '1',
      'count': '$limit',
      'newver': '3',
      'uid': '0',
      'sid': sid,
      'commentId': commentId,
    }),
    headers: const {
      'User-Agent': 'Dalvik/2.1.0 (Linux; U; Android 9;)',
      'Referer': 'https://www.kuwo.cn/',
    },
    path: 'comment/reply',
  );
  final raw = body['comments'] ?? body['reply_comments'];
  final list = <KwComment>[];
  if (raw is List) {
    for (final item in raw.whereType<Map>()) {
      final c = kwCommentFromJson(Map<String, dynamic>.from(item));
      if (c != null) list.add(c);
    }
  }
  return list;
}

/// 评论条目 JSON → [KwComment]。
KwComment? kwCommentFromJson(Map<String, dynamic> json) {
  final id = (json['id'] ?? '').toString();
  if (id.isEmpty) return null;
  final children = json['child_comments'];
  return KwComment(
    id: id,
    userId: (json['u_id'] ?? '').toString(),
    userName: decodeKwText(json['u_name']).isEmpty
        ? currentL10n().commentAnonymousUser
        : decodeKwText(json['u_name']),
    avatar: kwCover((json['u_pic'] ?? '').toString(), 100),
    text: decodeKwText(json['msg']),
    likedCount: kwInt(json['like_num']),
    replyTotal: kwInt(json['child_comment_count']),
    timeMs: _commentTime(json['time']),
    reply: children is List
        ? [
            for (final c in children.whereType<Map>())
              ?kwCommentFromJson(Map<String, dynamic>.from(c)),
          ].take(1).toList()
        : const [],
  );
}

int? _commentTime(Object? raw) {
  final seconds = kwInt(raw);
  if (seconds <= 0) return null;
  return seconds * 1000;
}
