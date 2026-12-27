// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../request.dart';

/// 可注入的传输层（测试用 fake；默认走 dart:io HttpClient 直连）。
typedef QmHttpTransport = Future<Map<String, dynamic>> Function(
  Map<String, dynamic> body, {
  Map<String, String>? extraHeaders,
  String? url,
});

/// 当前传输实现（默认直连；测试注入 fake 后由 [qmPostRaw] 统一出口）。
QmHttpTransport qmHttpTransport = _defaultTransport;

/// 直接发起一次 fcg POST（自动注入 Cookie；供内部 session 初始化使用）。
///
/// 传输级错误（网络/超时/非 JSON 响应）抛 [QmRequestException]（kind=transient、
/// retryable=true），由 [qmRequest] 决定是否重试。
///
/// **节奏闸门在此统一入口生效**（限并发 + 最小间隔）：包括自建请求体的
/// `search.dart`（桌面签名）与 `song_url.dart`（GetVkey）——这两条是最容易
/// 被限流的路径，旧实现完全绕过重试/退避逻辑。测试注入 fake 时同样经过闸门，
/// 但 fake 极快，不会引入可感知延迟。
Future<Map<String, dynamic>> qmPostRaw(
  Map<String, dynamic> body, {
  Map<String, String>? extraHeaders,
  String? url,
}) {
  return qmPaced(
    () => qmHttpTransport(body, extraHeaders: extraHeaders, url: url),
  );
}

/// 确保设备已拿到 QIMEI（只在真实传输层调用，避免 fake 传输时联网）。
///
/// 失败静默：上报失败只意味着请求少一个 `QIMEI36` 字段，不应连带业务失败。
Future<void> _ensureDeviceQimei() async {
  if (qmGetDevice().qimeiFresh) return;
  await qmEnsureQimei();
}

/// 可注入的 GET 传输（默认直连；测试注入 fake）。
typedef QmHttpGetTransport = Future<Map<String, dynamic>> Function(
  Uri uri, {
  Map<String, String>? extraHeaders,
});

/// 当前 GET 传输实现（默认直连；测试注入 fake）。
QmHttpGetTransport qmHttpGetTransport = _defaultGetTransport;

/// 直接发起一次 fcg GET（自动注入 Cookie）——用于 `c.y.qq.com` 的 fcgi 端点
/// （用户歌单 / 我喜欢等，纯 GET、无需签名）。
Future<Map<String, dynamic>> qmGetRaw(
  Uri uri, {
  Map<String, String>? extraHeaders,
}) {
  return qmHttpGetTransport(uri, extraHeaders: extraHeaders);
}

/// 默认 GET 传输：dart:io HttpClient 直连 fcgi。
Future<Map<String, dynamic>> _defaultGetTransport(
  Uri uri, {
  Map<String, String>? extraHeaders,
}) async {
  final cookies = qmGetQQMusicCookies();
  final cookieStr = qmSessionToCookieHeader(cookies);
  final headers = <String, String>{
    'Accept': 'application/json, text/plain, */*',
    'User-Agent': qmHeaders['User-Agent']!,
    'Referer': 'https://y.qq.com/',
    'Cookie': ?cookieStr,
    ...?extraHeaders,
  };
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await client.getUrl(uri);
    headers.forEach((k, v) => req.headers.set(k, v));
    final res = await req.close().timeout(const Duration(seconds: 8));
    final status = res.statusCode;
    final bytes = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    if (status < 200 || status >= 300) {
      throw QmRequestException(
        currentL10n().qqErrHttp(status: status),
        kind: QmErrorKind.transient,
        retryable: true,
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    } catch (_) {
      throw QmRequestException(
        currentL10n().qqErrResponseNotJson(status: status),
        kind: QmErrorKind.transient,
        retryable: true,
      );
    }
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    throw QmRequestException(
      currentL10n().qqErrResponseBadShape(status: status),
      kind: QmErrorKind.transient,
      retryable: true,
    );
  } on QmRequestException {
    rethrow;
  } catch (err) {
    throw QmRequestException(
      currentL10n().qqErrNetworkFailed(err: '$err'),
      kind: QmErrorKind.transient,
      retryable: true,
    );
  } finally {
    client.close();
  }
}

/// 默认传输：dart:io HttpClient 直连 musicu.fcg。
Future<Map<String, dynamic>> _defaultTransport(
  Map<String, dynamic> body, {
  Map<String, String>? extraHeaders,
  String? url,
}) async {
  await _ensureDeviceQimei();
  final cookies = qmGetQQMusicCookies();
  final cookieStr = qmSessionToCookieHeader(cookies);
  final headers = <String, String>{
    ...qmHeaders,
    'Cookie': ?cookieStr,
    ...?extraHeaders,
  };
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final req = await client.postUrl(Uri.parse(url ?? qmApiUrl));
    headers.forEach((k, v) => req.headers.set(k, v));
    req.add(utf8.encode(jsonEncode(body)));
    final res = await req.close().timeout(const Duration(seconds: 8));
    final status = res.statusCode;
    final bytes = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    if (status < 200 || status >= 300) {
      throw QmRequestException(
        currentL10n().qqErrHttp(status: status),
        kind: QmErrorKind.transient,
        retryable: true,
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    } catch (_) {
      throw QmRequestException(
        currentL10n().qqErrResponseNotJson(status: status),
        kind: QmErrorKind.transient,
        retryable: true,
      );
    }
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    throw QmRequestException(
      currentL10n().qqErrResponseBadShape(status: status),
      kind: QmErrorKind.transient,
      retryable: true,
    );
  } on QmRequestException {
    rethrow;
  } catch (err) {
    throw QmRequestException(
      currentL10n().qqErrNetworkFailed(err: '$err'),
      kind: QmErrorKind.transient,
      retryable: true,
    );
  } finally {
    client.close();
  }
}
