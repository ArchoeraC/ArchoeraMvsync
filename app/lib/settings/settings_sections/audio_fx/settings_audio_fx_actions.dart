// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

// ── 音频效果：草稿更新 / 落盘下发 / 标签 ──────────────────────────────

extension _AudioEffectsActions on _AudioEffectsSectionState {
  /// 改份数时同步收敛错开草稿，避免滑块值越界（份数↑ → 可用错开↓）。
  void _setDraftChorusVoices(int voices) {
    final maxStep = chorusMaxStepMsFor(voices);
    _rebuild(() {
      _draftChorusVoices = voices;
      final step = _draftChorusStep ?? ref.read(appPrefsProvider).chorusStepMs;
      if (step > maxStep) _draftChorusStep = maxStep;
    });
  }

  /// 参数化段：拖动中只更新草稿（顺滑），松手落盘并下发。
  void _draftPeqBand(int index, ParametricBand band) {
    final bands = [..._peqBands]..[index] = band;
    _rebuild(() => _draftPeqBands = bands);
  }

  /// 参数化段：落盘并下发。
  void _commitPeqBand(int index, ParametricBand band) {
    final bands = [..._peqBands]..[index] = band;
    _rebuild(() => _draftPeqBands = bands);
    ref.read(appPrefsProvider.notifier).setPeq(bands: bands);
    _apply();
  }

  void _addPeqBand() {
    if (_peqBands.length >= peqMaxBands) return;
    final bands = [..._peqBands, const ParametricBand()];
    _rebuild(() => _draftPeqBands = bands);
    ref.read(appPrefsProvider.notifier).setPeq(bands: bands);
    _apply();
  }

  void _removePeqBand(int index) {
    final bands = [..._peqBands]..removeAt(index);
    _rebuild(() => _draftPeqBands = bands);
    ref.read(appPrefsProvider.notifier).setPeq(bands: bands);
    _apply();
  }

  /// 把当前偏好下发到引擎（实时生效）。
  void _apply() {
    // ignore: discarded_futures
    ref.read(playbackProvider.notifier).applyAudioEffects();
  }

  String _peqKindLabel(AppLocalizations l10n, int kind) => switch (kind) {
    peqKindLowShelf => l10n.settingsPeqKindLowShelf,
    peqKindHighShelf => l10n.settingsPeqKindHighShelf,
    _ => l10n.settingsPeqKindPeak,
  };

  String _presetLabel(AppLocalizations l10n, String id) => switch (id) {
    'flat' => l10n.settingsEqPresetFlat,
    'pop' => l10n.settingsEqPresetPop,
    'rock' => l10n.settingsEqPresetRock,
    'jazz' => l10n.settingsEqPresetJazz,
    'classical' => l10n.settingsEqPresetClassical,
    'vocal' => l10n.settingsEqPresetVocal,
    'bass' => l10n.settingsEqPresetBass,
    _ => l10n.settingsEqPresetCustom,
  };

  /// 变调值标签（带正负号 + 本地化单位）。
  String _pitchLabel(AppLocalizations l10n) {
    final v = _pitch;
    final sign = v > 0 ? '+' : '';
    return '$sign${v.toStringAsFixed(1)} ${l10n.settingsPitchUnit}';
  }
}
