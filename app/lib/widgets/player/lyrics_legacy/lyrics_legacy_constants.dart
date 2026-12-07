// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../lyrics_legacy.dart';

/// 当前行字号相对非当前行的倍率。
///
/// 旧实现固定 `+3px`：默认 18px 时放大 16.7%，大字号时又几乎不变，
/// 视觉重量偏重且不随字号收敛。改为固定 5% 的轻微放大，配合主色与
/// 非当前行透明度层级，已经足够区分当前行。
const double kActiveLineFontScale = 1.05;

/// 滚动预滚提前量（毫秒）：下一行开始前多久启动滚动。
///
/// 对齐 `lyric-dom` 的 `advanceNoOverlap`（600ms），但本引擎的滚动动画
/// 只有 280ms，500ms 已足够让当前行在开唱时就位，且不会在很短的换行
/// 间隔里连续触发。
const int kLyricsScrollPrerollMs = 500;
