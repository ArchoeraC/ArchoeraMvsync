// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 「流沙」背景 GLSL 片元着色器加载与 uniform 布局（对齐上游 AMLL
/// `TitaniumRenderer`）。
///
/// 程序从 `shaders/titanium.frag` 加载；失败返回 null，调用方回退主题渐变。
/// 全程序化、无纹理采样，CPU 侧只负责封面取色与时间/随机状态推进。
library;

import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../../../services/log/log.dart';

/// 着色器资产路径（pubspec `flutter: shaders:`）。
const String kTitaniumShaderAsset = 'shaders/titanium.frag';

/// 是否启用 GPU 着色器流沙路径。
///
/// **默认开启**；设环境变量 `ARCHOERA_TITANIUM_SHADER=0` 可回退主题渐变。
final bool kEnableTitaniumShader =
    Platform.environment['ARCHOERA_TITANIUM_SHADER'] != '0';

/// 浮点 uniform 的展平索引布局（顺序须与 `shaders/titanium.frag` 声明一致）。
///
/// `FragmentShader.setFloat` 的索引 = 全部 uniform 按声明顺序展平的位置；
/// 本 shader 无 sampler。修改着色器 uniform 必须同步此处。
class TitaniumUniforms {
  const TitaniumUniforms._();

  static const int size = 0; // vec2 uSize → 0,1
  static const int aspect = 2; // uAspect
  static const int colorTime = 3; // uColorTime
  static const int flowTime = 4; // uFlowTime
  static const int flowSpeed = 5; // uFlowSpeed
  static const int color0 = 6; // vec3 → 6,7,8
  static const int color1 = 9; // vec3 → 9,10,11
  static const int color2 = 12; // vec3 → 12,13,14
  static const int color3 = 15; // vec3 → 15,16,17
  static const int seed = 18; // vec3 → 18,19,20
  static const int crestMotion = 21; // vec3 → 21,22,23
  static const int grainOffset = 24; // vec2 → 24,25
  static const int metal = 26; // vec4 → 26..29
  static const int lyricScrim = 30; // uLyricScrim
  static const int lowFreq = 31; // uLowFreq
  static const int enableDithering = 32; // uEnableDithering

  /// 全部浮点 uniform 槽数（最后一个索引 + 1）。
  static const int count = 33;
}

/// 着色器程序加载器：成功缓存，失败返回 null（调用方回退）。
class TitaniumShaderLoader {
  TitaniumShaderLoader._();

  static ui.FragmentProgram? _program;
  static bool _tried = false;

  /// 是否已加载到可用程序。
  static bool get available => _program != null;

  /// 加载（幂等）。失败打印一次并返回 null。
  static Future<ui.FragmentProgram?> load() async {
    if (_tried) return _program;
    _tried = true;
    // flutter test 的软件渲染不保证 runtime effect 被光栅化（会得到空白帧），
    // 故测试环境直接走回退，保证 widget 测试确定；真机/打包走 GPU 主路径。
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      _program = null;
      return null;
    }
    try {
      _program = await ui.FragmentProgram.fromAsset(kTitaniumShaderAsset);
    } catch (e) {
      Log.w('titanium', 'GLSL shader unavailable, falling back to theme gradient: $e');
      _program = null;
    }
    return _program;
  }

  /// 测试用：重置缓存。
  @visibleForTesting
  static void reset() {
    _tried = false;
    _program = null;
  }
}
