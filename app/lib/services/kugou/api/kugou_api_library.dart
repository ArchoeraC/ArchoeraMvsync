// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kugou_api.dart';

/// 歌单详情/分页、用户歌单与曲库、「我喜欢」增删与 hash 集合。
mixin _KugouLibraryMixin on _KugouApiBase, _KugouPlaybackMixin {
  /// 把歌单 id 归一成公开歌单接口需要的 `global_collection_id`。
  ///
  /// 搜索歌单（`/v1/search/special`）与旧版歌单给的是纯数字 `specialid`，
  /// 直接塞进 `global_collection_id` 会得到 `error_code=20010 invalid param`。
  /// 数字 id 先查 mobilecdn `special/info` 取 `global_specialid`（对齐
  /// SPlayer Desktop-only `apis/kugou/modules/playlist.ts` 的兼容逻辑）；
  /// 已经是 `collection_...` 的 id 原样返回。
  Future<String> _globalCollectionId(String id) async {
    final trimmed = id.trim();
    if (trimmed.isEmpty || !RegExp(r'^\d+$').hasMatch(trimmed)) {
      return trimmed;
    }
    final cached = _globalCollectionIds[trimmed];
    if (cached != null) return cached;
    final body = await kgGet(
      Uri.parse(kgSpecialInfoUrl)
          .replace(queryParameters: {'specialid': trimmed, 'format': 'json'}),
    );
    final data = body is Map<String, dynamic> ? body['data'] : null;
    final raw = data is Map
        ? (data['global_specialid'] ?? data['global_collection_id'])
        : null;
    final gid = raw?.toString().trim() ?? '';
    if (gid.isEmpty) {
      throw KgApiException(currentL10n().kgErrPlaylistNotFound(id: trimmed));
    }
    _globalCollectionIds[trimmed] = gid;
    return gid;
  }

  /// 歌单详情（v3/get_list_info）。
  Future<Map<String, dynamic>?> playlistDetail(String id) async {
    final gid = await _globalCollectionId(id);
    final resp = await _gateway(
      '/v3/get_list_info',
      method: 'POST',
      body: {
        'data': [
          {'global_collection_id': gid},
        ],
        'userid': int.tryParse(session?.userid ?? '') ?? 0,
        'token': session?.token ?? '',
      },
      headers: {'x-router': 'pubsongs.kugou.com'},
    );
    final data = resp is Map ? resp['data'] : null;
    if (data is List && data.isNotEmpty && data.first is Map) {
      return Map<String, dynamic>.from(data.first as Map);
    }
    return data is Map ? Map<String, dynamic>.from(data) : null;
  }

  /// 公开歌单全量歌曲（playlist_track_all；循环拉满，最多 [max] 首）。
  ///
  /// 终止条件只以接口 total 收敛（tracks.isEmpty 兜底防死循环），不依赖
  /// 「本页不足 pagesize」——个别歌曲被解析过滤后页长会小于 pagesize，
  /// 用页长判断会提前 break 导致歌单只拉到前若干首。
  Future<List<Track>> playlistTracksAll(String id, {int max = 300}) async {
    const pagesize = 300;
    final gid = await _globalCollectionId(id);
    final all = <Track>[];
    var page = 1;
    while (all.length < max && page <= 40) {
      final resp = await _gateway(
        '/pubsongs/v2/get_other_list_file_nofilt',
        method: 'GET',
        query: {
          'area_code': 1,
          'begin_idx': (page - 1) * pagesize,
          'plat': 1,
          'type': 1,
          'mode': 1,
          'personal_switch': 1,
          'extend_fields': 'abtags,hot_cmt,popularization',
          'pagesize': pagesize,
          'global_collection_id': gid,
        },
      );
      // 歌曲与 list_info 在 data 内（实测 gateway 响应统一包在 data 内）
      final data = resp is Map ? resp['data'] : null;
      final songs = data is Map
          ? (data['songs'] ?? resp['songs'])
          : (resp is Map ? resp['songs'] : null);
      if (songs is! List || songs.isEmpty) break;
      final parsed = songs
          .whereType<Map<String, dynamic>>()
          .map(kgTrackFromKgPlain)
          .where((t) => t.kugou != null)
          .toList();
      all.addAll(parsed);
      final listInfo = data is Map
          ? (data['list_info'] ?? resp['list_info'])
          : (resp is Map ? resp['list_info'] : null);
      final total = listInfo is Map ? listInfo['count'] : null;
      final totalNum = total is num
          ? total.toInt()
          : int.tryParse('$total') ?? 0;
      // 仅以接口 total 收敛；songs.isEmpty 兜底防死循环
      if (totalNum > 0 && all.length >= totalNum) break;
      page++;
    }
    return all;
  }

  /// 私有歌单（用户歌单/"我喜欢"）歌曲单页。
  ///
  /// 返回 `(tracks, total)`：tracks 为当页歌曲，**保持接口返回顺序**
  /// （最新收藏在前）。[gid] 非空时走公开歌单接口
  /// `/pubsongs/v2/get_other_list_file_nofilt`（global_collection_id，
  /// 按「最新收藏在前」稳定分页，与官方客户端 /playlist/track/all
  /// 行为一致）；该 id 无法用于公开接口（实为 listid）时回退个人接口
  /// `/v4/get_list_all_file`。两种接口均不按 sort 排序——sort 字段在
  /// 部分条目缺失/不稳定，依赖它会打乱接口顺序。
  /// 返回 `(tracks, total, rawCount)`：tracks 为当页歌曲，total 为歌单
  /// 总数（接口返回），rawCount 为当页 RAW 响应条数（过滤前，短页终止
  /// 判定用——见 [playlistTracksAllNew]）。
  Future<(List<Track>, int, int)> playlistTracksNewPage(
    String listid, {
    String? gid,
    int page = 1,
    int pagesize = 60,
  }) async {
    if (session == null) return (const <Track>[], 0, 0);
    if (gid != null && gid.isNotEmpty) {
      try {
        return await _playlistTracksByGid(gid, page: page, pagesize: pagesize);
      } catch (_) {
        // 该 id 无法用于公开歌单接口（实为 listid 或接口异常）→ 回退个人接口
      }
    }
    return _playlistTracksByListid(listid, page: page, pagesize: pagesize);
  }

  /// 公开歌单接口单页（get_other_list_file_nofilt，GET + android 签名）。
  ///
  /// 对齐 KuGouMusicApi playlist_track_all.js：begin_idx 分页 + plat/mode/
  /// personal_switch/extend_fields；歌曲在 `data.songs`，总数在
  /// `data.list_info.count`。条目字段（name="歌手 - 歌名" 合并名、
  /// relate_goods 档位）由 [kgTrackFromKgPlain] 的 preferMergedName 处理。
  Future<(List<Track>, int, int)> _playlistTracksByGid(
    String gid, {
    required int page,
    required int pagesize,
  }) async {
    final collectionId = await _globalCollectionId(gid);
    final resp = await _gateway(
      '/pubsongs/v2/get_other_list_file_nofilt',
      method: 'GET',
      query: {
        'begin_idx': (page - 1) * pagesize,
        'plat': 1,
        'type': 1,
        'mode': 1,
        'personal_switch': 1,
        'extend_fields': 'abtags,hot_cmt,popularization',
        'pagesize': pagesize,
        'global_collection_id': collectionId,
      },
    );
    final data = resp is Map ? resp['data'] : null;
    final songs = data is Map ? data['songs'] : null;
    final tracks = songs is List
        ? songs
              .whereType<Map<String, dynamic>>()
              .map((s) => kgTrackFromKgPlain(s, preferMergedName: true))
              .where((t) => t.kugou != null)
              .toList()
        : const <Track>[];
    final listInfo = data is Map ? data['list_info'] : null;
    final totalRaw = listInfo is Map ? listInfo['count'] : null;
    final total = totalRaw is num
        ? totalRaw.toInt()
        : int.tryParse('$totalRaw') ?? tracks.length;
    // rawCount：本页 RAW 响应条数（过滤前），短页终止判定用（见
    // [playlistTracksAllNew] 的短页终止判定）
    return (tracks, total, songs is List ? songs.length : 0);
  }

  /// 个人歌单接口单页（get_list_all_file，POST + listid）。
  Future<(List<Track>, int, int)> _playlistTracksByListid(
    String listid, {
    required int page,
    required int pagesize,
  }) async {
    final resp = await _gateway(
      '/v4/get_list_all_file',
      method: 'POST',
      body: {
        'listid': listid,
        'userid': session!.userid,
        'area_code': 1,
        // 1 = 返回各品质档（relate_goods：128k/320k/flac/hash_high）。
        // 0 时响应只有默认 128k hash，歌单/「我喜欢」会被裁剪成「只有 SQ」。
        'show_relate_goods': 1,
        'pagesize': pagesize,
        'allplatform': 1,
        'show_cover': 1,
        'type': 0,
        'token': session!.token,
        'page': page,
      },
      headers: {'x-router': 'cloudlist.service.kugou.com'},
    );
    final data = resp is Map ? resp['data'] : null;
    // v4/get_list_all_file 歌曲在 data.info（非 data.songs），
    // 总数在 data.count（非 data.total）
    final songs = data is Map ? data['info'] : null;
    final tracks = <Track>[];
    if (songs is List) {
      tracks.addAll(
        songs
            .whereType<Map<String, dynamic>>()
            .map(kgTrackFromKgPlain)
            .where((t) => t.kugou != null),
      );
    }
    final totalRaw = data is Map ? data['count'] : null;
    final total = totalRaw is num
        ? totalRaw.toInt()
        : int.tryParse('$totalRaw') ?? tracks.length;
    return (tracks, total, songs is List ? songs.length : 0);
  }

  /// 私有歌单（用户歌单/"我喜欢"）全量歌曲。
  ///
  /// 300/页循环翻页。终止条件 = 本页 RAW 响应不足即停 或 收敛到接口
  /// total（对齐接口实际行为与 b2e6415 原链路，
  /// **非纯 total 收敛**）：RAW 不足说明已是末页；total 仅作兜底防接口
  /// 异常。逐条按 hash 去重防接口边界重复。[gid] 非空走公开歌单接口
  /// （顺序稳定），否则回退 listid 个人接口。
  Future<List<Track>> playlistTracksAllNew(String listid, {String? gid}) async {
    const pagesize = 300;
    final all = <Track>[];
    final seen = <String>{};
    var page = 1;
    // 安全上限：300 首/页 × 40 页 = 12000 首，防接口异常时死循环
    while (page <= 40) {
      final (tracks, total, rawCount) = await playlistTracksNewPage(
        listid,
        gid: gid,
        page: page,
        pagesize: pagesize,
      );
      if (tracks.isEmpty) break;
      for (final t in tracks) {
        final h = t.kugou?.hash ?? t.id;
        if (h.isNotEmpty && seen.add(h)) all.add(t);
      }
      // 本页 RAW 响应不足 → 末页；或已收敛到接口 total
      if (rawCount < pagesize) break;
      if (total > 0 && all.length >= total) break;
      page++;
    }
    return all;
  }

  /// 用户歌单列表（v7/get_all_list，需登录）。
  Future<List<CoverItem>> userPlaylists({int pagesize = 500}) async {
    if (session == null) return const [];
    final resp = await _gateway(
      '/v7/get_all_list',
      method: 'POST',
      query: {
        'plat': 1,
        'userid': int.tryParse(session!.userid) ?? 0,
        'token': session!.token,
      },
      body: {
        'userid': session!.userid,
        'token': session!.token,
        'total_ver': 979,
        'type': 2,
        'page': 1,
        'pagesize': pagesize,
      },
      headers: {'x-router': 'cloudlist.service.kugou.com'},
    );
    final data = resp is Map ? resp['data'] : null;
    final info = data is Map ? data['info'] : null;
    if (info is! List) return const [];
    return info.whereType<Map<String, dynamic>>().map((p) {
      final id = p['listid']?.toString() ?? '';
      return CoverItem(
        id: id,
        title: p['name']?.toString() ?? '',
        cover: kgFillCover(p['cover']?.toString(), 300),
        subtitle: p['list_create_userid']?.toString() ?? '',
      );
    }).toList();
  }

  /// 拉取KG 用户曲库并按归属分类（创建的歌单 / 收藏的歌单 / 收藏的专辑）。
  ///
  /// 对齐 `/v7/get_all_list` 的实际返回结构：
  /// - `list_create_userid == 登录 userid` 或 `name == '我喜欢'` → 创建的歌单；
  /// - 其余按 `authors` 字段区分「收藏的歌单」（无）与「收藏的专辑」（有）。
  /// 详情 id 取 `global_collection_id`（本人副本）优先 / `list_create_gid`
  /// 兜底；「我喜欢」用 `is_def`（2）或名称识别。
  /// 保留 [userPlaylists]（id=listid）作为轻量歌单列表接口。
  Future<KugouLibrary> userLibrary() async {
    final s = session;
    if (s == null) return const KugouLibrary(items: []);
    final resp = await _gateway(
      '/v7/get_all_list',
      method: 'POST',
      query: {
        'plat': 1,
        'userid': int.tryParse(s.userid) ?? 0,
        'token': s.token,
      },
      body: {
        'userid': s.userid,
        'token': s.token,
        'total_ver': 979,
        'type': 2,
        'page': 1,
        'pagesize': 500,
      },
      headers: {'x-router': 'cloudlist.service.kugou.com'},
    );
    final data = resp is Map ? resp['data'] : null;
    final info = data is Map ? data['info'] : null;
    if (info is! List) return const KugouLibrary(items: []);
    final mine = s.userid;
    final items = <KugouLibraryItem>[];
    for (final p in info.whereType<Map<String, dynamic>>()) {
      final item = kgLibraryItemFromKg(p, myUserid: mine);
      if (item != null) items.add(item);
    }
    // 「我喜欢」置顶（官方客户端同样优先展示）
    items.sort((a, b) {
      final al = a.isLiked ? -1 : 0;
      final bl = b.isLiked ? -1 : 0;
      return al - bl;
    });
    return KugouLibrary(items: items);
  }

  /// 查找「我喜欢」歌单 listid（`is_def == 2` 优先，兼容 name == '我喜欢'）。
  Future<String?> likeListId() async {
    final cached = _likeListId;
    if (cached != null) return cached;
    final lib = await userLibrary();
    final like = lib.items.where((p) => p.isLiked).toList();
    _likeListId = like.isEmpty ? null : like.first.listid;
    return _likeListId;
  }

  /// 查找「我喜欢」歌单的公开 id（global_collection_id / list_create_gid，
  /// 打开歌单用 global_collection_id 调
  /// `/playlist/track/all` 公开接口，分页顺序稳定「最新收藏在前」）。
  /// 账号数据缺失公开 id 时返回 null（调用方回退 listid 个人接口）。
  Future<String?> likeGid() async {
    final cached = _likeGid;
    if (cached != null) return cached;
    final lib = await userLibrary();
    final like = lib.items.where((p) => p.isLiked).toList();
    final item = like.isEmpty ? null : like.first;
    // userLibrary 的 id 已 gid 优先；与 listid 相同说明无公开 id
    final gid = item != null && item.id != item.listid ? item.id : null;
    _likeGid = gid;
    return gid;
  }

  /// 清除「我喜欢」listid/gid 缓存（登录态/歌单变更后调用）。
  void invalidateLikeListId() {
    _likeListId = null;
    _likeGid = null;
  }

  /// 用户歌单（账号内创建/收藏）曲目：**统一「最新在前」**。
  ///
  /// 个人接口（listid，`/v4/get_list_all_file`）返回**最早在前**，反转后
  /// 与官方 UI 一致（kugou_sdk 协议说明：own-list 为 fileid 升序）；公开
  /// 接口（gid）本身就是**最新在前**，不能再反转。listid 优先（私有歌单
  /// 也能拉全量且带 fileid）；缺失时才用 gid。
  Future<List<Track>> userPlaylistTracks(String? listid, {String? gid}) async {
    if (listid != null && listid.isNotEmpty) {
      return (await playlistTracksAllNew(listid)).reversed.toList();
    }
    if (gid != null && gid.isNotEmpty) {
      return playlistTracksAllNew('', gid: gid);
    }
    return const [];
  }

  /// 「我喜欢」歌曲列表：**优先 listid 个人接口**（v4/get_list_all_file，
  /// 能拉全量）。**不可用 gid 公开接口**（get_other_list_file_nofilt）——
  /// 它是为普通（公开）歌单设计的：对私有的「我喜欢」歌单服务端只暴露
  /// 前 ~600 首（实测 1271 首歌单仅拉到 596 首，且第二页起 count 字段
  /// 被改写为剩余量）。gid 仅在 listid 缺失时兜底。
  Future<List<Track>> likedTracks() async {
    final listid = await likeListId();
    if (listid != null) return userPlaylistTracks(listid);
    final gid = await likeGid();
    return userPlaylistTracks(null, gid: gid);
  }

  /// KG 红心 hash 集合（轻量：分页只取 hash，不构造/保存 Track、不写库）。
  ///
  /// 对齐NT [likedIds]（likelist）语义——红心状态与「我喜欢」列表
  /// 解耦：启动/登录态变化时由 LikeController 做轻量 id 同步（避免启动
  /// 期全量 Track 拉取 + 写库被杀进程/写失败），全量列表仅进收藏页才拉。
  Future<Set<String>> likedHashSet() async {
    final listid = await likeListId();
    if (listid == null) {
      // 账号无 listid（数据异常）时兜底公开 gid，避免红心集合恒空
      // （对齐 [likedTracks] 的 listid → gid 回落链路）。
      final gid = await likeGid();
      if (gid == null) return const {};
      return _collectHashes(listid: listid, gid: gid);
    }
    return _collectHashes(listid: listid);
  }

  /// 分页收集「我喜欢」歌曲 hash 集合（listid 个人接口优先，gid 兜底）。
  ///
  /// **统一转小写**：歌单接口存大写 hash，而 mobilecdn 搜索返回小写，
  /// 与红心匹配键（[songLikeKey] / LikeController）保持一致，否则
  /// 已收藏歌曲在搜索结果中误标为非红心。
  Future<Set<String>> _collectHashes({String? listid, String? gid}) async {
    const pagesize = 300;
    final hashes = <String>{};
    var page = 1;
    while (page <= 40) {
      final (tracks, total, rawCount) = await playlistTracksNewPage(
        listid ?? '',
        gid: gid,
        page: page,
        pagesize: pagesize,
      );
      if (tracks.isEmpty) break;
      for (final t in tracks) {
        final h = (t.kugou?.hash ?? t.id).toLowerCase();
        if (h.isNotEmpty) hashes.add(h);
      }
      if (rawCount < pagesize) break;
      if (total > 0 && hashes.length >= total) break;
      page++;
    }
    return hashes;
  }

  /// 添加歌曲到「我喜欢」（对齐 KuGouMusicApi playlist_tracks_add.js）。
  ///
  /// 参数：`userid, token, listid, list_ver:0, type:0, slow_upload:1,
  /// scene:'false;null', data:[{number, name, hash, size, sort, timelen,
  /// bitrate, album_id, mixsongid}]`，query 带 `last_time/last_area`。
  Future<void> addToLike(Track track) async {
    final l10n = currentL10n();
    final s = session;
    if (s == null) throw KgApiException(l10n.kgErrLoginRequired);
    final listid = await likeListId();
    if (listid == null) throw KgApiException(l10n.kgErrNoLikedPlaylist);
    final hash = track.kugou?.hash ?? '';
    if (hash.isEmpty) throw KgApiException(l10n.kgErrMissingHashAdd);
    final clienttime = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await _gateway(
      '/cloudlist.service/v6/add_song',
      method: 'POST',
      query: {
        'last_time': clienttime,
        'last_area': 'gztx',
        'userid': s.userid,
        'token': s.token,
      },
      body: {
        'userid': s.userid,
        'token': s.token,
        'listid': listid,
        'list_ver': 0,
        'type': 0,
        'slow_upload': 1,
        'scene': 'false;null',
        'data': [
          {
            'number': 1,
            'name': track.title,
            'hash': hash,
            'size': 0,
            'sort': 0,
            'timelen': 0,
            'bitrate': 0,
            'album_id': track.kugou?.albumId ?? 0,
            'mixsongid': track.kugou?.mixSongId ?? 0,
          },
        ],
      },
    );
  }

  /// 从「我喜欢」移除歌曲（对齐 KuGouMusicApi playlist_tracks_del.js）。
  ///
  /// 参数：`listid, userid, data:[{fileid}], type:0, token, list_ver:0`，
  /// header `x-router: cloudlist.service.kugou.com`。[fileid] 取自歌单条目
  /// （playlistTracksAllNew 返回的 Track.kugou.fileid）。搜索结果等来源的
  /// 曲目无 fileid 字段，此时按 hash 从「我喜欢」歌单反查补全。
  Future<void> removeFromLike(Track track) async {
    final l10n = currentL10n();
    final s = session;
    if (s == null) throw KgApiException(l10n.kgErrLoginRequired);
    final listid = await likeListId();
    if (listid == null) throw KgApiException(l10n.kgErrNoLikedPlaylist);
    var fileid = track.kugou?.fileid;
    if (fileid == null) {
      // 搜索结果无 fileid：反查「我喜欢」歌单，用 hash 匹配补全
      final hash = track.kugou?.hash ?? '';
      if (hash.isEmpty) throw KgApiException(l10n.kgErrMissingHashRemove);
      final liked = await playlistTracksAllNew(listid);
      // 大小写不敏感比较：搜索结果 hash 为小写（mobilecdn），歌单存大写
      // FileHash——与红心匹配键（[songLikeKey]）一致，否则永远找不到 fileid
      final h = hash.toLowerCase();
      for (final t in liked) {
        final k = t.kugou;
        if (k == null) continue;
        if (k.hash.toLowerCase() == h && k.fileid != null) {
          fileid = k.fileid;
          break;
        }
      }
      if (fileid == null) throw KgApiException(l10n.kgErrMissingFileIdRemove);
    }
    await _gateway(
      '/v4/delete_songs',
      method: 'POST',
      body: {
        'listid': listid,
        'userid': s.userid,
        'data': [
          {'fileid': fileid},
        ],
        'type': 0,
        'token': s.token,
        'list_ver': 0,
      },
      headers: {'x-router': 'cloudlist.service.kugou.com'},
    );
  }
}
