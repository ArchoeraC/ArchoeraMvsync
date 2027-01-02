// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kugou_request.dart';

/// 概念版验证码登录 t1 的固定 key/iv（AES-256-CBC）。
const _kgLiteT1Key = '5e4ef500e9597fe004bd09a46d8add98';
const _kgLiteT1Iv = '04bd09a46d8add98';

/// 概念版验证码登录 t2 的固定 key/iv（AES-256-CBC）。
const _kgLiteT2Key = 'fd14b35e3f81af3817a20ae7adae7020';
const _kgLiteT2Iv = '17a20ae7adae7020';

// ─── 账号登录（对齐 KuGouMusicApi module/login*.js，lite 平台）───────────

Map<String, String> _kgLoginHeaders(
  String mid,
  int ts, {
  String dfid = '-',
  String? router,
}) => {
  'User-Agent': kgAndroidUa,
  'dfid': dfid,
  'clienttime': '$ts',
  'mid': mid,
  'kg-rc': '1',
  'kg-thash': '5d816a0',
  'kg-rec': '1',
  'kg-rf': 'B9EDA08A64250DEFFBCADDEE00F8F25F',
  'Content-Type': 'application/json',
  'x-router': ?router,
};

/// 从登录响应中解出 `secu_params`（AES-256，用本次请求的临时 key 解密），
/// 合并回 data。返回 (token, userid, nickname, avatar) 供上层存会话。
Map<String, dynamic> _kgDecodeLoginData(
  Map<String, dynamic> resp,
  String tempKey,
) {
  final data = resp['data'];
  if (data is! Map) return resp;
  final merged = data.cast<String, dynamic>();
  final secu = data['secu_params'];
  if (secu is String && secu.isNotEmpty) {
    try {
      final dec = kgAesDecryptHex256(secu, tempKey);
      try {
        final obj = jsonDecode(dec);
        if (obj is Map) merged.addAll(obj.cast<String, dynamic>());
      } catch (_) {
        merged['token'] = dec;
      }
    } catch (_) {
      // 解密失败：保留原 data，由上层按缺 token 处理
    }
  }
  resp['data'] = merged;
  return resp;
}

/// 手机验证码发送（对齐 module/captcha_sent.js）。
Future<void> kgCaptchaSent({
  required String mobile,
  String? mid,
  String dfid = '-',
}) async {
  mid ??= kgCalcMid(kgRandomString(16));
  final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final body = jsonEncode({'businessid': 5, 'mobile': mobile, 'plat': 3});
  final q = <String, dynamic>{
    'dfid': dfid,
    'mid': mid,
    'uuid': '-',
    'appid': kgLiteAppid,
    'clientver': kgLiteClientver,
    'clienttime': ts,
  };
  q['signature'] = kgSignature(q, data: body, salt: kgLiteSignSalt);
  final uri = Uri.parse(
    'http://login.user.kugou.com/v7/send_mobile_code?${kgQueryString(q)}',
  );
  final bytes = await kgPost(
    uri,
    body: body,
    headers: _kgLoginHeaders(mid, ts, dfid: dfid),
  );
  final resp = jsonDecode(utf8.decode(bytes, allowMalformed: true));
  if (resp is! Map || (resp['status'] as num?)?.toInt() != 1) {
    final err = resp is Map
        ? (resp['error'] ?? resp['errmsg'] ?? resp['status'])
        : resp;
    throw KgApiException(currentL10n().kgErrSmsSendFailed(err: '$err'));
  }
}

/// 账号密码登录（对齐 module/login.js：v9/login_by_pwd）。
Future<Map<String, dynamic>> kgLoginByPwd({
  required String username,
  required String password,
  String? mid,
  String dfid = '-',
  String? dev,
}) async {
  mid ??= kgCalcMid(kgRandomString(16));
  final tsMs = DateTime.now().millisecondsSinceEpoch;
  final ts = tsMs ~/ 1000;
  final tempKey = kgRandomString(16).toLowerCase();
  final paramsEnc = kgAesEncryptHex256(
    jsonEncode({'pwd': password, 'code': '', 'clienttime_ms': tsMs}),
    tempKey,
  );
  final pk = kgRsaRawEncryptHex(
    jsonEncode({'clienttime_ms': tsMs, 'key': tempKey}),
  ).toUpperCase();
  final dataMap = <String, dynamic>{
    'plat': 1,
    'support_multi': 1,
    'clienttime_ms': tsMs,
    't1': '562a6f12a6e803453647d16a08f5f0c2ff7eee692cba2ab74cc4c8ab47fc467561a7c6b586ce7dc46a63613b246737c03a1dc8f8d162d8ce1d2c71893d19f1d4b797685a4c6d3d81341cbde65e488c4829a9b4d42ef2df470eb102979fa5adcdd9b4eecfea8b909ff7599abeb49867640f10c3c70fc444effca9d15db44a9a6c907731e2bb0f22cd9b3536380169995693e5f0e2424e3378097d3813186e3fe96bbe7023808a0981b4e2b6135a76faac',
    't2': '31c4daf4cf480169ccea1cb7d4a209295865a9d2b788510301694db229b87807469ea0d41b4d4b9173c2151da7294aeebfc9738df154bbdf11a4e117bb5dff6a3af8ce5ce333e681c1f29a44038f27567d58992eb81283e080778ac77db1400fdf49b7cf7e26be2e5af4da7830cc3be4',
    't3': 'MCwwLDAsMCwwLDAsMCwwLDA=',
    // 对齐 login.js：账号密码登录体也要带稳定设备名。
    if (dev != null && dev.isNotEmpty) 'dev': dev,
    'username': username,
    'params': paramsEnc,
    'pk': pk,
  };
  final body = jsonEncode(dataMap);
  final q = <String, dynamic>{
    'dfid': dfid,
    'mid': mid,
    'uuid': '-',
    'appid': kgLiteAppid,
    'clientver': kgLiteClientver,
    'clienttime': ts,
  };
  q['signature'] = kgSignature(q, data: body, salt: kgLiteSignSalt);
  final uri = Uri.parse(
    'https://login-user.kugou.com/v9/login_by_pwd?${kgQueryString(q)}',
  );
  final bytes = await kgPost(
    uri,
    body: body,
    headers: _kgLoginHeaders(
      mid,
      ts,
      dfid: dfid,
      router: 'login.user.kugou.com',
    ),
  );
  final resp = jsonDecode(utf8.decode(bytes, allowMalformed: true));
  if (resp is! Map<String, dynamic>) {
    throw KgApiException(currentL10n().kgErrLoginBadResponse);
  }
  if ((resp['status'] as num?)?.toInt() != 1) {
    throw KgApiException(
      (resp['error'] ??
              resp['errmsg'] ??
              currentL10n().kgErrWrongPassword)
          .toString(),
    );
  }
  return _kgDecodeLoginData(resp, tempKey);
}

/// 手机验证码登录（对齐 module/login_cellphone.js：v7/login_by_verifycode）。
///
/// 新版 lite 协议把设备信封从静态常量升级为按 GUID / MAC / DEV / 时间
/// 现场生成：
/// - `t1 = AES-CBC("|<clienttime_ms>")`
/// - `t2 = AES-CBC("<guid>|0f6072…|<mac>|<dev>|<clienttime_ms>")`
/// 同时 body 需要 `dfid` / `dev` / `gitversion`，query 需要真实 `dfid`。
/// 仍沿用旧的 `t1=0,t2=0,t3=...` 会被服务端当作非官方客户端，验证码
/// 登录更容易触发二次验证。
Future<Map<String, dynamic>> kgLoginByVerifyCode({
  required String mobile,
  required String code,
  String? mid,
  required String guid,
  required String mac,
  required String dev,
  String dfid = '-',
}) async {
  mid ??= kgCalcMid(kgRandomString(16));
  final tsMs = DateTime.now().millisecondsSinceEpoch;
  final ts = tsMs ~/ 1000;
  final tempKey = kgRandomString(16).toLowerCase();
  final paramsEnc = kgAesEncryptHex256(
    jsonEncode({'mobile': mobile, 'code': code}),
    tempKey,
  );
  final masked = mobile.length >= 11
      ? '${mobile.substring(0, 2)}*****${mobile.substring(10, 11)}'
      : mobile;
  final pk = kgRsaRawEncryptHex(
    jsonEncode({'clienttime_ms': tsMs, 'key': tempKey}),
  ).toUpperCase();

  final t1 = kgAesEncryptHexRawKeyIv('|$tsMs', _kgLiteT1Key, _kgLiteT1Iv);
  final t2 = kgAesEncryptHexRawKeyIv(
    '$guid|0f607264fc6318a92b9e13c65db7cd3c|$mac|$dev|$tsMs',
    _kgLiteT2Key,
    _kgLiteT2Iv,
  );

  final dataMap = <String, dynamic>{
    'plat': 1,
    'support_multi': 1,
    't1': t1,
    't2': t2,
    'clienttime_ms': tsMs,
    'mobile': masked,
    'key': kgSignParamsKey('$tsMs'),
    'pk': pk,
    'params': paramsEnc,
    'dfid': dfid,
    'dev': dev,
    'gitversion': kgLiteGitVersion,
  };
  final body = jsonEncode(dataMap);
  final q = <String, dynamic>{
    'dfid': dfid,
    'mid': mid,
    'uuid': '-',
    'appid': kgLiteAppid,
    'clientver': kgLiteClientver,
    'clienttime': ts,
  };
  q['signature'] = kgSignature(q, data: body, salt: kgLiteSignSalt);
  final uri = Uri.parse(
    'https://loginserviceretry.kugou.com/v7/login_by_verifycode?${kgQueryString(q)}',
  );
  final bytes = await kgPost(
    uri,
    body: body,
    headers: {
      ..._kgLoginHeaders(mid, ts, dfid: dfid),
      'support-calm': '1',
      'User-Agent': 'Android16-1070-11440-130-0-LOGIN-wifi',
    },
  );
  final resp = jsonDecode(utf8.decode(bytes, allowMalformed: true));
  if (resp is! Map<String, dynamic>) {
    throw KgApiException(currentL10n().kgErrLoginBadResponse);
  }
  if ((resp['status'] as num?)?.toInt() != 1) {
    throw KgApiException(
      (resp['error'] ??
              resp['errmsg'] ??
              currentL10n().kgErrWrongSmsCode)
          .toString(),
    );
  }
  return _kgDecodeLoginData(resp, tempKey);
}
