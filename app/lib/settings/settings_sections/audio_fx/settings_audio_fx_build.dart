// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

// ── 音频效果：均衡器 / 参数化 EQ / 低频管理 ───────────────────────────

extension _AudioEffectsBuild on _AudioEffectsSectionState {
  Widget _buildEqualizerSection(AppLocalizations l10n, AppPrefs prefs) {
    final notifier = ref.read(appPrefsProvider.notifier);
    final eqOn = prefs.eqEnabled;
    return SettingSection(
      title: l10n.settingsSectionEqualizer,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.soundLine,
          title: l10n.settingsEqEnabled,
          subtitle: eqOn ? l10n.settingsEqEnabledOn : l10n.settingsEqEnabledOff,
          value: eqOn,
          onChanged: (v) {
            notifier.setEq(enabled: v);
            _apply();
          },
        ),
        SettingTile(
          icon: EtaIcons.magic2Outline,
          title: l10n.settingsEqPreset,
          subtitle: _presetLabel(l10n, prefs.eqPreset),
          enabled: eqOn,
          trailing: DropdownButton<String>(
            value: prefs.eqPreset,
            underline: const SizedBox.shrink(),
            isDense: true,
            items: [
              for (final id in eqPresetIds)
                DropdownMenuItem(
                  value: id,
                  child: Text(_presetLabel(l10n, id)),
                ),
            ],
            onChanged: eqOn
                ? (v) {
                    if (v == null || v == 'custom') return;
                    final gains = eqPresets[v];
                    if (gains == null) return;
                    _rebuild(() => _draftGains = null);
                    notifier.setEq(preset: v, gains: gains);
                    _apply();
                  }
                : null,
          ),
        ),
        _bandTile(
          l10n,
          enabled: eqOn,
          label: l10n.settingsEqPreamp,
          sub: '${_preamp.toStringAsFixed(1)} dB',
          value: _preamp,
          onChanged: (v) => _rebuild(() => _draftPreamp = v),
          onChangeEnd: (v) {
            _rebuild(() => _draftPreamp = v);
            notifier.setEq(preampDb: v);
            _apply();
          },
        ),
        for (var i = 0; i < eqBandCount; i++)
          _bandTile(
            l10n,
            enabled: eqOn,
            label: eqBandLabels[i],
            sub: '${_gains[i].toStringAsFixed(1)} dB',
            value: _gains[i],
            onChanged: (v) =>
                _rebuild(() => _draftGains = [..._gains]..[i] = v),
            onChangeEnd: (v) {
              final gains = [..._gains]..[i] = v;
              _rebuild(() => _draftGains = gains);
              notifier.setEq(gains: gains, preset: 'custom');
              _apply();
            },
          ),
        SettingSwitchTile(
          icon: EtaIcons.dashboard4Outline,
          title: l10n.settingsEqLimiter,
          subtitle: l10n.settingsEqLimiterDesc,
          value: prefs.limiterEnabled,
          onChanged: (v) {
            notifier.setEq(limiter: v);
            _apply();
          },
        ),
        SettingTile(
          icon: EtaIcons.refresh,
          title: l10n.settingsEqReset,
          subtitle: _presetLabel(l10n, 'flat'),
          trailing: SButton(
            label: l10n.commonReset,
            variant: SButtonVariant.secondary,
            size: SButtonSize.small,
            onPressed: () {
              _rebuild(() => _draftGains = null);
              notifier.setEq(gains: eqPresets['flat'], preset: 'flat');
              _apply();
            },
          ),
        ),
      ],
    );
  }

  Widget _buildPeqSection(AppLocalizations l10n, AppPrefs prefs) {
    final notifier = ref.read(appPrefsProvider.notifier);
    return SettingSection(
      title: l10n.settingsSectionPeq,
      note: l10n.settingsSectionPeqDesc,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.chartLine,
          title: l10n.settingsPeq,
          subtitle: prefs.peqEnabled
              ? l10n.settingsEqEnabledOn
              : l10n.settingsEqEnabledOff,
          value: prefs.peqEnabled,
          onChanged: (v) {
            notifier.setPeq(enabled: v);
            _apply();
          },
        ),
        _bandTile(
          l10n,
          enabled: prefs.peqEnabled,
          label: l10n.settingsEqPreamp,
          sub: '${_peqPreamp.toStringAsFixed(1)} dB',
          value: _peqPreamp,
          min: peqPreampMinDb,
          max: peqPreampMaxDb,
          divisions: 48,
          onChanged: (v) => _rebuild(() => _draftPeqPreamp = v),
          onChangeEnd: (v) {
            _rebuild(() => _draftPeqPreamp = v);
            notifier.setPeq(preampDb: v);
            _apply();
          },
        ),
        for (var i = 0; i < _peqBands.length; i++)
          _peqBandTile(l10n, i, _peqBands[i], prefs.peqEnabled),
        SettingTile(
          icon: EtaIcons.add,
          title: l10n.settingsPeqAddBand,
          subtitle: '${_peqBands.length} / $peqMaxBands',
          trailing: SButton(
            label: l10n.settingsPeqAdd,
            variant: SButtonVariant.secondary,
            size: SButtonSize.small,
            onPressed: _peqBands.length >= peqMaxBands ? null : _addPeqBand,
          ),
        ),
      ],
    );
  }

  Widget _buildLowfreqSection(AppLocalizations l10n, AppPrefs prefs) {
    final notifier = ref.read(appPrefsProvider.notifier);
    return SettingSection(
      title: l10n.settingsSectionLowfreq,
      note: l10n.settingsSectionLowfreqDesc,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.dashboard3,
          title: l10n.settingsLowfreq,
          subtitle: prefs.lowfreqEnabled
              ? l10n.settingsEqEnabledOn
              : l10n.settingsEqEnabledOff,
          value: prefs.lowfreqEnabled,
          onChanged: (v) {
            notifier.setLowFreq(enabled: v);
            _apply();
          },
        ),
        SettingTile(
          icon: EtaIcons.filter,
          title: l10n.settingsLowfreqHpfCutoff,
          subtitle: l10n.settingsLowfreqHpfSummary(
            freq: _hpfFreq.toStringAsFixed(0),
            order: _hpfOrder,
          ),
          trailing: DropdownButton<int>(
            value: _hpfOrder,
            underline: const SizedBox.shrink(),
            isDense: true,
            items: [
              DropdownMenuItem(
                value: 1,
                child: Text(l10n.settingsLowfreqOrder1),
              ),
              DropdownMenuItem(
                value: 2,
                child: Text(l10n.settingsLowfreqOrder2),
              ),
            ],
            onChanged: (v) {
              if (v == null) return;
              _rebuild(() => _draftHpfOrder = v);
              notifier.setLowFreq(hpfOrder: v);
              _apply();
            },
          ),
        ),
        _bandTile(
          l10n,
          enabled: prefs.lowfreqEnabled,
          label: l10n.settingsLowfreqHpfFreq,
          sub: '${_hpfFreq.toStringAsFixed(0)} Hz',
          value: _hpfFreq,
          min: lowfreqHpfFreqMin,
          max: lowfreqHpfFreqMax,
          divisions: 38,
          onChanged: (v) => _rebuild(() => _draftHpfFreq = v),
          onChangeEnd: (v) {
            _rebuild(() => _draftHpfFreq = v);
            notifier.setLowFreq(hpfFreq: v);
            _apply();
          },
        ),
        _bandTile(
          l10n,
          enabled: prefs.lowfreqEnabled,
          label: l10n.settingsLowfreqBassGain,
          sub: '${_bassGain.toStringAsFixed(1)} dB',
          value: _bassGain,
          min: lowfreqBassGainMinDb,
          max: lowfreqBassGainMaxDb,
          divisions: 48,
          onChanged: (v) => _rebuild(() => _draftBassGain = v),
          onChangeEnd: (v) {
            _rebuild(() => _draftBassGain = v);
            notifier.setLowFreq(bassGainDb: v);
            _apply();
          },
        ),
        _bandTile(
          l10n,
          enabled: prefs.lowfreqEnabled,
          label: l10n.settingsLowfreqBassFreq,
          sub: '${_bassFreq.toStringAsFixed(0)} Hz',
          value: _bassFreq,
          min: lowfreqBassFreqMin,
          max: lowfreqBassFreqMax,
          divisions: 46,
          onChanged: (v) => _rebuild(() => _draftBassFreq = v),
          onChangeEnd: (v) {
            _rebuild(() => _draftBassFreq = v);
            notifier.setLowFreq(bassFreq: v);
            _apply();
          },
        ),
      ],
    );
  }
}
