// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 外观预设 / 主题包：把外观相关偏好组合保存、应用与导入导出。
library;

import 'app_prefs.dart';

/// 预设会捕获的外观相关键（不包含播放/音频/系统等无关偏好）。
const Set<String> appearancePresetKeys = {
  'appearance.themeSource',
  'appearance.themeMode',
  'appearance.globalTint',
  'appearance.appearanceStyle',
  'appearance.backgroundImage',
  'appearance.backgroundBlur',
  'appearance.backgroundDim',
  'appearance.backgroundScale',
  'appearance.routeTransition',
  'appearance.sidebarNavStyle',
  'appearance.floatingPlayerBar',
  'appearance.windowDecor',
  'appearance.coverRadius',
  'appearance.oledBlack',
  'appearance.highContrast',
  'appearance.windowMaterial',
  'appearance.uiDensity',
  'appearance.uiRadiusScale',
  'player.bgType',
  'player.bgRippleSpeed',
  'player.bgFlowSpeed',
  'player.bgRenderScale',
  'player.bgFps',
  'player.bgFreezeOnPause',
  'player.bgBeat',
  'player.bgTitaniumPaletteAlgorithm',
  'player.bgTitaniumGrain',
  'player.bgTitaniumSparkle',
  'player.bgTitaniumSheen',
  'player.bgTitaniumMetalness',
  'player.bgTitaniumCrestShiftMs',
  'player.bgTitaniumDithering',
  'player.bgDim',
  'player.bgBlurRadius',
  'player.bgSaturation',
  'player.bgCoverToneContrast',
  'player.bgHybridEffect',
  'player.bgHybridOpacity',
  'player.bgFadeMs',
  'player.bgFadeCurve',
  'player.bgFluidRenderer',
  'player.scrimPreset',
  'player.coverStyle',
  'player.coverLayout',
  'player.coverLyricRatio',
  'player.autoCenterCover',
  'player.followCoverColor',
  'player.transitionStyle',
  'player.spectrumStyle',
  'player.spectrumBarWidth',
  'player.spectrumReverse',
  'player.spectrumPeakHold',
  'player.enableSpectrum',
  'lyrics.typography',
  'lyrics.fontSize',
  'lyrics.fontWeight',
  'lyrics.followAccent',
  'lyrics.adaptiveFontSize',
};

/// 捕获当前外观偏好快照。
Map<String, dynamic> snapshotAppearance(AppPrefs prefs) => {
  for (final key in appearancePresetKeys)
    if (prefs.data.containsKey(key)) key: prefs.data[key],
};

/// 应用预设（仅允许外观键，避免导入的 JSON 污染其它偏好）。
Map<String, dynamic> applyAppearancePresetToData(
  Map<String, dynamic> data,
  Map<String, dynamic> preset,
) {
  final next = Map<String, dynamic>.of(data);
  for (final entry in preset.entries) {
    if (appearancePresetKeys.contains(entry.key)) {
      next[entry.key] = entry.value;
    }
  }
  return next;
}

/// 内置预设描述。
class BuiltinAppearancePreset {
  const BuiltinAppearancePreset(this.id, this.data);

  final String id;
  final Map<String, Object?> data;
}

const List<BuiltinAppearancePreset> builtinAppearancePresets = [
  BuiltinAppearancePreset('default', {}),
  BuiltinAppearancePreset('minimal', {
    'appearance.oledBlack': true,
    'appearance.highContrast': false,
    'appearance.uiDensity': 'compact',
    'appearance.uiRadiusScale': 0.7,
    'appearance.globalTint': false,
    'player.bgType': 'solid',
    'player.scrimPreset': 'none',
    'player.coverStyle': 'normal',
    'player.transitionStyle': 'fade',
    'player.spectrumStyle': 'wave',
    'lyrics.typography': 'compact',
  }),
  BuiltinAppearancePreset('immersive', {
    'appearance.oledBlack': false,
    'appearance.highContrast': false,
    'appearance.globalTint': true,
    'appearance.uiRadiusScale': 1.0,
    'player.bgType': 'titanium',
    'player.scrimPreset': 'subtle',
    'player.coverStyle': 'vinyl',
    'player.transitionStyle': 'zoom',
    'player.spectrumStyle': 'wave',
    'lyrics.typography': 'relaxed',
  }),
  BuiltinAppearancePreset('vinyl', {
    'appearance.globalTint': false,
    'appearance.uiRadiusScale': 1.1,
    'player.bgType': 'coverTone',
    'player.bgCoverToneContrast': 0.35,
    'player.scrimPreset': 'auto',
    'player.coverStyle': 'vinyl',
    'player.transitionStyle': 'fade',
    'player.spectrumStyle': 'mirrorBars',
    'lyrics.typography': 'centered',
  }),
  BuiltinAppearancePreset('highContrast', {
    'appearance.oledBlack': true,
    'appearance.highContrast': true,
    'appearance.uiDensity': 'comfortable',
    'appearance.uiRadiusScale': 0.8,
    'player.bgType': 'solid',
    'player.scrimPreset': 'strong',
    'player.transitionStyle': 'fade',
    'player.spectrumStyle': 'bars',
  }),
];
