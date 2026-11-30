// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../ttml_parser.dart';

/// 行内片段：计时 `<span>` 为计时片段，纯文本节点为未计时片段。
///
/// [beginMs] / [endMs] 为绝对毫秒；未计时片段在行时间确定后统一补齐。
class _Piece {
  _Piece(this.text, {this.beginMs, this.endMs});

  String text;
  int? beginMs;
  int? endMs;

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
}
