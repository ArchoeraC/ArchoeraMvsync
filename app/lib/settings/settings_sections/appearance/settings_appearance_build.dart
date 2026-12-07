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
        // Linux 专属：原生 Wayland 渲染异常时改走 XWayland（下次启动生效）。
        // 偏好落在数据目录的标记文件里，由原生 runner 在 GTK 初始化前读取，
        // 因此本次运行不会立即切换；无 DISPLAY 的会话由 runner 自动回退。
        if (Platform.isLinux)
          SettingSwitchTile(
            icon: EtaIcons.monitorOutline,
            title: l10n.settingsLinuxX11Launch,
            subtitle: l10n.settingsLinuxX11LaunchDesc,
            value: _x11Launch,
            onChanged: (on) {
              final ok = setLinuxBackendPreference(
                on ? linuxBackendX11 : linuxBackendAuto,
              );
              if (ok) {
                _rebuild(() => _x11Launch = on);
              } else if (mounted) {
                // 写入失败时不改开关状态：偏好文件才是权威，界面不能谎报。
                toast(
                  context.l10n.settingsLinuxX11LaunchFailed,
                  type: ToastType.error,
                );
              }
            },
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
