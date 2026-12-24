// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

extension _PlaybackSpectrumSection on _PlaybackSectionState {
  Widget _buildSpectrumSection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsSectionSpectrum,
      children: [
        ..._buildSpectrumDisplayChildren(l10n, prefs),
        ..._buildSpectrumTuningChildren(l10n, prefs),
      ],
    );
  }

  List<Widget> _buildSpectrumDisplayChildren(
    AppLocalizations l10n,
    AppPrefs prefs,
  ) {
    return [
      SettingSwitchTile(
        icon: prefs.enableSpectrum
            ? EtaIcons.soundLine
            : EtaIcons.soundLineOutline,
        title: l10n.settingsSpectrum,
        subtitle: prefs.enableSpectrum
            ? l10n.settingsSpectrumOn
            : l10n.settingsSpectrumOff,
        value: prefs.enableSpectrum,
        onChanged: (value) =>
            ref.read(appPrefsProvider.notifier).setSpectrumEnabled(value),
      ),
      SettingSwitchTile(
        icon: prefs.coverBeatScale ? EtaIcons.music : EtaIcons.musicOutline,
        title: l10n.settingsCoverBeatScale,
        subtitle: prefs.coverBeatScale
            ? l10n.settingsCoverBeatScaleOn
            : l10n.settingsCoverBeatScaleOff,
        value: prefs.coverBeatScale,
        onChanged: (value) =>
            ref.read(appPrefsProvider.notifier).setCoverBeatScale(value),
      ),
      SettingSliderTile(
        icon: EtaIcons.columnsOutline,
        title: l10n.settingsSpectrumBarWidth,
        subtitle: l10n.settingsSpectrumBarWidthDesc(
          width: prefs.spectrumBarWidth,
        ),
        value: prefs.spectrumBarWidth.toDouble(),
        min: 1,
        max: 12,
        divisions: 11,
        label: '${prefs.spectrumBarWidth}px',
        onChanged: (v) =>
            ref.read(appPrefsProvider.notifier).setSpectrumBarWidth(v.round()),
      ),
      SettingTile(
        icon: EtaIcons.soundLineOutline,
        title: l10n.settingsSpectrumStyle,
        subtitle: l10n.settingsSpectrumStyleDesc,
        trailing: DropdownButton<String>(
          value: prefs.spectrumStyle,
          isDense: true,
          underline: const SizedBox.shrink(),
          borderRadius: BorderRadius.circular(10),
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: Theme.of(context).colorScheme.onSurface,
          ),
          onChanged: (v) {
            if (v == null) return;
            ref.read(appPrefsProvider.notifier).setSpectrumStyle(v);
          },
          items: [
            DropdownMenuItem(
              value: 'bars',
              child: Text(l10n.settingsSpectrumStyleBars),
            ),
            DropdownMenuItem(
              value: 'legacy',
              child: Text(l10n.settingsSpectrumStyleLegacy),
            ),
            DropdownMenuItem(
              value: 'wave',
              child: Text(l10n.settingsSpectrumStyleWave),
            ),
            DropdownMenuItem(
              value: 'waveUp',
              child: Text(l10n.settingsSpectrumStyleWaveUp),
            ),
            DropdownMenuItem(
              value: 'mirrorBars',
              child: Text(l10n.settingsSpectrumStyleMirrorBars),
            ),
            DropdownMenuItem(
              value: 'ring',
              child: Text(l10n.settingsSpectrumStyleRing),
            ),
          ],
        ),
      ),
      SettingSwitchTile(
        icon: EtaIcons.flipHorizontal,
        title: l10n.settingsReverseSpectrum,
        subtitle: l10n.settingsReverseSpectrumDesc,
        value: prefs.reverseSpectrum,
        onChanged: (value) =>
            ref.read(appPrefsProvider.notifier).setReverseSpectrum(value),
      ),
      SettingSwitchTile(
        icon: prefs.spectrumAgc ? EtaIcons.magic2 : EtaIcons.magic2Outline,
        title: l10n.settingsSpectrumAgc,
        subtitle: prefs.spectrumAgc
            ? l10n.settingsSpectrumAgcOn
            : l10n.settingsSpectrumAgcOff,
        value: prefs.spectrumAgc,
        onChanged: (value) =>
            ref.read(appPrefsProvider.notifier).setSpectrumAgc(value),
      ),
    ];
  }

  List<Widget> _buildSpectrumTuningChildren(
    AppLocalizations l10n,
    AppPrefs prefs,
  ) {
    return [
      SettingSwitchTile(
        icon: prefs.spectrumGamma ? EtaIcons.sun : EtaIcons.sunOutline,
        title: l10n.settingsSpectrumGamma,
        subtitle: prefs.spectrumGamma
            ? l10n.settingsSpectrumGammaOn
            : l10n.settingsSpectrumGammaOff,
        value: prefs.spectrumGamma,
        onChanged: (value) =>
            ref.read(appPrefsProvider.notifier).setSpectrumGamma(value),
      ),
      SettingSliderTile(
        icon: EtaIcons.sunOutline,
        title: l10n.settingsSpectrumGammaValue,
        subtitle: l10n.settingsSpectrumGammaValueDesc(
          value: prefs.spectrumGammaValue.toStringAsFixed(2),
        ),
        value: prefs.spectrumGammaValue,
        min: minSpectrumGammaValue,
        max: maxSpectrumGammaValue,
        divisions: 20,
        label: 'γ ${prefs.spectrumGammaValue.toStringAsFixed(2)}',
        enabled: prefs.spectrumGamma,
        onChanged: (v) =>
            ref.read(appPrefsProvider.notifier).setSpectrumGammaValue(v),
      ),
      SettingSwitchTile(
        icon: EtaIcons.chartLine,
        title: l10n.settingsSpectrumTilt,
        subtitle: prefs.spectrumTilt
            ? l10n.settingsSpectrumTiltOn
            : l10n.settingsSpectrumTiltOff,
        value: prefs.spectrumTilt,
        onChanged: (value) =>
            ref.read(appPrefsProvider.notifier).setSpectrumTilt(value),
      ),
      SettingSliderTile(
        icon: EtaIcons.chartLine,
        title: l10n.settingsSpectrumTiltValue,
        subtitle: l10n.settingsSpectrumTiltValueDesc(
          value:
              '${prefs.spectrumTiltValue >= 0 ? '+' : ''}'
              '${prefs.spectrumTiltValue.toStringAsFixed(1)}',
        ),
        value: prefs.spectrumTiltValue,
        min: minSpectrumTiltValue,
        max: maxSpectrumTiltValue,
        divisions: 90,
        label:
            '${prefs.spectrumTiltValue >= 0 ? '+' : ''}'
            '${prefs.spectrumTiltValue.toStringAsFixed(1)} dB/oct',
        enabled: prefs.spectrumTilt,
        onChanged: (v) =>
            ref.read(appPrefsProvider.notifier).setSpectrumTiltValue(v),
      ),
      SettingSwitchTile(
        icon: prefs.spectrumPeakHold
            ? EtaIcons.soundLine
            : EtaIcons.soundLineOutline,
        title: l10n.settingsSpectrumPeakHold,
        subtitle: prefs.spectrumPeakHold
            ? l10n.settingsSpectrumPeakHoldOn
            : l10n.settingsSpectrumPeakHoldOff,
        value: prefs.spectrumPeakHold,
        onChanged: (value) =>
            ref.read(appPrefsProvider.notifier).setSpectrumPeakHold(value),
      ),
      SettingSwitchTile(
        icon: prefs.barSpectrum ? EtaIcons.chartBar : EtaIcons.chartBarOutline,
        title: l10n.settingsBarSpectrum,
        subtitle: prefs.barSpectrum
            ? l10n.settingsBarSpectrumOn
            : l10n.settingsBarSpectrumOff,
        value: prefs.barSpectrum,
        onChanged: (value) => ref
            .read(appPrefsProvider.notifier)
            .setBarDisplay(barSpectrum: value),
      ),
    ];
  }
}
