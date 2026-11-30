// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyric_line.dart';

/// QRC 行头：`[起始毫秒,时长毫秒]`（与本项目其它格式的正则区分：逗号分隔）。
final RegExp _qrcLineRe = RegExp(r'^\[(\d+),(\d+)\](.*)$');

/// QRC 字级时间标记：`(起始毫秒,时长毫秒)`（绝对时间，文字在前）。
final RegExp _qrcTimeRe = RegExp(r'\((\d+),(\d+)\)');

/// 行内 QRC 字级标记（同上，用于「标准 LRC 行头 + 行内字级标记」的混合行）。
final RegExp _reInlineQrc = RegExp(r'\((\d{1,9}),(\d{1,9})\)');

/// 行内 QRC 解析结果：清洗后的正文 + 逐字片段（相对行首）。
typedef _InlineQrc = ({String text, List<LyricFragment> fragments});

/// 解析「标准 LRC 行头 + 行内 QRC 字级标记」的混合行。
///
/// 部分服务端歌词会出现这种形态（生成时把字级标记原样带进了正文），例如：
///
///   `[00:00.000]我只能离开 (2025仲(3160,632)夏(3792,632)…`
///
/// QRC 语义是「文字在前、时间在后」：标记前的文字由该标记计时；首个标记前
/// 的文字没有字级时间，归行首。返回 null 表示没有可信的字级标记。
///
/// 判定条件（避免把正文里的 `(1980,1990)` 误当字级时间）：
/// - 至少 2 个标记，起始时间非递减、时长在 1..60s；或
/// - 恰好 1 个标记且位于行尾。
_InlineQrc? _inlineQrc(String rest, int lineStartMs) {
  final matches = _reInlineQrc.allMatches(rest).toList();
  if (matches.isEmpty) return null;
  if (matches.length == 1 && matches.single.end != rest.length) return null;
  var prevStart = -1;
  for (final m in matches) {
    final start = int.parse(m.group(1)!);
    final dur = int.parse(m.group(2)!);
    if (start < prevStart || dur <= 0 || dur > 60000) return null;
    prevStart = start;
  }

  final fragments = <LyricFragment>[];
  final text = StringBuffer();
  var pos = 0;
  for (var i = 0; i < matches.length; i++) {
    final m = matches[i];
    final chunk = rest.substring(pos, m.start);
    final startAbs = i == 0 ? lineStartMs : int.parse(m.group(1)!);
    final rel = startAbs < lineStartMs ? 0 : startAbs - lineStartMs;
    if (chunk.isNotEmpty) {
      fragments.add(
        LyricFragment(
          text: chunk,
          startMs: rel,
          durationMs: int.parse(m.group(2)!),
        ),
      );
      text.write(chunk);
    }
    pos = m.end;
  }
  final tail = rest.substring(pos);
  if (tail.isNotEmpty) {
    final last = matches.last;
    final rel = int.parse(last.group(1)!) < lineStartMs
        ? 0
        : int.parse(last.group(1)!) - lineStartMs;
    fragments.add(
      LyricFragment(
        text: tail,
        startMs: rel,
        durationMs: int.parse(last.group(2)!),
      ),
    );
    text.write(tail);
  }
  if (text.toString().trim().isEmpty) return null;
  return (text: text.toString(), fragments: fragments);
}

/// 解开 QRC 的 XML 外壳（`<Lyric_1 LyricContent="..."/>`）。
///
/// 云端 QRC 响应是 XML、正文放在 `LyricContent` 属性里（内含**真实换行**）；
/// 已是纯文本则原样返回。XML 实体按常见五元组还原（`&#10;` 换行等）。
String _unwrapQrcXml(String raw) {
  final t = raw.trimLeft();
  const marker = 'LyricContent="';
  if (!t.startsWith('<') || !t.contains(marker)) return raw;
  final start = t.indexOf(marker) + marker.length;
  final end = t.lastIndexOf('"');
  if (end <= start) return raw;
  return t
      .substring(start, end)
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#10;', '\n')
      .replaceAll('&#13;', '\r')
      .replaceAll('&amp;', '&');
}

/// 解析 QRC 单行字级内容为 (文字, 绝对起始, 时长) 序列。
///
/// QRC 正文形如 `字(start,dur)字(start,dur)...`：**文字在前、时间在后**，
/// 文本可含裸括号（仅 `(` 后紧跟数字才算时间标记）；右括号若紧跟时间标记
/// 则是正文而非配对符。逐字对齐 AMLL `parseQRC.parseWords`。
List<({String text, int start, int dur})> _parseQrcWords(String rest) {
  final words = <({String text, int start, int dur})>[];
  var pos = 0;
  while (pos < rest.length) {
    var ti = rest.indexOf('(', pos);
    while (ti != -1) {
      final hasDigit =
          ti + 1 < rest.length &&
          rest.codeUnitAt(ti + 1) >= 0x30 &&
          rest.codeUnitAt(ti + 1) <= 0x39;
      if (hasDigit) break;
      ti = rest.indexOf('(', ti + 1);
    }
    if (ti == -1) break;
    final m = _qrcTimeRe.matchAsPrefix(rest, ti);
    if (m == null) break;
    final start = int.parse(m.group(1)!);
    final dur = int.parse(m.group(2)!);
    // 时间标记前被跳过的裸 `(` 视为正文。
    for (var i = pos; i < ti; i++) {
      if (rest.codeUnitAt(i) == 0x28) {
        words.add((text: '(', start: start, dur: dur));
      }
    }
    final text = rest.substring(pos, ti).replaceAll('(', '');
    if (text.isNotEmpty) words.add((text: text, start: start, dur: dur));
    pos = m.end;
    if (pos < rest.length && rest.codeUnitAt(pos) == 0x29) {
      words.add((text: ')', start: start, dur: dur));
      pos++;
    }
  }
  return words;
}

/// QRC（QM 逐字）→ 传统 YRC 归一化文本。
///
/// QRC 与 YRC 的行头都是 `[起始,时长]` 毫秒，但字级为 `字(起始,时长)`
/// （**文字在前、时间为绝对值**）；归一化为 `[m:ss.xxx]<相对起始,时长>字`，
/// 后续交 [parseLyricGroups] 统一按字级标签解析。
///
/// 未识别为 QRC（无 `[毫秒,毫秒]` 行头）时返回空串，调用方可据此回退。
String convertQrcToYrc(String raw) {
  final content = _unwrapQrcXml(raw);
  final out = StringBuffer();
  for (final rawLine in content.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    final m = _qrcLineRe.firstMatch(line);
    if (m == null) continue;
    final lineStart = int.parse(m.group(1)!);
    final words = _parseQrcWords(m.group(3)!);
    if (words.isEmpty) continue;
    out.write(_fmtMsTag(lineStart));
    for (final w in words) {
      final rel = w.start - lineStart;
      out.write('<${rel < 0 ? 0 : rel},${w.dur}>');
      out.write(w.text);
    }
    out.write('\n');
  }
  return out.toString();
}

/// 内容是否为 QRC：显式 `format == 'qrc'`，或云端 XML 外壳包裹的 QRC。
bool _isQrcContent(String content, String format) {
  if (format == 'qrc') return true;
  final t = content.trimLeft();
  return t.startsWith('<') && t.contains('LyricContent="');
}
