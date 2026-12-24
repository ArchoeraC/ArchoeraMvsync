// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `bars`：经典条形（双声道镜像、底部对齐、圆角柱）。
library;

import 'package:material_ui/material_ui.dart';

import 'spectrum_paint_helpers.dart';
import 'spectrum_style.dart';

class BarsSpectrumStyle extends SpectrumStyleRenderer {
  const BarsSpectrumStyle();

  /// 相邻 bar 的间隙（px，与旧实现一致）。
  static const int barGap = spectrumBarGap;

  @override
  String get id => 'bars';

  @override
  void paint(Canvas canvas, Size size, SpectrumPaintContext c) =>
      paintBottomBars(canvas, size, c);
}
