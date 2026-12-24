// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `coverGradient`：封面 4 色 OkLab 多色渐变（复用 Isolation 着色器的静态构图）。
library;

import 'package:material_ui/material_ui.dart';

import '../isolation_background.dart';
import '../player_background_style.dart';

class CoverGradientBackgroundStyle extends PlayerBackgroundStyle {
  const CoverGradientBackgroundStyle();

  @override
  String get id => 'coverGradient';

  @override
  bool get needsPreview => true;

  @override
  Widget build(BuildContext context, PlayerBackgroundContext c) {
    if (!c.hasCover) return c.gradient;
    return Stack(
      fit: StackFit.expand,
      children: [
        c.gradient,
        IsolationBackground(
          cover: c.cover,
          playing: c.playing,
          animate: true,
          flowSpeed: 0,
          renderScale: 0.5,
          fps: 24,
          freezeOnPause: true,
          dithering: true,
          paletteAlgorithm: c.paletteAlgorithm,
          onReady: c.onReady,
        ),
      ],
    );
  }
}
