// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kuwo_api.dart';

/// 歌词 / 评论（协议层取流 + 歌词解码）。
mixin _KuwoPlaybackMixin on _KuwoApiBase {
  /// 解析可播放直链。
  ///
  /// 先走带账号态的 PC DES 协议（`nmobi.kuwo.cn`，实测未登录也能拿到真实
  /// 码率，VIP 档要看账号权益），该档无权益 / 链路报错再走免登录明文链路
  /// （`mobi.kuwo.cn`，服务端会降级，但至少能播）。两者都无效 → null。
  ///
  /// [quality] 为档位（lq/sq/hq/lossless/hi-res）；内部按请求档**只降不升**
  /// 依次尝试：高码率无权益时继续往下试，而不是直接跳到另一条链路。
  Future<String?> resolvePlayUrl(Track track, {String quality = 'hq'}) async {
    final rid = _ridOf(track);
    if (rid.isEmpty) return null;
    Object? lastError;
    for (final level in _levelsFor(quality)) {
      final info = await _tryFetch(rid, level, onError: (e) => lastError = e);
      if (info != null) return info.url;
    }
    final error = lastError;
    if (error != null) throw error;
    return null;
  }

  /// 取流并给出实际档位（播放成功后回填「实际最高档」用）。
  Future<KwAudioInfo?> resolveAudioInfo(
    Track track, {
    String quality = 'hq',
  }) async {
    final rid = _ridOf(track);
    if (rid.isEmpty) return null;
    for (final level in _levelsFor(quality)) {
      final info = await _tryFetch(rid, level, onError: (_) {});
      if (info != null) return info;
    }
    return null;
  }

  /// 歌词（按 rid 直取；逐字优先，无则回退行级）。
  Future<KwLyricResult?> lyric(String rid) => kwLyricByRid(rid);

  /// 歌词（按歌名 + 歌手搜索后取；[rid] 命中则直接用）。
  Future<KwLyricResult?> lyricByQuery(
    String title, {
    String? artist,
    String? rid,
    bool preferRich = true,
  }) => kwLyricByQuery(
    title,
    artist: artist,
    rid: rid,
    preferRich: preferRich,
  );

  /// 评论（[hot] 为真取热门，否则最新；页号 1 起）。
  Future<KwCommentPage> comments(
    String rid, {
    bool hot = false,
    int page = 1,
    int limit = 20,
  }) => kwComments(rid, hot: hot, page: page, limit: limit);

  /// 楼内回复。
  Future<List<KwComment>> replies(
    String rid,
    String commentId, {
    int page = 1,
    int limit = 20,
  }) => kwCommentReplies(rid, commentId, page: page, limit: limit);

  /// 评论（宿主评论弹窗用的归一形态）。
  Future<NeteaseCommentPage> commentPage(
    String rid, {
    required bool hot,
    required int page,
  }) async {
    final result = await kwComments(rid, hot: hot, page: page);
    return NeteaseCommentPage(
      list: result.list.map(_commentToTile).toList(),
      total: result.total,
      page: result.page,
      limit: result.limit,
    );
  }

  /// 单档取流：账号链路 → 免登录链路。
  ///
  /// 账号链路只要给出**非占位**结果就采信；只有「该档无权益 / 链路报错」
  /// 才落到免登录明文链路（服务端会进一步降级）。
  Future<KwAudioInfo?> _tryFetch(
    String rid,
    String level, {
    required void Function(Object error) onError,
  }) async {
    try {
      final signed = await kwFetchSigned(rid: rid, quality: level);
      if (signed != null) return signed;
    } catch (e) {
      // 账号链路失败不致命：免登录链路还能播（只是档位更低）。
      onError(e);
    }
    try {
      return await kwFetchPlain(rid: rid, quality: level);
    } catch (e) {
      onError(e);
      return null;
    }
  }

  /// 取云端「我喜欢」列表（`type == MYFAVORITE`）；不存在返回 null。
  ///
  /// `pl3_add` / `pl3_delete` 的 `pid` 只能来自这里——它与旧接口
  /// `getlikeinfo` 的 `abslist[].id`（公开歌单）不是一回事。
  Future<KwCloudList?> myFavoriteList() async {
    final l10n = currentL10n();
    if (!kwLoggedIn) throw KwApiException(l10n.kwErrLikedNotLoggedIn);
    final lists = await kwCloudUserLists();
    if (!lists.response.ok) {
      throw KwApiException(
        l10n.kwErrLikedSyncFailed(
          errcode: lists.response.errcode,
          reason: lists.response.reason.isEmpty
              ? ''
              : ' ${lists.response.reason}',
        ),
        path: 'cloud/pl3_getuserlists',
      );
    }
    for (final list in lists.lists) {
      if (list.isMyFavorite) return list;
    }
    return null;
  }

  /// 红心 / 取消红心（`pl3_add` / `pl3_delete`）。
  ///
  /// 请求体按客户端 `Json::FastWriter` 复刻：`{"data":[rid],"pid":<pid>,"pos":0}\n`
  /// （删除无 `pos`）。`pid` 由 [myFavoriteList] 现取——客户端本地 `pid==0`
  /// 时根本不发请求，这里同样先解析再写。
  ///
  /// [rid] 接受 `123` / `MUSIC_123` / `MP3_123`（前缀会被剥掉）。
  Future<void> setFavorite(String rid, {required bool like}) async {
    final l10n = currentL10n();
    final favorite = await myFavoriteList();
    if (favorite == null) {
      throw KwApiException(l10n.kwErrNoLikedList, path: 'cloud/pl3_add');
    }
    final response = await kwCloudSetFavorite(
      like: like,
      rids: [rid],
      pid: favorite.pid,
    );
    if (!response.ok) {
      throw KwApiException(
        l10n.kwErrLikedWriteFailed(
          action: like ? l10n.commonLike : l10n.commonUnlike,
          errcode: response.errcode,
          reason: response.reason.isEmpty ? '' : ' ${response.reason}',
        ),
        path: like ? 'cloud/pl3_add' : 'cloud/pl3_delete',
      );
    }
  }

  /// 「我喜欢」云列表同步（`pl3_getuserlists` → `pl3_getlist`）。
  ///
  /// 「我喜欢」不是独立接口，而是云列表里 `type == MYFAVORITE` 的特殊歌单：
  ///
  /// 1. `pl3_getuserlists` 拉用户全部列表，找 `MYFAVORITE` 的 `pid` / `sig`；
  /// 2. `pl3_getlist&pid=…&sig=…` 拉歌曲（不带 `pn` 一次返回整张列表）。
  ///
  /// 失败语义：未登录直接抛 [KwApiException]；新云未开通（`errcode != 0`）同样
  /// 抛错，**不静默返回空列表**——否则会被当成「我没有收藏过任何歌」。
  Future<List<Track>> likedTracks() async {
    final l10n = currentL10n();
    if (!kwLoggedIn) throw KwApiException(l10n.kwErrLikedNotLoggedIn);
    final favorite = await myFavoriteList();
    if (favorite == null) {
      // 新账号 / 未使用过「我喜欢」：服务端不返回该列表，视为空但不是错误。
      return const [];
    }
    final tracks = <Track>[];
    void collect(List<dynamic> songs) {
      for (final raw in songs.whereType<Map>()) {
        final song = kwSongFromCloudSong(Map<String, dynamic>.from(raw));
        if (song != null) tracks.add(kuwoSongToTrack(song));
      }
    }

    final first = await kwCloudListSongs(favorite);
    if (!first.response.ok) {
      throw KwApiException(
        l10n.kwErrLikedFetchFailed(
          errcode: first.response.errcode,
          reason: first.response.reason.isEmpty
              ? ''
              : ' ${first.response.reason}',
        ),
        path: 'cloud/pl3_getlist',
      );
    }
    collect(first.page.songs);
    // `pagenum` 为总页数；只有 > 1 时才需要补拉后续页（上限防御死循环）。
    final totalPages = first.page.pagenum.clamp(0, 500);
    for (var pn = 2; pn <= totalPages; pn++) {
      final page = await kwCloudListSongs(favorite, pn: pn);
      if (!page.response.ok) {
        throw KwApiException(
          l10n.kwErrLikedPageFetchFailed(
            page: pn,
            errcode: page.response.errcode,
          ),
          path: 'cloud/pl3_getlist',
        );
      }
      if (page.page.songs.isEmpty) break;
      collect(page.page.songs);
    }
    return tracks;
  }

  String _ridOf(Track track) {
    final rid = track.kuwo?.rid ?? '';
    if (rid.isNotEmpty) return rid;
    // 历史 / 收藏快照早于 `kuwo` 字段时只有 id。
    return track.source == kwSourceId ? track.id : '';
  }
}

/// KW 评论 → 宿主评论条目。
///
/// KW 没有点赞/回复/删除的开放接口：能力位全关，这里只保证展示字段齐全
/// （正文、昵称、头像、时间、赞数、楼内首条回复）。
NeteaseComment _commentToTile(KwComment comment) => NeteaseComment(
  id: comment.id,
  userId: comment.userId.isEmpty ? null : comment.userId,
  userName: comment.userName,
  avatar: comment.avatar,
  text: comment.text,
  time: comment.timeMs,
  likedCount: comment.likedCount,
  replyTotal: comment.replyTotal,
  reply: comment.reply.map(_commentToTile).toList(),
);

/// 档位降级序：请求档往下取（`hq` → hq/sq/lq）。
List<String> _levelsFor(String quality) {
  const order = ['lq', 'sq', 'hq', 'lossless', 'hi-res'];
  final start = order.indexOf(quality);
  if (start < 0) return const ['hq'];
  return order.sublist(0, start + 1).reversed.toList(growable: false);
}

/// 歌词管线入口：把 [Track] 映射到 KW 歌词（供 `KuwoLyricSource` 调用）。
///
/// 本源曲目按 rid 直取；其它源（自动换源 / 歌词补全）用「标题 + 歌手」先搜
/// 后取。[preferRich] 决定返回逐字还是行级文本。
Future<LyricMatchResult?> kwDecodeLyricForTrack(
  Track track, {
  String? trackId,
  bool preferRich = true,
}) async {
  final KwLyricResult? result;
  if (track.source == kwSourceId) {
    final rid = track.kuwo?.rid ?? trackId ?? track.id;
    if (rid.isEmpty) return null;
    result = await kwLyricByRid(rid, preferRich: preferRich);
  } else {
    result = await kwLyricByQuery(
      track.title,
      artist: track.artists.isEmpty ? null : track.artistNames,
      preferRich: preferRich,
    );
  }
  if (result == null || result.isEmpty) return null;
  return LyricMatchResult(
    platform: kwSourceId,
    format: 'lrc',
    content: preferRich ? result.rich : result.lrc,
  );
}
