// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 激活行逐字绘制——两个墙体引擎共用。
///
/// 负责「已唱 / 未唱 / 正在扫亮」三态与羽化扫亮遮罩；每个字/词的位移与
/// 缩放由调用方通过 [LyricsWordTransform] 提供（AMLL 有长音强调，墙只有
/// 基础上浮）。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import 'lyrics_fragment_render.dart';

/// 单个字/词的当帧变换（相对其自身中心，逻辑像素）。
typedef LyricsWordTransform =
    ({double dx, double dy, double scale}) Function(
      int index,
      int durationMs,
      int lineRelMs,
    );

/// 绘制一行逐字片段。
///
/// [featherPx] 为扫亮羽化带宽度（像素）；[transform] 返回该字的位移/缩放。
void paintLyricsFragments(
  ui.Canvas canvas,
  LyricsFragmentRender fr, {
  required int lineStartMs,
  required int positionMs,
  required double featherPx,
  required LyricsWordTransform transform,
}) {
  for (var k = 0; k < fr.length; k++) {
    final box = fr.boxes[k];
    final dur = fr.durationMs[k];
    final lineRelMs = positionMs - lineStartMs;
    final t = lineRelMs - fr.startMs[k];
    final tf = transform(k, dur, lineRelMs);

    canvas.save();
    final cx = box.left + box.width / 2;
    final cy = box.top + box.height / 2;
    if (tf.dx != 0 || tf.dy != 0 || tf.scale != 1.0) {
      canvas.translate(cx + tf.dx, cy + tf.dy);
      canvas.scale(tf.scale);
      canvas.translate(-cx, -cy);
    }
    if (t >= dur) {
      canvas.drawParagraph(fr.lit[k], Offset(box.left, box.top));
    } else if (t <= 0) {
      canvas.drawParagraph(fr.dim[k], Offset(box.left, box.top));
    } else {
      canvas.drawParagraph(fr.dim[k], Offset(box.left, box.top));
      paintLyricsSweep(
        canvas,
        fr,
        k,
        box,
        t / dur,
        featherPx: featherPx,
      );
    }
    canvas.restore();
  }
}

/// 扫亮羽化：在未唱底上叠一层「已唱」，并用 x 方向线性渐变做 dstIn 遮罩。
void paintLyricsSweep(
  ui.Canvas canvas,
  LyricsFragmentRender fr,
  int index,
  FragBox box,
  double progress, {
  required double featherPx,
}) {
  final lit = fr.lit[index];
  final rect = Rect.fromLTWH(
    box.left - 1,
    box.top - 1,
    box.width + 2,
    box.height + 2,
  );
  final width = math.max(1.0, box.width);
  final feather = featherPx.clamp(1.0, width * 2);
  final x0 = width * progress.clamp(0.0, 1.0);
  var a = ((x0 - feather / 2) / width).clamp(0.0, 1.0);
  var b = ((x0 + feather / 2) / width).clamp(0.0, 1.0);
  if (b <= a) b = math.min(1.0, a + 1e-3);
  final shader = ui.Gradient.linear(
    Offset(box.left, box.top),
    Offset(box.left + width, box.top),
    const [Color(0xFFFFFFFF), Color(0x00FFFFFF)],
    [a, b],
  );
  canvas.saveLayer(rect, Paint());
  canvas.drawParagraph(lit, Offset(box.left, box.top));
  canvas.drawRect(
    rect,
    Paint()
      ..blendMode = BlendMode.dstIn
      ..shader = shader,
  );
  canvas.restore();
}
