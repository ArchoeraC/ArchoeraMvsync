// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../ttml_parser.dart';

/// 单行 / 单片段解析出的声部（agent id + 声明类型 + 水平轨道）。
class _LineAgent {
  const _LineAgent(this.id, this.type, this.side);

  static const none = _LineAgent(null, null, null);

  final String? id;
  final LyricAgentType? type;
  final LyricVocalSide? side;

  bool get hasId => id != null && id!.isNotEmpty;

  _LineAgent withFallback(_LineAgent other) => hasId ? this : other;
}

/// 行内片段：计时 `<span>` 为计时片段，纯文本节点为未计时片段。
///
/// [beginMs] / [endMs] 为绝对毫秒；未计时片段在行时间确定后统一补齐。
/// 片段可携带自己的 `ttm:agent`（Apple TTML 允许词级换人），用于把同一
/// `<p>` 内不同声部的片段拆分到各自声部。
class _Piece {
  _Piece(this.text, {this.beginMs, this.endMs, this.agent = _LineAgent.none});

  String text;
  int? beginMs;
  int? endMs;

  /// 本片段的声部（未单独标注时继承行 / 祖先 agent）。
  _LineAgent agent;

  bool get timed => beginMs != null && endMs != null;
}

/// 一个译文候选（文本 + 语言标签）。
class _Translation {
  _Translation(this.text, this.lang);

  final String text;
  final String? lang;
}

/// 解析结果：行时间、文本、片段、译文 / 音译与背景子行。
class _ParsedLine {
  _ParsedLine({
    required this.beginMs,
    required this.endMs,
    required this.text,
    required this.pieces,
    required this.hasTimedWords,
    required this.isBg,
    this.translation,
    this.romaji,
    this.agentId,
    this.agentType,
    this.vocalSide,
    List<_ParsedLine>? backgrounds,
  }) : backgrounds = backgrounds ?? const [];

  final int beginMs;
  final int endMs;
  final String text;
  final List<_Piece> pieces;
  final bool hasTimedWords;
  final bool isBg;
  final String? translation;
  final String? romaji;
  final List<_ParsedLine> backgrounds;

  /// 原始 `ttm:agent` 值（多 agent 齐唱为空格分隔）；背景行可继承主行。
  final String? agentId;
  final LyricAgentType? agentType;
  final LyricVocalSide? vocalSide;

  /// 落在右侧声部（兼容旧 `isDuet` 判定）。
  bool get isDuet => vocalSide == LyricVocalSide.right;
}
