// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `hybrid`：模糊封面铺底 + 半透明流体/流沙/水纹叠加。
library;

import 'package:material_ui/material_ui.dart';

import '../blurred_cover.dart';
import '../fluid_background.dart';
import '../isolation_background.dart';
import '../palette_fluid_background.dart';
import '../palette_fluid_shader.dart' show kPaletteFluidRendererIds;
import '../player_background_style.dart';
import '../ripple_background.dart';
import '../titanium_background.dart';

class HybridBackgroundStyle extends PlayerBackgroundStyle {
  const HybridBackgroundStyle();

  @override
  String get id => 'hybrid';

  @override
  bool get needsPreview => true;

  @override
  Widget build(BuildContext context, PlayerBackgroundContext c) {
    if (!c.hasCover) return c.gradient;
    final f = c.fluid;
    final t = c.titanium;
    final Widget effect;
    switch (c.hybridEffect) {
      case 'fluid':
        if (f.renderer == 'isolation') {
          effect = IsolationBackground(
            cover: c.cover,
            playing: c.playing,
            animate: f.animate,
            flowSpeed: f.flowSpeed,
            renderScale: f.renderScale,
            fps: f.fps,
            freezeOnPause: f.freezeOnPause,
            paletteAlgorithm: f.paletteAlgorithm,
            onReady: c.onReady,
          );
        } else if (kPaletteFluidRendererIds.contains(f.renderer)) {
          effect = PaletteFluidBackground(
            renderer: f.renderer,
            cover: c.cover,
            playing: c.playing,
            animate: f.animate,
            flowSpeed: f.flowSpeed,
            renderScale: f.renderScale,
            fps: f.fps,
            freezeOnPause: f.freezeOnPause,
            paletteAlgorithm: f.paletteAlgorithm,
            onReady: c.onReady,
          );
        } else {
          effect = FluidBackground(
            cover: c.cover,
            playing: c.playing,
            animate: f.animate,
            flowSpeed: f.flowSpeed,
            renderScale: f.renderScale,
            fps: f.fps,
            freezeOnPause: f.freezeOnPause,
            beat: f.beat,
            onReady: c.onReady,
          );
        }
      case 'ripple':
        effect = RippleBackground(
          cover: c.cover,
          playing: c.playing,
          speed: c.ripple.speed,
          animate: c.ripple.animate,
          useShader: c.ripple.useShader,
          renderScale: c.ripple.renderScale,
          damageClippedDynamic: c.ripple.damageClippedDynamic,
          fallbackColor: Colors.transparent,
          onReady: c.onReady,
        );
      default:
        effect = TitaniumBackground(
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
        );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        BlurredCover(
          cover: c.cover!,
          dim: c.blurDim,
          blurRadius: c.blurRadius,
          saturation: c.blurSaturation,
        ),
        Opacity(opacity: c.hybridOpacity, child: effect),
      ],
    );
  }
}
