// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

extension _LyricsBuildSections on _LyricsSectionState {
  Widget _buildPlayerLyricsSection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsSectionPlayerLyrics,
      children: [
        SettingSwitchTile(
          icon: prefs.showLyricsInPlayer
              ? EtaIcons.fileMusicOutline
              : EtaIcons.fileMusic,
          title: l10n.settingsPlayerLyrics,
          subtitle: prefs.showLyricsInPlayer
              ? l10n.settingsPlayerLyricsOn
              : l10n.settingsPlayerLyricsOff,
          value: prefs.showLyricsInPlayer,
          onChanged: (value) =>
              ref.read(appPrefsProvider.notifier).setShowLyricsInPlayer(value),
        ),
        SettingSwitchTile(
          icon: prefs.barLyrics ? EtaIcons.bookOutline : EtaIcons.book,
          title: l10n.settingsBarLyrics,
          subtitle: prefs.barLyrics
              ? l10n.settingsBarLyricsOn
              : l10n.settingsBarLyricsOff,
          value: prefs.barLyrics,
          onChanged: (value) => ref
              .read(appPrefsProvider.notifier)
              .setBarDisplay(barLyrics: value),
        ),
        SettingSwitchTile(
          icon: prefs.barEnhancedLyrics ? EtaIcons.micOutline : EtaIcons.mic,
          title: l10n.settingsBarEnhancedLyrics,
          subtitle: prefs.barEnhancedLyrics
              ? l10n.settingsBarEnhancedLyricsOn
              : l10n.settingsBarEnhancedLyricsOff,
          value: prefs.barEnhancedLyrics,
          onChanged: (value) {
            ref
                .read(appPrefsProvider.notifier)
                .setBarDisplay(barEnhancedLyrics: value);
            if (value) {
              ref.read(appPrefsProvider.notifier).setShowTranslation(false);
            }
          },
        ),
        SettingSwitchTile(
          icon: prefs.showTranslation
              ? EtaIcons.translate
              : EtaIcons.translateOutline,
          title: l10n.settingsShowTranslation,
          subtitle: prefs.showTranslation
              ? l10n.settingsShowTranslationOn
              : l10n.settingsShowTranslationOff,
          value: prefs.showTranslation,
          onChanged: (value) =>
              ref.read(appPrefsProvider.notifier).setShowTranslation(value),
          enabled: !prefs.barEnhancedLyrics,
        ),
        SettingSwitchTile(
          icon: EtaIcons.abcOutline,
          title: l10n.settingsShowRomanization,
          subtitle: prefs.showRomanization
              ? l10n.settingsShowRomanizationOn
              : l10n.settingsShowRomanizationOff,
          value: prefs.showRomanization,
          onChanged: (value) =>
              ref.read(appPrefsProvider.notifier).setShowRomanization(value),
        ),
      ],
    );
  }

  Widget _buildEngineSection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsSectionLyricEngine,
      note: l10n.settingsLyricEngineNote,
      children: [
        SettingTile(
          icon: EtaIcons.fileMusicOutline,
          title: l10n.settingsLyricEngine,
          subtitle: l10n.settingsLyricEngineDesc,
          trailing: SSegmented<String>(
            options: [
              SSegmentedOption('legacy', l10n.settingsLyricEngineDefault),
              SSegmentedOption('wall', l10n.settingsLyricEngineWall),
              SSegmentedOption('amll', l10n.settingsLyricEngineAmll),
            ],
            selected: prefs.lyricEngine,
            onChanged: (v) =>
                ref.read(appPrefsProvider.notifier).setLyricAmll(engine: v),
          ),
        ),
      ],
    );
  }

  Widget _buildStyleSection(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
  ) {
    return SettingSection(
      title: l10n.settingsSectionLyricStyle,
      note: l10n.settingsLyricsNote,
      children: [
        SettingTile(
          icon: EtaIcons.abcOutline,
          title: l10n.settingsLyricTypography,
          subtitle: prefs.lyricTypography,
          trailing: DropdownButton<String>(
            value: prefs.lyricTypography,
            isDense: true,
            underline: const SizedBox.shrink(),
            borderRadius: BorderRadius.circular(10),
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
            onChanged: (v) {
              if (v == null) return;
              ref.read(appPrefsProvider.notifier).setLyricTypography(v);
            },
            items: [
              DropdownMenuItem(
                value: 'default',
                child: Text(l10n.settingsLyricTypographyDefault),
              ),
              DropdownMenuItem(
                value: 'compact',
                child: Text(l10n.settingsLyricTypographyCompact),
              ),
              DropdownMenuItem(
                value: 'relaxed',
                child: Text(l10n.settingsLyricTypographyRelaxed),
              ),
              DropdownMenuItem(
                value: 'centered',
                child: Text(l10n.settingsLyricTypographyCentered),
              ),
            ],
          ),
        ),
        SettingSliderTile(
          icon: EtaIcons.fontSize,
          title: l10n.settingsLyricFontSize,
          subtitle: l10n.settingsLyricFontSizeDesc(
            size: prefs.lyricFontSize.round(),
          ),
          value: prefs.lyricFontSize,
          min: 14,
          max: 60,
          divisions: 46,
          label: '${prefs.lyricFontSize.round()}px',
          onChanged: (v) =>
              ref.read(appPrefsProvider.notifier).setLyricStyle(fontSize: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.paletteOutline,
          title: l10n.settingsLyricFollowAccent,
          subtitle: l10n.settingsLyricFollowAccentDesc,
          value: prefs.lyricFollowAccent,
          onChanged: (v) => ref
              .read(appPrefsProvider.notifier)
              .setLyricStyle(followAccent: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.fullscreen,
          title: l10n.settingsLyricAdaptiveFontSize,
          subtitle: prefs.lyricAdaptiveFontSize
              ? l10n.settingsLyricAdaptiveFontSizeOn
              : l10n.settingsLyricAdaptiveFontSizeOff,
          value: prefs.lyricAdaptiveFontSize,
          onChanged: (v) =>
              ref.read(appPrefsProvider.notifier).setLyricAdaptiveFontSize(v),
        ),
        SettingTile(
          icon: EtaIcons.abcOutline,
          title: l10n.settingsLyricFontWeight,
          subtitle: l10n.settingsLyricFontWeightDesc,
          trailing: SSegmented<int>(
            options: [
              SSegmentedOption(400, l10n.settingsLyricWeightRegular),
              SSegmentedOption(500, l10n.settingsLyricWeightMedium),
              SSegmentedOption(600, l10n.settingsLyricWeightSemiBold),
              SSegmentedOption(700, l10n.settingsLyricWeightBold),
            ],
            selected: prefs.lyricFontWeight,
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setLyricStyle(fontWeight: v),
          ),
        ),
        SettingTile(
          icon: EtaIcons.paletteOutline,
          title: l10n.settingsLyricPlayedColor,
          subtitle: l10n.settingsLyricPlayedColorDesc,
          enabled: !prefs.lyricFollowAccent,
          trailing: _colorSwatches(
            scheme,
            current: prefs.lyricPlayedColor,
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setLyricStyle(playedColor: v),
          ),
        ),
        SettingTile(
          icon: EtaIcons.paletteOutline,
          title: l10n.settingsLyricUnplayedColor,
          subtitle: l10n.settingsLyricUnplayedColorDesc,
          trailing: _colorSwatches(
            scheme,
            current: prefs.lyricUnplayedColor,
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setLyricStyle(unplayedColor: v),
          ),
        ),
      ],
    );
  }

  Widget _buildSourceOrderSection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsLyricSourceOrder,
      note: l10n.settingsLyricOrderHint,
      children: [
        SettingTile(
          icon: EtaIcons.serverOutline,
          title: l10n.settingsLyricSourceOrder,
          subtitle: l10n.settingsLyricSourceOrderDesc,
          trailing: SButton(
            label: l10n.commonConfigure,
            variant: SButtonVariant.secondary,
            size: SButtonSize.small,
            onPressed: () => _editSourceOrder(context, prefs),
          ),
        ),
        SettingTile(
          icon: EtaIcons.fileMusicOutline,
          title: l10n.settingsLyricFormatOrder,
          subtitle: l10n.settingsLyricFormatOrderDesc,
          trailing: SButton(
            label: l10n.commonConfigure,
            variant: SButtonVariant.secondary,
            size: SButtonSize.small,
            onPressed: () => _editFormatOrder(context, prefs),
          ),
        ),
      ],
    );
  }

  Widget _buildTtmlSection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsLyricTtml,
      note: l10n.settingsLyricTtmlDesc,
      children: [
        SettingSwitchTile(
          icon: prefs.lyricEnableOnlineTtml
              ? EtaIcons.cloud
              : EtaIcons.cloudOutline,
          title: l10n.settingsLyricTtmlEnable,
          subtitle: l10n.settingsLyricTtmlEnableDesc,
          value: prefs.lyricEnableOnlineTtml,
          onChanged: (v) =>
              ref.read(appPrefsProvider.notifier).setLyricTtml(enable: v),
        ),
        SettingTile(
          icon: EtaIcons.serverOutline,
          title: l10n.settingsLyricTtmlServer,
          subtitle: prefs.lyricAmllDbServer,
          enabled: prefs.lyricEnableOnlineTtml,
          trailing: SButton(
            label: l10n.commonConfigure,
            variant: SButtonVariant.secondary,
            size: SButtonSize.small,
            onPressed: prefs.lyricEnableOnlineTtml
                ? () => _editTtmlServer(context, prefs)
                : null,
          ),
        ),
      ],
    );
  }

  Widget _buildExcludeSection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsSectionLyricExclude,
      children: [
        SettingSwitchTile(
          icon: prefs.lyricExcludeEnabled
              ? EtaIcons.eyeCloseOutline
              : EtaIcons.eyeOutline,
          title: l10n.settingsLyricExcludeEnabled,
          subtitle: prefs.lyricExcludeEnabled
              ? l10n.settingsLyricExcludeEnabledOn
              : l10n.settingsLyricExcludeEnabledOff,
          value: prefs.lyricExcludeEnabled,
          onChanged: (v) =>
              ref.read(appPrefsProvider.notifier).setLyricExclude(enabled: v),
        ),
        SettingTile(
          icon: EtaIcons.magic2Outline,
          title: l10n.settingsLyricExcludeRules,
          subtitle: l10n.settingsLyricExcludeRulesDesc,
          enabled: prefs.lyricExcludeEnabled,
          trailing: SButton(
            label: l10n.commonConfigure,
            variant: SButtonVariant.secondary,
            size: SButtonSize.small,
            onPressed: prefs.lyricExcludeEnabled
                ? () => _editExclude(context, prefs)
                : null,
          ),
        ),
      ],
    );
  }

  String _blurQualityLabel(AppLocalizations l10n, String key) => switch (key) {
    'fast' => l10n.settingsAmllBlurFast,
    'lite' => l10n.settingsAmllBlurLite,
    'quality' => l10n.settingsAmllBlurQuality,
    'off' => l10n.settingsAmllBlurOff,
    _ => l10n.settingsAmllBlurAuto,
  };

  Widget _buildAmllWallSection(
    AppLocalizations l10n,
    ColorScheme scheme,
    AppPrefs prefs,
  ) {
    final notifier = ref.read(appPrefsProvider.notifier);
    return SettingSection(
      title: l10n.settingsSectionLyricWall,
      note: l10n.settingsAmllNote,
      children: [
        SettingSliderTile(
          icon: EtaIcons.aimingOutline,
          title: l10n.settingsAmllAlign,
          subtitle: '${(prefs.amllAlignFraction * 100).round()}%',
          value: prefs.amllAlignFraction,
          min: 0.15,
          max: 0.6,
          divisions: 45,
          onChanged: (v) => notifier.setLyricAmll(alignFraction: v),
        ),
        SettingSliderTile(
          icon: EtaIcons.drop,
          title: l10n.settingsAmllDim,
          subtitle: '${(prefs.amllInactiveAlpha * 100).round()}%',
          value: prefs.amllInactiveAlpha,
          min: 0.05,
          max: 1,
          divisions: 19,
          onChanged: (v) => notifier.setLyricAmll(inactiveAlpha: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.abcOutline,
          title: l10n.settingsAmllWordSweep,
          subtitle: '',
          value: prefs.amllWordSweep,
          onChanged: (v) => notifier.setLyricAmll(wordSweep: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.transferHorizontal,
          title: l10n.settingsLyricDuetMix,
          subtitle: prefs.lyricDuetMix
              ? l10n.settingsLyricDuetMixOn
              : l10n.settingsLyricDuetMixOff,
          value: prefs.lyricDuetMix,
          onChanged: (v) => notifier.setLyricDuetMix(v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.eyeCloseOutline,
          title: l10n.settingsAmllHidePassed,
          subtitle: '',
          value: prefs.amllHidePassed,
          onChanged: (v) => notifier.setLyricAmll(hidePassed: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.fullscreenExit2Outline,
          title: l10n.settingsAmllScale,
          subtitle: '',
          value: prefs.amllEnableScale,
          onChanged: (v) => notifier.setLyricAmll(enableScale: v),
        ),
        SettingTile(
          icon: EtaIcons.blurOnOutline,
          title: l10n.settingsAmllBlur,
          subtitle: l10n.settingsAmllBlurNote,
          trailing: DropdownButton<String>(
            value: prefs.amllBlurQuality,
            underline: const SizedBox.shrink(),
            isDense: true,
            items: [
              for (final q in amllBlurQualities)
                DropdownMenuItem(
                  value: q,
                  child: Text(_blurQualityLabel(l10n, q)),
                ),
            ],
            onChanged: (v) {
              if (v != null) notifier.setLyricAmll(blurQuality: v);
            },
          ),
        ),
        SettingTile(
          icon: EtaIcons.magic2Outline,
          title: l10n.settingsAmllSpring,
          subtitle: prefs.amllSpringPreset,
          trailing: DropdownButton<String>(
            value: prefs.amllSpringPreset,
            underline: const SizedBox.shrink(),
            isDense: true,
            items: [
              for (final p in const [
                'default',
                'smooth',
                'responsive',
                'jello',
                'heavy',
              ])
                DropdownMenuItem(value: p, child: Text(p)),
            ],
            onChanged: (v) {
              if (v != null) notifier.setLyricAmll(springPreset: v);
            },
          ),
        ),
      ],
    );
  }

  Widget _colorSwatches(
    ColorScheme scheme, {
    required int current,
    required ValueChanged<int> onChanged,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.end,
      children: [
        for (final v in _LyricsSectionState._lyricColorPresets)
          Tooltip(
            message: '#${(v & 0xFFFFFF).toRadixString(16).toUpperCase()}',
            child: SStateLayer(
              onTap: () => onChanged(v),
              borderRadius: BorderRadius.circular(100),
              selected: current == v,
              stateColor: Color(v),
              excludeFromSemantics: true,
              child: SettingSwatchCircle(
                color: Color(v),
                selected: current == v,
                size: 22,
                iconSize: 12,
                unselectedBorderColor: scheme.outline.withValues(alpha: 0.4),
                checkColor: Color(v).computeLuminance() > 0.5
                    ? Colors.black
                    : Colors.white,
              ),
            ),
          ),
      ],
    );
  }
}
