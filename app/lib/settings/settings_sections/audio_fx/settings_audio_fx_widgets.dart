// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

// ── 音频效果：滑块/参数化段组件与剩余小分组 ───────────────────────────

extension _AudioEffectsWidgets on _AudioEffectsSectionState {
  Widget _buildReverbSection(AppLocalizations l10n, AppPrefs prefs) {
    final notifier = ref.read(appPrefsProvider.notifier);
    final hasCustom = prefs.reverbIrPath.isNotEmpty ||
        prefs.reverbPreset == 'custom';
    final presetValue = prefs.reverbPreset == 'custom' && !hasCustom
        ? 'hall'
        : prefs.reverbPreset;
    return SettingSection(
      title: l10n.settingsSectionReverb,
      note: l10n.settingsSectionReverbDesc,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.soundLine,
          title: l10n.settingsReverbEnabled,
          subtitle: prefs.reverbEnabled
              ? l10n.settingsEqEnabledOn
              : l10n.settingsEqEnabledOff,
          value: prefs.reverbEnabled,
          onChanged: (v) {
            notifier.setReverb(enabled: v);
            _apply();
          },
        ),
        SettingTile(
          icon: EtaIcons.magic2Outline,
          title: l10n.settingsReverbPreset,
          subtitle: _reverbPresetLabel(l10n, presetValue),
          enabled: prefs.reverbEnabled,
          trailing: DropdownButton<String>(
            value: presetValue,
            underline: const SizedBox.shrink(),
            isDense: true,
            items: [
              for (final id in reverbBuiltinPresets)
                DropdownMenuItem(
                  value: id,
                  child: Text(_reverbPresetLabel(l10n, id)),
                ),
              if (hasCustom)
                DropdownMenuItem(
                  value: 'custom',
                  child: Text(_reverbPresetLabel(l10n, 'custom')),
                ),
            ],
            onChanged: prefs.reverbEnabled
                ? (v) {
                    if (v == null) return;
                    if (v == 'custom') return;
                    notifier.setReverb(preset: v);
                    _apply();
                  }
                : null,
          ),
        ),
        SettingTile(
          icon: EtaIcons.columnsOutline,
          title: l10n.settingsReverbQuality,
          subtitle: l10n.settingsReverbQualityDesc,
          enabled: prefs.reverbEnabled,
          trailing: DropdownButton<String>(
            value: prefs.reverbQuality,
            underline: const SizedBox.shrink(),
            isDense: true,
            items: [
              for (final id in reverbQualityIds)
                DropdownMenuItem(
                  value: id,
                  child: Text(_reverbQualityLabel(l10n, id)),
                ),
            ],
            onChanged: prefs.reverbEnabled
                ? (v) {
                    if (v == null) return;
                    notifier.setReverb(quality: v);
                    _apply();
                  }
                : null,
          ),
        ),
        _bandTile(
          l10n,
          enabled: prefs.reverbEnabled,
          label: l10n.settingsReverbWet,
          sub: '${(_reverbWet * 100).round()} %',
          value: _reverbWet,
          min: reverbWetMin,
          max: reverbWetMax,
          divisions: 100,
          onChanged: (v) => _rebuild(() => _draftReverbWet = v),
          onChangeEnd: (v) {
            _rebuild(() => _draftReverbWet = v);
            notifier.setReverb(wet: v);
            _apply();
          },
        ),
        _bandTile(
          l10n,
          enabled: prefs.reverbEnabled,
          label: l10n.settingsReverbPredelay,
          sub: '${_reverbPredelay.round()} ms',
          value: _reverbPredelay,
          min: reverbPredelayMinMs,
          max: reverbPredelayMaxMs,
          divisions: 40,
          onChanged: (v) => _rebuild(() => _draftReverbPredelay = v),
          onChangeEnd: (v) {
            _rebuild(() => _draftReverbPredelay = v);
            notifier.setReverb(predelayMs: v);
            _apply();
          },
        ),
        SettingTile(
          icon: EtaIcons.albumOutline,
          title: l10n.settingsReverbImport,
          subtitle: prefs.reverbIrPath.isEmpty
              ? l10n.settingsReverbImportHint
              : _reverbIrName(prefs.reverbIrPath),
          enabled: prefs.reverbEnabled,
          trailing: SButton(
            label: l10n.settingsReverbImportButton,
            variant: SButtonVariant.secondary,
            size: SButtonSize.small,
            onPressed: prefs.reverbEnabled ? _pickReverbIr : null,
          ),
        ),
        if (prefs.reverbEnabled && _reverbWarning)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  EtaIcons.alertOutline,
                  size: 16,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.settingsReverbWarning,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.35,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
        SettingTile(
          icon: EtaIcons.refresh,
          title: l10n.settingsReverbReset,
          subtitle: l10n.settingsReverbPresetHall,
          trailing: SButton(
            label: l10n.commonReset,
            variant: SButtonVariant.secondary,
            size: SButtonSize.small,
            onPressed: () {
              _rebuild(() {
                _draftReverbWet = null;
                _draftReverbPredelay = null;
              });
              notifier.setReverb(
                enabled: false,
                preset: 'hall',
                wet: reverbWetDefault,
                predelayMs: reverbPredelayDefaultMs,
                quality: reverbQualityDefault,
                irPath: '',
              );
              _apply();
            },
          ),
        ),
      ],
    );
  }

  Widget _buildChannelsSection(AppLocalizations l10n, AppPrefs prefs) {
    final notifier = ref.read(appPrefsProvider.notifier);
    return SettingSection(
      title: l10n.settingsSectionChannels,
      note: l10n.settingsSectionChannelsDesc,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.speakerOutline,
          title: l10n.settingsChannelMerge,
          subtitle: prefs.channelMergeEnabled
              ? l10n.settingsChannelMergeOn
              : l10n.settingsChannelMergeOff,
          value: prefs.channelMergeEnabled,
          onChanged: (v) {
            notifier.setChannelMerge(v);
            _apply();
          },
        ),
      ],
    );
  }

  Widget _buildChorusSection(AppLocalizations l10n, AppPrefs prefs) {
    final notifier = ref.read(appPrefsProvider.notifier);
    return SettingSection(
      title: l10n.settingsSectionChorus,
      note: l10n.settingsChorusNote,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.music2Outline,
          title: l10n.settingsChorusEnabled,
          subtitle: prefs.chorusEnabled
              ? l10n.settingsChorusEnabledDesc
              : l10n.settingsEqEnabledOff,
          value: prefs.chorusEnabled,
          onChanged: (v) {
            notifier.setChorus(enabled: v);
            _apply();
          },
        ),
        _bandTile(
          l10n,
          enabled: prefs.chorusEnabled,
          label: l10n.settingsChorusVoices,
          sub: l10n.settingsChorusSummary(
            voices: _chorusVoices,
            step: _chorusStep.round(),
            span: _chorusSpanMs,
          ),
          value: _chorusVoices.toDouble(),
          min: chorusVoicesMin.toDouble(),
          max: chorusVoicesMax.toDouble(),
          divisions: chorusVoicesMax - chorusVoicesMin,
          onChanged: (v) => _setDraftChorusVoices(v.round()),
          onChangeEnd: (v) {
            final voices = v.round();
            _setDraftChorusVoices(voices);
            notifier.setChorus(voices: voices);
            _apply();
          },
        ),
        _bandTile(
          l10n,
          enabled: prefs.chorusEnabled,
          label: l10n.settingsChorusStep,
          sub: '${_chorusStep.toStringAsFixed(0)} ms',
          value: _chorusStep,
          min: chorusStepMinMs,
          max: _chorusStepMax,
          divisions: (_chorusStepMax - chorusStepMinMs).round(),
          onChanged: (v) => _rebuild(() => _draftChorusStep = v),
          onChangeEnd: (v) {
            _rebuild(() => _draftChorusStep = v);
            notifier.setChorus(stepMs: v);
            _apply();
          },
        ),
        if (prefs.chorusEnabled && _chorusWarning)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  EtaIcons.alertOutline,
                  size: 16,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.settingsChorusWarning(
                      voices: _chorusVoices,
                      threads: Platform.numberOfProcessors,
                      span: _chorusSpanMs,
                    ),
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.35,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildNormalizationSection(AppLocalizations l10n, AppPrefs prefs) {
    final notifier = ref.read(appPrefsProvider.notifier);
    return SettingSection(
      title: l10n.settingsSectionNormalization,
      note: l10n.settingsNormalizationDesc,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.transferHorizontal,
          title: l10n.settingsNormalization,
          subtitle: prefs.normalizationEnabled
              ? l10n.settingsNormalizationOn
              : l10n.settingsNormalizationOff,
          value: prefs.normalizationEnabled,
          onChanged: (v) {
            notifier.setNormalization(v);
            _apply();
          },
        ),
        SettingTile(
          icon: EtaIcons.albumOutline,
          title: l10n.settingsNormalizationMode,
          subtitle: l10n.settingsNormalizationModeDesc,
          enabled: prefs.normalizationEnabled,
          trailing: SSegmented<String>(
            options: [
              SSegmentedOption('track', l10n.settingsNormalizationModeTrack),
              SSegmentedOption('album', l10n.settingsNormalizationModeAlbum),
            ],
            selected: prefs.normalizationAlbum ? 'album' : 'track',
            onChanged: (v) {
              notifier.setNormalization(
                prefs.normalizationEnabled,
                album: v == 'album',
              );
              _apply();
            },
          ),
        ),
      ],
    );
  }

  Widget _buildSpeedSection(AppLocalizations l10n) {
    final notifier = ref.read(appPrefsProvider.notifier);
    return SettingSection(
      title: l10n.settingsSectionSpeed,
      children: [
        _bandTile(
          l10n,
          enabled: true,
          label: l10n.settingsPlaybackSpeed,
          sub: '${_speed.toStringAsFixed(2)}×',
          value: _speed,
          min: speedMin,
          max: speedMax,
          divisions: 30,
          onChanged: (v) => _rebuild(() => _draftSpeed = v),
          onChangeEnd: (v) {
            _rebuild(() => _draftSpeed = v);
            notifier.setPlaybackSpeed(v);
            _apply();
          },
        ),
        SettingTile(
          icon: EtaIcons.refresh,
          title: l10n.settingsPlaybackSpeedNormal,
          subtitle: l10n.settingsPlaybackSpeedDesc,
          trailing: SButton(
            label: '1.00×',
            variant: SButtonVariant.secondary,
            size: SButtonSize.small,
            onPressed: () {
              _rebuild(() => _draftSpeed = null);
              notifier.setPlaybackSpeed(1.0);
              _apply();
            },
          ),
        ),
      ],
    );
  }

  Widget _buildPitchSection(AppLocalizations l10n) {
    final notifier = ref.read(appPrefsProvider.notifier);
    return SettingSection(
      title: l10n.settingsSectionPitch,
      children: [
        _bandTile(
          l10n,
          enabled: true,
          label: l10n.settingsPitch,
          sub: _pitchLabel(l10n),
          value: _pitch,
          min: pitchMinSemitones,
          max: pitchMaxSemitones,
          divisions: 48,
          onChanged: (v) => _rebuild(() => _draftPitch = v),
          onChangeEnd: (v) {
            _rebuild(() => _draftPitch = v);
            notifier.setPitch(v);
            _apply();
          },
        ),
        SettingTile(
          icon: EtaIcons.refresh,
          title: l10n.settingsPitchNormal,
          subtitle: l10n.settingsPitchDesc,
          trailing: SButton(
            label: '0.0 ${l10n.settingsPitchUnit}',
            variant: SButtonVariant.secondary,
            size: SButtonSize.small,
            onPressed: () {
              _rebuild(() => _draftPitch = null);
              notifier.setPitch(0);
              _apply();
            },
          ),
        ),
      ],
    );
  }

  Widget _peqBandTile(
    AppLocalizations l10n,
    int index,
    ParametricBand band,
    bool enabled,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingTile(
          icon: EtaIcons.columnsOutline,
          title: l10n.settingsPeqBand(index: index + 1),
          subtitle: _peqKindLabel(l10n, band.kind),
          enabled: enabled,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButton<int>(
                value: band.kind,
                underline: const SizedBox.shrink(),
                isDense: true,
                items: [
                  for (final k in peqKinds)
                    DropdownMenuItem(
                      value: k,
                      child: Text(_peqKindLabel(l10n, k)),
                    ),
                ],
                onChanged: enabled
                    ? (v) {
                        if (v == null) return;
                        _commitPeqBand(index, band.copyWith(kind: v));
                      }
                    : null,
              ),
              const SizedBox(width: 4),
              SButton(
                label: l10n.commonDelete,
                variant: SButtonVariant.secondary,
                size: SButtonSize.small,
                onPressed: () => _removePeqBand(index),
              ),
            ],
          ),
        ),
        _bandTile(
          l10n,
          enabled: enabled,
          label: l10n.settingsPeqFreq,
          sub: '${band.freq.toStringAsFixed(0)} Hz',
          value: band.freq,
          min: peqFreqMin,
          max: peqFreqMax,
          divisions: null,
          onChanged: (v) => _draftPeqBand(index, band.copyWith(freq: v)),
          onChangeEnd: (v) => _commitPeqBand(index, band.copyWith(freq: v)),
        ),
        _bandTile(
          l10n,
          enabled: enabled,
          label: 'Q',
          sub: band.q.toStringAsFixed(2),
          value: band.q,
          min: peqQMin,
          max: peqQMax,
          divisions: null,
          onChanged: (v) => _draftPeqBand(index, band.copyWith(q: v)),
          onChangeEnd: (v) => _commitPeqBand(index, band.copyWith(q: v)),
        ),
        _bandTile(
          l10n,
          enabled: enabled,
          label: l10n.settingsPeqGain,
          sub: '${band.gainDb.toStringAsFixed(1)} dB',
          value: band.gainDb,
          min: peqGainMinDb,
          max: peqGainMaxDb,
          divisions: 48,
          onChanged: (v) => _draftPeqBand(index, band.copyWith(gainDb: v)),
          onChangeEnd: (v) => _commitPeqBand(index, band.copyWith(gainDb: v)),
        ),
      ],
    );
  }

  Widget _bandTile(
    AppLocalizations l10n, {
    required bool enabled,
    required String label,
    required String sub,
    required double value,
    double min = eqGainMinDb,
    double max = eqGainMaxDb,
    int? divisions = 24,
    required ValueChanged<double> onChanged,
    required ValueChanged<double> onChangeEnd,
  }) {
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: IgnorePointer(
        ignoring: !enabled,
        child: SettingSliderTile(
          icon: EtaIcons.columnsOutline,
          title: label,
          subtitle: sub,
          value: value,
          min: min,
          max: max,
          divisions: divisions,
          label: sub,
          onChanged: onChanged,
          onChangeEnd: onChangeEnd,
        ),
      ),
    );
  }
}
