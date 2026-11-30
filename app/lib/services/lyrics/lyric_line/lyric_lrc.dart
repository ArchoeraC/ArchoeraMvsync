// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyric_line.dart';

/// 解析 LRC 文本 → 时间轴有序行。
///
/// 支持 `[mm:ss.xx]` / `[mm:ss:xx]` / `[mm:ss]` 多时间标签叠加
/// （同一行多个时间戳 = 重复歌词）；忽略元数据标签（[ti:]/[ar:] 等
/// 无正文的行）与空行。
///
/// [keepEmpty] 为 true 时保留空正文行（翻译歌词常见前几行为空串
/// 占位，如 KRC 译文首行 `[00:00.000] `——丢弃会把翻译时间轴整体
/// 错位：0ms 主行错误挂上后续翻译）。默认 false（普通 LRC 跳过空行）。
List<LyricLine> parseLrc(String lrc, {bool keepEmpty = false}) {
  final lines = <LyricLine>[];
  final re = RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');
  for (final raw in lrc.split('\n')) {
    final matches = re.allMatches(raw).toList();
    if (matches.isEmpty) continue;
    final text = raw.replaceAll(re, '').trim();
    if (text.isEmpty && !keepEmpty) continue;
    for (final m in matches) {
      final min = int.parse(m.group(1)!);
      final sec = int.parse(m.group(2)!);
      final fracStr = m.group(3) ?? '';
      final frac = fracStr.isEmpty
          ? 0
          : int.parse(fracStr.padRight(3, '0').substring(0, 3));
      lines.add(LyricLine(timeMs: min * 60000 + sec * 1000 + frac, text: text));
    }
  }
  lines.sort((a, b) => a.timeMs.compareTo(b.timeMs));
  return lines;
}

/// 增强 LRC 词序列：扫描行内全部 `[mm:ss]`，标签之间的文本为前一个标签开始的词。
///
/// 仅当「标签之间的词」非空才视为逐字（`[t1][t2]重复行` 这类纯多行标签仍走
/// 普通重复行分支），与 AMLL `parseLrcWords` 的 `words.length === 0` 判据一致。
List<_Frag>? _enhancedWords(String raw) {
  final ms = _reLineTs.allMatches(raw).toList();
  if (ms.length < 2) return null;
  final words = <_Frag>[];
  for (var i = 0; i + 1 < ms.length; i++) {
    final text = raw.substring(ms[i].end, ms[i + 1].start);
    if (text.isEmpty) continue;
    words.add(_Frag(text, startMs: _tsToMs(ms[i])));
  }
  if (words.isEmpty) return null;
  final tail = raw.substring(ms.last.end);
  if (tail.isNotEmpty) words.add(_Frag(tail, startMs: _tsToMs(ms.last)));
  return words;
}
