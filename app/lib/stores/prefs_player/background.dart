// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../prefs_player.dart';

extension PlayerBackgroundPrefs on AppPrefs {
  /// 封面切换动效样式（'scale' 缩放 / 'slide' 侧边滑动 / 'fade' 淡入淡出；
  /// 默认 scale）。对齐原版 settings.player.transitionStyle，全屏播放器
  /// 切歌时封面与歌曲信息的过渡动画。
  String get transitionStyle {
    final v = data[transitionStyleKey];
    if (transitionStyles.contains(v)) return v as String;
    return 'scale';
  }

  /// 播放页背景样式（'gradient' 渐变 / 'blur' 模糊封面 / 'solid' 纯色 /
  /// 'ripple' 水纹 / 'fluid' 流体 / 'titanium' 流沙；非法值回退默认
  /// 'gradient'）。
  String get playerBgType {
    final v = data[playerBgTypeKey];
    if (playerBgTypes.contains(v)) return v as String;
    return defaultPlayerBgType;
  }

  /// 水纹流动速度（1~6，默认 3）。
  double get playerBgRippleSpeed {
    final v = data[playerBgRippleSpeedKey] as num?;
    if (v == null) return defaultPlayerBgRippleSpeed;
    return v.toDouble().clamp(1.0, 6.0);
  }

  /// 流体流动速度（0.1~10，默认 4）。
  double get playerBgFlowSpeed {
    final v = data[playerBgFlowSpeedKey] as num?;
    if (v == null) return defaultPlayerBgFlowSpeed;
    return v.toDouble().clamp(0.1, 10.0);
  }

  /// 流体渲染比例（0.5~2，默认 0.5）。
  double get playerBgRenderScale {
    final v = data[playerBgRenderScaleKey] as num?;
    if (v == null) return defaultPlayerBgRenderScale;
    return v.toDouble().clamp(0.5, 2.0);
  }

  /// 流体帧率上限（24~120，默认 30）。
  int get playerBgFps {
    final v = data[playerBgFpsKey] as num?;
    if (v == null) return defaultPlayerBgFps;
    return v.round().clamp(24, 120);
  }

  /// 暂停时冻结流体流动（默认 false）。
  bool get playerBgFreezeOnPause =>
      data[playerBgFreezeOnPauseKey] as bool? ?? defaultPlayerBgFreezeOnPause;

  /// 低频节拍脉动（默认 false）。
  bool get playerBgBeat =>
      data[playerBgBeatKey] as bool? ?? defaultPlayerBgBeat;

  /// 流沙取色算法（'auto' / 'kmeans' / 'octtree'；非法值回退 'auto'）。
  String get playerBgTitaniumPaletteAlgorithm {
    final v = data[playerBgTitaniumPaletteAlgorithmKey];
    if (titaniumPaletteAlgorithms.contains(v)) return v as String;
    return defaultPlayerBgTitaniumPaletteAlgorithm;
  }

  /// 流沙细颗粒强度（0~1，默认 0.7）。
  double get playerBgTitaniumGrain {
    final v = data[playerBgTitaniumGrainKey] as num?;
    if (v == null) return defaultPlayerBgTitaniumGrain;
    return v.toDouble().clamp(0.0, 1.0);
  }

  /// 流沙闪粉强度（0~1，默认 0.75）。
  double get playerBgTitaniumSparkle {
    final v = data[playerBgTitaniumSparkleKey] as num?;
    if (v == null) return defaultPlayerBgTitaniumSparkle;
    return v.toDouble().clamp(0.0, 1.0);
  }

  /// 流沙金属高光强度（0~1，默认 0.5）。
  double get playerBgTitaniumSheen {
    final v = data[playerBgTitaniumSheenKey] as num?;
    if (v == null) return defaultPlayerBgTitaniumSheen;
    return v.toDouble().clamp(0.0, 1.0);
  }

  /// 流沙金属化程度（0~1，默认 0.35）。
  double get playerBgTitaniumMetalness {
    final v = data[playerBgTitaniumMetalnessKey] as num?;
    if (v == null) return defaultPlayerBgTitaniumMetalness;
    return v.toDouble().clamp(0.0, 1.0);
  }

  /// 流沙锋线迁移时长（300~6000ms，默认 2000）。
  int get playerBgTitaniumCrestShiftMs {
    final v = data[playerBgTitaniumCrestShiftMsKey] as num?;
    if (v == null) return defaultPlayerBgTitaniumCrestShiftMs;
    return v.round().clamp(300, 6000);
  }

  /// 流沙抖动开关（默认开）。
  bool get playerBgTitaniumDithering =>
      data[playerBgTitaniumDitheringKey] as bool? ??
      defaultPlayerBgTitaniumDithering;

  double get playerBgDim =>
      ((data[playerBgDimKey] as num?)?.toDouble() ?? defaultPlayerBgDim)
          .clamp(0.0, 0.9);

  double get playerBgBlurRadius =>
      ((data[playerBgBlurRadiusKey] as num?)?.toDouble() ??
              defaultPlayerBgBlurRadius)
          .clamp(0.0, 80.0);

  double get playerBgSaturation =>
      ((data[playerBgSaturationKey] as num?)?.toDouble() ??
              defaultPlayerBgSaturation)
          .clamp(0.0, 2.0);

  double get playerBgCoverToneContrast =>
      ((data[playerBgCoverToneContrastKey] as num?)?.toDouble() ??
              defaultPlayerBgCoverToneContrast)
          .clamp(0.0, 1.0);

  String get playerBgHybridEffect {
    final v = data[playerBgHybridEffectKey];
    return v is String && playerBgHybridEffects.contains(v)
        ? v
        : defaultPlayerBgHybridEffect;
  }

  double get playerBgHybridOpacity =>
      ((data[playerBgHybridOpacityKey] as num?)?.toDouble() ??
              defaultPlayerBgHybridOpacity)
          .clamp(0.1, 1.0);

  int get playerBgFadeMs =>
      ((data[playerBgFadeMsKey] as num?)?.toInt() ?? defaultPlayerBgFadeMs)
          .clamp(0, 1000);

  String get playerBgFadeCurve {
    final v = data[playerBgFadeCurveKey];
    return v is String && playerBgFadeCurves.contains(v)
        ? v
        : defaultPlayerBgFadeCurve;
  }

  String get playerBgFluidRenderer {
    final v = data[playerBgFluidRendererKey];
    return v is String && playerBgFluidRenderers.contains(v)
        ? v
        : defaultPlayerBgFluidRenderer;
  }

  String get playerScrimPreset {
    final v = data[playerScrimPresetKey];
    return v is String && playerScrimPresets.contains(v)
        ? v
        : defaultPlayerScrimPreset;
  }

  String get playerCoverStyle {
    final v = data[playerCoverStyleKey];
    return v is String && playerCoverStyles.contains(v)
        ? v
        : defaultPlayerCoverStyle;
  }

  /// 自适应画质（默认关）：开启后按帧时间自动调整水纹渲染分辨率。
  bool get adaptiveRenderQuality =>
      data[adaptiveRenderQualityKey] as bool? ?? defaultAdaptiveRenderQuality;

  /// 播放页封面布局（`default` 左右分栏 / `fullscreen` 全屏封面）。
  String get coverLayout {
    final v = data[coverLayoutKey];
    if (coverLayouts.contains(v)) return v as String;
    return defaultCoverLayout;
  }

  /// 封面/歌词宽度比例（0.3~0.6，默认 0.45）。
  double get coverLyricRatio {
    final v = data[coverLyricRatioKey] as num?;
    if (v == null) return defaultCoverLyricRatio;
    return v.toDouble().clamp(0.3, 0.6);
  }

  /// 无歌词时自动居中封面（默认开）。
  bool get autoCenterCover =>
      data[autoCenterCoverKey] as bool? ?? defaultAutoCenterCover;

  /// 歌词颜色跟随封面主色（默认关）。
  bool get followCoverColor =>
      data[followCoverColorKey] as bool? ?? defaultFollowCoverColor;

  /// 设置封面切换动效样式（非法值不写入，getter 回退默认 scale）。
  AppPrefs copyWithTransitionStyle(String value) => AppPrefs(
    initialData: {
      ...data,
      if (transitionStyles.contains(value)) transitionStyleKey: value,
    },
  );

  /// 设置播放页背景样式 / 水纹速度（非法样式不写入，getter 回退默认）。
  ///
  /// 流体参数同段写入：流速 0.1~10、渲染比例 0.5~2、帧率 24~120、
  /// 暂停冻结 / 节拍脉动开关。
  AppPrefs copyWithPlayerBackground({
    String? type,
    double? rippleSpeed,
    double? flowSpeed,
    double? renderScale,
    int? fps,
    bool? freezeOnPause,
    bool? beat,
    String? titaniumPaletteAlgorithm,
    double? titaniumGrain,
    double? titaniumSparkle,
    double? titaniumSheen,
    double? titaniumMetalness,
    int? titaniumCrestShiftMs,
    bool? titaniumDithering,
    double? dim,
    double? blurRadius,
    double? saturation,
    double? coverToneContrast,
    String? hybridEffect,
    double? hybridOpacity,
    int? fadeMs,
    String? fadeCurve,
    String? fluidRenderer,
    String? scrimPreset,
    String? coverStyle,
  }) => AppPrefs(
    initialData: {
      ...data,
      if (playerBgTypes.contains(type)) playerBgTypeKey: type,
      playerBgRippleSpeedKey: ?rippleSpeed?.clamp(1.0, 6.0),
      playerBgFlowSpeedKey: ?flowSpeed?.clamp(0.1, 10.0),
      playerBgRenderScaleKey: ?renderScale?.clamp(0.5, 2.0),
      playerBgFpsKey: ?fps?.clamp(24, 120),
      playerBgFreezeOnPauseKey: ?freezeOnPause,
      playerBgBeatKey: ?beat,
      if (titaniumPaletteAlgorithms.contains(titaniumPaletteAlgorithm))
        playerBgTitaniumPaletteAlgorithmKey: titaniumPaletteAlgorithm,
      playerBgTitaniumGrainKey: ?titaniumGrain?.clamp(0.0, 1.0),
      playerBgTitaniumSparkleKey: ?titaniumSparkle?.clamp(0.0, 1.0),
      playerBgTitaniumSheenKey: ?titaniumSheen?.clamp(0.0, 1.0),
      playerBgTitaniumMetalnessKey: ?titaniumMetalness?.clamp(0.0, 1.0),
      playerBgTitaniumCrestShiftMsKey: ?titaniumCrestShiftMs?.clamp(300, 6000),
      playerBgTitaniumDitheringKey: ?titaniumDithering,
      playerBgDimKey: ?dim?.clamp(0.0, 0.9),
      playerBgBlurRadiusKey: ?blurRadius?.clamp(0.0, 80.0),
      playerBgSaturationKey: ?saturation?.clamp(0.0, 2.0),
      playerBgCoverToneContrastKey: ?coverToneContrast?.clamp(0.0, 1.0),
      if (playerBgHybridEffects.contains(hybridEffect))
        playerBgHybridEffectKey: hybridEffect,
      playerBgHybridOpacityKey: ?hybridOpacity?.clamp(0.1, 1.0),
      playerBgFadeMsKey: ?fadeMs?.clamp(0, 1000),
      if (playerBgFadeCurves.contains(fadeCurve))
        playerBgFadeCurveKey: fadeCurve,
      if (playerBgFluidRenderers.contains(fluidRenderer))
        playerBgFluidRendererKey: fluidRenderer,
      if (playerScrimPresets.contains(scrimPreset))
        playerScrimPresetKey: scrimPreset,
      if (playerCoverStyles.contains(coverStyle))
        playerCoverStyleKey: coverStyle,
    },
  );

  /// 设置自适应画质开关（默认关）。
  AppPrefs copyWithAdaptiveRenderQuality(bool value) =>
      AppPrefs(initialData: {...data, adaptiveRenderQualityKey: value});

  /// 设置播放页封面布局（布局 / 占比 / 自动居中 / 跟随封面色）。
  AppPrefs copyWithCoverLayout({
    String? layout,
    double? ratio,
    bool? autoCenter,
    bool? followCoverColor,
  }) => AppPrefs(
    initialData: {
      ...data,
      if (coverLayouts.contains(layout)) coverLayoutKey: layout,
      coverLyricRatioKey: ?ratio?.clamp(0.3, 0.6),
      autoCenterCoverKey: ?autoCenter,
      followCoverColorKey: ?followCoverColor,
    },
  );
}
