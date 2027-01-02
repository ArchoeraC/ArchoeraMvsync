// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 调色板流体着色器（Twist / Aurora / Metaball / Marbling）uniform 布局一致性测试。
///
/// 四个着色器共用同一套 uniform 契约；`FragmentShader.setFloat` 的索引依赖 GLSL
/// 声明顺序，本测试逐个解析源码，校验 [PaletteFluidUniforms] 未漂移。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/prefs_player.dart';
import 'package:archoera_mvsync/widgets/player/background/palette_fluid_shader.dart';

const Map<String, int> _typeFloats = {
  'float': 1,
  'vec2': 2,
  'vec3': 3,
  'vec4': 4,
};

void main() {
  for (final entry in kPaletteFluidShaderAssets.entries) {
    test('${entry.value} float uniform offsets match PaletteFluidUniforms', () {
      final src = File(entry.value).readAsStringSync();
      final re = RegExp(r'uniform\s+(\w+)\s+(\w+)\s*;');
      final offsets = <String, int>{};
      var off = 0;
      for (final line in src.split('\n')) {
        final m = re.firstMatch(line);
        if (m == null) continue;
        offsets[m.group(2)!] = off;
        off += _typeFloats[m.group(1)!] ?? 1;
      }
      expect(offsets['uSize'], PaletteFluidUniforms.size);
      expect(offsets['uTime'], PaletteFluidUniforms.time);
      expect(offsets['uColor0'], PaletteFluidUniforms.color0);
      expect(offsets['uColor1'], PaletteFluidUniforms.color1);
      expect(offsets['uColor2'], PaletteFluidUniforms.color2);
      expect(offsets['uColor3'], PaletteFluidUniforms.color3);
      expect(offsets['uRandom'], PaletteFluidUniforms.random);
      expect(offsets['uFlowParams'], PaletteFluidUniforms.flowParams);
      expect(offsets['uDither'], PaletteFluidUniforms.dither);
      expect(off, PaletteFluidUniforms.count);
    });
  }

  test('renderer ids match the shader asset table', () {
    expect(kPaletteFluidShaderAssets.keys.toSet(), kPaletteFluidRendererIds);
  });

  test('prefs whitelist covers every palette renderer', () {
    expect(playerBgFluidRenderers, containsAll(kPaletteFluidRendererIds));
  });
}
