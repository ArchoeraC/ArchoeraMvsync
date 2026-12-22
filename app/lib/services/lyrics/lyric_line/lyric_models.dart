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
    this.agentId,
    this.agentType,
    this.vocalSide,
  });

  /// 片段文本（一个字/词）。
  final String text;

  /// 相对行起始的偏移（毫秒）。
  final int startMs;

  /// 片段时长（毫秒；仅信息展示用，不参与高亮判定）。
  final int? durationMs;

  /// 片段级 `ttm:agent`（Apple TTML 词级换人）；未标注为 null，回退所在行。
  final String? agentId;
  final LyricAgentType? agentType;
  final LyricVocalSide? vocalSide;
}

/// 声部在左右分栏布局中的水平轨道。
///
/// `left` / `right` 是双人对唱两侧；`center` 是齐唱 / 合唱与
/// `ttm:agent type="group"` 等居中行，不参与左右缩进。
enum LyricVocalSide { left, right, center }

/// TTML `ttm:agent` 声明的类型（对齐 Apple TTML：person / group / other）。
enum LyricAgentType { person, group, other, unknown }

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
    this.agentId,
    this.agentType,
    LyricVocalSide? vocalSide,
    bool isDuet = false,
  }) : vocalSide = vocalSide ?? (isDuet ? LyricVocalSide.right : null);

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

  /// 本行声明的原始 `ttm:agent` 值（如 `v1`；多声部齐唱为空格分隔的
  /// `v1 v2`）。保留原始归属，布局/校准不再只看二元 `isDuet`。
  final String? agentId;

  /// 声部声明类型（`person` / `group` / `other` / `unknown`）；无 agent 为 null。
  final LyricAgentType? agentType;

  /// 本行水平轨道：`left` / `right` / `center`；null 表示未标声部（布局按
  /// 默认处理：分栏开启时归入左侧）。
  final LyricVocalSide? vocalSide;

  /// 对唱歌词行（对齐 SPlayer-Next `isDuet`）：落在右侧声部的行。
  ///
  /// 来源：TTML `ttm:agent`（见 `ttml_parser.dart`），或 KRC / QRC / YRC /
  /// LRC 等格式的独立说话人标记行（如 `牧言：`）经 `lyric_roles.dart` 与
  /// TTML 逐行声部对齐后的结果；背景人声继承主行。整首出现任意右侧声部
  /// 行时，两个墙体切换为左右分栏（主声部靠左、对唱声部靠右，齐唱 / 合唱
  /// 居中，对侧缩进 15% / 窄屏 8%）。
  bool get isDuet => vocalSide == LyricVocalSide.right;

  /// 某一片段的有效轨道：片段自身标注优先，其次继承行的声部，缺省归左。
  LyricVocalSide fragmentSide(LyricFragment f) =>
      f.vocalSide ?? vocalSide ?? LyricVocalSide.left;

  /// 行内片段是否出现多个不同声部轨道（词级换人 → 单行左右混排）。
  ///
  /// 纯空白片段不参与判定；无片段或只有一个轨道时为 false。
  bool get hasMixedFragmentSides {
    final frags = fragments;
    if (frags == null || frags.isEmpty) return false;
    LyricVocalSide? first;
    for (final f in frags) {
      if (f.text.trim().isEmpty) continue;
      final side = fragmentSide(f);
      if (first == null) {
        first = side;
      } else if (side != first) {
        return true;
      }
    }
    return false;
  }
}
