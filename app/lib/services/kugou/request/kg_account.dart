// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kugou_request.dart';

/// 生成扫码登录二维码 key。
/// 对齐 KuGouMusicApi module/login_qr_key.js：GET login-user.kugou.com
/// /v2/qrcode，`appid=1001`（web 登录专用，覆盖平台 appid）+ srcappid，
/// web 签名。返回 key，二维码内容 = `$kgQrLoginPage?qrcode=$key`。
Future<String> kgQrKey({String? mid}) async {
  mid ??= kgCalcMid(kgRandomString(16));
  final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final params = <String, dynamic>{
    'appid': 1001,
    'type': 1,
    'plat': 4,
    // 对齐 login_qr_key.js：qrcode_txt 里的 appid 用当前平台 appid
    // （lite=3116），不是 srcappid；旧实现填 2919 会与 appid=1001 不一致。
    'qrcode_txt': '$kgQrLoginPage?appid=$kgLiteAppid&',
    'srcappid': kgSrcAppid,
    'dfid': '-',
    'mid': mid,
    'uuid': '-',
    'clientver': kgLiteClientver,
    'clienttime': ts,
  };
  params['signature'] = kgSignatureWeb(params);
  final uri = Uri.parse('$kgQrKeyUrl?${kgQueryStringEncoded(params)}');
  final body = await kgGet(uri, headers: _kgBaseHeaders(mid, ts));
  final data = body is Map ? body['data'] : null;
  final key = data is Map ? data['qrcode']?.toString() : null;
  if (key == null || key.isEmpty) {
    throw KgApiException(currentL10n().kgErrQrKeyMissing(body: '$body'));
  }
  return key;
}

/// 轮询扫码状态。
/// 对齐 KuGouMusicApi module/login_qr_check.js：GET /v2/get_userinfo_qrcode，
/// web 签名。返回 {status, token, userid, nickname}：
/// status 0=已过期 / 1=等待扫码 / 2=已扫待确认 / 4=登录成功（带 token）。
Future<Map<String, dynamic>> kgQrCheck(
  String key, {
  String? mid,
  String? dev,
}) async {
  mid ??= kgCalcMid(kgRandomString(16));
  final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final params = <String, dynamic>{
    'plat': 4,
    'appid': kgLiteAppid,
    'srcappid': kgSrcAppid,
    'qrcode': key,
    // 对齐 login_qr_check.js：轮询也要带稳定设备名，缺失会被当作
    // 另一台设备在确认登录，提高二次验证概率。
    if (dev != null && dev.isNotEmpty) 'dev': dev,
    'dfid': '-',
    'mid': mid,
    'uuid': '-',
    'clientver': kgLiteClientver,
    'clienttime': ts,
  };
  params['signature'] = kgSignatureWeb(params);
  final uri = Uri.parse('$kgQrCheckUrl?${kgQueryStringEncoded(params)}');
  final body = await kgGet(uri, headers: _kgBaseHeaders(mid, ts));
  final data = body is Map && body['data'] is Map
      ? (body['data'] as Map).cast<String, dynamic>()
      : const <String, dynamic>{};
  return {
    'status': data['status'],
    'token': data['token']?.toString(),
    'userid': data['userid']?.toString(),
    'nickname': data['nickname']?.toString(),
  };
}

/// 登录用户详情（user_detail.js：POST usercenter.kugou.com/v3/get_my_info）。
///
/// body：`{visit_time, usertype, p, userid}`，其中 p = raw RSA 加密
/// `{token, clienttime}`（cryptoRSAEncrypt，零填充模幂）大写 hex；
/// android 签名 + `x-router: usercenter.kugou.com` 头。
/// 返回 data：`{nickname, pic(头像), gender, vip_type, ...}`。
Future<Map<String, dynamic>> kgGetMyInfo({
  required String token,
  required String userid,
  String dfid = '-',
  String? mid,
}) async {
  mid ??= kgCalcMid(kgRandomString(16));
  final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final p = kgRsaRawEncryptHex(jsonEncode({'token': token, 'clienttime': ts}));
  final body = await kgGateway(
    '/v3/get_my_info',
    method: 'POST',
    query: {'plat': 1},
    body: {
      'visit_time': ts,
      'usertype': 1,
      'p': p,
      'userid': int.tryParse(userid) ?? 0,
    },
    headers: {'x-router': 'usercenter.kugou.com'},
    baseUrl: 'https://usercenter.kugou.com',
    dfid: dfid,
    mid: mid,
    token: token,
    userid: userid,
  );
  final data = body is Map && body['data'] is Map
      ? (body['data'] as Map).cast<String, dynamic>()
      : const <String, dynamic>{};
  return data;
}

// ─── SSA 安全验证（对齐 module/get_verify_info.js / verify_user_info.js）──

/// 获取风控验证信息（`/verifyservice/v3/get_verify_info`）。
///
/// 返回 data（通常含 `v_type`、`txappid`）；23=腾讯 TCaptcha，32=短信。
Future<Map<String, dynamic>> kgGetVerifyInfo(
  String eventId, {
  String dfid = '-',
  String? mid,
  String? token,
  String? userid,
}) async {
  final resp = await kgGateway(
    '/verifyservice/v3/get_verify_info',
    method: 'POST',
    body: {
      'eventid': eventId,
      'userid': int.tryParse(userid ?? '') ?? 0,
      'platid': 2,
      'rtype': 1,
      'wasm': 1,
      'i': '',
      'sid': '',
      'edt': '',
    },
    dfid: dfid,
    mid: mid,
    token: token,
    userid: userid,
  );
  final data = resp is Map ? resp['data'] : null;
  if (data is Map) return Map<String, dynamic>.from(data);
  if (resp is Map) return Map<String, dynamic>.from(resp);
  return const {};
}

/// 提交 SSA 验证（`/v4/verify_user_info`）。
///
/// 对齐 verify_user_info.js：
/// - v_type=23（腾讯）：`verifycode` + AES({}) 的 `params/pk`；
/// - v_type=32（短信）：`code` + AES({code}) 的 `params/pk`。
/// `sid/edt` 由 [kgGenerateSidEdt] 生成。
Future<Map<String, dynamic>> kgVerifyUserInfo({
  required String eventId,
  required int vType,
  required String sid,
  required String edt,
  String verifyCode = '',
  String dfid = '-',
  String? mid,
  String? token,
  String? userid,
}) async {
  final body = <String, dynamic>{
    'eventid': eventId,
    'userid': int.tryParse(userid ?? '') ?? 0,
    'platid': 2,
    'v_type': vType,
    'wasm': 1,
    'i': '',
    'sid': sid,
    'edt': edt,
  };

  if (vType == 23 || vType == 32) {
    final tempKey = kgRandomString(16).toLowerCase();
    final payload = vType == 23
        ? <String, dynamic>{}
        : <String, dynamic>{'code': verifyCode};
    body['params'] = kgAesEncryptHex256(jsonEncode(payload), tempKey);
    body['pk'] = kgRsaRawEncryptHex(jsonEncode({'key': tempKey})).toUpperCase();
    if (vType == 23) {
      body['verifycode'] = verifyCode;
    } else {
      body['code'] = verifyCode;
    }
  }

  final resp = await kgGateway(
    '/v4/verify_user_info',
    method: 'POST',
    query: {'clientver': 11510},
    body: body,
    baseUrl: 'https://verifyservice.kugou.com',
    dfid: dfid,
    mid: mid,
    token: token,
    userid: userid,
  );
  return resp is Map ? Map<String, dynamic>.from(resp) : const {};
}

/// 通用 kg-* 请求头（对齐 KuGouMusicApi request.js，无 x-router）
Map<String, String> _kgBaseHeaders(String mid, int ts) => {
  'User-Agent': kgAndroidUa,
  'dfid': '-',
  'clienttime': '$ts',
  'mid': mid,
  'kg-rc': '1',
  'kg-thash': '5d816a0',
  'kg-rec': '1',
  'kg-rf': 'B9EDA08A64250DEFFBCADDEE00F8F25F',
};
