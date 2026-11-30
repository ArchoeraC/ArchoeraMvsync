// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kugou_api.dart';

/// 搜索（mobilecdn / 旧接口）、热搜、搜索建议与分类搜索。
mixin _KugouSearchMixin on _KugouApiBase, _KugouPlaybackMixin {
  // ─── 搜索 ─────────────────────────────────────────────────────────

  /// 搜索歌曲（mobilecdn → 兜底 songsearch）。
  ///
  /// 返回 [Track]（source == 'kugou'，含 kugou 品质信息）。
  Future<SearchResult<Track>> searchSongs(
    String keyword, {
    int page = 1,
    int limit = 30,
  }) async {
    if (keyword.isEmpty) {
      return SearchResult(items: const [], total: 0, hasMore: false);
    }
    try {
      final result = await _searchMobile(keyword, page, limit);
      if (result.items.isNotEmpty) return result;
    } catch (_) {
      // 主路径失败，兜底旧接口
    }
    return _searchLegacy(keyword, page, limit);
  }

  /// 下载前补齐KG hash 链：按 title 重新 mobilecdn 搜索，把匹配条目的
  /// 高音质 hash（320k/flac/flac24bit）合并进 [track]（原 hash 优先，缺档补上）。
  /// 历史/收藏/歌单等入口恢复的旧 Track 可能只有 128k hash，直接下载会被
  /// 静默降级；此方法保证下载能用上最高可用音质。已完整或无匹配返回 null。
  Future<Track?> enrichKugouHashes(Track track) async {
    final kugou = track.kugou;
    if (kugou == null || track.title.trim().isEmpty) return null;
    const wanted = ['flac24bit', 'flac', '320k', '128k'];
    if (wanted.every((k) => (kugou.hashes[k] ?? '').isNotEmpty)) return null;

    final result = await searchSongs(track.title.trim(), page: 1, limit: 20);
    Track? best;
    final curHash = kugou.hash.toLowerCase();
    final curId = track.id.toLowerCase();
    // 1) 音频级 hash 精确匹配（最稳，不会下错版本）
    for (final t in result.items) {
      final info = t.kugou;
      if (info == null) continue;
      final h = info.hash.toLowerCase();
      if (h.isNotEmpty && (h == curHash || h == curId)) {
        best = t;
        break;
      }
    }
    // 2) 标题 + 歌手规范化匹配（原 hash 可能来自旧数据源/不同接口）
    if (best == null) {
      String norm(String s) => s.replaceAll(RegExp(r'\s+'), '').toLowerCase();
      final nt = norm(track.title);
      final na = norm(track.artistNames);
      for (final t in result.items) {
        if (t.kugou == null) continue;
        if (norm(t.title) == nt && norm(t.artistNames) == na) {
          best = t;
          break;
        }
      }
    }
    final src = best?.kugou;
    if (best == null || src == null) return null;

    final newHashes = <String, String>{};
    final newSizes = <String, int>{};
    for (final k in wanted) {
      final old = kugou.hashes[k];
      newHashes[k] = (old != null && old.isNotEmpty)
          ? old
          : (src.hashes[k] ?? '');
      final os = kugou.sizes[k];
      newSizes[k] = (os != null && os > 0) ? os : (src.sizes[k] ?? 0);
    }
    final info = KugouTrackInfo(
      hash: kugou.hash,
      hashes: newHashes,
      sizes: newSizes,
      fileid: kugou.fileid,
      albumId: kugou.albumId,
      mixSongId: kugou.mixSongId,
      sort: kugou.sort,
    );
    return track.copyWithKugou(info);
  }

  Future<SearchResult<Track>> _searchMobile(
    String keyword,
    int page,
    int limit,
  ) async {
    final uri = Uri.parse(kgMobilecdnUrl).replace(
      queryParameters: {
        'keyword': keyword,
        'page': '$page',
        'pagesize': '$limit',
        'format': 'json',
        'showtype': '1',
      },
    );
    final body = await kgGet(uri);
    final data = body is Map<String, dynamic> ? body['data'] : null;
    final info = data is Map<String, dynamic> ? data['info'] : null;
    final raw = info is List ? info : const [];
    final total = (data is Map<String, dynamic> ? data['total'] : null);
    final totalNum = total is num
        ? total.toInt()
        : (total != null ? int.tryParse(total.toString()) ?? 0 : 0);

    final items = <Track>[];
    final seen = <String>{};
    void push(Map<String, dynamic> song) {
      final key = '${song['audio_id']}_${song['hash']}';
      if (seen.contains(key)) return;
      seen.add(key);
      items.add(Track.fromKugouSong(song));
    }

    for (final item in raw) {
      if (item is! Map<String, dynamic>) continue;
      push(item);
      final group = item['group'];
      if (group is List) {
        for (final sub in group) {
          if (sub is Map<String, dynamic>) push(sub);
        }
      }
    }
    return SearchResult(
      items: items,
      total: totalNum > 0 ? totalNum : items.length,
      hasMore: items.length >= limit,
    );
  }

  Future<SearchResult<Track>> _searchLegacy(
    String keyword,
    int page,
    int limit,
  ) async {
    final uri = Uri.parse(kgSearchUrl).replace(
      queryParameters: {
        'keyword': keyword,
        'page': '$page',
        'pagesize': '$limit',
        'userid': '0',
        'clientver': '',
        'platform': 'WebFilter',
        'filter': '2',
        'iscorrection': '1',
        'privilege_filter': '0',
        'area_code': '1',
      },
    );
    final body = await kgGet(uri);
    final data = body is Map<String, dynamic> ? body['data'] : null;
    final lists = data is Map<String, dynamic> ? data['lists'] : null;
    final raw = lists is List ? lists : const [];
    final total = (data is Map<String, dynamic> ? data['total'] : null);
    final totalNum = total is num
        ? total.toInt()
        : (total != null ? int.tryParse(total.toString()) ?? 0 : 0);

    final items = <Track>[];
    final seen = <String>{};
    void push(Map<String, dynamic> song) {
      final key = '${song['Audioid']}_${song['FileHash']}';
      if (seen.contains(key)) return;
      seen.add(key);
      items.add(Track.fromKugouSong(song));
    }

    for (final item in raw) {
      if (item is! Map<String, dynamic>) continue;
      push(item);
      final grp = item['Grp'];
      if (grp is List) {
        for (final sub in grp) {
          if (sub is Map<String, dynamic>) push(sub);
        }
      }
    }
    return SearchResult(
      items: items,
      total: totalNum > 0 ? totalNum : items.length,
      hasMore: items.length >= limit,
    );
  }

  // ─── 热搜 / 搜索建议（补全） ─────────────────────────────────────

  /// KG 热搜（mobilecdn /api/v3/search/hot，公网无鉴权）。
  ///
  /// 返回 [HotSearchItem]（keyword 为热词，score 可能缺失）；接口失败抛
  /// [KgApiException] 由调用方兜底静默。
  Future<List<HotSearchItem>> searchHot({int count = 30}) async {
    final uri = Uri.parse(kgSearchHotUrl).replace(
      queryParameters: {'format': 'json', 'plat': '0', 'count': '$count'},
    );
    final body = await kgGet(uri);
    final data = body is Map<String, dynamic> ? body['data'] : null;
    final info = data is Map<String, dynamic> ? data['info'] : null;
    if (info is! List) return const [];
    return info
        .whereType<Map<String, dynamic>>()
        .where((row) => (row['keyword']?.toString() ?? '').isNotEmpty)
        .map(
          (row) => HotSearchItem(
            keyword: row['keyword'].toString(),
            score: (row['score'] as num?)?.toInt(),
          ),
        )
        .toList();
  }

  /// KG 搜索建议（gateway /v2/getSearchTip，对齐 KuGouMusicApi
  /// search_suggest.js：Android 签名 + `x-router: searchtip.kugou.com`）。
  ///
  /// 解析 `data.music_tip`（歌曲）与 `data.album_tip`（专辑）；建议条目
  /// 只有 songid/name/singer/album_id，无 hash 与封面——歌曲点击播放需经
  /// [suggestSongToTrack] 再解析。接口失败返回空 [SuggestData]。
  Future<SuggestData> searchSuggest(String keyword) async {
    final word = keyword.trim();
    if (word.isEmpty) return const SuggestData();
    final resp = await _gateway(
      '/v2/getSearchTip',
      method: 'GET',
      query: {
        'keyword': word,
        'AlbumTipCount': 10,
        'CorrectTipCount': 10,
        'MVTipCount': 10,
        'MusicTipCount': 10,
        'radiotip': 1,
      },
      headers: {'x-router': 'searchtip.kugou.com'},
    );
    final data = resp is Map ? resp['data'] : null;
    final songs = <SuggestSongItem>[];
    final albums = <SuggestSimpleItem>[];

    // 新结构（实测 2026-11）：`data` 是 List 分组
    // `[{LableName, RecordDatas:[{HintInfo}]}]`，条目**没有 songid/albumid**。
    // 只有空标签分组是歌曲/关键词建议；`MV`/`专辑` 分组是其它实体，当歌名
    // 搜索会播到无关曲目，跳过（[kgSuggestSongKeywords]）。命中后点击由
    // [suggestSongToTrack] 按名称搜歌补 hash。
    if (data is List) {
      for (final text in kgSuggestSongKeywords(data)) {
        songs.add(SuggestSongItem(id: text, name: text, source: 'kugou'));
      }
      return SuggestData(songs: songs);
    }

    if (data is! Map) return const SuggestData();

    final musicTip = data['music_tip'];
    if (musicTip is List) {
      for (final m in musicTip.whereType<Map<String, dynamic>>()) {
        final id = (m['songid'] ?? m['hash'] ?? '').toString();
        final name = (m['name'] ?? '').toString().trim();
        if (id.isEmpty || name.isEmpty) continue;
        songs.add(
          SuggestSongItem(
            id: id,
            name: name,
            artist: (m['singer'] ?? '').toString().trim().isEmpty
                ? null
                : (m['singer'] ?? '').toString().trim(),
            album: (m['album_name'] ?? '').toString().trim().isEmpty
                ? null
                : (m['album_name'] ?? '').toString().trim(),
            source: 'kugou',
          ),
        );
      }
    }

    final albumTip = data['album_tip'];
    if (albumTip is List) {
      for (final a in albumTip.whereType<Map<String, dynamic>>()) {
        final id = (a['albumid'] ?? a['album_id'] ?? a['id'] ?? '').toString();
        final name = (a['albumname'] ?? a['album_name'] ?? '')
            .toString()
            .trim();
        if (id.isEmpty || name.isEmpty) continue;
        albums.add(
          SuggestSimpleItem(
            id: id,
            name: name,
            subtitle: (a['singername'] ?? a['singer'] ?? '').toString().trim(),
            source: 'kugou',
          ),
        );
      }
    }
    return SuggestData(songs: songs, albums: albums);
  }

  /// 把搜索建议歌曲（仅有 songid/name/singer，无 hash/封面）解析为完整
  /// [Track]：按歌名快速 mobilecdn 搜索，名称 + 歌手匹配命中项。
  ///
  /// 命中即返回（含 hash 品质链与封面，可直接 [resolvePlayUrl] / 播放）；
  /// 找不到返回 null。匹配策略：①歌名+歌手精确 → ②仅歌名 → ③首个结果。
  Future<Track?> suggestSongToTrack(String name, {String? singer}) async {
    final keyword = name.trim();
    if (keyword.isEmpty) return null;
    String norm(String s) => s.replaceAll(RegExp(r'\s+'), '').toLowerCase();
    final nn = norm(keyword);
    final ns = norm(singer ?? '');
    final result = await searchSongs(keyword, page: 1, limit: 20);
    if (result.items.isEmpty) return null;
    Track? best;
    for (final t in result.items) {
      if (norm(t.title) == nn && (ns.isEmpty || norm(t.artistNames) == ns)) {
        best = t;
        break;
      }
    }
    if (best == null) {
      for (final t in result.items) {
        if (norm(t.title) == nn) {
          best = t;
          break;
        }
      }
    }
    return best ?? result.items.first;
  }

  /// 分类搜索（对齐 KuGouMusicApi search.js：song/album/author/special）。
  ///
  /// 返回泛型：type == 'song' 时 items 为 [Track]，其余为 [CoverItem]。
  Future<SearchResult<Object>> searchByType(
    String keyword, {
    String type = 'song',
    int page = 1,
    int pagesize = 30,
  }) async {
    final resp = await _gateway(
      '/${type == 'song' ? 'v3' : 'v1'}/search/$type',
      method: 'GET',
      query: {
        'albumhide': 0,
        'iscorrection': 1,
        'keyword': keyword,
        'nocollect': 0,
        'page': page,
        'pagesize': pagesize,
        'platform': 'AndroidFilter',
      },
      headers: {'x-router': 'complexsearch.kugou.com'},
      baseUrl: 'https://complexsearch.kugou.com',
    );
    final data = resp is Map ? resp['data'] : null;
    final lists = data is Map ? (data['lists'] ?? data['info']) : null;
    final total = data is Map ? data['total'] : null;
    final totalNum = total is num ? total.toInt() : int.tryParse('$total') ?? 0;
    if (lists is! List) {
      return SearchResult(items: const [], total: totalNum, hasMore: false);
    }
    final items = <Object>[];
    if (type == 'song') {
      for (final s in lists.whereType<Map<String, dynamic>>()) {
        // gateway /v3/search/song 返回 PascalCase + Duration(ms) + Image 封面
        final hash = s['FileHash']?.toString() ?? s['hash']?.toString() ?? '';
        if (hash.isEmpty) continue;
        final name = kgDecodeName(
          (s['SongName'] ?? s['OriSongName'] ?? '').toString(),
        );
        final author = s['SingerName']?.toString() ?? '';
        final hashes = <String, String>{'128k': hash};
        void add(String key, Object? h) {
          final hs = h?.toString() ?? '';
          if (hs.isNotEmpty) hashes[key] = hs;
        }

        add('320k', s['HQFileHash']);
        add('flac', s['SQFileHash']);
        add('flac24bit', s['ResFileHash']);
        final cover = s['Image']?.toString();
        items.add(
          Track(
            id: s['AudioId']?.toString() ?? hash,
            title: name,
            artists: author.isEmpty ? const [] : kugouArtists(author),
            album: null,
            duration: kgDurationMs(s['Duration']),
            cover: kgFillCover(cover, 300),
            source: 'kugou',
            kugou: KugouTrackInfo(
              hash: hash,
              hashes: hashes,
              sizes: const {},
              albumId: int.tryParse('${s['AlbumID'] ?? s['album_id'] ?? ''}'),
              mixSongId: int.tryParse(
                '${s['MixSongID'] ?? s['mixsongid'] ?? ''}',
              ),
            ),
          ),
        );
      }
    } else {
      for (final c in lists.whereType<Map<String, dynamic>>()) {
        // 字段为 camelCase（对齐 KuGouMusicApi / SPlayer Desktop-only
        // `apis/kugou/modules/search.ts`）；歌单 id 由 [kgSearchItemId]
        // 优先取 `gid`，避免把数字 `specialid` 当 global_collection_id。
        final id = kgSearchItemId(c, type: type);
        if (id.isEmpty) continue;
        final title =
            (c['specialname'] ??
                    c['albumname'] ??
                    c['AlbumName'] ??
                    c['authorname'] ??
                    c['AuthorName'])
                ?.toString() ??
            '';
        final coverTpl =
            (c['img'] ??
                    c['imgurl'] ??
                    c['ImgUrl'] ??
                    c['Avatar'] ??
                    c['FirstFrameImage'])
                ?.toString();
        items.add(
          CoverItem(
            id: id,
            title: title,
            cover: kgFillCover(coverTpl, 300),
            source: 'kugou',
            subtitle: type == 'special'
                ? (c['nickname']?.toString() ?? '')
                : type == 'album'
                ? (c['singer']?.toString() ??
                      c['singername']?.toString() ??
                      c['SingerName']?.toString() ??
                      '')
                : '',
          ),
        );
      }
    }
    return SearchResult(
      items: items,
      total: totalNum > 0 ? totalNum : items.length,
      hasMore: items.length >= pagesize,
    );
  }
}
