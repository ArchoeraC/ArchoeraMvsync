// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 间奏（长空隙）识别——两个墙体引擎共用。
///
/// - 两行之间「上一行真实唱完 → 下一行开始」的空隙达到
///   [kLyricsMinInterludeGapMs]（7s）即视为间奏；
/// - 间奏期间保持间奏前一行作为布局锚点、不点亮任何行（对齐 AMLL 的
///   `LyricLineAllText` 间奏语义）。
///
/// 纯 Dart（无 Flutter 依赖），可单测。
library;

import '../../../services/lyrics/lyric_line.dart';

/// 判定为间奏的最小空隙（毫秒，对齐 AMLL `MIN_INTERLUDE_GAP`）。
const int kLyricsMinInterludeGapMs = 7000;

/// 一段间奏（长空隙）。
class LyricsInterlude {
  const LyricsInterlude({
    required this.startMs,
    required this.endMs,
    required this.anchorIndex,
  });

  /// 空隙起点（上一行真实唱完的时间）。
  final int startMs;

  /// 空隙终点（下一行起始时间）。
  final int endMs;

  /// 空隙前最后一行的索引（-1 = 位于首行之前，如超长前奏）。
  final int anchorIndex;

  /// 播放位置是否落在本段间奏内（左闭右开）。
  bool contains(int pos) => pos >= startMs && pos < endMs;
}

/// 识别全部间奏。
///
/// [endMsOf] 取第 `index` 行的真实唱完时间；不传时按「逐字片段真实结束
/// 时间优先，否则退回 [LyricGroup.endMs]」。墙体引擎已经预计算了行时间轴，
/// 可直接复用避免重复扫描片段。
List<LyricsInterlude> computeLyricsInterludes(
  List<LyricGroup> groups, {
  int Function(LyricGroup group, int index)? endMsOf,
}) {
  final out = <LyricsInterlude>[];
  if (groups.isEmpty) return out;
  final endOf = endMsOf ?? _realEndMs;
  var maxEnd = 0;
  for (var i = 0; i < groups.length; i++) {
    final g = groups[i];
    final start = g.original.timeMs;
    if (start - maxEnd >= kLyricsMinInterludeGapMs) {
      out.add(
        LyricsInterlude(startMs: maxEnd, endMs: start, anchorIndex: i - 1),
      );
    }
    final end = endOf(g, i);
    if (end > maxEnd) maxEnd = end;
  }
  return out;
}

/// 真实唱完时间：逐字片段结束优先，否则退回行结束/起始。
int _realEndMs(LyricGroup g, int index) {
  final start = g.original.timeMs;
  var end = g.endMs ?? start;
  if (end < start) end = start;
  final frags = g.fragments;
  if (frags != null) {
    for (final f in frags) {
      final d = f.durationMs ?? 0;
      if (d <= 0) continue;
      final e = start + f.startMs + d;
      if (e > end) end = e;
    }
  }
  return end;
}
