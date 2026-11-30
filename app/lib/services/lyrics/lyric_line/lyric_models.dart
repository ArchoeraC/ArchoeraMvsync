// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyric_line.dart';

/// 一行歌词（毫秒时间戳 + 文本）。
class LyricLine {
  const LyricLine({required this.timeMs, required this.text});

  /// 行起始时间（毫秒）。
  final int timeMs;

  /// 行文本（原文；翻译行由 [LyricGroup.translation] 承载）。
  final String text;
}

/// 增强型歌词的逐字/逐词片段（卡拉OK 高亮粒度）。
///
/// 来源：NT YRC（`<start,dur>字`）与KG KRC（解密后同为 LX
/// 字级格式）；[startMs] 是相对**所在行起始**的偏移（毫秒）。
class LyricFragment {
  const LyricFragment({
    required this.text,
    required this.startMs,
    this.durationMs,
  });

  /// 片段文本（一个字/词）。
  final String text;

  /// 相对行起始的偏移（毫秒）。
  final int startMs;

  /// 片段时长（毫秒；仅信息展示用，不参与高亮判定）。
  final int? durationMs;
}

/// 一组歌词（原文 + 可选翻译 + 可选逐字片段，按行对齐）。
class LyricGroup {
  const LyricGroup({
    required this.original,
    this.translation,
    this.translationFragments,
    this.romaji,
    this.romajiFragments,
    this.fragments,
    this.endMs,
    this.isBG = false,
  });

  final LyricLine original;

  /// 该行翻译文本（与原文行时间对齐；无翻译为 null）。
  final String? translation;

  /// 翻译的合成逐字片段（无逐字时间的翻译按行窗口推算，供扫亮；
  /// 与 [translation] 文本拼接一致；无翻译/未启用为 null）。
  final List<LyricFragment>? translationFragments;

  /// 该行音译（罗马音）文本（与原文行时间对齐；无音译为 null）。
  final String? romaji;

  /// 音译（罗马音）的合成逐字片段（同 [translationFragments]）。
  final List<LyricFragment>? romajiFragments;

  /// 增强型逐字片段（行内按 [LyricFragment.startMs] 升序；
  /// 普通 LRC 行为 null，或由合成器按行窗口推算）。
  final List<LyricFragment>? fragments;

  /// 行结束时间（毫秒，取下一行起始；末行由调用方/引擎用默认时长兜底）。
  /// 由解析器按有序时间轴后置计算，供 AMLL 引擎做连续滚动与逐字时长。
  final int? endMs;

  /// 背景人声行（整行被圆括号包裹，对齐 AMLL `isBG`）。
  ///
  /// 渲染为更小、更暗、挂在主行下方的一行（不单独占一个纵向槽位）。
  final bool isBG;
}
