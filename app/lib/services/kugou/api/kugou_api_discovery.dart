// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kugou_api.dart';

/// 每日推荐、排行榜、新碟、专辑与歌手相关接口。
mixin _KugouDiscoveryMixin on _KugouApiBase, _KugouPlaybackMixin {
  /// 每日推荐（需登录；未登录抛异常提示）。
  Future<List<Track>> everydayRecommend() async {
    if (session == null) {
      throw KgApiException(currentL10n().kgErrDailyRecommendLogin);
    }
    final resp = await _gateway(
      '/everyday_song_recommend',
      method: 'POST',
      query: {'platform': 'ios'},
      headers: {'x-router': 'everydayrec.service.kugou.com'},
    );
    // 歌曲列表在 data.song_list（实测 gateway 响应统一包在 data 内）；
    // 保留顶层读取作兼容兜底
    final data = resp is Map ? resp['data'] : null;
    final list = data is Map
        ? (data['song_list'] ?? resp['song_list'])
        : (resp is Map ? resp['song_list'] : null);
    if (list is! List) return const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(kgTrackFromKgPlain)
        .where((t) => t.kugou != null)
        .toList();
  }

  /// 推荐歌单（categoryId 0=推荐，其余分类 id 走 /v2/special_recommend）。
  Future<List<CoverItem>> topPlaylists({
    int categoryId = 0,
    int page = 1,
    int pagesize = 30,
  }) async {
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final resp = await _gateway(
      '/v2/special_recommend',
      method: 'POST',
      body: {
        // 对齐 top_playlist.js：body 与查询串/key 统一用当前客户端身份（lite），
        // 不再混用标准版 appid/clientver。
        'appid': kgLiteAppid,
        'mid': _device.mid,
        'clientver': kgLiteClientver,
        'platform': 'android',
        'clienttime': ts,
        'userid': int.tryParse(session?.userid ?? '') ?? 0,
        'module_id': 1,
        'page': page,
        'pagesize': pagesize,
        'key': kgSignParamsKey('$ts'),
        'special_recommend': {
          'withtag': 1,
          'withsong': 1,
          'sort': 1,
          'ugc': 1,
          'is_selected': 0,
          'withrecommend': 1,
          'area_code': 1,
          'categoryid': categoryId,
        },
        'req_multi': 1,
        'retrun_min': 5,
        'return_special_falg': 1,
      },
      headers: {'x-router': 'specialrec.service.kugou.com'},
    );
    // 歌单列表在 data.special_list（实测 gateway 响应统一包在 data 内）；
    // 保留顶层读取作兼容兜底
    final data = resp is Map ? resp['data'] : null;
    final list = data is Map
        ? (data['special_list'] ?? resp['special_list'])
        : (resp is Map ? resp['special_list'] : null);
    if (list is! List) return const [];
    return list.whereType<Map<String, dynamic>>().map((p) {
      // 推荐位字段兼容：global_collection_id / global_specialid / gid 都是
      // 公开歌单 id，缺字段才退回数字 specialid（后续由
      // _globalCollectionId 归一）。
      final id =
          (p['global_collection_id'] ??
                  p['global_specialid'] ??
                  p['gid'] ??
                  p['specialid'])
              ?.toString() ??
          '';
      return CoverItem(
        id: id,
        title: p['specialname']?.toString() ?? '',
        cover: kgFillCover(p['flexible_cover']?.toString(), 300),
        subtitle: p['intro']?.toString() ?? '',
      );
    }).toList();
  }

  /// 排行榜列表（ocean/v6/rank/list，带部分歌曲）。
  Future<List<CoverItem>> rankList() async {
    final resp = await _gateway(
      '/ocean/v6/rank/list',
      method: 'GET',
      query: {'plat': 2, 'withsong': 1, 'parentid': 0},
    );
    final data = resp is Map ? resp['data'] : null;
    final info = data is Map ? data['info'] : null;
    if (info is! List) return const [];
    return info.whereType<Map<String, dynamic>>().map((r) {
      final id = r['rankid']?.toString() ?? '';
      return CoverItem(
        id: id,
        title: r['rankname']?.toString() ?? '',
        // imgurl 含 {size} 占位，需 kgFillCover 填充（否则图片 URL 失效）
        cover: kgFillCover(
          r['imgurl']?.toString() ??
              r['img_9']?.toString() ??
              r['bannerurl']?.toString() ??
              r['banner_9']?.toString() ??
              r['banner']?.toString(),
          300,
        ),
        subtitle: r['intro']?.toString() ?? '',
      );
    }).toList();
  }

  /// 榜单歌曲（openapi/kmr/v2/rank/audio）。
  ///
  /// 循环翻页拉全量（60/页，安全上限 200 页），避免「播放全部」只取单页。
  Future<List<Track>> rankTracks(
    String rankId, {
    int page = 1,
    int pagesize = 60,
  }) async {
    final all = <Track>[];
    var p = page;
    // 安全上限：60 首/页 × 200 页 = 12000 首，防接口异常时死循环
    while (p - page < 200) {
      final resp = await _gateway(
        '/openapi/kmr/v2/rank/audio',
        method: 'POST',
        body: {
          'show_portrait_mv': 1,
          'show_type_total': 1,
          'filter_original_remarks': 1,
          'area_code': 1,
          'pagesize': pagesize,
          'rank_cid': 0,
          'type': 1,
          'page': p,
          'rank_id': rankId,
        },
        headers: {'kg-tid': '369'},
      );
      final data = resp is Map ? resp['data'] : null;
      final list = data is Map ? data['songlist'] : null;
      if (list is! List || list.isEmpty) break;
      final parsed = list
          .whereType<Map<String, dynamic>>()
          .map((s) {
            // hash 嵌套在 deprecated 内（接口实际结构）
            final deprecated = s['deprecated'];
            final item = <String, dynamic>{
              if (deprecated is Map) ...Map<String, dynamic>.from(deprecated),
              ...s,
            };
            return kgTrackFromKgPlain(item);
          })
          .where((t) => t.kugou != null)
          .toList();
      if (parsed.isEmpty) break;
      all.addAll(parsed);
      if (list.length < pagesize) break;
      p++;
    }
    return all;
  }

  /// 新碟上架（musicadservice/v1/mobile_newalbum_sp；chn/eur/jpn/kor 合并）。
  Future<List<CoverItem>> newAlbums({int page = 1, int pagesize = 30}) async {
    final resp = await _gateway(
      '/musicadservice/v1/mobile_newalbum_sp',
      method: 'POST',
      body: {
        'apiver': 20,
        'token': session?.token ?? '',
        'page': page,
        'pagesize': pagesize,
        'withpriv': 1,
      },
    );
    final data = resp is Map ? resp['data'] : null;
    if (data is! Map) return const [];
    final items = <CoverItem>[];
    for (final key in const ['chn', 'eur', 'jpn', 'kor']) {
      final list = data[key];
      if (list is! List) continue;
      for (final a in list.whereType<Map<String, dynamic>>()) {
        final id = a['albumid']?.toString() ?? '';
        if (id.isEmpty) continue;
        items.add(
          CoverItem(
            id: id,
            title: a['albumname']?.toString() ?? '',
            cover: kgFillCover(a['imgurl']?.toString(), 300),
            subtitle: a['singername']?.toString() ?? '',
            trackCount: a['songcount'] is num ? a['songcount']!.toInt() : 0,
          ),
        );
      }
    }
    return items;
  }

  /// 专辑详情（kmr/v2/albums，返回 data[0]）。
  Future<Map<String, dynamic>?> albumDetail(String albumId) async {
    final resp = await _gateway(
      '/kmr/v2/albums',
      method: 'POST',
      body: {
        'data': [
          {'album_id': albumId},
        ],
        'is_buy': 0,
        'fields': 'album_id,album_name,publish_date,sizable_cover,intro,language,is_publish,heat,type,quality,authors,exclusive,author_name,trans_param',
      },
      headers: {'x-router': 'openapi.kugou.com', 'kg-tid': '255'},
    );
    final data = resp is Map ? resp['data'] : null;
    if (data is List && data.isNotEmpty && data.first is Map) {
      return Map<String, dynamic>.from(data.first as Map);
    }
    return null;
  }

  /// 专辑歌曲（openapi.kugou.com/v1/album_audio/lite）。
  ///
  /// 循环翻页拉全量（60/页，安全上限 200 页），避免「播放全部」只取单页。
  ///
  /// 网关 `/v1/album_audio/lite` 在未登录 / 部分设备上返回
  /// `error_code=20010 invalid param`（实测匿名请求稳定复现），此时回退
  /// mobilecdn `/api/v3/album/song`（公网无鉴权，对齐 baka 插件）。
  Future<List<Track>> albumTracks(
    String albumId, {
    int page = 1,
    int pagesize = 60,
  }) async {
    try {
      final tracks = await _albumTracksGateway(
        albumId,
        page: page,
        pagesize: pagesize,
      );
      // 网关「成功但空」也回退：20010 之前曾表现为空列表而非抛错。
      if (tracks.isNotEmpty) return tracks;
    } on KgRiskVerifyException {
      // 风控验证不能被兜底通道静默吞掉。
      rethrow;
    } on KgApiException {
      // 走 mobilecdn 兜底
    }
    return _albumTracksMobile(albumId, page: page);
  }

  Future<List<Track>> _albumTracksGateway(
    String albumId, {
    required int page,
    required int pagesize,
  }) async {
    final all = <Track>[];
    var p = page;
    // 安全上限：60 首/页 × 200 页 = 12000 首，防接口异常时死循环
    while (p - page < 200) {
      final resp = await _gateway(
        '/v1/album_audio/lite',
        method: 'POST',
        body: {
          'album_id': albumId,
          'is_buy': '',
          'page': p,
          'pagesize': pagesize,
        },
        headers: {'x-router': 'openapi.kugou.com', 'kg-tid': '255'},
      );
      final data = resp is Map ? resp['data'] : null;
      final songs = data is Map ? data['songs'] : null;
      if (songs is! List || songs.isEmpty) break;
      final parsed = songs
          .whereType<Map<String, dynamic>>()
          .map(kgTrackFromKgPlain)
          .where((t) => t.kugou != null)
          .toList();
      if (parsed.isEmpty) break;
      all.addAll(parsed);
      if (songs.length < pagesize) break;
      p++;
    }
    return all;
  }

  /// mobilecdn 专辑歌曲兜底（`/api/v3/album/song`，无需登录）。
  ///
  /// 条目字段：`filename`（"歌手 - 歌名"）、`hash`/`320hash`/`sqhash`、
  /// `album_audio_id`、`duration`（秒）等；按合并名拆分歌名/歌手。
  Future<List<Track>> _albumTracksMobile(
    String albumId, {
    required int page,
  }) async {
    const pagesize = 100;
    final all = <Track>[];
    var p = page;
    while (p - page < 200) {
      final uri = Uri.parse(kgAlbumSongUrl).replace(
        queryParameters: {
          'version': '9108',
          'albumid': albumId,
          'plat': '0',
          'pagesize': '$pagesize',
          'area_code': '1',
          'page': '$p',
          'with_res_tag': '0',
        },
      );
      final body = await kgGet(uri);
      final data = body is Map ? body['data'] : null;
      final info = data is Map ? data['info'] : null;
      if (info is! List || info.isEmpty) break;
      final parsed = info
          .whereType<Map<String, dynamic>>()
          .map((s) {
            final item = <String, dynamic>{
              ...s,
              'name': s['filename'] ?? s['remark'] ?? '',
              'mixsongid': s['album_audio_id'] ?? s['mixsongid'],
            };
            return kgTrackFromKgPlain(item, preferMergedName: true);
          })
          .where((t) => t.kugou != null)
          .toList();
      if (parsed.isEmpty) break;
      all.addAll(parsed);
      final total = data is Map ? (data['total'] as num?)?.toInt() ?? 0 : 0;
      if (total > 0 && all.length >= total) break;
      if (info.length < pagesize) break;
      p++;
    }
    return all;
  }

  /// 歌手详情（kmr/v3/author）。
  Future<Map<String, dynamic>?> artistDetail(String authorId) async {
    final id = await _resolveAuthorId(authorId);
    final resp = await _gateway(
      '/kmr/v3/author',
      method: 'POST',
      body: {'author_id': id},
      headers: {'x-router': 'openapi.kugou.com', 'kg-tid': '36'},
    );
    final data = resp is Map ? resp['data'] : null;
    return data is Map ? Map<String, dynamic>.from(data) : null;
  }

  /// 歌手 id 归一：纯数字直接用；否则按名称查 `/v1/search/author` 取
  /// 首个 `AuthorId`。
  ///
  /// 歌单/搜索曲目里的 [TrackArtist] 只有名字（`kugouArtists` 不解析歌手 id），
  /// 右键「查看歌手」会把名字当 id 传进来；直接拼进 `author_id` 会让
  /// `/kmr/v1/audio_group/author` 返回
  /// `{error_code: 20010, errcode: 20010, errmsg: "invalid param"}`。
  Future<String> _resolveAuthorId(String idOrName) async {
    final raw = idOrName.trim();
    if (raw.isEmpty) throw KgApiException(currentL10n().kgErrArtistIdEmpty);
    if (RegExp(r'^\d+$').hasMatch(raw)) return raw;
    final resp = await _gateway(
      '/v1/search/author',
      method: 'GET',
      query: {
        'albumhide': 0,
        'iscorrection': 1,
        'keyword': raw,
        'nocollect': 0,
        'page': 1,
        'pagesize': 1,
        'platform': 'AndroidFilter',
      },
      headers: {'x-router': 'complexsearch.kugou.com'},
      baseUrl: 'https://complexsearch.kugou.com',
    );
    final data = resp is Map ? resp['data'] : null;
    final lists = data is Map ? (data['lists'] ?? data['info']) : null;
    final first = lists is List && lists.isNotEmpty ? lists.first : null;
    final resolved = first is Map
        ? (first['AuthorId'] ?? first['AuthorID'] ?? first['authorid'])
                  ?.toString()
                  .trim() ??
              ''
        : '';
    if (resolved.isEmpty) {
      throw KgApiException(currentL10n().kgErrArtistNotFound(name: raw));
    }
    return resolved;
  }

  /// 歌手单曲（openapi.kugou.com/kmr/v1/audio_group/author）。
  ///
  /// 循环翻页拉全量（60/页，安全上限 200 页），避免「播放全部」只取单页。
  Future<List<Track>> artistAudios(
    String authorId, {
    String sort = 'hot', // 'hot' 最热 / 'new' 最新
    int page = 1,
    int pagesize = 60,
  }) async {
    final id = await _resolveAuthorId(authorId);
    final all = <Track>[];
    var p = page;
    // 安全上限：60 首/页 × 200 页 = 12000 首，防接口异常时死循环
    while (p - page < 200) {
      final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final resp = await _gateway(
        '/kmr/v1/audio_group/author',
        method: 'POST',
        body: {
          // body 与查询串/key 统一用 lite 身份（与其余网关请求保持一致）。
          'appid': kgLiteAppid,
          'clientver': kgLiteClientver,
          'mid': _device.mid,
          'clienttime': ts,
          'key': kgSignParamsKey('$ts'),
          'author_id': id,
          'pagesize': pagesize,
          'page': p,
          'sort': sort == 'hot' ? 1 : 2,
          'area_code': 'all',
        },
        headers: {'x-router': 'openapi.kugou.com', 'kg-tid': '220'},
        baseUrl: 'https://openapi.kugou.com',
      );
      final data = resp is Map ? resp['data'] : null;
      final list = data is Map
          ? data['songlist']
          : data is List
          ? data
          : null;
      if (list is! List || list.isEmpty) break;
      final parsed = list
          .whereType<Map<String, dynamic>>()
          .map(kgTrackFromKgPlain)
          .where((t) => t.kugou != null)
          .toList();
      if (parsed.isEmpty) break;
      all.addAll(parsed);
      if (list.length < pagesize) break;
      p++;
    }
    return all;
  }

  /// 歌手专辑（openapi.kugou.com/kmr/v1/author/albums）。
  Future<List<CoverItem>> artistAlbums(
    String authorId, {
    String sort = 'new', // 'hot' 最热 / 'new' 最新
    int page = 1,
    int pagesize = 30,
  }) async {
    final id = await _resolveAuthorId(authorId);
    final resp = await _gateway(
      '/kmr/v1/author/albums',
      method: 'POST',
      body: {
        'author_id': id,
        'pagesize': pagesize,
        'page': page,
        'sort': sort == 'hot' ? 3 : 1,
        'category': 1,
        'area_code': 'all',
      },
      headers: {'x-router': 'openapi.kugou.com', 'kg-tid': '36'},
    );
    final data = resp is Map ? resp['data'] : null;
    final list = data is Map
        ? data['album_list']
        : data is List
        ? data
        : null;
    if (list is! List) return const [];
    return list.whereType<Map<String, dynamic>>().map((a) {
      final id = a['album_id']?.toString() ?? '';
      return CoverItem(
        id: id,
        title: a['album_name']?.toString() ?? '',
        cover: kgFillCover(a['sizable_cover']?.toString(), 300),
        subtitle: a['publish_date']?.toString() ?? '',
        trackCount: a['song_count'] is num ? a['song_count']!.toInt() : 0,
      );
    }).toList();
  }
}
