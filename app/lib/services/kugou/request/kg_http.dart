// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../kugou_request.dart';

/// 清洗 KG 响应文本：剥离 `<!--KG_TAG_RES_START-->` / `<!--KG_TAG_RES_END-->`
/// 包裹注释（网关/部分 CDN 会加，直接 jsonDecode 会 FormatException）。
/// 对齐 KuGouMusicApi `cleanKgResponse`。
String kgCleanResponse(String text) => text
    .trim()
    .replaceFirst(RegExp(r'^<!--KG_TAG_RES_START-->'), '')
    .replaceFirst(RegExp(r'<!--KG_TAG_RES_END-->$'), '');

/// 一次 KG GET 请求 → 解析 JSON body；失败抛 [KgApiException] 由上层兜底
Future<dynamic> kgGet(
  Uri uri, {
  Map<String, String>? headers,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri).timeout(timeout);
    headers?.forEach(req.headers.set);
    final res = await req.close().timeout(timeout);
    if (res.statusCode != 200) {
      throw KgApiException(currentL10n().kgErrHttp(status: res.statusCode));
    }
    final ssaCode = _kgSsaCode(res);
    final bytes = <int>[];
    await for (final chunk in res) {
      bytes.addAll(chunk);
    }
    final text = kgCleanResponse(utf8.decode(bytes, allowMalformed: true));
    dynamic body;
    try {
      body = jsonDecode(text);
    } on FormatException {
      // 非 JSON 且带 ssa：无法判断业务结果，按需要验证处理。
      if (ssaCode != null) throw KgRiskVerifyException(ssaCode);
      rethrow;
    }
    // ssa-code 在成功响应上也可能出现（上游会附着 edt/sid）；只有业务
    // 确实失败时才中断，避免把已经成功的登录/操作误判为风控失败。
    if (ssaCode != null && _kgBodyIsFailure(body)) {
      throw KgRiskVerifyException(ssaCode);
    }
    return body;
  } finally {
    client.close(force: true);
  }
}

/// 一次 KG POST 请求（register_dev 用），返回原始字节
Future<Uint8List> kgPost(
  Uri uri, {
  required String body,
  required Map<String, String> headers,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final client = HttpClient();
  try {
    final req = await client.postUrl(uri).timeout(timeout);
    headers.forEach(req.headers.set);
    req.write(body);
    final res = await req.close().timeout(timeout);
    if (res.statusCode != 200) {
      throw KgApiException(currentL10n().kgErrPostHttp(status: res.statusCode));
    }
    final ssaCode = _kgSsaCode(res);
    final bytes = <int>[];
    await for (final chunk in res) {
      bytes.addAll(chunk);
    }
    if (ssaCode != null) {
      // JSON 响应能判断成功/失败；加密/二进制响应无法判断，按需要验证处理
      // （register_dev 失败会走 _safeDfid 的降级路径，不会误伤登录成功）。
      try {
        final text = kgCleanResponse(utf8.decode(bytes, allowMalformed: true));
        final body = jsonDecode(text);
        if (_kgBodyIsFailure(body)) throw KgRiskVerifyException(ssaCode);
      } on FormatException {
        throw KgRiskVerifyException(ssaCode);
      }
    }
    return Uint8List.fromList(bytes);
  } finally {
    client.close(force: true);
  }
}

/// 读取 SSA 事件 id（响应头大小写不敏感，兼容 `ssa`）。
String? _kgSsaCode(HttpClientResponse res) {
  for (final name in const ['ssa-code', 'ssa']) {
    final value = res.headers.value(name)?.trim();
    if (value != null && value.isNotEmpty) return value;
  }
  return null;
}

/// 兼容两种失败码约定：status=0 或 error_code 非 0/200。
bool _kgBodyIsFailure(dynamic body) {
  if (body is! Map) return false;
  final status = body['status'];
  if (status is num && status == 0) return true;
  final raw = body['error_code'] ?? body['errcode'] ?? body['err_code'];
  final code = raw is num ? raw.toInt() : int.tryParse('$raw') ?? 0;
  return code != 0 && code != 200;
}

/// KG 业务异常
class KgApiException implements Exception {
  KgApiException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 服务端返回 `ssa-code`：需要完成二次安全验证后才能重试原请求。
///
/// [eventId] 是风控事件 id，交给 UI 走 `/get/verify/info` → `/sidedt`。
class KgRiskVerifyException extends KgApiException {
  KgRiskVerifyException(this.eventId)
    : super(currentL10n().kgErrRiskEvent(eventId: eventId));

  final String eventId;
}

/// 验证未完成/验证后仍被拦截：这是给用户看的最终提示。
class KgRiskVerifyRequiredException extends KgApiException {
  KgRiskVerifyRequiredException(super.message);
}

/// 按「签名原文」拼接 query：`key=value`（空值保留 `=`，逗号等不做
/// URL 编码）。服务器按收到的参数原文校验 signature，Uri 的
/// queryParameters 会把空值变成裸键（丢 `=`）、编码逗号，导致验签失败。
String kgQueryString(Map<String, dynamic> params) =>
    params.entries.map((e) => '${e.key}=${e.value}').join('&');

/// 值做标准 URL 编码的 query（扫码登录用：qrcode_txt 含 `://?&` 等，
/// 必须编码，否则会被当作参数分隔符截断；服务器解码后按原文验签）。
String kgQueryStringEncoded(Map<String, dynamic> params) => params.entries
    .map((e) => '${e.key}=${Uri.encodeQueryComponent('${e.value}')}')
    .join('&');
