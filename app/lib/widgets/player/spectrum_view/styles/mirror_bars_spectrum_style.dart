// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `mirrorBars`：居中镜像条形，从水平中线向上下对称伸展。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'bars_spectrum_style.dart';
import 'spectrum_paint_helpers.dart';
import 'spectrum_style.dart';

class MirrorBarsSpectrumStyle extends SpectrumStyleRenderer {
  const MirrorBarsSpectrumStyle();

  @override
  String get id => 'mirrorBars';

  @override
  void paint(Canvas canvas, Size size, SpectrumPaintContext c) {
    final usableLen = c.usableLen;
    final slotWidth = c.barWidth + BarsSpectrumStyle.barGap;
    final numBars = (size.width / slotWidth).floor();
    if (numBars <= 0) return;
    final midY = size.height / 2;
    final path = Path();
    for (var i = 0; i < numBars; i++) {
      final startBin = (i * usableLen / numBars).floor();
      final endBin = ((i + 1) * usableLen / numBars).floor();
      final lo = math.max(0, startBin - 1);
      final hi = math.min(usableLen, math.max(endBin, startBin + 1) + 1);
      var sum = 0.0;
      for (var j = lo; j < hi; j++) {
        sum += c.stereo[j];
      }
      final v = (sum / (hi - lo)).clamp(0.0, 1.0);
      final half = v * midY;
      if (half <= 0.25) continue;
      final x = i * slotWidth;
      path.addRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, midY - half, c.barWidth, half * 2),
          Radius.circular(c.radius),
        ),
      );
    }
    if (path.getBounds().isEmpty) return;
    canvas.drawPath(path, Paint()..shader = spectrumFadeShader(size, c.color));
  }
}
