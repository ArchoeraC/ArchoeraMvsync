// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 词级换人的单行左右混排：同一行内不同 `ttm:agent` 片段分属不同声部轨道。
///
/// Apple TTML 允许 `<span ttm:agent>` 在同一 `<p>` 内逐词切换演唱者。
/// 这里把一行按有效轨道拆成最多三列（左 / 中 / 右），同一垂直行内并排
/// 绘制：左声部贴左、右声部贴右、居中声部居中，各自在原列宽内换行；行高
/// 取各列最高者，仍保持单行行块（不拆成多行歌词）。译文 / 音译继续挂在
/// 整个行块下方。
library;

import 'dart:math' as math;
import 'dart:ui' show TextAlign;

import '../../../services/lyrics/lyric_line.dart';

/// 混排列之间的间隙比例（相对内容宽度）。
const double kMixedLaneGapRatio = 0.06;

/// 单列的片段集合（已去掉首尾空白）。
class LyricMixedLane {
  const LyricMixedLane({
    required this.side,
    required this.fragments,
    required this.text,
  });

  final LyricVocalSide side;
  final List<LyricFragment> fragments;
  final String text;

  TextAlign get align => switch (side) {
    LyricVocalSide.left => TextAlign.left,
    LyricVocalSide.right => TextAlign.right,
    LyricVocalSide.center => TextAlign.center,
  };
}

/// 一列在行内容区内的水平位置与宽度。
class LyricMixedLaneSlot {
  const LyricMixedLaneSlot({
    required this.lane,
    required this.left,
    required this.width,
  });

  final LyricMixedLane lane;

  /// 相对内容区左缘的偏移。
  final double left;

  /// 该列可用排版宽度。
  final double width;

  TextAlign get align => lane.align;
}

/// 若一行是词级混排，返回按 [LyricVocalSide] 分组后的列（至少 2 列）；
/// 否则返回 null。
List<LyricMixedLane>? splitLyricMixedLanes(LyricGroup group) {
  if (!group.hasMixedFragmentSides) return null;
  final frags = group.fragments;
  if (frags == null || frags.isEmpty) return null;
  final bySide = <LyricVocalSide, List<LyricFragment>>{};
  for (final f in frags) {
    if (f.text.isEmpty) continue;
    final side = group.fragmentSide(f);
    bySide.putIfAbsent(side, () => []).add(f);
  }
  final lanes = <LyricMixedLane>[];
  for (final side in const [
    LyricVocalSide.left,
    LyricVocalSide.center,
    LyricVocalSide.right,
  ]) {
    final list = bySide[side];
    if (list == null) continue;
    final trimmed = _trimLaneFragments(list);
    if (trimmed.isEmpty) continue;
    final text = trimmed.map((f) => f.text).join();
    if (text.trim().isEmpty) continue;
    lanes.add(LyricMixedLane(side: side, fragments: trimmed, text: text));
  }
  return lanes.length >= 2 ? lanes : null;
}

/// 把列按等分槽位摆放：N 列 + (N-1) 个间隙，按左 / 中 / 右顺序排开。
List<LyricMixedLaneSlot>? mixedLaneSlotsFor(LyricGroup group, double maxWidth) {
  final lanes = splitLyricMixedLanes(group);
  if (lanes == null) return null;
  return layoutLyricMixedLanes(lanes, maxWidth);
}

List<LyricMixedLaneSlot> layoutLyricMixedLanes(
  List<LyricMixedLane> lanes,
  double maxWidth,
) {
  if (lanes.isEmpty || maxWidth <= 0) return const [];
  final n = lanes.length;
  final gap = maxWidth * kMixedLaneGapRatio;
  final laneW = math.max(20.0, (maxWidth - gap * (n - 1)) / n);
  return [
    for (var i = 0; i < n; i++)
      LyricMixedLaneSlot(lane: lanes[i], left: i * (laneW + gap), width: laneW),
  ];
}

List<LyricFragment> _trimLaneFragments(List<LyricFragment> input) {
  final list = [for (final f in input) _copyFragment(f, f.text)];
  while (list.isNotEmpty && list.first.text.trim().isEmpty) {
    list.removeAt(0);
  }
  while (list.isNotEmpty && list.last.text.trim().isEmpty) {
    list.removeLast();
  }
  if (list.isEmpty) return const [];
  list[0] = _copyFragment(list[0], list[0].text.trimLeft());
  list[list.length - 1] = _copyFragment(list.last, list.last.text.trimRight());
  list.removeWhere((f) => f.text.isEmpty);
  return list;
}

LyricFragment _copyFragment(LyricFragment f, String text) => LyricFragment(
  text: text,
  startMs: f.startMs,
  durationMs: f.durationMs,
  agentId: f.agentId,
  agentType: f.agentType,
  vocalSide: f.vocalSide,
);
