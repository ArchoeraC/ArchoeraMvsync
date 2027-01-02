// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// QM 搜索（签名桌面协议）——`musics.fcg` + `zzcSign`，覆盖四类。
///
/// 统一走 `music.search.SearchCgiService / DoSearchForQQMusicDesktop`：
/// - `comm.ct=19` 下发完整音质字段（`size_hires`/`size_new`/`size_dolby`/
///   `size_dts`/`hires_*`），供上层精确档位；
/// - `search_type`：0 单曲 / 1 歌手 / 2 专辑 / 3 歌单；
/// - 响应体按类分列（`body.{song,singer,album,songlist}.list`）。
///
/// 单页硬上限：`num_per_page>50` 服务端直接返回空（实测），歌手更严（>40 空）。
/// 签名只覆盖请求体，调用方需保证签名串与实际发送字节一致（见 core/sign.dart）。
///
/// 来源：协议事实参考 baka-plugins `plugins/qq.js`（无许可证，未复制其表达）。
library;

import 'dart:convert';
import 'dart:math';

import '../core/config.dart';
import '../core/device.dart';
import '../core/pacing.dart';
import '../core/params.dart';
import '../core/request.dart';
import '../core/sign.dart';
import '../core/song_map.dart';
import '../core/types.dart';
import '../../../l10n/l10n.dart' show currentL10n;

/// 搜索响应带封面（`album.mid`/`pmid`），且 `size_hires` 优先于 `size_new`；
/// 封面字段保持重构前「排在音质字段之后」的键顺序。
const _songConfig = QmSongMapConfig(
  albumNameKeys: ['name', 'title'],
  withCover: true,
  preferSizeHires: true,
  coverFieldsLast: true,
);

String _secureUrl(String? url) => qmNormalizeCover(url);

String _stripHighlight(String? text) =>
    (text ?? '').replaceAll(RegExp(r'</?em>'), '');

/// 桌面 comm：`ct=19` 取全量音质。
///
/// 已登录时注入 `uin/qq/authst/tmeLoginType=2`（对齐 core/request.dart 的
/// 移动 comm 组装；未登录为访客 `uin=0`/`tmeLoginType=0`）。
///
/// `guid` 取自持久化设备身份（旧实现是社区共享的硬编码常量——所有用户都用
/// 同一个 GUID，是很容易被聚类的特征）。`wid` 仍是客户端公开常量。
Map<String, dynamic> _desktopComm() {
  final cookies = qmGetQQMusicCookies();
  final uin = qmGetQQMusicUin();
  final musicKey = cookies['qm_keyst'] ?? cookies['qqmusic_key'];
  final loggedIn = uin != '0' && musicKey != null && musicKey.isNotEmpty;
  return <String, dynamic>{
    '_channelid': '0',
    '_os_version': '6.2.9200-2',
    'ct': '19',
    'cv': '2151',
    'guid': qmGetDevice().guid.toUpperCase(),
    'patch': '118',
    'psrf_access_token_expiresAt': 0,
    'psrf_qqaccess_token': '',
    'psrf_qqopenid': '',
    'psrf_qqunionid': '',
    'tmeAppID': 'qqmusic',
    'tmeLoginType': loggedIn ? 2 : 0,
    'uin': loggedIn ? uin : '0',
    'wid': '7223299733393904640',
    if (loggedIn) ...<String, dynamic>{'qq': uin, 'authst': musicKey},
  };
}

/// 桌面 searchid：32 位随机 hex（大写）+ 5 位随机数字（对齐 `qq.js:327`）。
String _genSearchId() {
  const hex = '0123456789abcdef';
  final rnd = Random();
  final buf = StringBuffer();
  for (var i = 0; i < 32; i++) {
    buf.write(hex[rnd.nextInt(16)]);
  }
  return '${buf.toString().toUpperCase()}'
      '${rnd.nextInt(100000).toString().padLeft(5, '0')}';
}

/// 瞬时错误重试次数与退避（只对传输级错误；风控/业务码不重试）。
///
/// 旧实现为 2（共 3 次），叠加上请求层重试，一次搜索最多 9 个请求；实测
/// 同出口连打 4 次即触发 `inner=2001`，故收窄到 1 次。
const int _maxRetry = 1;
const int _retryBackoffMs = 400;

Future<void> _delay(int ms) => Future.delayed(Duration(milliseconds: ms));

/// 发起一次签名桌面搜索，返回 `SearchCgiService.data`（含 `body`/`meta`）。
///
/// 非零外层/内层码按 `core/request.dart` 语义归一：`2001` 归风控 [QmErrorKind.risk]，
/// 其余归 [QmErrorKind.code]；`meta.is_filter<0`（额外验证过滤为空）亦归风控。
Future<Map<String, dynamic>> _desktopSearch(
  String keywords,
  int page,
  int limit,
  int searchType,
) async {
  // 全局风控冷却：命中过 risk 后冷却期内直接失败，不联网（见 core/pacing.dart）。
  final cooling = qmRiskCooldownRemaining();
  if (cooling > Duration.zero) {
    throw QmRequestException(
      currentL10n().qqErrRiskCooling(seconds: cooling.inSeconds + 1),
      kind: QmErrorKind.risk,
      inner: qmRiskInnerCode,
    );
  }
  final comm = _desktopComm();
  final userAgent = qmHeaders['User-Agent'] ?? '';
  final body = <String, dynamic>{
    'comm': comm,
    'music.search.SearchCgiService': <String, dynamic>{
      'module': 'music.search.SearchCgiService',
      'method': 'DoSearchForQQMusicDesktop',
      'param': <String, dynamic>{
        'grp': 1,
        'num_per_page': limit.clamp(1, 50),
        'page_num': page,
        'query': keywords,
        'remoteplace': 'txt.newclient.top',
        'search_type': searchType,
        'searchid': _genSearchId(),
      },
    },
  };
  final sign = qmZzcSign(jsonEncode(body));
  final url = '$qmDesktopApiUrl?sign=$sign';

  // 瞬时错误自动重试（带退避）；风控（2001 / is_filter<0）**不重试并记全局
  // 冷却**；业务码不重试（参数/权限问题重试也不会恢复）。
  Object? lastErr;
  for (var attempt = 0; attempt <= _maxRetry; attempt++) {
    try {
      final data = await qmPostRaw(
        body,
        url: url,
        extraHeaders: {'User-Agent': userAgent},
      );
      final node = data['music.search.SearchCgiService'];
      final nodeMap = node is Map ? node : const <String, dynamic>{};
      final outer = qmNumOf(data['code']);
      final inner = qmNumOf(nodeMap['code']);
      if (outer == 0 && inner == 0) {
        final nodeData = nodeMap['data'];
        final dataMap = nodeData is Map
            ? Map<String, dynamic>.from(nodeData)
            : const <String, dynamic>{};
        final metaRaw = dataMap['meta'];
        final metaMap = metaRaw is Map ? metaRaw : const <String, dynamic>{};
        final filter = metaMap['is_filter'];
        if (filter is num && filter.toInt() < 0) {
          qmNoteRisk();
          throw QmRequestException(
            currentL10n().qqErrSearchRiskFilter(filter: filter.toInt()),
            kind: QmErrorKind.risk,
            outer: outer,
            inner: qmRiskInnerCode,
          );
        }
        qmNoteSuccess();
        return dataMap;
      }
      final risk = outer == qmRiskInnerCode || inner == qmRiskInnerCode;
      if (risk) qmNoteRisk();
      throw QmRequestException(
        risk
            ? currentL10n().qqErrSearchBlocked(outer: outer, inner: inner)
            : currentL10n().qqErrSearchFailed(outer: outer, inner: inner),
        kind: risk ? QmErrorKind.risk : QmErrorKind.code,
        outer: outer,
        inner: inner,
      );
    } on QmRequestException catch (e) {
      // risk 立即抛（不重试）；业务码同样不重试。
      if (e.kind == QmErrorKind.risk || e.kind == QmErrorKind.code) rethrow;
      lastErr = e;
      if (attempt >= _maxRetry) break;
    } catch (err) {
      lastErr = err;
      if (attempt >= _maxRetry) break;
    }
    await _delay(_retryBackoffMs * (attempt + 1));
  }
  throw QmRequestException(
    currentL10n().qqErrSearchNetwork(err: '$lastErr'),
    kind: QmErrorKind.transient,
    retryable: false,
  );
}

/// 取分列节点（`body.<key>.list`）为可写 Map 列表。
List<Map<String, dynamic>> _listOf(Object? node) {
  if (node is! Map) return const [];
  final list = node['list'];
  if (list is! List) return const [];
  return list
      .whereType<Map>()
      .map((m) => Map<String, dynamic>.from(m))
      .toList();
}

Map<String, dynamic> _mapAlbum(Map album) {
  final singerList = album['singer_list'] as List?;
  return <String, dynamic>{
    'id': '${album['albumID'] ?? album['albumMID'] ?? ''}',
    'name': album['albumName'] ?? '',
    'cover': _secureUrl(album['albumPic']?.toString()),
    'artist': album['singerName'] ?? qmFormatSingerName(singerList),
    'artistMid': album['singerMID'] ?? '',
    'trackCount': qmNumOf(album['song_count']),
  };
}

Map<String, dynamic> _mapArtist(Map artist) => <String, dynamic>{
  'id': artist['singerMID'] ?? '${artist['singerID'] ?? ''}',
  'name': _stripHighlight(artist['singerName']?.toString()),
  'cover': _secureUrl(artist['singerPic']?.toString()),
  'albumCount': qmNumOf(artist['albumNum']),
  'songCount': qmNumOf(artist['songNum']),
};

Map<String, dynamic> _mapPlaylist(Map playlist) {
  final creator = playlist['creator'];
  final creatorMap = creator is Map ? creator : const <String, dynamic>{};
  return <String, dynamic>{
    'id': '${playlist['dissid'] ?? ''}',
    'name': _stripHighlight(playlist['dissname']?.toString()),
    'cover': _secureUrl(playlist['imgurl']?.toString()),
    'creator': creatorMap['name'] ?? '',
    'trackCount': qmNumOf(playlist['song_count']),
    'playCount': qmNumOf(playlist['listennum']),
  };
}

/// 类型码（桌面协议）：0 单曲 / 1 歌手 / 2 专辑 / 3 歌单。
QmModule qmSearch = (params) async {
  final keywords = params['keywords'] as String?;
  final page = params.number('page', 1);
  final limit = params.number('limit', 30);
  final type = params.number('type');

  if (keywords == null || keywords.isEmpty) {
    return {'code': 400, 'total': 0, 'message': 'keywords required'};
  }

  final data = await _desktopSearch(keywords, page, limit, type);
  final meta = data['meta'];
  final metaMap = meta is Map ? meta : const <String, dynamic>{};
  final body = data['body'];
  final bodyMap = body is Map ? body : const <String, dynamic>{};
  final total = qmNumOf(metaMap['sum'] ?? metaMap['estimate_sum']);

  switch (type) {
    case 0:
      return {
        'code': 200,
        'total': total,
        'songs': _listOf(bodyMap['song'])
            .map((song) => qmMapSong(song, config: _songConfig))
            .toList(),
      };
    case 1:
      return {
        'code': 200,
        'total': total,
        'artists': _listOf(bodyMap['singer']).map(_mapArtist).toList(),
      };
    case 2:
      return {
        'code': 200,
        'total': total,
        'albums': _listOf(bodyMap['album']).map(_mapAlbum).toList(),
      };
    case 3:
      return {
        'code': 200,
        'total': total,
        'playlists': _listOf(bodyMap['songlist']).map(_mapPlaylist).toList(),
      };
    default:
      return {
        'code': 400,
        'total': 0,
        'message': 'unsupported search type: $type',
      };
  }
};
