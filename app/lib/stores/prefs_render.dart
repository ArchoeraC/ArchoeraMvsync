// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'app_prefs.dart';

// ── 渲染 / 显卡加速域键（render. 前缀）─────────────────────────────
//
// 「性能 / 渲染」分类的可选开关（见 docs/runtime-resource-optimization.md）：
// 水纹渲染器（GPU 着色器 / CPU 网格）、动态层降分辨率、损伤区裁剪、歌词边缘
// 渐隐实现、全局渲染帧数上限。
const rippleShaderKey = 'render.rippleShader';
const rippleLowResKey = 'render.rippleLowRes';
const rippleDamageClipKey = 'render.rippleDamageClip';
const lyricsEdgeFadeKey = 'render.lyricsEdgeFade';
const renderFpsKey = 'render.fpsCap';

/// macOS 显卡选择键（三档，见 docs/player-render-optimization.md §3.5）。
///
/// Flutter 引擎在 macOS 上硬编码「优先集显」（`FlutterRenderer.mm` 的
/// `SelectMetalDevice()`，flutter#164569），Runner 的 `GPUSelection.m` 用
/// dyld interpose 改写 `MTLCopyAllDevices` / `MTLCreateSystemDefaultDevice`。
/// 该文件在**启动时**直接读 `prefs.json` 的同一个键，因此修改后必须重启应用
/// 才生效；Apple Silicon 只有一块统一内存 GPU，本项不产生行为差异。
const macosGPUKey = 'render.macos_gpu';

/// 旧布尔键（早期预览版写过）。仅用于迁移到 [macosGPUKey]。
const legacyMacosDiscreteGPUKey = 'render.macos_discrete_gpu';

/// `auto`：独显的 Metal 能力**不低于**集显时才用独显（否则保持集显）；
/// `discrete`：强制独显（可能降级，例如 Metal 3 集显 + Metal 2 独显）；
/// `integrated`：始终集显（省电）。
const String defaultMacosGPU = 'auto';
const Set<String> macosGPUValues = {'auto', 'discrete', 'integrated'};

/// 渲染帧数上限的可调范围（设置页滑块）。
const int kRenderFpsMin = 30;
const int kRenderFpsMax = 165;

/// 默认渲染帧数上限：60 FPS（设置页在该值及以下用主题色，以上转黄/红）。
const int kRenderFpsDefault = 60;

/// 水纹 GPU 着色器（默认开）。关闭则走 CPU 网格回退路径。
///
/// 环境变量 `ARCHOERA_RIPPLE_SHADER=0` 可全局强制回退（优先级高于本偏好，
/// 见 `ripple_shader.dart` 的 [kEnableRippleShader]），用于现场 A/B。
const bool defaultRippleShader = true;

/// 动态层降分辨率（默认关；**仅 CPU 网格回退路径生效**）。
///
/// 开启后 CPU 动态层以 [rippleLowResScale] 离屏绘制再放大（见
/// `RippleBackground.renderScale`）。
const bool defaultRippleLowRes = false;

/// 动态层降分辨率倍率（开启 [defaultRippleLowRes] 时使用）。
const double rippleLowResScale = 0.5;

/// 损伤区裁剪（默认关；**仅 CPU 网格回退路径生效**）。
///
/// 开启后只重绘活动涟漪波带（`RippleBackground.damageClippedDynamic`）。
const bool defaultRippleDamageClip = false;

/// 歌词区上下渐隐的实现（默认 `wall`；见 `docs/player-render-optimization.md`
/// §4.2d）。
///
/// - `wall`：逐行 alpha，零离屏层（最省 GPU；legacy 列表与两种歌词墙都支持，
///   部分越出视口的行直接隐藏，避免视口裁切处露出硬切字形）；
/// - `shader`：外层 `ShaderMask`，每帧一次歌词列面积的离屏层（最平滑）；
/// - `off`：不做渐隐。
const String defaultLyricsEdgeFade = 'wall';
const Set<String> lyricsEdgeFadeValues = {'wall', 'shader', 'off'};

/// 渲染 / 显卡加速域偏好。
extension RenderPrefs on AppPrefs {
  /// 水纹 GPU 着色器（默认开）。
  bool get rippleShaderEnabled =>
      data[rippleShaderKey] as bool? ?? defaultRippleShader;

  /// 动态层降分辨率（默认关；仅 CPU 回退生效）。
  bool get rippleLowRes =>
      data[rippleLowResKey] as bool? ?? defaultRippleLowRes;

  /// 损伤区裁剪（默认关；仅 CPU 回退生效）。
  bool get rippleDamageClip =>
      data[rippleDamageClipKey] as bool? ?? defaultRippleDamageClip;

  /// 歌词区上下渐隐实现（`wall` / `shader` / `off`；默认 `wall`）。
  String get lyricsEdgeFade {
    final v = data[lyricsEdgeFadeKey];
    if (v is String && lyricsEdgeFadeValues.contains(v)) return v;
    return defaultLyricsEdgeFade;
  }

  /// 渲染帧数上限（[kRenderFpsMin]~[kRenderFpsMax]，默认 60）。
  ///
  /// 只是**上限**：真正的出帧节奏还受显示器刷新率与节能档位限制
  /// （见 `frame_governor.dart`）。
  int get renderFps =>
      ((data[renderFpsKey] as num?)?.toInt() ?? kRenderFpsDefault).clamp(
        kRenderFpsMin,
        kRenderFpsMax,
      );

  /// 设置渲染帧数上限（越界值收敛到 [kRenderFpsMin]~[kRenderFpsMax]）。
  AppPrefs copyWithRenderFps(int fps) => AppPrefs(
    initialData: {
      ...data,
      renderFpsKey: fps.clamp(kRenderFpsMin, kRenderFpsMax),
    },
  );

  /// 设置歌词区上下渐隐实现（非法值回退默认）。
  AppPrefs copyWithLyricsEdgeFade(String value) => AppPrefs(
    initialData: {
      ...data,
      lyricsEdgeFadeKey: lyricsEdgeFadeValues.contains(value)
          ? value
          : defaultLyricsEdgeFade,
    },
  );

  /// macOS 显卡选择（`auto` / `discrete` / `integrated`，默认 `auto`）。
  ///
  /// 只影响**下一次启动**：引擎在 Flutter 初始化时就选定了 `MTLDevice`。
  /// 非法值回退默认；早期布尔键（`true`/`false`）按 `discrete`/`integrated` 迁移。
  String get macosGPU {
    final v = data[macosGPUKey];
    if (v is String && macosGPUValues.contains(v)) return v;
    final legacy = data[legacyMacosDiscreteGPUKey];
    if (legacy is bool) return legacy ? 'discrete' : 'integrated';
    return defaultMacosGPU;
  }

  /// 设置 macOS 显卡选择（非法值回退默认；重启后生效）。
  AppPrefs copyWithMacosGPU(String value) => AppPrefs(
    initialData: {
      ...data,
      macosGPUKey: macosGPUValues.contains(value) ? value : defaultMacosGPU,
    },
  );

  /// 设置水纹渲染器 / 动态层降分辨率 / 损伤区裁剪开关。
  AppPrefs copyWithRippleRender({
    bool? shader,
    bool? lowRes,
    bool? damageClip,
  }) => AppPrefs(
    initialData: {
      ...data,
      rippleShaderKey: ?shader,
      rippleLowResKey: ?lowRes,
      rippleDamageClipKey: ?damageClip,
    },
  );
}
