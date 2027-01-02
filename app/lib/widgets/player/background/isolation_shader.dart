// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 「Isolation / 四色流动渐变」片元着色器加载与 uniform 布局。
library;

import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../../../services/log/log.dart';

const String kIsolationShaderAsset = 'shaders/isolation.frag';

final bool kEnableIsolationShader =
    Platform.environment['ARCHOERA_ISOLATION_SHADER'] != '0';

class IsolationUniforms {
  const IsolationUniforms._();

  static const int size = 0; // vec2 → 0,1
  static const int time = 2;
  static const int color0 = 3; // vec3 → 3..5
  static const int color1 = 6;
  static const int color2 = 9;
  static const int color3 = 12;
  static const int random = 15; // vec3 → 15..17
  static const int flowParams = 18; // vec4 → 18..21
  static const int angleJitter = 22;
  static const int enableLightWave = 23;
  static const int enableDithering = 24;
  static const int count = 25;
}

class IsolationShaderLoader {
  IsolationShaderLoader._();

  static ui.FragmentProgram? _program;
  static bool _tried = false;

  static bool get available => _program != null;

  static Future<ui.FragmentProgram?> load() async {
    if (_tried) return _program;
    _tried = true;
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      _program = null;
      return null;
    }
    try {
      _program = await ui.FragmentProgram.fromAsset(kIsolationShaderAsset);
    } catch (e) {
      Log.w('isolation', 'GLSL shader unavailable, falling back to theme gradient: $e');
      _program = null;
    }
    return _program;
  }

  @visibleForTesting
  static void reset() {
    _tried = false;
    _program = null;
  }
}
