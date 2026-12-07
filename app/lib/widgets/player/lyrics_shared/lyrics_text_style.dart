// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 歌词段落/文本样式构建——两个墙体引擎共用。
///
/// 行高必须与 `lyrics_layout.dart` 实测的行高一致，否则布局行高与实际渲染
/// 不符（间距会漂）。
library;

import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'lyrics_layout.dart' show kLyricLineHeightEm;

/// 段落样式：对齐、方向、字体与行高。
ui.ParagraphStyle lyricsParagraphStyle(
  String? family,
  double fontSize,
  FontWeight weight, {
  double height = kLyricLineHeightEm,
  ui.TextAlign textAlign = ui.TextAlign.center,
}) => ui.ParagraphStyle(
  textAlign: textAlign,
  textDirection: ui.TextDirection.ltr,
  fontFamily: family,
  fontSize: fontSize,
  fontWeight: weight,
  height: height,
);

/// 文本样式：颜色、字体、行高与可选阴影。
ui.TextStyle lyricsTextStyle(
  String? family,
  double fontSize,
  FontWeight weight,
  Color color, {
  double height = kLyricLineHeightEm,
  List<ui.Shadow>? shadows,
}) => ui.TextStyle(
  color: color,
  fontFamily: family,
  fontSize: fontSize,
  fontWeight: weight,
  height: height,
  shadows: shadows,
);

/// 按最大宽度排版并返回段落。
ui.Paragraph layoutLyricsParagraph(ui.ParagraphBuilder builder, double maxWidth) {
  final paragraph = builder.build();
  paragraph.layout(ui.ParagraphConstraints(width: maxWidth));
  return paragraph;
}
