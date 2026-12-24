// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

extension _AppearanceBuildSections on _AppearanceSectionState {
  Widget _buildThemeSection(AppLocalizations l10n, ThemeMode themeMode) {
    return SettingSection(
      title: l10n.settingsSectionTheme,
      note: l10n.settingsThemeNote,
      children: [
        SettingTile(
          icon: EtaIcons.moonOutline,
          title: l10n.settingsThemeMode,
          subtitle: l10n.settingsThemeModeDesc,
          trailing: SSegmented<ThemeMode>(
            options: [
              SSegmentedOption(ThemeMode.light, l10n.settingsThemeLight),
              SSegmentedOption(ThemeMode.dark, l10n.settingsThemeDark),
              SSegmentedOption(ThemeMode.system, l10n.settingsThemeSystem),
            ],
            selected: themeMode,
            onChanged: (mode) =>
                ref.read(themeModeProvider.notifier).setMode(mode),
          ),
        ),
        SettingSwitchTile(
          icon: EtaIcons.moonOutline,
          title: l10n.settingsOledBlack,
          subtitle: l10n.settingsOledBlackDesc,
          value: ref.watch(appPrefsProvider).oledBlack,
          onChanged: ref.read(appPrefsProvider.notifier).setOledBlack,
        ),
        SettingSwitchTile(
          icon: EtaIcons.sunOutline,
          title: l10n.settingsHighContrast,
          subtitle: l10n.settingsHighContrastDesc,
          value: ref.watch(appPrefsProvider).highContrast,
          onChanged: ref.read(appPrefsProvider.notifier).setHighContrast,
        ),
      ],
    );
  }

  List<Widget> _buildAccentWidgets(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
    AppPrefsNotifier notifier,
  ) {
    final accent = prefs.accent;
    final themeSource = themeSourceStyleFor(prefs.themeSource);
    return [
      SettingSection(
        title: l10n.settingsSectionAccent,
        children: [
          SettingTile(
            icon: EtaIcons.palette2Outline,
            title: l10n.settingsThemeSource,
            subtitle: l10n.settingsThemeSourceDesc,
            trailing: SSegmented<String>(
              options: [
                SSegmentedOption('default', l10n.settingsThemeSourceDefault),
                SSegmentedOption('custom', l10n.settingsThemeSourceCustom),
                SSegmentedOption('cover', l10n.settingsThemeSourceCover),
                SSegmentedOption('solid', l10n.settingsThemeSourceSolid),
              ],
              selected: prefs.themeSource,
              onChanged: (v) => notifier.setThemeSource(v),
            ),
          ),
        ],
      ),
      if (themeSource.allowsCustomAccent) ...[
        const SizedBox(height: 8),
        SettingCard(
          children: [
            SettingTile(
              icon: EtaIcons.paletteOutline,
              title: l10n.settingsAccentTitle,
              subtitle: l10n.settingsThemeSourceCustomHint,
              trailing: _accentSwatches(scheme, accent, l10n),
            ),
          ],
        ),
      ] else if (themeSource.usesCoverAccent) ...[
        const SizedBox(height: 8),
        SettingNote(text: l10n.settingsThemeSourceCoverHint),
      ],
      const SizedBox(height: 12),
      SettingCard(
        children: [
          SettingSwitchTile(
            icon: EtaIcons.tonalityOutline,
            title: l10n.settingsGlobalTint,
            subtitle: l10n.settingsGlobalTintDesc,
            value: prefs.globalTint,
            onChanged: notifier.setGlobalTint,
          ),
        ],
      ),
      const SizedBox(height: 8),
      SettingNote(text: l10n.settingsGlobalTintNote),
    ];
  }

  List<Widget> _buildStyleWidgets(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
    AppPrefsNotifier notifier,
  ) {
    final appearanceStyle = appearanceStyleFor(prefs.appearanceStyle);
    // 图片风格「有效」才有背景子项可调（无图时回退 solid，对齐原版 effectiveStyle）
    final imageStyle = appearanceStyle.effectiveImageBackground(prefs);
    // 遮罩滑块：下限随背景图亮度自动抬高（可读性下限），显示值取两者高者。
    final dimFloor = prefs.backgroundDimFloor;
    final dimValue = prefs.effectiveBackgroundDim;
    return [
      SettingSection(
        title: l10n.settingsSectionStyle,
        children: [
          SettingTile(
            icon: EtaIcons.picOutline,
            title: l10n.settingsAppearanceStyle,
            subtitle: l10n.settingsAppearanceStyleDesc,
            trailing: SSegmented<String>(
              options: [
                SSegmentedOption('solid', l10n.settingsAppearanceStyleSolid),
                SSegmentedOption('image', l10n.settingsAppearanceStyleImage),
              ],
              selected: prefs.appearanceStyle,
              onChanged: (v) => notifier.setAppearanceStyle(v),
            ),
          ),
        ],
      ),
      if (appearanceStyle.usesImageBackground) ...[
        const SizedBox(height: 8),
        _backgroundCard(scheme, prefs, l10n, notifier),
        if (imageStyle) ...[
          const SizedBox(height: 12),
          SettingCard(
            children: [
              SettingSliderTile(
                icon: EtaIcons.blurOnOutline,
                title: l10n.settingsBackgroundBlur,
                subtitle: l10n.settingsBackgroundBlurDesc(
                  blur: prefs.backgroundBlur,
                ),
                value: prefs.backgroundBlur.toDouble(),
                min: 0,
                max: 80,
                divisions: 16,
                label: '${prefs.backgroundBlur}px',
                onChanged: (v) => notifier.setBackground(blur: v.round()),
              ),
              SettingSliderTile(
                icon: EtaIcons.moonOutline,
                title: l10n.settingsBackgroundDim,
                // 亮图会自动抬高下限：补一句说明，避免用户以为滑块坏了
                // （拖不到更低，或者显示值比自己上次设的高）。
                subtitle: dimFloor > kBackgroundDimMin + 0.001
                    ? '${l10n.settingsBackgroundDimDesc(dim: (dimValue * 100).round())} '
                          '${l10n.settingsBackgroundDimAuto}'
                    : l10n.settingsBackgroundDimDesc(
                        dim: (dimValue * 100).round(),
                      ),
                value: dimValue,
                min: dimFloor,
                max: kBackgroundDimMax,
                divisions: ((kBackgroundDimMax - dimFloor) * 100).round().clamp(
                  1,
                  100,
                ),
                label: '${(dimValue * 100).round()}%',
                onChanged: (v) => notifier.setBackground(dim: v),
              ),
              SettingSliderTile(
                icon: EtaIcons.fullscreenExit2Outline,
                title: l10n.settingsBackgroundScale,
                subtitle: l10n.settingsBackgroundScaleDesc(
                  scale: prefs.backgroundScale,
                ),
                value: prefs.backgroundScale,
                min: 1,
                max: 2,
                divisions: 20,
                label: '${prefs.backgroundScale.toStringAsFixed(1)}x',
                onChanged: (v) => notifier.setBackground(scale: v),
              ),
            ],
          ),
        ],
      ],
    ];
  }

  Widget _buildWindowSection(
    AppLocalizations l10n,
    AppPrefs prefs,
    AppPrefsNotifier notifier,
  ) {
    return SettingSection(
      title: l10n.settingsSectionWindow,
      note: l10n.settingsWindowDecorNote,
      children: [
        SettingTile(
          icon: EtaIcons.square,
          title: l10n.settingsWindowDecor,
          subtitle: l10n.settingsWindowDecorDesc,
          trailing: SSegmented<String>(
            options: [
              SSegmentedOption('system', l10n.settingsWindowDecorSystem),
              SSegmentedOption('caption', l10n.settingsWindowDecorCaption),
              SSegmentedOption(
                'borderless',
                l10n.settingsWindowDecorBorderless,
              ),
            ],
            selected: prefs.windowDecor,
            onChanged: (v) {
              notifier.setWindowDecor(v);
              applyWindowDecor(v);
            },
          ),
        ),
        SettingSwitchTile(
          icon: EtaIcons.eyeCloseOutline,
          title: l10n.settingsWindowControlsAutoHide,
          subtitle: l10n.settingsWindowControlsAutoHideDesc,
          value: prefs.autoHideWindowControls,
          enabled: prefs.windowDecor == 'borderless',
          onChanged: notifier.setAutoHideWindowControls,
        ),
        SettingTile(
          icon: EtaIcons.square,
          title: l10n.settingsWindowMaterial,
          subtitle: l10n.settingsWindowMaterialDesc,
          trailing: DropdownButton<String>(
            value: prefs.windowMaterial,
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
              notifier.setWindowMaterial(v);
              applyWindowMaterial(v);
            },
            items: [
              DropdownMenuItem(
                value: 'none',
                child: Text(l10n.settingsWindowMaterialNone),
              ),
              DropdownMenuItem(
                value: 'mica',
                child: Text(l10n.settingsWindowMaterialMica),
              ),
              DropdownMenuItem(
                value: 'acrylic',
                child: Text(l10n.settingsWindowMaterialAcrylic),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildLayoutSection(
    AppLocalizations l10n,
    AppPrefs prefs,
    AppPrefsNotifier notifier,
  ) {
    return SettingSection(
      title: l10n.settingsSectionLayout,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.miniplayerOutline,
          title: l10n.settingsFloatingBar,
          subtitle: prefs.floatingPlayerBar
              ? l10n.settingsFloatingBarOn
              : l10n.settingsFloatingBarOff,
          value: prefs.floatingPlayerBar,
          onChanged: notifier.setFloatingPlayerBar,
        ),
        SettingSwitchTile(
          icon: prefs.sidebarCollapsed ? EtaIcons.menu : EtaIcons.menu,
          title: l10n.settingsSidebarCollapsed,
          subtitle: l10n.settingsSidebarCollapsedDesc,
          value: prefs.sidebarCollapsed,
          onChanged: (value) => notifier.setSidebar(collapsed: value),
        ),
        SettingTile(
          icon: EtaIcons.arrowRight,
          title: l10n.settingsSidebarNavStyle,
          subtitle: l10n.settingsSidebarNavStyleDesc,
          trailing: SSegmented<String>(
            options: [
              SSegmentedOption('default', l10n.settingsSidebarNavStyleDefault),
              SSegmentedOption(
                'animated',
                l10n.settingsSidebarNavStyleAnimated,
              ),
            ],
            selected: prefs.sidebarNavStyle,
            onChanged: (v) => notifier.setSidebar(navStyle: v),
          ),
        ),
        SettingTile(
          icon: EtaIcons.listCheck2,
          title: l10n.settingsSidebarCustomize,
          subtitle: l10n.settingsSidebarCustomizeDesc,
          trailing: SButton(
            label: l10n.commonConfigure,
            variant: SButtonVariant.secondary,
            size: SButtonSize.small,
            onPressed: () => _editSidebar(context, prefs),
          ),
        ),
        SettingTile(
          icon: EtaIcons.magic2Outline,
          title: l10n.settingsRouteTransition,
          subtitle: l10n.settingsRouteTransitionDesc,
          trailing: SSegmented<String>(
            options: [
              SSegmentedOption('none', l10n.settingsRouteTransitionNone),
              SSegmentedOption('fade', l10n.settingsRouteTransitionFade),
              SSegmentedOption('slide', l10n.settingsRouteTransitionSlide),
              SSegmentedOption('zoom', l10n.settingsRouteTransitionZoom),
            ],
            selected: prefs.routeTransition,
            onChanged: (v) => notifier.setRouteTransition(v),
          ),
        ),
      ],
    );
  }

  Widget _buildUiMetricsSection(AppLocalizations l10n, AppPrefs prefs, AppPrefsNotifier notifier) {
    return SettingSection(
      title: l10n.settingsSectionLayout,
      children: [
        SettingTile(
          icon: EtaIcons.menu,
          title: l10n.settingsUiDensity,
          subtitle: l10n.settingsUiDensityDesc,
          trailing: SSegmented<String>(
            options: [
              SSegmentedOption('comfortable', l10n.settingsUiDensityComfortable),
              SSegmentedOption('compact', l10n.settingsUiDensityCompact),
            ],
            selected: prefs.uiDensity,
            onChanged: (v) => notifier.setUiDensity(v),
          ),
        ),
        SettingSliderTile(
          icon: EtaIcons.square,
          title: l10n.settingsUiRadiusScale,
          subtitle: l10n.settingsUiRadiusScaleDesc(
            scale: prefs.uiRadiusScale.toStringAsFixed(1),
          ),
          value: prefs.uiRadiusScale,
          min: 0.5,
          max: 1.5,
          divisions: 10,
          label: '${prefs.uiRadiusScale.toStringAsFixed(1)}×',
          onChanged: (v) => notifier.setUiRadiusScale(v),
        ),
      ],
    );
  }

  Widget _buildPresetSection(
    AppLocalizations l10n,
    AppPrefs prefs,
    AppPrefsNotifier notifier,
  ) {
    String labelOf(String id) => switch (id) {
      'default' => l10n.settingsAppearancePresetDefault,
      'minimal' => l10n.settingsAppearancePresetMinimal,
      'immersive' => l10n.settingsAppearancePresetImmersive,
      'vinyl' => l10n.settingsAppearancePresetVinyl,
      'highContrast' => l10n.settingsAppearancePresetHighContrast,
      _ => id,
    };
    final custom = prefs.customAppearancePresets;
    return SettingSection(
      title: l10n.settingsAppearancePreset,
      note: l10n.settingsAppearancePresetDesc,
      children: [
        SettingTile(
          icon: EtaIcons.magic2Outline,
          title: l10n.settingsAppearancePreset,
          subtitle: l10n.settingsAppearancePresetDesc,
          trailing: DropdownButton<String>(
            value: null,
            hint: Text(
              l10n.settingsAppearancePresetApply,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
            isDense: true,
            underline: const SizedBox.shrink(),
            borderRadius: BorderRadius.circular(10),
            onChanged: (v) {
              if (v == null) return;
              Map<String, dynamic>? preset;
              if (v.startsWith('builtin:')) {
                final id = v.substring(8);
                for (final p in builtinAppearancePresets) {
                  if (p.id == id) {
                    preset = Map<String, dynamic>.from(p.data);
                    break;
                  }
                }
              } else if (v.startsWith('custom:')) {
                final idx = int.tryParse(v.substring(7));
                if (idx != null && idx >= 0 && idx < custom.length) {
                  preset = Map<String, dynamic>.from(custom[idx]);
                }
              }
              if (preset == null) return;
              notifier.setAppearancePresetData(
                applyAppearancePresetToData(prefs.data, preset),
              );
              toastController.show(l10n.settingsAppearancePresetSaved(name: l10n.settingsAppearancePreset));
            },
            items: [
              for (final p in builtinAppearancePresets)
                DropdownMenuItem(
                  value: 'builtin:${p.id}',
                  child: Text(labelOf(p.id)),
                ),
              for (var i = 0; i < custom.length; i++)
                DropdownMenuItem(
                  value: 'custom:$i',
                  child: Text(
                    (custom[i]['__name'] as String?) ?? '${l10n.settingsAppearancePresetSave} ${i + 1}',
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              TextButton(
                onPressed: () {
                  final name =
                      '${l10n.settingsAppearancePresetSave} ${custom.length + 1}';
                  final map = <String, dynamic>{
                    '__name': name,
                    ...snapshotAppearance(prefs),
                  };
                  notifier.setCustomAppearancePresets([...custom, map]);
                  toastController.show(l10n.settingsAppearancePresetSaved(name: name));
                },
                child: Text(l10n.settingsAppearancePresetSave),
              ),
              TextButton(
                onPressed: () async {
                  await Clipboard.setData(
                    ClipboardData(text: jsonEncode(snapshotAppearance(prefs))),
                  );
                  toastController.show(l10n.settingsAppearancePresetExported);
                },
                child: Text(l10n.settingsAppearancePresetExport),
              ),
              TextButton(
                onPressed: () async {
                  final data = await Clipboard.getData(Clipboard.kTextPlain);
                  try {
                    final decoded = jsonDecode(data?.text ?? '');
                    if (decoded is! Map) throw const FormatException();
                    final map = decoded.map(
                      (k, v) => MapEntry(k.toString(), v),
                    );
                    final name =
                        '${l10n.settingsAppearancePresetImport} ${custom.length + 1}';
                    notifier.setCustomAppearancePresets([
                      ...custom,
                      <String, dynamic>{'__name': name, ...map},
                    ]);
                    toastController.show(l10n.settingsAppearancePresetSaved(name: name));
                  } catch (_) {
                    toastController.show(
                      l10n.settingsAppearancePresetImportFailed,
                      type: ToastType.error,
                    );
                  }
                },
                child: Text(l10n.settingsAppearancePresetImport),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFontSection(AppLocalizations l10n) {
    return SettingSection(
      title: l10n.settingsSectionFont,
      children: [
        SettingTile(
          icon: EtaIcons.fontOutline,
          title: l10n.settingsFontTitle,
          subtitle: l10n.settingsFontMiSans,
          trailing: const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _buildLanguageSection(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
  ) {
    return SettingSection(
      title: l10n.settingsSectionLanguage,
      children: [
        SettingTile(
          icon: EtaIcons.translateOutline,
          title: l10n.settingsLanguageTitle,
          subtitle: l10n.settingsLanguageDesc,
          trailing: _languageDropdown(scheme, prefs.locale, l10n),
        ),
      ],
    );
  }

  Widget _buildCoverSection(
    AppLocalizations l10n,
    AppPrefs prefs,
    AppPrefsNotifier notifier,
  ) {
    return SettingSection(
      title: l10n.settingsSectionCover,
      children: [
        SettingTile(
          icon: EtaIcons.square,
          title: l10n.settingsCoverRadius,
          subtitle: prefs.coverRadius == 0
              ? l10n.settingsCoverRadiusSharp
              : l10n.settingsCoverRadiusPx(radius: prefs.coverRadius.round()),
          trailing: SSegmented<double>(
            options: [
              SSegmentedOption(0, l10n.settingsCoverRadiusSharpLabel),
              SSegmentedOption(8, l10n.settingsCoverRadiusRoundedLabel),
              SSegmentedOption(12, l10n.settingsCoverRadiusLargeLabel),
            ],
            selected: prefs.coverRadius,
            onChanged: (v) => notifier.setCoverRadius(v),
          ),
        ),
      ],
    );
  }

  Widget _buildWeatherSection(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
    AppPrefsNotifier notifier,
  ) {
    return SettingSection(
      title: l10n.settingsSectionWeather,
      note: l10n.settingsWeatherNote,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.sunOutline,
          title: l10n.settingsWeather,
          subtitle: l10n.settingsWeatherDesc,
          value: prefs.weatherEnabled,
          onChanged: (v) => _setWeatherEnabled(context, l10n, notifier, v),
        ),
        if (prefs.weatherEnabled) ...[
          SettingSwitchTile(
            icon: EtaIcons.aimingOutline,
            title: l10n.settingsWeatherAutoLocate,
            subtitle: l10n.settingsWeatherAutoLocateDesc,
            value: prefs.weatherAutoLocate,
            onChanged: (v) => _setWeatherAutoLocate(context, l10n, notifier, v),
          ),
          if (prefs.weatherAutoLocate)
            SettingTile(
              icon: EtaIcons.aimingOutline,
              title: l10n.settingsWeatherLocateSource,
              subtitle: l10n.settingsWeatherLocateSourceDesc,
              trailing: SSegmented<String>(
                options: [
                  SSegmentedOption('ip', l10n.settingsWeatherLocateSourceIp),
                  SSegmentedOption(
                    'system',
                    l10n.settingsWeatherLocateSourceSystem,
                  ),
                ],
                selected: prefs.weatherLocateSource,
                onChanged: (v) =>
                    _setWeatherLocateSource(context, l10n, notifier, v),
              ),
            ),
          _weatherCityField(scheme, l10n, notifier),
        ],
      ],
    );
  }
}
