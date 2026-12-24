// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `ring`：环形频谱，围绕画布中心作径向柱状分布。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'spectrum_style.dart';

class RingSpectrumStyle extends SpectrumStyleRenderer {
  const RingSpectrumStyle();

  @override
  String get id => 'ring';

  @override
  void paint(Canvas canvas, Size size, SpectrumPaintContext c) {
    final usableLen = c.usableLen;
    if (usableLen <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final minSide = math.min(size.width, size.height);
    final inner = minSide * 0.22;
    final maxLen = minSide * 0.26;
    final bars = math.max(24, (usableLen / 2).round());
    final paint = Paint()
      ..color = c.color
      ..strokeWidth = math.max(1.5, math.min(c.barWidth, 8.0))
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < bars; i++) {
      final t = i / (bars - 1);
      final bin = ((t * (usableLen - 1))).round();
      final v = c.stereo[bin].clamp(0.0, 1.0);
      final angle = -math.pi / 2 + t * math.pi * 2;
      final dir = Offset(math.cos(angle), math.sin(angle));
      final p0 = center + dir * inner;
      final p1 = center + dir * (inner + maxLen * v);
      canvas.drawLine(p0, p1, paint);
    }
  }
}
