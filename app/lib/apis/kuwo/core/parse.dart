// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 解析工具：`'单引号'` JSON 兼容、HTML 实体、音质描述串、封面尺寸。
///
/// 旧版 search / 榜单服务返回的不是标准 JSON：键值是**单引号**字符串，
/// 正文里可能裸带换行与 `&nbsp;`。标准 `jsonDecode` 会直接失败，这里先做
/// 单引号 → 双引号的安全替换（只替换不在双引号内的单引号）再解析。
library;

import 'dart:convert';

/// 解析旧版接口的 `'单引号'` JSON（失败抛 [FormatException]）。
dynamic decodeKwLegacyJson(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) throw const FormatException('empty body');
  try {
    return jsonDecode(trimmed);
  } on FormatException {
    return jsonDecode(_quote(trimmed));
  }
}

/// 把合法的**单引号**字符串字面量改写成双引号（双引号内的单引号不动）。
String _quote(String src) {
  final out = StringBuffer();
  var i = 0;
  var inString = false;
  var quote = '';
  while (i < src.length) {
    final c = src[i];
    if (inString) {
      if (c == '\\' && i + 1 < src.length) {
        out
          ..write(c)
          ..write(src[i + 1]);
        i += 2;
        continue;
      }
      if (c == quote) {
        inString = false;
        out.write('"');
        i++;
        continue;
      }
      if (c == '"') {
        out.write(r'\"');
        i++;
        continue;
      }
      if (c == '\r' || c == '\n') {
        // 字符串内的裸换行 → 转义（旧接口未转义）
        out.write(r'\n');
        i++;
        continue;
      }
      out.write(c);
      i++;
      continue;
    }
    if (c == '"' || c == "'") {
      inString = true;
      quote = c;
      out.write('"');
      i++;
      continue;
    }
    out.write(c);
    i++;
  }
  return out.toString();
}

/// HTML 实体反转义（`&nbsp;` / `&amp;` / 数字实体）。
String decodeKwText(Object? raw) {
  final text = raw?.toString() ?? '';
  if (text.isEmpty || !text.contains('&')) return text;
  return text.replaceAllMapped(RegExp(r'&(#x?[0-9a-fA-F]+|[a-zA-Z]+);'), (m) {
    final name = m.group(1)!;
    switch (name) {
      case 'nbsp':
        return ' ';
      case 'amp':
        return '&';
      case 'lt':
        return '<';
      case 'gt':
        return '>';
      case 'quot':
        return '"';
      case 'apos':
        return "'";
    }
    if (name.startsWith('#x') || name.startsWith('#X')) {
      final code = int.tryParse(name.substring(2), radix: 16);
      return code == null ? m.group(0)! : String.fromCharCode(code);
    }
    if (name.startsWith('#')) {
      final code = int.tryParse(name.substring(1));
      return code == null ? m.group(0)! : String.fromCharCode(code);
    }
    return m.group(0)!;
  });
}

/// 封面缩略图：`…/150/…` 尺寸段替换为 [size]（酷我图床按路径段定尺寸）。
///
/// 入参既可以是完整 URL，也可以是 `musiclist` 里的相对短路径
/// （`120/s3s94/93/211513640.jpg`，见 [kwPicFromShort]）；后者走图床根域。
String? kwCover(String? url, [int size = 300]) {
  final raw = url?.trim() ?? '';
  if (raw.isEmpty) return null;
  var upgraded =
      raw.replaceFirst(RegExp(r'^http://'), 'https://').replaceAll(r'\/', '/');
  // 协议相对 URL（`//img1.kuwo.cn/…`，收藏歌单常见）补 https，别当短路径。
  if (upgraded.startsWith('//')) upgraded = 'https:$upgraded';
  if (!upgraded.startsWith('http')) upgraded = kwPicFromShort(upgraded);
  // 用户歌单封面是**后缀**尺寸（`…_150.jpg`，见 `getlikeinfo` 的 `pic`），
  // 与路径段尺寸（`/150/`）是两套规则，先处理后缀再退回路径段。
  final suffixed = upgraded.replaceFirstMapped(
    RegExp(r'_(\d{2,4})\.(jpg|jpeg|png|webp)$', caseSensitive: false),
    (m) => '_$size.${m.group(2)}',
  );
  return suffixed.replaceFirstMapped(
    RegExp(r'/(120|150|240|300|400|500|800|1000)/'),
    (m) => '/$size/',
  );
}

/// 旧版 `musiclist` 的相对封面路径 → 完整 URL（`img1.kuwo.cn/star/albumcover/…`）。
String kwPicFromShort(String path) {
  final clean = path.replaceFirst(RegExp(r'^/+'), '');
  return 'https://img1.kuwo.cn/star/albumcover/$clean';
}

/// 时长字符串（`mm:ss` / `hh:mm:ss` / 纯秒）→ 秒。
int kwDurationSeconds(Object? raw) {
  if (raw is num) return raw.toInt();
  final text = raw?.toString().trim() ?? '';
  if (text.isEmpty) return 0;
  final direct = int.tryParse(text);
  if (direct != null) return direct;
  final parts = text.split(':').map(int.tryParse).toList();
  var seconds = 0;
  var unit = 1;
  while (parts.isNotEmpty) {
    final v = parts.removeLast();
    if (v != null) seconds += v * unit;
    unit *= 60;
  }
  return seconds;
}

/// 解析 `MINFO` / `N_MINFO` 音质描述串。
///
/// 形如 `level:ff,bitrate:2000,format:flac,size:52.83Mb;level:p,bitrate:320,…`；
/// 返回「码率(bitrate) + 格式(format)」集合（去重，忽略 size 字段）。
List<({int bitrate, String format, String level})> parseKwMInfo(String? minfo) {
  final text = minfo?.trim() ?? '';
  if (text.isEmpty) return const [];
  final out = <({int bitrate, String format, String level})>[];
  final seen = <String>{};
  for (final entry in text.split(';')) {
    var level = '';
    var bitrate = 0;
    var format = '';
    for (final field in entry.split(',')) {
      final idx = field.indexOf(':');
      if (idx <= 0) continue;
      final key = field.substring(0, idx).trim().toLowerCase();
      final value = field.substring(idx + 1).trim();
      switch (key) {
        case 'level':
          level = value;
        case 'bitrate':
          bitrate = int.tryParse(value) ?? 0;
        case 'format':
          format = value.toLowerCase();
      }
    }
    if (bitrate <= 0 || format.isEmpty) continue;
    final tag = '$bitrate:$format';
    if (!seen.add(tag)) continue;
    out.add((bitrate: bitrate, format: format, level: level));
  }
  out.sort((a, b) => b.bitrate.compareTo(a.bitrate));
  return out;
}

/// 由音质描述串推导曲目最高档（lq/sq/hq/lossless/hi-res）。
String? kwLevelFromMInfo(String? minfo) {
  final list = parseKwMInfo(minfo);
  if (list.isEmpty) return null;
  final best = list.first;
  if (best.format == 'flac' || best.format == 'mflac') {
    return best.bitrate >= 1000 ? 'hi-res' : 'lossless';
  }
  if (best.bitrate >= 320) return 'hq';
  if (best.bitrate >= 192) return 'sq';
  return 'lq';
}

/// 首档文件体积（字节；`52.83Mb` → 字节）。
int? kwSizeFromMInfo(String? minfo) {
  final text = minfo?.trim() ?? '';
  if (text.isEmpty) return null;
  for (final entry in text.split(';')) {
    final m = RegExp(r'size:([0-9.]+)\s*([kKmMgG]?)[bB]').firstMatch(entry);
    if (m == null) continue;
    final value = double.tryParse(m.group(1)!) ?? 0;
    final unit = m.group(2)!.toLowerCase();
    final factor = switch (unit) {
      'k' => 1024,
      'm' => 1024 * 1024,
      'g' => 1024 * 1024 * 1024,
      _ => 1,
    };
    final bytes = (value * factor).round();
    if (bytes > 0) return bytes;
  }
  return null;
}

/// 从 `MUSICRID`（`MUSIC_123`）或纯数字 id 里取数字 rid。
String kwRid(Object? raw) {
  final text = raw?.toString().trim() ?? '';
  if (text.isEmpty) return '';
  final idx = text.lastIndexOf('_');
  final tail = idx >= 0 ? text.substring(idx + 1) : text;
  return RegExp(r'^\d+$').hasMatch(tail) ? tail : text;
}

/// 歌手分隔（旧接口用 `&` 连接多歌手）。
String kwJoinArtists(Object? raw) => decodeKwText(raw).replaceAll('&', '/');

/// 安全取整数（`'12'` / `12` / `12.0`）。
int kwInt(Object? raw) {
  if (raw is num) return raw.toInt();
  if (raw == null) return 0;
  final text = raw.toString().trim();
  if (text.isEmpty) return 0;
  return int.tryParse(text) ?? double.tryParse(text)?.toInt() ?? 0;
}
