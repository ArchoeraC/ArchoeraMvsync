// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 请求层：明文 GET / 旧版 `'JSON'` / DES 加密参数。
///
/// 酷我接口三类响应格式都要兼容：
/// - 标准 JSON（`nmobi` / `ncomment` / `nplserver`）；
/// - 旧版单引号 JSON（`search.kuwo.cn` / `kbangserver`）；
/// - `text/plain` 包裹的 JSON（`mobi.kuwo.cn` 免登录取流）。
library;

import 'dart:convert';
import 'dart:io';

import 'config.dart';
import 'parse.dart';
import 'session.dart';
import '../../../l10n/l10n.dart' show currentL10n;

/// KW 接口 / 传输错误。
class KwApiException implements Exception {
  KwApiException(this.message, {this.path});

  final String message;

  /// 出错接口（便于日志定位；不含密钥材料）。
  final String? path;

  @override
  String toString() => path == null ? message : '$path: $message';
}

/// 默认 UA（PC 客户端/网页通用）。
const kwUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36';

/// 低层 GET → 原始字节。
Future<List<int>> kwHttpGetBytes(
  String url, {
  Map<String, String> headers = const {},
  Duration timeout = const Duration(seconds: 12),
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final req = await client.getUrl(Uri.parse(url)).timeout(timeout);
    req.headers.set(HttpHeaders.userAgentHeader, kwUserAgent);
    headers.forEach(req.headers.set);
    final res = await req.close().timeout(timeout);
    final bytes = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    if (res.statusCode != 200) {
      throw KwApiException(currentL10n().kwErrHttp(code: res.statusCode));
    }
    return bytes;
  } on KwApiException {
    rethrow;
  } on SocketException catch (e) {
    throw KwApiException(
      currentL10n().kwNetErr(reason: e.osError?.message ?? e.message),
    );
  } finally {
    client.close(force: true);
  }
}

/// 低层 GET → 文本（按 UTF-8 宽松解码；歌词等二进制请用字节版本）。
Future<String> kwHttpGet(
  String url, {
  Map<String, String> headers = const {},
  Duration timeout = const Duration(seconds: 12),
}) async {
  final bytes = await kwHttpGetBytes(url, headers: headers, timeout: timeout);
  return utf8.decode(bytes, allowMalformed: true);
}

/// 低层 POST → 文本（新云同步 `pl3_*` 用：业务数据走 JSON body）。
Future<String> kwHttpPost(
  String url, {
  String body = '{}',
  Map<String, String> headers = const {},
  Duration timeout = const Duration(seconds: 15),
}) async {
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final req = await client.postUrl(Uri.parse(url)).timeout(timeout);
    req.headers.set(HttpHeaders.userAgentHeader, kwUserAgent);
    headers.forEach(req.headers.set);
    final payload = utf8.encode(body);
    req.headers.contentLength = payload.length;
    req.add(payload);
    final res = await req.close().timeout(timeout);
    final bytes = await res.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    if (res.statusCode != 200) {
      throw KwApiException(currentL10n().kwErrHttp(code: res.statusCode));
    }
    return utf8.decode(bytes, allowMalformed: true);
  } on KwApiException {
    rethrow;
  } on SocketException catch (e) {
    throw KwApiException(
      currentL10n().kwNetErr(reason: e.osError?.message ?? e.message),
    );
  } finally {
    client.close(force: true);
  }
}

/// 标准 JSON GET（`nmobi` / `ncomment` 等）。
Future<Map<String, dynamic>> kwGetJson(
  String url, {
  Map<String, String> headers = const {},
  String? path,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final l10n = currentL10n();
  final text = await kwHttpGet(url, headers: headers, timeout: timeout);
  final dynamic body;
  try {
    body = jsonDecode(text);
  } on FormatException {
    throw KwApiException(
      l10n.kwErrNotJson(
        preview: text.trim().isEmpty
            ? l10n.kwErrEmptyPreview
            : text.trim().substring(0, text.trim().length.clamp(0, 120)),
      ),
      path: path,
    );
  }
  if (body is! Map) {
    throw KwApiException(
      l10n.kwErrBadShape(type: '${body.runtimeType}'),
      path: path,
    );
  }
  return Map<String, dynamic>.from(body);
}

/// 旧版单引号 JSON GET（`search.kuwo.cn` / `kbangserver`）。
Future<Map<String, dynamic>> kwGetLegacyJson(
  String url, {
  Map<String, String> headers = const {},
  String? path,
  Duration timeout = const Duration(seconds: 12),
}) async {
  final l10n = currentL10n();
  final text = await kwHttpGet(url, headers: headers, timeout: timeout);
  final dynamic body;
  try {
    body = decodeKwLegacyJson(text);
  } on FormatException {
    throw KwApiException(l10n.kwErrLegacyNotJson, path: path);
  }
  if (body is! Map) {
    throw KwApiException(
      l10n.kwErrLegacyBadShape(type: '${body.runtimeType}'),
      path: path,
    );
  }
  return Map<String, dynamic>.from(body);
}

/// 取流响应里 `data` 段的解析结果。
class KwAudioInfo {
  const KwAudioInfo({
    required this.url,
    required this.bitrate,
    required this.format,
    this.duration = 0,
    this.sourceId = '',
    this.sig = '',
  });

  /// 播放直链。
  final String url;

  /// 实际码率（kbps）。
  final int bitrate;

  /// 实际格式（mp3 / flac / aac / m4a）。
  final String format;

  /// 时长（秒）。
  final int duration;

  /// P2P 音源 id（客户端用于同源缓存，服务端可选）。
  final String sourceId;

  /// 签名信息。
  final String sig;

  /// 实际档位（lq/sq/hq/lossless/hi-res）。
  ///
  /// 按**实际**码率/格式反推，不看请求档位：免登录链路会把 `320kmp3` 降到
  /// `bitrate=1` 的占位流、把 `2000kflac` 降到 48k AAC，直接信请求档位会
  /// 把「试听/占位」当 HQ 展示。
  String get level {
    if (format == 'flac' || format == 'mflac') {
      return bitrate >= 1000 ? 'hi-res' : 'lossless';
    }
    if (format == 'ape' || format == 'wav') return 'lossless';
    if (bitrate >= 320) return 'hq';
    if (bitrate >= 192) return 'sq';
    return 'lq';
  }

  /// 是否只是占位/试听流（码率不足 2kbps 的「success」响应不是真音频）。
  bool get isPlaceholder => bitrate > 0 && bitrate < 2;
}

/// 解析取流响应（`{code:200, data:{url,bitrate,format,…}}`）。
///
/// 码率 / 时长 / 曲目 id 与请求不符时视为无效：部分节点会对无权益的曲目返回
/// `code:200` + 另一首占位歌（实测请求 rid=228908 回来 `rid=260839262`、
/// `bitrate=1`、`duration=11`），交给播放器就是「点 A 播 B」。
KwAudioInfo? kwParseAudioInfo(Map<String, dynamic> body, {String? expectRid}) {
  final code = body['code'];
  if (code != null && kwInt(code) != 200 && kwInt(code) != 0) return null;
  final data = body['data'];
  if (data is! Map) return null;
  final url = (data['url'] ?? '').toString().trim();
  if (url.isEmpty || !url.startsWith('http')) return null;
  final rid = kwRid(data['rid']);
  if (expectRid != null && expectRid.isNotEmpty && rid.isNotEmpty && rid != kwRid(expectRid)) {
    return null;
  }
  var format = (data['format'] ?? '').toString().toLowerCase();
  if (format.isEmpty) {
    final path = Uri.tryParse(url)?.path ?? '';
    final dot = path.lastIndexOf('.');
    format = dot >= 0 ? path.substring(dot + 1).toLowerCase() : 'mp3';
  }
  final info = KwAudioInfo(
    url: url,
    bitrate: kwInt(data['bitrate']),
    format: format,
    duration: kwInt(data['duration']),
    sourceId: (data['p2p_audiosourceid'] ?? '').toString(),
    sig: (data['sig'] ?? '').toString(),
  );
  return info.isPlaceholder ? null : info;
}

/// 旧版 `MINFO`：音质描述串是否含 [bitrate]+[format] 组合。
bool kwMInfoHas(String? minfo, int bitrate, String format) {
  for (final item in parseKwMInfo(minfo)) {
    if (item.bitrate == bitrate && item.format == format) return true;
  }
  return false;
}

/// 旧版接口通用参数（`pn` / `rn` / `rformat` / `encoding`）。
Map<String, String> kwLegacyPageParams({
  required int page,
  required int limit,
  bool showCopyrightOff = true,
}) => {
  'pn': '$page',
  'rn': '$limit',
  'rformat': 'json',
  'encoding': 'utf8',
  if (showCopyrightOff) 'show_copyright_off': '1',
};

/// 拼 query（保留既有顺序，值做百分号编码）。
String kwBuildUrl(String base, Map<String, String> params, {bool query = true}) {
  final encoded = params.entries
      .map(
        (e) =>
            '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}',
      )
      .join('&');
  if (encoded.isEmpty) return base;
  if (!query) return '$base$encoded';
  return base.contains('?') ? '$base&$encoded' : '$base?$encoded';
}

/// 取流请求头（PC 客户端的伪 Cookie：只做请求归因，不含账号态）。
Map<String, String> kwFetchHeaders({String reqsrc = 'kwfetch'}) => {
  'Cookie':
      'kwreqinfo=client:KWMUSIC&version:$kwClientVersion&instsrc:&id:${kwDeviceSx()}&reqsrc:$reqsrc',
};
