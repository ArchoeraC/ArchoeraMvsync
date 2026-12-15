// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 歌词解码（`newlyric.lrc` 的 lrcx 逐字格式）。
///
/// 服务端返回一个自描述文本头 + zlib 载荷：
///
/// ```
/// tp=content\r\nlrcx=1\r\n…其它头…\r\n\r\n<zlib>
/// ```
///
/// - `lrcx=0`：解压后即 GBK 编码的标准 LRC；
/// - `lrcx=1`：解压后仍是 Base64（含换行），解码后再用 `yeelion` 做循环异或，
///   得到带 `<offset,duration>` 字级标记的 LRC。
///
/// 字级标记换算（同第三方客户端口径）：`[kuwo:127]` 声明 `offset=12`、
/// `offset2=7`；单字 `start = |a+b| / (2×offset)`、
/// `duration = |a-b| / (2×offset2)`，且后字起点早于前字终点时回裁前字。
library;

import 'dart:convert';
import 'dart:io' show ZLibCodec;

import 'gbk.dart';

/// 歌词异或密钥（`yeelion`）。
const List<int> _lyricKey = [0x79, 0x65, 0x65, 0x6C, 0x69, 0x6F, 0x6E];

/// 解码后的歌词：行级 LRC（去字级标记）+ 逐字富文本。
class KwLyricResult {
  const KwLyricResult({required this.lrc, required this.rich});

  /// 行级 LRC。
  final String lrc;

  /// 逐字 LRC（`<start,duration>` 标记）。
  final String rich;

  bool get isEmpty => lrc.trim().isEmpty;
}

/// 构造 `newlyric.lrc` 的查询参数值（异或 + Base64）。
String kwNewLyricQuery(String rid, {bool lyricx = true}) {
  final plain =
      'user=12345,web,web,web&requester=localhost&req=1'
      '&rid=MUSIC_$rid${lyricx ? '&lrcx=1' : ''}';
  return base64Encode(_xorText(utf8.encode(plain)));
}

List<int> _xorText(List<int> data) {
  final out = List<int>.filled(data.length, 0);
  for (var i = 0; i < data.length; i++) {
    out[i] = data[i] ^ _lyricKey[i % _lyricKey.length];
  }
  return out;
}

/// 解码 `newlyric.lrc` 响应；格式不符 / 解压失败返回 null。
KwLyricResult? kwDecodeLyric(List<int> body, {bool lyricx = true}) {
  if (body.length < 12) return null;
  final head = latin1.decode(body.sublist(0, 12)).toLowerCase();
  if (!head.startsWith('tp=content')) return null;
  final marker = _indexOf(body, const [0x0D, 0x0A, 0x0D, 0x0A]);
  if (marker < 0) return null;
  final List<int> inflated;
  try {
    inflated = ZLibCodec().decode(body.sublist(marker + 4));
  } catch (_) {
    return null;
  }
  if (!lyricx) {
    final text = decodeGb18030(inflated);
    return KwLyricResult(lrc: text, rich: text);
  }
  final compact = latin1.decode(inflated).replaceAll(RegExp(r'\s'), '');
  if (compact.isEmpty) return const KwLyricResult(lrc: '', rich: '');
  final List<int> decoded;
  try {
    decoded = base64Decode(compact);
  } on FormatException {
    return null;
  }
  final raw = decodeGb18030(_xorText(decoded));
  final rich = _convertWordLyric(raw);
  if (rich.isEmpty) {
    final lrc = _stripWordTags(raw);
    return KwLyricResult(lrc: lrc, rich: lrc);
  }
  return KwLyricResult(lrc: _stripWordTags(rich), rich: rich);
}

int _indexOf(List<int> haystack, List<int> needle) {
  outer:
  for (var i = 0; i + needle.length <= haystack.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

final RegExp _wordLine = RegExp(
  r'^(\[\d{1,2}:.*?\d{1,4}\])\s*(.*)$',
);
final RegExp _wordMark = RegExp(r'<(-?\d+),(-?\d+)(?:,-?\d+)?>');
final RegExp _tagLine = RegExp(
  r'\[(ver|ti|ar|al|offset|by|kuwo):\s*(\S+(?:\s+\S+)*)\s*\]',
);

/// 字级标记换算：`<a,b>` → `<start,duration>`，并裁掉与前字重叠的时间。
String _convertWordLyric(String raw) {
  final out = <String>[];
  var offset = 1;
  var offset2 = 1;
  var ok = true;
  for (final line in raw.split(RegExp(r'\r\n|\r|\n'))) {
    if (!ok) return '';
    final w = _wordLine.firstMatch(line);
    if (w != null) {
      final marks = _wordMark.allMatches(w.group(2) ?? '').toList();
      if (marks.isEmpty) continue;
      final words = w.group(2) ?? '';
      final pieces = <({int start, int duration})>[];
      var cursor = 0;
      final texts = <String>[];
      for (final m in marks) {
        final gap = words.substring(cursor, m.start);
        if (gap.isNotEmpty) texts.add(gap);
        cursor = m.end;
        final a = int.parse(m.group(1)!);
        final b = int.parse(m.group(2)!);
        var start = ((a + b).abs() / (offset * 2)).truncate();
        var end = ((a - b).abs() / (offset2 * 2)).truncate() + start;
        if (pieces.isNotEmpty && start < pieces.last.start + pieces.last.duration) {
          final prev = pieces.last;
          final clampedEnd = start;
          pieces[pieces.length - 1] = (
            start: prev.start.clamp(0, clampedEnd),
            duration: clampedEnd - prev.start.clamp(0, clampedEnd),
          );
        }
        pieces.add((start: start, duration: end - start));
        texts.add('\u0000');
      }
      final tail = words.substring(cursor);
      if (tail.isNotEmpty) texts.add(tail);
      final sb = StringBuffer(w.group(1)!);
      var piece = 0;
      for (final text in texts) {
        if (text == '\u0000') {
          final p = pieces[piece++];
          sb.write('<${p.start},${p.duration}>');
        } else {
          sb.write(text);
        }
      }
      out.add(sb.toString());
      continue;
    }
    final t = _tagLine.firstMatch(line);
    if (t == null) continue;
    if (t.group(1) == 'kuwo') {
      var content = t.group(2) ?? '';
      final split = content.indexOf('][');
      if (split >= 0) content = content.substring(0, split);
      final value = int.tryParse(content, radix: 8) ?? 0;
      offset = value ~/ 10;
      offset2 = value % 10;
      if (offset == 0 || offset2 == 0) ok = false;
    } else {
      out.add(line);
    }
  }
  return ok ? out.join('\n') : '';
}

/// 去掉字级标记，得到行级 LRC。
String _stripWordTags(String text) => text
    .split(RegExp(r'\r\n|\r|\n'))
    .map((line) {
      if (!line.contains('<')) return line;
      return line.replaceAll(_wordMark, '').trimRight();
    })
    .join('\n');
