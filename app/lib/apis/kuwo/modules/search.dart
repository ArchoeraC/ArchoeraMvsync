// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 旧版搜索（`search.kuwo.cn/r.s`）：单曲 / 专辑 / 歌手 / 歌单 / 专辑详情 /
/// 歌手曲目。所有条目字段名全大写、值为字符串，正文含 `&nbsp;`。
library;

import '../core/config.dart';
import '../core/parse.dart';
import '../core/request.dart';

/// 搜索分页结果。
class KwSearchPage<T> {
  const KwSearchPage({
    required this.items,
    required this.total,
    required this.hasMore,
  });

  final List<T> items;
  final int total;
  final bool hasMore;
}

/// 旧版搜索原始单曲条目（未归一化；由宿主转成 `Track`）。
class KwSong {
  const KwSong({
    required this.rid,
    required this.name,
    this.artist = '',
    this.album = '',
    this.albumId = '',
    this.artistId = '',
    this.duration = 0,
    this.cover,
    this.mInfo = '',
    this.pay = false,
  });

  final String rid;
  final String name;
  final String artist;
  final String album;
  final String albumId;
  final String artistId;

  /// 时长（秒）。
  final int duration;
  final String? cover;

  /// 音质描述串（`MINFO`）。
  final String mInfo;

  /// 是否付费曲目（`PAY` 非 0）。
  final bool pay;

  String get link => 'https://www.kuwo.cn/play_detail/$rid';

  bool get hasHiRes => kwLevelFromMInfo(mInfo) == 'hi-res';
  bool get hasLossless => kwLevelFromMInfo(mInfo) == 'lossless';
  bool get hasHq => kwLevelFromMInfo(mInfo) == 'hq';
}

/// 旧版搜索原始专辑条目。
class KwAlbum {
  const KwAlbum({
    required this.id,
    required this.name,
    this.artist = '',
    this.artistId = '',
    this.cover,
    this.trackCount = 0,
    this.company = '',
    this.publishTime = '',
    this.intro = '',
  });

  final String id;
  final String name;
  final String artist;
  final String artistId;
  final String? cover;
  final int trackCount;
  final String company;
  final String publishTime;
  final String intro;
}

/// 旧版搜索原始歌手条目。
class KwArtist {
  const KwArtist({
    required this.id,
    required this.name,
    this.cover,
    this.songCount = 0,
    this.albumCount = 0,
    this.intro = '',
    this.country = '',
  });

  final String id;
  final String name;
  final String? cover;
  final int songCount;
  final int albumCount;
  final String intro;
  final String country;
}

/// 旧版搜索原始歌单条目。
class KwPlaylist {
  const KwPlaylist({
    required this.id,
    required this.name,
    this.cover,
    this.creator = '',
    this.trackCount = 0,
    this.playCount = 0,
    this.intro = '',
    this.tags = '',
  });

  final String id;
  final String name;
  final String? cover;
  final String creator;
  final int trackCount;
  final int playCount;
  final String intro;
  final String tags;
}

/// 搜索单曲（`ft=music`）。
Future<KwSearchPage<KwSong>> kwSearchSongs(
  String keyword, {
  int page = 0,
  int limit = 30,
}) async {
  final body = await kwGetLegacyJson(
    kwBuildUrl(kwLegacySearchUrl, {
      'all': keyword,
      'ft': 'music',
      'itemset': 'web_2013',
      'client': 'kt',
      'pcmp4': '1',
      'geo': 'c',
      'vipver': '1',
      ...kwLegacyPageParams(page: page, limit: limit),
    }),
    path: 'search/music',
  );
  // 条目字段名与搜索 `abslist` 相同（`SONGNAME` / `MUSICRID` / `MINFO`），
  // 复用一套解析，避免两处口径漂移。
  final list = body['abslist'];
  final items = <KwSong>[];
  if (list is List) {
    for (final raw in list.whereType<Map>()) {
      final song = kwSongFromLegacy(Map<String, dynamic>.from(raw));
      if (song != null) items.add(song);
    }
  }
  final total = kwInt(body['TOTAL']);
  return KwSearchPage(
    items: items,
    total: total == 0 ? items.length : total,
    hasMore: total > (page + 1) * limit || (total == 0 && items.length >= limit),
  );
}

/// 旧版 `abslist` / `musiclist` 条目 → [KwSong]。
///
/// 两簇接口字段名不同，都要认：
/// - `search.kuwo.cn` 搜索 `abslist`：`SONGNAME` / `ARTIST` / `ALBUM` / `MINFO`；
/// - `search.kuwo.cn` 歌手曲目与 `kbangserver` / `nplserver` 的 `musiclist`：
///   小写 + `musicrid` / `web_albumpic_short` / `fpay`。
///
/// 只认前一套会让歌手页、榜单页整页空白（2026-12-15 实测歌手曲目 0 条）。
KwSong? kwSongFromLegacy(Map<String, dynamic> raw) {
  final rid = kwRid(
    raw['MUSICRID'] ??
        raw['musicrid'] ??
        raw['mp3rid'] ??
        raw['DC_TARGETID'] ??
        raw['id'] ??
        raw['rid'],
  );
  final name = decodeKwText(
    raw['SONGNAME'] ?? raw['name'] ?? raw['NAME'] ?? raw['fsongname'],
  );
  if (rid.isEmpty || name.isEmpty) {
    return null;
  }
  // `fpay` 是 `musiclist`（歌手曲目 / 歌单）的付费标记，`1` = 需 VIP / 购买。
  final pay = (raw['fpay']?.toString() ?? '0') != '0';
  final picShort = (raw['web_albumpic_short'] ?? '').toString();
  final cover = kwCover(
    (() {
      final value =
          raw['MVPIC'] ??
          raw['PICPATH'] ??
          raw['hts_MVPIC'] ??
          raw['albumpic'] ??
          raw['img'];
      if (value != null && value.toString().trim().isNotEmpty) {
        return value.toString();
      }
      return picShort.isEmpty ? null : kwPicFromShort(picShort);
    })(),
  );
  return KwSong(
    rid: rid,
    name: name,
    artist: kwJoinArtists(
      raw['ARTIST'] ?? raw['ARTISTNAME'] ?? raw['artist'] ?? raw['fartist'],
    ),
    album: decodeKwText(raw['ALBUM'] ?? raw['album']),
    albumId: kwInt(raw['ALBUMID'] ?? raw['albumid'] ?? raw['album_id']).toString(),
    artistId: kwInt(
      raw['ARTISTID'] ?? raw['artistid'] ?? raw['artist_id'] ?? raw['allartistid'],
    ).toString(),
    duration: kwDurationSeconds(raw['DURATION'] ?? raw['duration']),
    cover: cover,
    mInfo: (raw['MINFO'] ?? raw['N_MINFO'] ?? '').toString(),
    pay: pay,
  );
}

/// 新云同步（`pl3_getlist`）的歌曲数组元素 → [KwSong]。
///
/// **实测口径（2026-12-15，真实账号）**：`info.musiclist` 里的元素字段与旧接口
/// `getlistinfo` 的 `musiclist` **完全一致**——`id` / `name` / `artist` /
/// `album` / `albumid` / `artistid` / `duration` / `MINFO` / `fpay` /
/// `albumpic`，即直接复用 [kwSongFromLegacy] 即可。
///
/// 拆包文档 §3.1 列的 `rid` / `song` / `nsig1`… 是客户端**内部结构体**的字段名
/// （`_GetSongFormJsonArray` 写入 `CCloudSong` 时的键），线上 JSON 并不用这些
/// 键；这里仍兼容 `rid` / `song`，但以 `id` / `name` 为准。
KwSong? kwSongFromCloudSong(Map<String, dynamic> raw) {
  final song = kwSongFromLegacy(raw);
  if (song != null) return song;
  // 兜底：文档口径的 `rid` + `song`（字段集精简时的响应）。
  final rid = kwRid(raw['rid']);
  final name = decodeKwText(raw['song'] ?? raw['songname']);
  if (rid.isEmpty || name.isEmpty) return null;
  return KwSong(
    rid: rid,
    name: name,
    artist: kwJoinArtists(raw['artist']),
    album: decodeKwText(raw['album']),
    albumId: kwInt(raw['albumid']).toString(),
    artistId: kwInt(raw['artistid']).toString(),
    duration: kwDurationSeconds(raw['duration']),
    mInfo: (raw['MINFO'] ?? raw['N_MINFO'] ?? '').toString(),
    pay: kwInt(raw['fpay'] ?? raw['pay']) != 0,
  );
}

/// 搜索专辑（`ft=album`）。
Future<KwSearchPage<KwAlbum>> kwSearchAlbums(
  String keyword, {
  int page = 0,
  int limit = 30,
}) async {
  final body = await kwGetLegacyJson(
    kwBuildUrl(kwLegacySearchUrl, {
      'all': keyword,
      'ft': 'album',
      'itemset': 'web_2013',
      'client': 'kt',
      'pcmp4': '1',
      'geo': 'c',
      'vipver': '1',
      ...kwLegacyPageParams(page: page, limit: limit),
    }),
    path: 'search/album',
  );
  final list = body['albumlist'] ?? body['abslist'];
  final items = <KwAlbum>[];
  if (list is List) {
    for (final raw in list.whereType<Map>()) {
      final album = kwAlbumFromLegacy(Map<String, dynamic>.from(raw));
      if (album != null) items.add(album);
    }
  }
  final total = kwInt(body['TOTAL'] ?? body['SHOW']);
  return KwSearchPage(
    items: items,
    total: total == 0 ? items.length : total,
    hasMore: total > (page + 1) * limit || (total == 0 && items.length >= limit),
  );
}

/// 旧版专辑条目 → [KwAlbum]。
KwAlbum? kwAlbumFromLegacy(Map<String, dynamic> raw) {
  final id = kwInt(raw['albumid'] ?? raw['id'] ?? raw['ALBUMID']).toString();
  final name = decodeKwText(raw['name'] ?? raw['ALBUM'] ?? raw['album']);
  if (id.isEmpty || id == '0' || name.isEmpty) return null;
  return KwAlbum(
    id: id,
    name: name,
    artist: kwJoinArtists(raw['artist'] ?? raw['ARTIST']),
    artistId: kwInt(raw['artistid'] ?? raw['ARTISTID']).toString(),
    cover: kwCover(
      (raw['hts_img'] ?? raw['img'] ?? raw['pic'] ?? raw['albumpic'])
          ?.toString(),
    ),
    trackCount: kwInt(
      raw['musiccnt'] ?? raw['songnum'] ?? raw['SONGNUM'] ?? raw['trackcount'],
    ),
    company: decodeKwText(raw['company']),
    publishTime: (raw['pub'] ?? raw['publishTime'] ?? '').toString(),
    intro: decodeKwText(raw['info'] ?? raw['intro'] ?? raw['desc']),
  );
}

/// 搜索歌手（`ft=artist`）。
Future<KwSearchPage<KwArtist>> kwSearchArtists(
  String keyword, {
  int page = 0,
  int limit = 30,
}) async {
  final body = await kwGetLegacyJson(
    kwBuildUrl(kwLegacySearchUrl, {
      'all': keyword,
      'ft': 'artist',
      'itemset': 'web_2013',
      'client': 'kt',
      ...kwLegacyPageParams(page: page, limit: limit),
    }),
    path: 'search/artist',
  );
  final list = body['abslist'];
  final items = <KwArtist>[];
  if (list is List) {
    for (final raw in list.whereType<Map>()) {
      final artist = kwArtistFromLegacy(Map<String, dynamic>.from(raw));
      if (artist != null) items.add(artist);
    }
  }
  final total = kwInt(body['TOTAL']);
  return KwSearchPage(
    items: items,
    total: total == 0 ? items.length : total,
    hasMore: total > (page + 1) * limit || (total == 0 && items.length >= limit),
  );
}

/// 旧版歌手条目 → [KwArtist]（`PICPATH` 是相对路径，需拼 `BASEPICPATH`）。
KwArtist? kwArtistFromLegacy(Map<String, dynamic> raw) {
  final id = kwInt(raw['ARTISTID'] ?? raw['DC_TARGETID'] ?? raw['id'])
      .toString();
  final name = decodeKwText(raw['ARTIST'] ?? raw['name']);
  if (id.isEmpty || id == '0' || name.isEmpty) return null;
  final base = (raw['BASEPICPATH'] ?? '').toString();
  final picPath = (raw['PICPATH'] ?? raw['pic'] ?? '').toString();
  final cover = kwCover(
    picPath.isEmpty
        ? null
        : picPath.startsWith('http')
        ? picPath
        : '${base.endsWith('/') ? base : '$base/'}$picPath',
  );
  return KwArtist(
    id: id,
    name: name,
    cover: cover,
    songCount: kwInt(raw['SONGNUM'] ?? raw['musicnum']),
    albumCount: kwInt(raw['ALBUMNUM'] ?? raw['albumnum']),
    intro: decodeKwText(raw['desc'] ?? raw['intro']),
    country: decodeKwText(raw['COUNTRY'] ?? raw['country']),
  );
}

/// 搜索歌单（`ft=playlist`）。
Future<KwSearchPage<KwPlaylist>> kwSearchPlaylists(
  String keyword, {
  int page = 0,
  int limit = 30,
}) async {
  final body = await kwGetLegacyJson(
    kwBuildUrl(kwLegacySearchUrl, {
      'all': keyword,
      'ft': 'playlist',
      'itemset': 'web_2013',
      'client': 'kt',
      ...kwLegacyPageParams(page: page, limit: limit),
    }),
    path: 'search/playlist',
  );
  final list = body['abslist'];
  final items = <KwPlaylist>[];
  if (list is List) {
    for (final raw in list.whereType<Map>()) {
      final playlist = kwPlaylistFromLegacy(Map<String, dynamic>.from(raw));
      if (playlist != null) items.add(playlist);
    }
  }
  final total = kwInt(body['TOTAL']);
  return KwSearchPage(
    items: items,
    total: total == 0 ? items.length : total,
    hasMore: total > (page + 1) * limit || (total == 0 && items.length >= limit),
  );
}

/// 旧版歌单条目 → [KwPlaylist]。
KwPlaylist? kwPlaylistFromLegacy(Map<String, dynamic> raw) {
  final id = kwInt(
    raw['playlistid'] ?? raw['DC_TARGETID'] ?? raw['id'],
  ).toString();
  final name = decodeKwText(raw['name'] ?? raw['title']);
  if (id.isEmpty || id == '0' || name.isEmpty) return null;
  return KwPlaylist(
    id: id,
    name: name,
    cover: kwCover((raw['hts_pic'] ?? raw['pic'])?.toString()),
    creator: decodeKwText(raw['nickname'] ?? raw['userName']),
    trackCount: kwInt(raw['songnum'] ?? raw['songcount']),
    playCount: kwInt(raw['playcnt']),
    intro: decodeKwText(raw['intro']),
    tags: decodeKwText(raw['tags']),
  );
}

/// 旧版响应里的歌曲数组（`musiclist` / `abslist`）→ [KwSong] 列表。
///
/// `musiclist` 既可能直接是数组（旧版服务），也可能嵌一层 `mlist`
/// （`{musiclist: [...]}`，部分节点按平台分组返回），两种都认。
List<KwSong> kwSongsFromBody(Map<String, dynamic> body) {
  final mlist = body['mlist'];
  final candidates = <Object?>[
    body['musiclist'],
    body['abslist'],
    body['albumlist2'],
    if (mlist is Map) mlist['musiclist'],
  ];
  final out = <KwSong>[];
  for (final candidate in candidates) {
    if (candidate is! List) continue;
    for (final raw in candidate.whereType<Map>()) {
      final song = kwSongFromLegacy(Map<String, dynamic>.from(raw));
      if (song != null) out.add(song);
    }
    if (out.isNotEmpty) break;
  }
  return out;
}

/// 专辑详情（`stype=albuminfo`，`albumlist` 为曲目）。
Future<({KwAlbum? meta, List<KwSong> songs})> kwAlbumDetail(
  String albumId, {
  int page = 0,
  int limit = 100,
}) async {
  final body = await kwGetLegacyJson(
    kwBuildUrl(kwLegacySearchUrl, {
      'pn': '$page',
      'rn': '$limit',
      'stype': 'albuminfo',
      'albumid': albumId,
      'sortby': '0',
      'alflac': '1',
      'show_copyright_off': '1',
      'pcmp4': '1',
      'encoding': 'utf8',
    }),
    path: 'album/detail',
  );
  KwAlbum? meta;
  if (page == 0) {
    meta = kwAlbumFromLegacy(body);
  }
  return (meta: meta, songs: kwSongsFromBody(body));
}

/// 歌手曲目（`stype=artist2music`）。
Future<KwSearchPage<KwSong>> kwArtistSongs(
  String artistId, {
  int page = 0,
  int limit = 100,
}) async {
  final body = await kwGetLegacyJson(
    kwBuildUrl(kwLegacySearchUrl, {
      'stype': 'artist2music',
      'artistid': artistId,
      'sortby': '0',
      'alflac': '1',
      'pcmp4': '1',
      ...kwLegacyPageParams(page: page, limit: limit),
    }),
    path: 'artist/songs',
  );
  final items = kwSongsFromBody(body);
  final total = kwInt(body['total']);
  return KwSearchPage(
    items: items,
    total: total == 0 ? items.length : total,
    hasMore: total > (page + 1) * limit || (total == 0 && items.length >= limit),
  );
}

/// 歌手资料（`stype=artistinfo`）。
///
/// 这一支返回的字段与搜索条目完全不同：`name` / `pic` / `hts_pic` /
/// `musicnum` / `albumnum` / `desc` / `country`（没有 `ARTIST` / `SONGNUM`）。
Future<KwArtist?> kwArtistInfo(String artistId) async {
  final body = await kwGetLegacyJson(
    kwBuildUrl(kwLegacySearchUrl, {
      'stype': 'artistinfo',
      'artistid': artistId,
      'encoding': 'utf8',
      'rformat': 'json',
    }),
    path: 'artist/info',
  );
  final id = kwInt(body['id'] ?? body['ARTISTID'] ?? artistId).toString();
  final name = decodeKwText(body['name'] ?? body['ARTIST']);
  if (name.isEmpty) return null;
  final pic = (body['hts_pic'] ?? body['pic'] ?? body['PICPATH'] ?? '')
      .toString()
      .trim();
  return KwArtist(
    id: id.isEmpty || id == '0' ? artistId : id,
    name: name,
    cover: kwCover(pic.isEmpty ? null : pic),
    songCount: kwInt(body['musicnum'] ?? body['SONGNUM']),
    albumCount: kwInt(body['albumnum'] ?? body['ALBUMNUM']),
    intro: decodeKwText(body['desc'] ?? body['intro']),
    country: decodeKwText(body['country'] ?? body['COUNTRY']),
  );
}

/// 搜索建议关键词（`ft=music` 的结果名去重，最多 [limit] 条）。
Future<List<String>> kwSearchSuggest(String keyword, {int limit = 10}) async {
  final page = await kwSearchSongs(keyword, page: 0, limit: limit);
  final seen = <String>{};
  final out = <String>[];
  for (final song in page.items) {
    if (seen.add(song.name)) out.add(song.name);
    if (out.length >= limit) break;
  }
  return out;
}

/// 热搜词（搜索页热词条；来自搜索接口对空串的兜底不可用，改用榜单名兜底）。
Future<List<String>> kwHotKeywords({int limit = 10}) async {
  final page = await kwSearchSongs('热门', page: 0, limit: limit);
  return page.items.map((s) => s.name).toList(growable: false);
}
