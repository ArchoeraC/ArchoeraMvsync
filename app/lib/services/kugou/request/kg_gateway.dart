// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kugou_request.dart';

/// 校验网关响应：`status:0` / `error_code` 非 0/200 视为业务失败（抛异常）。
/// 成功码约定不统一：多数网关接口用 0，部分通道（歌词系）用 200，两值均放行。
///
/// [path] 仅用于错误信息（定位到具体接口；不参与签名/请求）。
void _checkKgStatus(dynamic body, {String? path}) {
  if (body is! Map) return;
  // 某些网关把风控事件 id 放在 body 里（request.js 的 ssaCode 兼容字段）。
  final ssa = body['ssaCode'] ?? body['ssa_code'] ?? body['ssa-code'];
  if (ssa is String && ssa.trim().isNotEmpty) {
    throw KgRiskVerifyException(ssa.trim());
  }
  final raw = body['error_code'] ?? body['errcode'] ?? body['err_code'] ?? 0;
  final code = raw is num ? raw.toInt() : int.tryParse('$raw') ?? 0;
  // 20028 为账号级风控（即使没有 ssa-code 头）。
  if (code == 20028) {
    throw KgRiskVerifyRequiredException(currentL10n().kgErrRiskVerify20028);
  }
  final label = path == null ? 'KG' : 'KG $path';
  final msg = body['error_msg'] ?? body['errmsg'] ?? body['msg'];
  final detail = msg == null ? '$body' : '$msg';
  final status = body['status'];
  if (status is num && status == 0) {
    final codeText = code != 0 ? ' (error_code=$code)' : '';
    throw KgApiException(
      currentL10n().kgErrGateStatus(label: label, codeText: codeText, detail: detail),
    );
  }
  if (code != 0 && code != 200) {
    throw KgApiException(
      currentL10n().kgErrGateCode(label: label, code: code, detail: detail),
    );
  }
}

/// 统一网关请求（对齐 KuGouMusicApi util/request.js createRequest）。
///
/// 流程（与 request.js 完全一致）：
/// 1. 注入默认参数 `{dfid, mid, uuid:'-', appid, clientver, clienttime}`
///    及登录态 `token` / `userid`（非空才注入）；
/// 2. [encryptKey] 时追加 `key = signKey(hash, mid, userid, appid)`；
/// 3. 序列化 [body]（POST JSON 原文参与签名）；
/// 4. android 签名（lite 盐）生成 `signature` 追加到 query；
/// 5. 组装 kg-* 头 + [headers]（x-router / kg-tid）后发送。
///
/// 响应非 2xx / status=0 / error_code!=0 抛 [KgApiException]；成功返回解析后的
/// JSON body（Map / List / 原始值）。
Future<dynamic> kgGateway(
  String path, {
  required String method,
  Map<String, dynamic>? query,
  Map<String, dynamic>? body,
  Map<String, String>? headers,
  String baseUrl = 'https://gateway.kugou.com',
  bool encryptKey = false,
  String dfid = '-',
  String? mid,
  String? token,
  String? userid,
  Duration timeout = const Duration(seconds: 10),
}) async {
  mid ??= kgCalcMid(kgRandomString(16));
  final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;

  // 默认参数注入（对齐 request.js defaultParams）
  final params = <String, dynamic>{
    'dfid': dfid,
    'mid': mid,
    'uuid': '-',
    'appid': kgLiteAppid,
    'clientver': kgLiteClientver,
    'clienttime': ts,
    ...?query,
  };
  if (token != null && token.isNotEmpty) params['token'] = token;
  if (userid != null && userid.isNotEmpty && userid != '0') {
    params['userid'] = userid;
  }

  // encryptKey：key = signKey(hash, mid, userid, appid)
  if (encryptKey) {
    final hash = (params['hash'] ?? '').toString().toLowerCase();
    params['key'] = kgSignKey(
      hash,
      mid,
      int.tryParse(userid ?? '') ?? 0,
      kgLiteAppid,
      salt: kgLiteKeySalt,
    );
  }

  // POST body 序列化（空 body → ''，与 request.js `data = ''` 一致）
  final data = body == null ? '' : jsonEncode(body);

  // android 签名（lite 盐）
  params['signature'] = kgSignature(params, data: data, salt: kgLiteSignSalt);

  final uri = Uri.parse('$baseUrl$path?${kgQueryString(params)}');
  final reqHeaders = <String, String>{
    'User-Agent': kgAndroidUa,
    'dfid': dfid,
    'clienttime': '$ts',
    'mid': mid,
    'kg-rc': '1',
    'kg-thash': '5d816a0',
    'kg-rec': '1',
    'kg-rf': 'B9EDA08A64250DEFFBCADDEE00F8F25F',
    ...?headers,
  };

  final dynamic resp;
  if (method == 'GET') {
    resp = await kgGet(uri, headers: reqHeaders, timeout: timeout);
  } else {
    final bytes = await kgPost(
      uri,
      body: data,
      headers: {
        ...reqHeaders,
        'Content-Type': 'application/json;charset=UTF-8',
      },
      timeout: timeout,
    );
    resp = jsonDecode(
      kgCleanResponse(utf8.decode(bytes, allowMalformed: true)),
    );
  }
  _checkKgStatus(resp, path: path);
  return resp;
}
