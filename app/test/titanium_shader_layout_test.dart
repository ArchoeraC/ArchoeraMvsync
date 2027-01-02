// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 流沙着色器 uniform 布局与 Dart 常量一致性测试。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/widgets/player/background/titanium_shader.dart';

const Map<String, int> _typeFloats = {
  'float': 1,
  'vec2': 2,
  'vec3': 3,
  'vec4': 4,
  'mat2': 4,
  'mat3': 9,
  'mat4': 16,
};

void main() {
  test('the float uniform offsets in titanium.frag match TitaniumUniforms', () {
    final src = File('shaders/titanium.frag').readAsStringSync();
    final re = RegExp(r'uniform\s+(\w+)\s+(\w+)\s*(?:\[(\d+)\])?\s*;');

    final floatOffsets = <String, int>{};
    var fOff = 0;
    for (final line in src.split('\n')) {
      final m = re.firstMatch(line);
      if (m == null) continue;
      final type = m.group(1)!;
      final name = m.group(2)!;
      expect(type, isNot('sampler2D'), reason: 'the quicksand shader must not sample textures');
      final count = int.tryParse(m.group(3) ?? '1') ?? 1;
      floatOffsets[name] = fOff;
      fOff += count * (_typeFloats[type] ?? 1);
    }

    expect(floatOffsets['uSize'], TitaniumUniforms.size);
    expect(floatOffsets['uAspect'], TitaniumUniforms.aspect);
    expect(floatOffsets['uColorTime'], TitaniumUniforms.colorTime);
    expect(floatOffsets['uFlowTime'], TitaniumUniforms.flowTime);
    expect(floatOffsets['uFlowSpeed'], TitaniumUniforms.flowSpeed);
    expect(floatOffsets['uColor0'], TitaniumUniforms.color0);
    expect(floatOffsets['uColor1'], TitaniumUniforms.color1);
    expect(floatOffsets['uColor2'], TitaniumUniforms.color2);
    expect(floatOffsets['uColor3'], TitaniumUniforms.color3);
    expect(floatOffsets['uSeed'], TitaniumUniforms.seed);
    expect(floatOffsets['uCrestMotion'], TitaniumUniforms.crestMotion);
    expect(floatOffsets['uGrainOffset'], TitaniumUniforms.grainOffset);
    expect(floatOffsets['uMetal'], TitaniumUniforms.metal);
    expect(floatOffsets['uLyricScrim'], TitaniumUniforms.lyricScrim);
    expect(floatOffsets['uLowFreq'], TitaniumUniforms.lowFreq);
    expect(
      floatOffsets['uEnableDithering'],
      TitaniumUniforms.enableDithering,
    );
    expect(fOff, TitaniumUniforms.count);

    // 着色器必须是全程序化片元路径（无纹理采样）。
    expect(src.contains('FlutterFragCoord'), isTrue);
    expect(src.contains('texture('), isFalse);
  });
}
