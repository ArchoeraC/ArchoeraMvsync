// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `titanium`：流沙背景（[TitaniumBackground]，对齐上游 AMLL TitaniumRenderer）。
library;

import 'package:material_ui/material_ui.dart';

import '../titanium_background.dart';
import '../player_background_style.dart';

class TitaniumBackgroundStyle extends PlayerBackgroundStyle {
  const TitaniumBackgroundStyle();

  @override
  String get id => 'titanium';

  @override
  bool get needsPreview => true;

  @override
  Widget build(BuildContext context, PlayerBackgroundContext c) {
    if (!c.hasCover) return c.gradient;
    final t = c.titanium;
    return Stack(
      fit: StackFit.expand,
      children: [
        c.gradient,
        TitaniumBackground(
          cover: c.cover,
          playing: c.playing,
          animate: t.animate,
          flowSpeed: t.flowSpeed,
          renderScale: t.renderScale,
          fps: t.fps,
          freezeOnPause: t.freezeOnPause,
          beat: t.beat,
          hasLyric: c.hasLyric,
          grain: t.grain,
          sparkle: t.sparkle,
          sheen: t.sheen,
          metalness: t.metalness,
          crestShiftMs: t.crestShiftMs,
          dithering: t.dithering,
          paletteAlgorithm: t.paletteAlgorithm,
          onReady: c.onReady,
        ),
      ],
    );
  }
}
