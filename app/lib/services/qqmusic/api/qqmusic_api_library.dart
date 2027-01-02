// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../qqmusic_api.dart';

/// 歌单 / 收藏 / 用户库（实验性在线红心 dirid=201 社区逆向 RPC）。
mixin _QqLibraryMixin on _QqMusicApiBase {
  /// 读「我喜欢」列表单页（favorite_list，dirid=201，登录态）。
  ///
  /// 社区 RPC 失败时回退 fcg `profile_order_songs`（纯 GET，见
  /// `modules/user_playlist.dart`），提升可用性。
  Future<Map<String, dynamic>> _favoritePage(int page, int num) async {
    try {
      final l10n = currentL10n();
      final body = await qmCall('favorite_list', {'page': page, 'num': num});
      if (body is! Map) throw QqApiException(l10n.qqErrLikedListBadResponse);
      final map = Map<String, dynamic>.from(body);
      final code = map['code'];
      if (code == 301 || map['loggedIn'] == false) {
        throw QqApiException(l10n.qqErrLoginRequired, loginRequired: true);
      }
      if (code != 200) {
        final msg = map['message']?.toString();
        throw QqApiException(
          msg?.isNotEmpty == true
              ? l10n.qqErrFavListWithMsg(msg: msg!)
              : l10n.qqErrFavReadFailed(code: int.tryParse('$code') ?? 0),
        );
      }
      return map;
    } on QqApiException catch (e) {
      if (e.loginRequired) rethrow;
      return _favoritePageViaFcg(page, num);
    } catch (_) {
      // 传输 / 超时 / 非 JSON 等异常也回退 fcg 稳定 GET（此前只捕获
      // QqApiException，导致网络类失败不会走上回退，与注释声明不符）。
      return _favoritePageViaFcg(page, num);
    }
  }

  /// fcg 回退：`profile_order_songs`（reqtype=1）→ 归一到 `favorite_list` 形状。
  Future<Map<String, dynamic>> _favoritePageViaFcg(int page, int num) async {
    final body = await _guard(
      () => qmCall('profile_order_songs', {'page': page, 'num': num}),
    );
    final raw = body is Map
        ? Map<String, dynamic>.from(body)
        : const <String, dynamic>{};
    final code = raw['code'];
    if (code == 301 || raw['loggedIn'] == false) {
      throw QqApiException(
        currentL10n().qqErrLoginRequired,
        loginRequired: true,
      );
    }
    if (code != 200) {
      final l10n = currentL10n();
      final msg = raw['message']?.toString();
      throw QqApiException(
        msg?.isNotEmpty == true
            ? l10n.qqErrFavListWithMsg(msg: msg!)
            : l10n.qqErrFavReadFailed(code: int.tryParse('$code') ?? 0),
      );
    }
    final songs = (raw['songs'] as List?) ?? const [];
    final mapped = songs.whereType<Map>().map((s) {
      final artists = (s['artists'] as List?) ?? const [];
      return <String, dynamic>{
        'mid': s['mid'],
        'id': s['id'],
        'name': s['name'],
        'artists': artists.map((n) => {'name': '$n'}).toList(),
        'album': s['album'],
        'albumMid': s['albumMid'],
        'cover': s['cover'],
        'coverOriginal': s['coverOriginal'],
        'mediaMid': s['mediaMid'],
        'duration': s['duration'],
        'size128': s['size128'],
        'size320': s['size320'],
        'sizeFlac': s['sizeFlac'],
      };
    }).toList();
    return {
      'code': 200,
      'loggedIn': true,
      'songs': mapped,
      'total': raw['total'],
      'hasMore': raw['hasMore'],
    };
  }

  /// 循环翻页收集全部收藏歌曲。
  Future<List<Track>> likedSongs() async {
    final tracks = <Track>[];
    var page = 1;
    while (page <= 60) {
      final body = await _favoritePage(page, 100);
      final songs = _extractList(body, 'songs');
      tracks.addAll(songs.map(_toTrack));
      if (body['hasMore'] != true || songs.length < 100) break;
      page++;
    }
    return tracks;
  }

  /// 轻量红心 songmid 集合（翻页只取 mid，不构造 Track；红心状态判定用，
  /// 对齐KG likedHashSet / NT likedIds 语义）。
  Future<Set<String>> likedSongmids() async {
    final mids = <String>{};
    var page = 1;
    while (page <= 60) {
      final body = await _favoritePage(page, 100);
      final songs = _extractList(body, 'songs');
      for (final s in songs) {
        final mid = (s['mid'] ?? '').toString();
        if (mid.isNotEmpty) mids.add(mid);
      }
      if (body['hasMore'] != true || songs.length < 100) break;
      page++;
    }
    return mids;
  }

  /// 用户歌单库（自建歌单 + 收藏歌单 + 我喜欢总数），供收藏页展示。
  ///
  /// 走 `fcgi` GET（见 `modules/user_playlist.dart`）；未登录返回空。
  Future<
    ({
      List<CoverItem> created,
      List<CoverItem> collected,
      int likedTotal,
      String likedCover,
    })
  >
  userLibrary() async {
    final created = await _playlistList('user_created_diss');
    final collected = await _playlistList('profile_order_playlists');
    final likedRaw = await _guard(
      () => qmCall('profile_order_songs', {'num': 1}),
    );
    final liked = likedRaw is Map
        ? Map<String, dynamic>.from(likedRaw)
        : const <String, dynamic>{};
    final total = (liked['total'] as num?)?.toInt() ?? 0;
    // 「我喜欢」无独立封面：取第一首收藏曲的专辑封面（对齐 music-lib/qq 的
    // fetchFavoriteSongsPlaylistSummary：cover = songs[0].Cover）。
    var likedCover = '';
    final likedSongs = liked['songs'];
    if (likedSongs is List &&
        likedSongs.isNotEmpty &&
        likedSongs.first is Map) {
      likedCover = (likedSongs.first as Map)['cover']?.toString() ?? '';
    }
    return (
      created: created,
      collected: collected,
      likedTotal: total,
      likedCover: likedCover,
    );
  }

  Future<List<CoverItem>> _playlistList(String module) async {
    final bodyRaw = await _guard(() => qmCall(module, {'limit': 100}));
    final body = bodyRaw is Map
        ? Map<String, dynamic>.from(bodyRaw)
        : const <String, dynamic>{};
    final raw = body['playlists'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map(
          (m) => CoverItem(
            id: '${m['id'] ?? ''}',
            title: '${m['name'] ?? ''}',
            cover: m['cover']?.toString(),
            subtitle: '${m['creator'] ?? ''}',
            trackCount: (m['trackCount'] as num?)?.toInt() ?? 0,
            source: 'qqmusic',
          ),
        )
        .toList();
  }

  /// 红心 / 取消红心（登录态，社区逆向 dirid=201 写接口，**实验性**）。
  ///
  /// - [mid]：songmid（红心键）；
  /// - [songId]：QM 歌曲数字 id（`Track.id`）。写接口按 songid 操作，
  ///   缺失时抛可读错误（不猜测、不静默跳过）。
  /// - 失败抛 [QqApiException]（message 可展示；由红心控制器回滚本地）。
  Future<void> like(String mid, {required bool like, String? songId}) async {
    final l10n = currentL10n();
    if (mid.trim().isEmpty) {
      throw QqApiException(l10n.qqErrMissingSongMidFav);
    }
    final sid = songId?.trim() ?? '';
    if (sid.isEmpty || int.tryParse(sid) == null) {
      throw QqApiException(
        like ? l10n.qqErrMissingSongIdFav : l10n.qqErrMissingSongIdUnfav,
      );
    }
    final body = await qmCall(like ? 'favorite_add' : 'favorite_remove', {
      'songId': sid,
      'mid': mid,
    });
    if (body is! Map) throw QqApiException(l10n.qqErrFavOpBadResponse);
    final code = body['code'];
    if (code == 301 || body['loggedIn'] == false) {
      throw QqApiException(l10n.qqErrLoginRequired, loginRequired: true);
    }
    if (code != 200 || body['ok'] != true) {
      final msg = body['message']?.toString();
      throw QqApiException(
        msg?.isNotEmpty == true
            ? l10n.qqErrFavFailedWithMsg(msg: msg!)
            : l10n.qqErrFavFailedUnconfirmed,
      );
    }
  }
}
