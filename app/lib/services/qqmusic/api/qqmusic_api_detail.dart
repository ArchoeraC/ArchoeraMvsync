// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../qqmusic_api.dart';

/// 歌单 / 专辑 / 歌手 / 榜单详情与评论。
mixin _QqDetailMixin on _QqMusicApiBase {
  // ── 歌单 / 专辑 / 歌手 / 榜单详情 ────────────────────────────────────

  /// 歌单全量曲目（song_list，c.y.qq.com GET）。
  Future<List<Track>> playlistTracks(String disstid, {String? cover}) async {
    final body = await qmCall('song_list', {'id': disstid});
    if (body is! Map) return const [];
    final raw = _extractList(body, 'songs');
    return raw.map((s) => _toTrack(s, cover: cover)).toList();
  }

  /// 专辑曲目（album，music.musichallAlbum.AlbumSongList）。
  Future<List<Track>> albumTracks(String albumMid) async {
    final body = await qmCall('album', {'mid': albumMid});
    if (body is! Map) return const [];
    final raw = _extractList(body, 'songs');
    return raw.map((s) => _toTrack(s, cover: qqCover(albumMid))).toList();
  }

  /// 歌手热门曲目（artist，GetSingerSongList）。
  Future<List<Track>> artistSongs(String artistMid) async {
    final body = await qmCall('artist', {'mid': artistMid, 'limit': 50});
    if (body is! Map) return const [];
    final raw = _extractList(body, 'songs');
    return raw.map(_toTrack).toList();
  }

  /// 榜单曲目（leaderboard，musicToplist.ToplistInfoServer）。
  Future<List<Track>> leaderboardTracks(String topid, {int limit = 50}) async {
    final body = await qmCall('leaderboard', {'topid': topid, 'limit': limit});
    if (body is! Map) return const [];
    final raw = _extractList(body, 'songs');
    return raw.map(_toTrack).toList();
  }

  // ── 评论 ────────────────────────────────────────────────────────────

  /// QM 歌曲评论（`music.globalComment.CommentRead`）。
  ///
  /// 官方接口**读取需登录态**（访客返回 `request.code=10000` 空列表），
  /// 未登录由调用方先引导登录。[hot] 热门 / 最新两 Tab。
  Future<NeteaseCommentPage> songComments(
    String mid, {
    int page = 1,
    int limit = 20,
    bool hot = false,
  }) async {
    if (mid.isEmpty) {
      return NeteaseCommentPage(
        list: const [],
        total: 0,
        page: page,
        limit: limit,
      );
    }
    return _guard(() async {
      final body = await qmCall('comment', {
        'id': mid,
        'type': hot ? 'hot' : 'new',
        'page': page,
        'limit': limit,
      });
      final raw = _extractList(body, 'comments');
      return NeteaseCommentPage(
        list: raw.map(_toComment).toList(),
        total: _extractTotal(body),
        page: page,
        limit: limit,
      );
    });
  }
}

/// QM 评论项 → [NeteaseComment]（`CmId/Nick/Avatar/Content/PraiseNum/PubTime/SubComments`）。
NeteaseComment _toComment(Map<String, dynamic> c) {
  final avatar = c['Avatar']?.toString() ?? '';
  final pubTime = int.tryParse('${c['PubTime'] ?? ''}') ?? 0;
  final subs = c['SubComments'];
  return NeteaseComment(
    id: c['CmId']?.toString() ?? '',
    userName: c['Nick']?.toString() ?? '',
    avatar: avatar.isEmpty ? null : avatar,
    text: c['Content']?.toString() ?? '',
    likedCount: (c['PraiseNum'] as num?)?.toInt() ?? 0,
    time: pubTime > 0 ? pubTime * 1000 : null,
    replyTotal: subs is List ? subs.length : 0,
    reply: subs is List
        ? subs
              .whereType<Map>()
              .map((m) => _toComment(Map<String, dynamic>.from(m)))
              .toList()
        : const [],
  );
}
