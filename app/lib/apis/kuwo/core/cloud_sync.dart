// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 新云同步协议（`KwModNewCloudSync.dll` 的 `pl3_*`）。
///
/// 「我喜欢」（`MYFAVORITE`）不是独立接口，而是云列表里的一个特殊歌单，
/// 只能经新云同步取：
///
/// ```
/// POST http://nplserver.kuwo.cn/pl.svc
///     ?op=%s&encode=utf-8&plat=pc&corp=kuwo&uid=%u&sid=%u
///     &devid=%d&prod=%s&ttime=%u&source=%s
/// Cookie: kwreqinfo=…
/// body: JSON（与业务相关，见各调用点）
/// ```
///
/// 与旧接口的区别：
/// - 旧接口（`getlikeinfo` / `getlistinfo`）是 GET + 明文参数，只能拿**收藏的
///   歌单**与公开歌单；
/// - 新云是 POST + JSON，`pl3_getuserlists` 拉用户全部列表（含 `MYFAVORITE`），
///   `pl3_getlist` 拉某个列表的歌曲（带 `sig` 增量签名）。
///
/// 响应一律以**顶层 `errcode`** 判定：`0` 成功，其余为业务失败（`reason` 可读）。
///
/// 本文事实来自对 `KwModNewCloudSync.dll` 的静态分析（操作分发 `0x1000ea80`、
/// URL 模板 `0x1001e040`、响应键 `info`/`musiclist`/`pagenum`/`songchange`）。
library;

import 'dart:convert';

import '../core/config.dart';
import '../core/parse.dart';
import '../core/request.dart';
import '../core/session.dart';

/// 云列表类型（`CNewCloudSyncImpl` 的列表 `type` 字段）。
const kwCloudListMyFavorite = 'MYFAVORITE';
const kwCloudListGeneral = 'GENERAL';
const kwCloudListRadio = 'RADIO';

/// 新云同步响应。
class KwCloudResponse {
  const KwCloudResponse({
    required this.errcode,
    required this.body,
    this.reason = '',
  });

  /// 业务码（`0` = 成功）。
  final int errcode;

  /// 原始响应体（调用方按 op 取字段）。
  final Map<String, dynamic> body;

  /// 失败原因（`reason` 字段；成功为空串）。
  final String reason;

  bool get ok => errcode == 0;

  /// 登录态失效：新云未登录 / sid 过期统一回 `603`（`param error`）。
  bool get sessionInvalid => errcode == 603 || errcode == 601;
}

/// 云列表条目（`pl3_getuserlists` 的 `plist` 元素）。
class KwCloudList {
  const KwCloudList({
    required this.pid,
    required this.title,
    required this.type,
    this.musicnum = 0,
    this.sig = 0,
    this.intro = '',
    this.pic,
    this.ispub = true,
  });

  /// 列表 id（`pid`）。
  final String pid;
  final String title;

  /// 列表类型：`GENERAL` / `RADIO` / `MYFAVORITE`。
  final String type;

  /// 歌曲数（`musicnum`）。
  final int musicnum;

  /// 增量签名（`pl3_getlist` 的 `sig`）。
  final int sig;

  final String intro;
  final String? pic;
  final bool ispub;

  bool get isMyFavorite => type == kwCloudListMyFavorite;

  factory KwCloudList.fromJson(Map<String, dynamic> json) => KwCloudList(
    pid: kwInt(json['pid'] ?? json['id']).toString(),
    title: decodeKwText(json['title'] ?? json['name']),
    type: (json['type'] ?? '').toString(),
    musicnum: kwInt(json['musicnum'] ?? json['music_num']),
    sig: kwInt(json['sig']),
    intro: decodeKwText(json['intro']),
    pic: kwCover(json['pic']?.toString()),
    // `hidden` / `ispub` 以 0/1 表示；缺省按公开处理。
    ispub: kwInt(json['ispub'] ?? 1) != 0,
  );
}

/// `pl3_getlist` 的一页结果。
class KwCloudListPage {
  const KwCloudListPage({
    required this.songs,
    required this.pagenum,
    required this.sig,
    required this.songchange,
    required this.info,
  });

  final List<dynamic> songs;

  /// 总页数（`pagenum`）；0 或缺省表示只有一页。
  final int pagenum;

  /// 服务端把 `sig` 回写（下次请求原样带上）。
  final int sig;

  /// 歌曲变更标记（`songchange`；本地缓存增量判断用）。
  final int songchange;

  /// 列表元信息（`info`）。
  final Map<String, dynamic> info;
}

/// 组装新云请求 URL（`op` 已经包含 `&pid=…&sig=…&pn=…` 等附加段）。
///
/// `op` 里的 `&` / `=` 是**协议的一部分**（服务端按 `pl3_getlist&pid=…` 整串
/// 匹配），因此这里手工拼接并让 `op` 原样保留，不能用 [kwBuildUrl]——那会把
/// `&pid=` 编码成 `%26pid%3D`，服务端解析不到 op 参数（实测表现为空响应）。
///
/// `devid` **必须非空**：模板是 `%d`，未注册设备号时传空串会被拒为
/// `errcode=603 param error`（实测），因此缺省补 `0`。
String kwCloudUrl(String op, {String? uid, String? sid, String? devid}) {
  final resolvedDevid = (devid ?? kwDevId()).trim();
  final params = <String, String>{
    'encode': 'utf-8',
    'plat': 'pc',
    'corp': 'kuwo',
    'uid': uid ?? kwUid(),
    'sid': sid ?? kwSid(),
    'devid': resolvedDevid.isEmpty ? '0' : resolvedDevid,
    'prod': kwClientVersion,
    'ttime': '${DateTime.now().millisecondsSinceEpoch ~/ 1000}',
    'source': kwCloudSource,
  };
  final tail = params.entries
      .map(
        (e) =>
            '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
      )
      .join('&');
  return '$kwPlaylistDetailUrl?op=$op&$tail';
}

/// `source` 参数：客户端取 `GetInstallSRC`（安装来源标识）。
///
/// 取不到安装来源时用客户端 `mbox` 系列（与取流 `source=mbox` 一致）；
/// 服务端实测不校验该值是否与 `prod` 匹配。
const kwCloudSource = 'mbox';

/// 新云 POST（`body` 为 JSON；无 body 时发 `{}`）。
Future<KwCloudResponse> kwCloudPost(
  String url, {
  Object? body,
  String op = '',
  Duration timeout = const Duration(seconds: 15),
}) async {
  final text = await kwHttpPost(
    url,
    body: jsonEncode(body ?? const <String, dynamic>{}),
    headers: {
      'Content-Type': 'application/json',
      ...kwFetchHeaders(reqsrc: op.isEmpty ? 'cloudsync' : op),
    },
    timeout: timeout,
  );
  final dynamic decoded;
  try {
    decoded = decodeKwLegacyJson(text);
  } on FormatException {
    throw KwApiException('新云响应不是 JSON', path: 'cloud/$op');
  }
  if (decoded is! Map) {
    throw KwApiException('新云响应结构异常（${decoded.runtimeType}）', path: 'cloud/$op');
  }
  final map = Map<String, dynamic>.from(decoded);
  return KwCloudResponse(
    errcode: kwInt(map['errcode']),
    body: map,
    reason: (map['reason'] ?? '').toString(),
  );
}

/// 拉用户全部云列表（`pl3_getuserlists`，无附加参数）。
///
/// 返回结果里含 `type == MYFAVORITE` 的「我喜欢」列表。
Future<({KwCloudResponse response, List<KwCloudList> lists})>
kwCloudUserLists({
  String? uid,
  String? sid,
  String? devid,
}) async {
  final response = await kwCloudPost(
    kwCloudUrl('pl3_getuserlists', uid: uid, sid: sid, devid: devid),
    op: 'pl3_getuserlists',
  );
  final raw = response.body['plist'] ?? response.body['lists'];
  final lists = <KwCloudList>[];
  if (raw is List) {
    for (final item in raw.whereType<Map>()) {
      final list = KwCloudList.fromJson(Map<String, dynamic>.from(item));
      if (list.pid.isEmpty || list.pid == '0') continue;
      lists.add(list);
    }
  }
  return (response: response, lists: lists);
}

/// 拉某个列表的歌曲（`pl3_getlist&pid=&sig=&pn=`）。
///
/// **实测要点（2026-12-15，真实账号）**：
/// - 歌曲在响应体的 **`info.musiclist`** 里，不是顶层 `musiclist`（顶层恒为空）；
/// - **不带 `pn`**（或 `pn=0`）时一次返回整张列表，`pagenum` 为总页数；
///   带 `pn=1` 反而**返回空**（页码语义与旧接口 `getlistinfo` 的偏移量不同，
///   这里不能用「从 1 开始翻页」的假设）；
/// - `sig` 可为 0 / 省略；响应回写 `sig` 供增量判断，不参与鉴权；
/// - 只能读**当前账号自己的**列表，公开歌单 pid 一律返回空。
Future<({KwCloudResponse response, KwCloudListPage page})> kwCloudListSongs(
  KwCloudList list, {
  int? pn,
  String? uid,
  String? sid,
  String? devid,
}) async {
  final op = pn == null
      ? 'pl3_getlist&pid=${list.pid}&sig=${list.sig}'
      : 'pl3_getlist&pid=${list.pid}&sig=${list.sig}&pn=$pn';
  final response = await kwCloudPost(
    kwCloudUrl(op, uid: uid, sid: sid, devid: devid),
    op: 'pl3_getlist',
  );
  final body = response.body;
  final info = body['info'];
  final infoMap = info is Map
      ? Map<String, dynamic>.from(info)
      : const <String, dynamic>{};
  // 歌曲在 `info.musiclist`；顶层 `musiclist` 只在极少数节点出现，兼容一下。
  final songs = infoMap['musiclist'] ?? body['musiclist'];
  return (
    response: response,
    page: KwCloudListPage(
      songs: songs is List ? songs : const [],
      pagenum: kwInt(body['pagenum'] ?? infoMap['pagenum']),
      sig: kwInt(body['sig'] ?? infoMap['sig']),
      songchange: kwInt(body['songchange']),
      info: infoMap,
    ),
  );
}
