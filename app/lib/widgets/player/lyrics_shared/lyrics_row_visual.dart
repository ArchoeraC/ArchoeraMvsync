// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 行级视觉辅助：非激活行透明度与上下渐隐保留量。
///
/// 两套歌词墙（声明式 [LyricsWallPainter] 与 AMLL 物理墙）的绘制器各自持有
/// 不同的状态类型（`WallFrame` / `_PaintCtx`），但「距焦点行的距离渐淡」与
/// 「行中心处的上下渐隐」是同一套曲线。这里只放与状态无关的纯函数，数值与
/// 原实现逐位相同。
library;

import 'dart:math' as math;

import '../lyrics_edge_fade.dart' show lyricsEdgeFadeAt;

/// 非激活行透明度：距「焦点行」（激活行，间奏时为锚点行）的距离渐淡，
/// 下限为 [inactiveAlpha]；背景人声行再乘 0.4（对齐 AMLL `.lyricBgLine`
/// opacity .4）。
///
/// [userScrolling] 为 true（用户手动浏览）时不按距离压暗：对齐 AMLL 的
/// `isUserScrolling`——此时所有非背景行都保持 1.0，读到哪行都清晰。
/// [focus] < 0（无焦点）按 99 行处理，即只剩 [inactiveAlpha]。
double lyricsInactiveRowAlpha({
  required int index,
  required int focus,
  required double inactiveAlpha,
  required bool userScrolling,
  required bool isBackground,
}) {
  var alpha = 1.0;
  if (!userScrolling) {
    final d = focus < 0 ? 99.0 : (index - focus).abs().toDouble();
    alpha = math
        .max(inactiveAlpha, 1 - (math.max(0.0, d - 1) * 0.35))
        .clamp(0.0, 1.0);
  }
  if (isBackground) alpha *= 0.4;
  return alpha;
}

/// 行块 `[top, bottom]` 的上下渐隐保留量（[edgeFade] 关闭或视口无效时恒为 1）。
///
/// 逐行模式把外层 `ShaderMask` 的面积级离屏层换成「绘制时乘 alpha」：零离屏层、
/// 零额外纹理，代价是整行同一透明度（不是逐像素渐变）。
///
/// 按**行块外缘**而不是行中心取样，并且**部分越出视口的行直接返回 0**：
/// 被视口裁掉一半的行若仍以非零 alpha 露出，切口就是一条硬边；先在
/// 视口外把 alpha 收到 0，行完整进入视口后再从 0 平滑淡入，硬切自然消失。
double lyricsRowEdgeAlpha({
  required double top,
  required double bottom,
  required double viewHeight,
  required bool edgeFade,
}) {
  if (!edgeFade) return 1.0;
  if (viewHeight <= 0) return 1.0;
  // 只要还有一部分在视口外，就整行暂隐（不露出被硬切的字形）。
  if (top < 0 || bottom > viewHeight) return 0.0;
  final aTop = lyricsEdgeFadeAt(top / viewHeight);
  final aBottom = lyricsEdgeFadeAt(bottom / viewHeight);
  return math.min(aTop, aBottom);
}
