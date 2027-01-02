// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 「流体」调色板类渲染器的片元着色器加载与共享 uniform 布局。
///
/// Twist 涡旋 / Aurora 极光带 / Metaball 液态球 / Marbling 墨流四者使用**完全
/// 相同的 uniform 契约**（见 [PaletteFluidUniforms] 与各 `shaders/fluid_*.frag`
/// 的声明顺序），差异只在片元算法；因此 Dart 侧只有一份着色器绑定逻辑。
///
/// 程序按需加载并缓存；任一渲染器加载失败返回 null，调用方回退主题渐变
/// （与 `IsolationBackground` 一致，不崩不空）。
library;

import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../../../services/log/log.dart';

/// 调色板流体渲染器 id 集合（与偏好白名单 `playerBgFluidRenderers` 同步）。
const Set<String> kPaletteFluidRendererIds = {
  'twist',
  'aurora',
  'metaball',
  'marbling',
};

/// 渲染器 id → 着色器资产路径（须登记到 `pubspec.yaml` 的 `flutter: shaders:`）。
const Map<String, String> kPaletteFluidShaderAssets = {
  'twist': 'shaders/fluid_twist.frag',
  'aurora': 'shaders/fluid_aurora.frag',
  'metaball': 'shaders/fluid_metaball.frag',
  'marbling': 'shaders/fluid_marbling.frag',
};

/// 是否启用 GPU 着色器路径。
///
/// **默认开启**；设环境变量 `ARCHOERA_PALETTE_FLUID_SHADER=0` 可在不改代码、
/// 不重编译的情况下回退主题渐变做 A/B（着色器加载失败/测试环境同样回退）。
final bool kEnablePaletteFluidShader =
    Platform.environment['ARCHOERA_PALETTE_FLUID_SHADER'] != '0';

/// 浮点 uniform 的展平索引布局（顺序须与四个 `fluid_*.frag` 声明一致）。
///
/// `FragmentShader.setFloat` 的索引 = 全部非 sampler uniform 按声明顺序展平的
/// 位置。修改任一着色器的 uniform 必须同步此处，
/// `test/palette_fluid_shader_layout_test.dart` 会逐文件校验。
class PaletteFluidUniforms {
  const PaletteFluidUniforms._();

  static const int size = 0; // vec2 uSize → 0,1
  static const int time = 2; // uTime
  static const int color0 = 3; // vec3 → 3..5
  static const int color1 = 6;
  static const int color2 = 9;
  static const int color3 = 12;
  static const int random = 15; // vec3 → 15..17
  static const int flowParams = 18; // vec4 → 18..21
  static const int dither = 22; // uDither
  static const int count = 23;
}

/// 分渲染器的着色器程序加载器：成功缓存，失败返回 null（调用方回退）。
class PaletteFluidShaderLoader {
  PaletteFluidShaderLoader._();

  static final Map<String, ui.FragmentProgram?> _programs = {};
  static final Set<String> _tried = {};

  /// 指定渲染器的程序是否已加载可用。
  static bool available(String renderer) => _programs[renderer] != null;

  /// 加载指定渲染器（幂等）。未知 id / 测试环境 / 加载失败返回 null。
  static Future<ui.FragmentProgram?> load(String renderer) async {
    if (!kPaletteFluidRendererIds.contains(renderer)) return null;
    if (_tried.contains(renderer)) return _programs[renderer];
    _tried.add(renderer);
    // flutter test 的软件渲染不保证 runtime effect 被光栅化（会得到空白帧），
    // 故测试环境直接走回退，保证 widget 测试确定；真机/打包走 GPU 主路径。
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      _programs[renderer] = null;
      return null;
    }
    final asset = kPaletteFluidShaderAssets[renderer];
    if (asset == null) return null;
    try {
      _programs[renderer] = await ui.FragmentProgram.fromAsset(asset);
    } catch (e) {
      Log.w(
        'fluid',
        'GLSL shader "$renderer" unavailable, falling back to theme gradient: $e',
      );
      _programs[renderer] = null;
    }
    return _programs[renderer];
  }

  /// 测试用：重置缓存。
  @visibleForTesting
  static void reset() {
    _programs.clear();
    _tried.clear();
  }
}
