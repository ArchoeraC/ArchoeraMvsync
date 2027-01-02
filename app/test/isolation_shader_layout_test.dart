// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Isolation 着色器 uniform 布局一致性测试。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/widgets/player/background/isolation_shader.dart';

const Map<String, int> _typeFloats = {
  'float': 1,
  'vec2': 2,
  'vec3': 3,
  'vec4': 4,
};

void main() {
  test('isolation.frag float uniform offsets match IsolationUniforms', () {
    final src = File('shaders/isolation.frag').readAsStringSync();
    final re = RegExp(r'uniform\s+(\w+)\s+(\w+)\s*;');
    final offsets = <String, int>{};
    var off = 0;
    for (final line in src.split('\n')) {
      final m = re.firstMatch(line);
      if (m == null) continue;
      offsets[m.group(2)!] = off;
      off += _typeFloats[m.group(1)!] ?? 1;
    }
    expect(offsets['uSize'], IsolationUniforms.size);
    expect(offsets['uTime'], IsolationUniforms.time);
    expect(offsets['uColor0'], IsolationUniforms.color0);
    expect(offsets['uColor1'], IsolationUniforms.color1);
    expect(offsets['uColor2'], IsolationUniforms.color2);
    expect(offsets['uColor3'], IsolationUniforms.color3);
    expect(offsets['uRandom'], IsolationUniforms.random);
    expect(offsets['uFlowParams'], IsolationUniforms.flowParams);
    expect(offsets['uAngleJitter'], IsolationUniforms.angleJitter);
    expect(offsets['uEnableLightWave'], IsolationUniforms.enableLightWave);
    expect(offsets['uEnableDithering'], IsolationUniforms.enableDithering);
    expect(off, IsolationUniforms.count);
  });
}
