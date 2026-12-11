// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili HTTP 传输与会话。
///
/// 安全边界（对齐项目网络策略）：
/// - 只访问固定官方 host；
/// - 不跟随重定向（3xx 直接判失败）；
/// - 单响应上限 4 MiB，连接/读取超时 15 秒；
/// - Cookie 只保留 [kBilibiliCookieNames] 白名单，经宿主 vault 持久化；
/// - 播放 CDN 不使用账号 Cookie（由播放器只带 UA/Referer）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../runtime.dart';
import 'config.dart';
import 'parse.dart';
import 'wbi.dart';

/// B 站错误分类（供 UI/搜索退避决策）。
enum BilibiliErrorKind {
  authRequired,
  verificationRequired,
  rateLimited,
  unavailable,
  network,
  invalidResponse,
  invalidRequest,
}

class BilibiliApiException implements Exception {
  const BilibiliApiException(
    this.message, {
    this.kind = BilibiliErrorKind.unavailable,
    this.code,
  });

  final String message;
  final BilibiliErrorKind kind;
  final int? code;

  @override
  String toString() => message;
}

/// 请求层：原始 JSON + 会话 Cookie。
class BilibiliRequest {
  BilibiliRequest({HttpClient? client}) : _client = client ?? HttpClient() {
    _client.connectionTimeout = const Duration(seconds: 15);
    _client.idleTimeout = const Duration(seconds: 15);
  }

  final HttpClient _client;

  /// 本次进程内新拿到的 Cookie（登录轮询等）；与 vault 中已存值合并。
  final Map<String, String> _pendingCookies = {};

  String? _imgKey;
  String? _subKey;
  DateTime? _keysAt;

  /// 匿名设备标识（buvid3/4）：只存内存，不写 vault。
  final Map<String, String> _ephemeralCookies = {};
  DateTime? _deviceAt;
  Future<void>? _deviceProbe;

  static const _responseLimit = 4 * 1024 * 1024;
  static const _requestTimeout = Duration(seconds: 15);
  static const _wbiKeyTtl = Duration(minutes: 10);
  static const _deviceTtl = Duration(hours: 1);

  bool get hasSession {
    final cookies = _cookieMap();
    return (cookies['SESSDATA']?.isNotEmpty ?? false);
  }

  /// 评论写是否可用：B 站要求 `SESSDATA`（会话）+ `bili_jct`（CSRF）。
  bool get canComment {
    final cookies = _cookieMap();
    return (cookies['SESSDATA']?.isNotEmpty ?? false) &&
        (cookies['bili_jct']?.isNotEmpty ?? false);
  }

  /// CSRF token（`bili_jct`）；写接口作为表单字段提交。
  String? get csrf => _cookieMap()['bili_jct'];

  /// 匿名设备标识兜底：未登录且没有 `buvid3` 时探测官方 `finger/spi`。
  ///
  /// 只取 `buvid3/buvid4`（忽略 `buvid_fp*`），**只存内存**（不写 vault、不落盘），
  /// 1 小时缓存；失败静默忽略，不影响主请求。已登录会话不走这里。
  Future<void> ensureAnonymousDevice() async {
    if (hasSession) return;
    final cookies = _cookieMap();
    if (cookies['buvid3']?.isNotEmpty ?? false) return;
    final at = _deviceAt;
    if (at != null && DateTime.now().difference(at) < _deviceTtl) return;
    final inflight = _deviceProbe;
    if (inflight != null) return inflight;
    final probe = _probeDeviceIdentity();
    _deviceProbe = probe;
    try {
      await probe;
    } finally {
      if (identical(_deviceProbe, probe)) _deviceProbe = null;
    }
  }

  Future<void> _probeDeviceIdentity() async {
    try {
      final root = await _sendJson(
        Uri.parse('$kBilibiliApiBase/x/frontend/finger/spi'),
        post: false,
        persistCookies: false,
      );
      final data = root['data'];
      if (data is! Map) return;
      final b3 = data['b_3']?.toString() ?? '';
      final b4 = data['b_4']?.toString() ?? '';
      if (b3.isEmpty) return;
      _ephemeralCookies['buvid3'] = b3;
      if (b4.isNotEmpty) _ephemeralCookies['buvid4'] = b4;
      _deviceAt = DateTime.now();
    } catch (_) {
      // 匿名兜底失败不影响主请求。
    }
  }

  String? get cookieHeader {
    final cookies = _cookieMap();
    if (cookies.isEmpty) return null;
    return cookies.entries
        .where((e) => e.value.isNotEmpty)
        .map((e) => '${e.key}=${e.value}')
        .join('; ');
  }

  /// 拉取 B 站官方接口 JSON（不做 `code` 业务校验）。
  ///
  /// [signed] 为 true 时走 WBI（自动取/缓存 key）。
  Future<Map<String, dynamic>> getJson(
    String path, {
    Map<String, String> params = const {},
    bool signed = false,
    bool passport = false,
  }) async {
    await ensureAnonymousDevice();
    final base = passport ? kBilibiliPassportBase : kBilibiliApiBase;
    final query = signed ? await _signedQuery(params) : _encodeQuery(params);
    final uri = Uri.parse('$base$path${query.isEmpty ? '' : '?$query'}');
    return _sendJson(uri, post: false);
  }

  /// POST 官方接口：参数放 query、body 为空（Web Ticket 等端点只接受 POST）。
  Future<Map<String, dynamic>> _postJson(
    String path, {
    Map<String, String> params = const {},
  }) {
    final query = _encodeQuery(params);
    final uri = Uri.parse(
      '$kBilibiliApiBase$path${query.isEmpty ? '' : '?$query'}',
    );
    return _sendJson(uri, post: true);
  }

  /// POST 官方接口：参数走表单 body（评论写接口要求 `csrf` 等在 body 里）。
  Future<Map<String, dynamic>> postForm(
    String path, {
    Map<String, String> fields = const {},
  }) {
    final uri = Uri.parse('$kBilibiliApiBase$path');
    return _sendJson(uri, post: true, formBody: _encodeQuery(fields));
  }

  Future<Map<String, dynamic>> _sendJson(
    Uri uri, {
    required bool post,
    String? formBody,
    bool persistCookies = true,
  }) async {
    try {
      final request = post
          ? await _client.postUrl(uri)
          : await _client.getUrl(uri);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, kBilibiliUserAgent);
      request.headers.set(HttpHeaders.refererHeader, kBilibiliReferer);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final cookie = cookieHeader;
      if (cookie != null) request.headers.set(HttpHeaders.cookieHeader, cookie);
      if (formBody != null) {
        request.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/x-www-form-urlencoded; charset=utf-8',
        );
        final payload = utf8.encode(formBody);
        request.contentLength = payload.length;
        request.add(payload);
      }

      final response = await request.close().timeout(_requestTimeout);
      if (persistCookies) _mergeSetCookies(response);
      final status = response.statusCode;
      if (status == HttpStatus.unauthorized) {
        throw const BilibiliApiException(
          'Bilibili sign-in is required.',
          kind: BilibiliErrorKind.authRequired,
          code: 401,
        );
      }
      if (status == HttpStatus.forbidden || status == 412) {
        throw BilibiliApiException(
          'Bilibili requires verification on its official website.',
          kind: BilibiliErrorKind.verificationRequired,
          code: status,
        );
      }
      if (status == HttpStatus.tooManyRequests) {
        throw const BilibiliApiException(
          'Bilibili request limit reached.',
          kind: BilibiliErrorKind.rateLimited,
          code: 429,
        );
      }
      if (status >= 300 && status < 400) {
        throw BilibiliApiException(
          'Bilibili returned an unexpected redirect (HTTP $status).',
          kind: BilibiliErrorKind.invalidResponse,
          code: status,
        );
      }
      if (status >= 500) {
        throw BilibiliApiException(
          'Bilibili service is temporarily unavailable (HTTP $status).',
          kind: BilibiliErrorKind.network,
          code: status,
        );
      }
      if (status != HttpStatus.ok) {
        throw BilibiliApiException(
          'Bilibili request failed (HTTP $status).',
          kind: BilibiliErrorKind.network,
          code: status,
        );
      }

      final bytes = await _readLimited(response);
      final text = utf8.decode(bytes, allowMalformed: true);
      final decoded = jsonDecode(text);
      if (decoded is! Map) {
        throw const BilibiliApiException(
          'Bilibili returned an invalid response.',
          kind: BilibiliErrorKind.invalidResponse,
        );
      }
      return Map<String, dynamic>.from(decoded);
    } on BilibiliApiException {
      rethrow;
    } on TimeoutException {
      throw const BilibiliApiException(
        'Bilibili request timed out.',
        kind: BilibiliErrorKind.network,
      );
    } on SocketException {
      throw const BilibiliApiException(
        'Bilibili connection failed. Check your network.',
        kind: BilibiliErrorKind.network,
      );
    } on FormatException {
      throw const BilibiliApiException(
        'Bilibili returned an invalid response.',
        kind: BilibiliErrorKind.invalidResponse,
      );
    }
  }

  Future<List<int>> _readLimited(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (builder.length + chunk.length > _responseLimit) {
        throw const BilibiliApiException(
          'Bilibili response is too large.',
          kind: BilibiliErrorKind.invalidResponse,
        );
      }
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<String> _signedQuery(Map<String, String> params) async {
    final keys = await _wbiKeys();
    final query = bilibiliWbiQuery(
      params: params,
      imageKey: keys.$1,
      subKey: keys.$2,
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    if (query == null) {
      throw const BilibiliApiException(
        'Bilibili signing keys are invalid.',
        kind: BilibiliErrorKind.invalidResponse,
      );
    }
    return query;
  }

  Future<(String, String)> _wbiKeys() async {
    final now = DateTime.now();
    final cachedImg = _imgKey;
    final cachedSub = _subKey;
    final at = _keysAt;
    if (cachedImg != null &&
        cachedSub != null &&
        at != null &&
        now.difference(at) < _wbiKeyTtl) {
      return (cachedImg, cachedSub);
    }

    final keys = await _refreshWbiKeys();
    _imgKey = keys.$1;
    _subKey = keys.$2;
    _keysAt = now;
    return keys;
  }

  /// 先从 nav 取 key；nav 因风控 / 空响应失败时用官方 Web Ticket 兜底。
  ///
  /// 网络错误与限流不兜底：再打一次只会更慢，也更容易加深风控。
  Future<(String, String)> _refreshWbiKeys() async {
    try {
      final keys = await _navWbiKeys();
      if (keys != null) return keys;
    } on BilibiliApiException catch (e) {
      if (e.kind == BilibiliErrorKind.network ||
          e.kind == BilibiliErrorKind.rateLimited) {
        rethrow;
      }
    }
    return _ticketWbiKeys();
  }

  Future<(String, String)?> _navWbiKeys() async {
    // nav 匿名访问会返回 code=-101，但仍会给出 wbi_img；这里刻意不解包 code。
    final root = await getJson('/x/web-interface/nav');
    final data = root['data'];
    final wbi = data is Map ? data['wbi_img'] : null;
    final imageKey = _keyFromUrl(wbi is Map ? wbi['img_url'] : null);
    final subKey = _keyFromUrl(wbi is Map ? wbi['sub_url'] : null);
    if (imageKey == null || subKey == null) return null;
    return (imageKey, subKey);
  }

  /// `GenWebTicket` 兜底：key 在 `data.nav.img/sub`（与 nav 的字段名不同）。
  Future<(String, String)> _ticketWbiKeys() async {
    final timestamp = '${DateTime.now().millisecondsSinceEpoch ~/ 1000}';
    final csrf = _cookieMap()['bili_jct'];
    final root = await _postJson(
      '/bapis/bilibili.api.ticket.v1.Ticket/GenWebTicket',
      params: {
        'key_id': 'ec02',
        'context[ts]': timestamp,
        'hexsign': bilibiliWebTicketHexsign(timestamp: timestamp),
        if (csrf != null && csrf.isNotEmpty) 'csrf': csrf,
      },
    );
    final data = bilibiliData(root);
    final nav = data['nav'];
    final imageKey = _keyFromUrl(nav is Map ? nav['img'] : null);
    final subKey = _keyFromUrl(nav is Map ? nav['sub'] : null);
    if (imageKey == null || subKey == null) {
      throw const BilibiliApiException(
        'Bilibili did not provide signing keys.',
        kind: BilibiliErrorKind.invalidResponse,
      );
    }
    return (imageKey, subKey);
  }

  String? _keyFromUrl(Object? raw) {
    final uri = Uri.tryParse(raw?.toString() ?? '');
    if (uri == null || uri.pathSegments.isEmpty) return null;
    final name = uri.pathSegments.last;
    final dot = name.lastIndexOf('.');
    final key = dot > 0 ? name.substring(0, dot) : name;
    return RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(key) ? key : null;
  }

  String _encodeQuery(Map<String, String> params) {
    if (params.isEmpty) return '';
    final keys = params.keys.toList()..sort();
    return keys
        .map(
          (key) =>
              '${Uri.encodeComponent(key)}=${Uri.encodeComponent(params[key] ?? '')}',
        )
        .join('&');
  }

  Map<String, String> _cookieMap({bool includeEphemeral = true}) {
    final saved = getRuntime().sessionStore.get(kBilibiliSessionPlatform);
    return <String, String>{
      ...saved,
      ..._pendingCookies,
      if (includeEphemeral) ..._ephemeralCookies,
    };
  }

  void _mergeSetCookies(HttpClientResponse response) {
    final rawCookies =
        response.headers[HttpHeaders.setCookieHeader] ?? const <String>[];
    var changed = false;
    for (final raw in rawCookies) {
      final first = raw.split(';').first;
      final equals = first.indexOf('=');
      if (equals <= 0) continue;
      final name = first.substring(0, equals).trim();
      final value = first.substring(equals + 1).trim();
      if (name.isEmpty ||
          value.isEmpty ||
          !kBilibiliCookieNames.contains(name)) {
        continue;
      }
      _pendingCookies[name] = value;
      changed = true;
    }
    if (changed) saveSession();
  }

  /// 把内存 Cookie 合并写回宿主 vault。
  void saveSession() {
    final cookies = _cookieMap(includeEphemeral: false);
    final store = getRuntime().sessionStore;
    if (cookies.isEmpty) {
      store.clear(kBilibiliSessionPlatform);
    } else {
      store.save(kBilibiliSessionPlatform, cookies);
    }
  }

  /// 退出登录：清空内存与 vault 中的 B 站会话（含匿名设备标识）。
  void clearSession() {
    _pendingCookies.clear();
    _ephemeralCookies.clear();
    _deviceAt = null;
    getRuntime().sessionStore.clear(kBilibiliSessionPlatform);
  }

  void dispose() {
    _client.close(force: true);
  }
}

/// 解析 B 站业务响应包：`{code, message, data}`。
///
/// 与 KMusic 的语义一致：`-101` 登录、`-352/-412/-403` 风控/验证、
/// `-509` 限流、其它非零不可用。
Map<String, dynamic> bilibiliData(Map<String, dynamic> root) {
  final code = bilibiliInt(root['code']);
  final data = root['data'];
  if (code == -101) {
    throw const BilibiliApiException(
      'Bilibili sign-in is required.',
      kind: BilibiliErrorKind.authRequired,
      code: -101,
    );
  }
  if (code == -352 ||
      code == -412 ||
      code == -403 ||
      (data is Map && data['v_voucher'] != null)) {
    throw BilibiliApiException(
      'Bilibili requires verification on its official website.',
      kind: BilibiliErrorKind.verificationRequired,
      code: code,
    );
  }
  if (code == -509 || code == -799) {
    throw BilibiliApiException(
      'Bilibili request limit reached.',
      kind: BilibiliErrorKind.rateLimited,
      code: code,
    );
  }
  if (code != 0) {
    final message = root['message']?.toString().trim() ?? '';
    throw BilibiliApiException(
      message.isEmpty ? 'Bilibili content is unavailable.' : message,
      kind: BilibiliErrorKind.unavailable,
      code: code,
    );
  }
  if (data is Map) return Map<String, dynamic>.from(data);
  if (data == null) return const <String, dynamic>{};
  throw const BilibiliApiException(
    'Bilibili response has no data object.',
    kind: BilibiliErrorKind.invalidResponse,
  );
}

/// 请求参数非法的统一异常：调用点 `throw bilibiliInvalidRequest('...')`。
///
/// 参数校验在各模块自己的端点语义里，这里只固定 `kind`，保证错误分类一致。
BilibiliApiException bilibiliInvalidRequest(String message) =>
    BilibiliApiException(message, kind: BilibiliErrorKind.invalidRequest);
