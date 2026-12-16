// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 取流：PC 客户端 DES 协议（带账号态）+ 免登录明文兜底。
///
/// 两条链路（实测口径，2026-12-15 复测）：
///
/// 1. **PC 协议**：`nmobi.kuwo.cn/mobi.s?type=convert_url_with_sign&br=…&rid=…
///    &f=pc&q=Base64(DES(明文, "MUSIC.*#$2016"))`。明文里带 `loginUid` /
///    `loginSid` / `token` / `br`；服务端按账号权益返回实际档位。未登录时
///    多数曲目仍能拿到真实码率（如 Hi-Res 2000k flac），VIP 档才需要账号。
/// 2. **免登录明文**：`mobi.kuwo.cn/mobi.s?f=web&source=…&type=convert_url_with_sign
///    &br=…&rid=…&user=…`，服务端会把高码率降级（Hi-Res 请求返回 48k AAC，
///    个别曲目直接给 `bitrate=1` 的占位流——[kwParseAudioInfo] 会拒收）。
///
/// 注意查询串里**必须**同时出现 `type` / `br` / `rid`：服务端先按 `type`
/// 分派处理链，只有 `f=…&q=…` 的一律 404（空 body）。
library;

import '../core/config.dart';
import '../core/crypto.dart';
import '../core/parse.dart';
import '../core/request.dart';
import '../core/session.dart';

/// 免登录请求用的随机 `user` 串（对齐车载端 `C_APK_guanwang_*` 形态）。
String kwRandomUser([int? seed]) {
  final now = DateTime.now().microsecondsSinceEpoch;
  final salt = seed ?? now % 1000000;
  return 'C_APK_guanwang_$now$salt';
}

/// 当前可用的取流凭据快照。
class KwFetchContext {
  const KwFetchContext({
    this.uid = '',
    this.sid = '',
    this.virtualUid = '',
    this.token = '',
    this.timestamp = 0,
  });

  final String uid;
  final String sid;

  /// 虚拟用户 id（客户端 `GetVirtulUsrIdSid` 的第一个输出；缺省用设备串）。
  final String virtualUid;

  /// 服务端下发的资源 token（无 → 仅按 uid/sid 请求档位）。
  final String token;
  final int timestamp;

  bool get loggedIn => uid.isNotEmpty && sid.isNotEmpty;
}

/// 从会话 / 设备存储构造取流上下文（未登录时只有空账号态）。
KwFetchContext kwCurrentFetchContext() {
  final session = kwSession();
  final device = kwDeviceInfo();
  return KwFetchContext(
    uid: (session['uid'] ?? '').trim(),
    sid: (session['sid'] ?? '').trim(),
    virtualUid: (device['vuid'] ?? '').trim(),
    token: (session['token'] ?? '').trim(),
    timestamp: kwInt(session['tokenTs']),
  );
}

/// 取流（PC DES 协议）。返回 null 表示该档位不可用（无权益 / 无版权）。
Future<KwAudioInfo?> kwFetchSigned({
  required String rid,
  required String quality,
  KwFetchContext? context,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final br = kwQualityBr[quality] ?? kwQualityBr['hq']!;
  final ctx = context ?? kwCurrentFetchContext();
  final devId = kwDevId();
  final user = ctx.loggedIn
      ? (ctx.virtualUid.isNotEmpty ? ctx.virtualUid : kwDeviceSx())
      : kwRandomUser();
  final ts = ctx.timestamp != 0
      ? ctx.timestamp
      : DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final plain =
      '$kwFetchTemplateSign'
      '&br=$br'
      '&user=$user'
      '&uid=${devId.isEmpty ? 0 : devId}'
      '&loginUid=${ctx.uid}'
      '&loginSid=${ctx.sid}'
      '&prod=$kwClientVersion'
      '&source=mbox'
      '&timestamp=$ts'
      '&token=${ctx.token}'
      '&rid=$rid';
  final url = kwBuildUrl(kwFetchUrl, {
    // 服务端先按 `type` 分派处理链，命中后才解密/校验 `q`：只带 `f=…&q=…`
    // 一定 404；缺 `br` / `rid` 回 4011 parameter error（2026-12-15 实测）。
    'type': 'convert_url_with_sign',
    'br': br,
    'rid': rid,
    'f': 'pc',
    // 明文 `from`（大写）留在 query：服务端据此选 `pc` 处理链。
    'from': 'PC',
    'q': kwEncodeParam(plain, kwFetchKey),
  });
  final body = await kwGetJson(
    url,
    headers: kwFetchHeaders(reqsrc: 'convert_url_with_sign'),
    path: 'fetch/$quality',
    timeout: timeout,
  );
  return kwParseAudioInfo(body, expectRid: rid);
}

/// 取流（免登录明文协议）。返回 null 表示该档位不可用。
Future<KwAudioInfo?> kwFetchPlain({
  required String rid,
  required String quality,
  String? user,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final br = kwQualityBr[quality] ?? kwQualityBr['hq']!;
  final text = await kwHttpGet(
    kwBuildUrl(kwMobiLegacyUrl, {
      'f': 'web',
      'source': kwMobiLegacySource,
      'from': 'PC',
      'type': 'convert_url_with_sign',
      'br': br,
      'rid': rid,
      'user': user ?? kwRandomUser(),
    }),
    headers: const {'Accept': 'application/json, text/plain, */*'},
    timeout: timeout,
  );
  // 免登录响应是 `text/plain` 包裹的 JSON（个别节点带 BOM）。
  var body = text.trim();
  if (body.startsWith('\uFEFF')) body = body.substring(1).trim();
  if (body.isEmpty) return null;
  final dynamic decoded;
  try {
    decoded = decodeKwLegacyJson(body);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  return kwParseAudioInfo(Map<String, dynamic>.from(decoded), expectRid: rid);
}
