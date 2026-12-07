// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_legacy.dart';

/// 逐字扫亮的预滚上限（毫秒）：在字/词开始前就开始染色，
/// 让相邻字的高亮边缘衔接而不是硬切（对齐 `lyric-kit` 的 `sweep`）。
const int kLyricWordSweepPreRollMs = 80;

/// 逐字扫亮进度（0~1）：按片段时长连续插值，带 80ms 上限的预滚。
///
/// 与 `lyric-kit` 的 `getWordSweepProgress` 一致：
/// `adjustedStart = max(行首, 字首 - min(80, 时长 × 0.3))`。
/// 片段无时长时退化为「到点即亮」，与旧行为兼容。
double lyricWordSweepProgress(
  LyricGroup group,
  LyricFragment fragment,
  int positionMs,
) {
  final start = group.original.timeMs + fragment.startMs;
  final duration = fragment.durationMs ?? 0;
  if (duration <= 0) return positionMs >= start ? 1.0 : 0.0;
  final preRoll = math.min(kLyricWordSweepPreRollMs, duration * 0.3);
  final adjustedStart = math.max(group.original.timeMs, start - preRoll);
  final adjustedDuration = math.max(1, start + duration - adjustedStart);
  return ((positionMs - adjustedStart) / adjustedDuration)
      .clamp(0.0, 1.0)
      .toDouble();
}
