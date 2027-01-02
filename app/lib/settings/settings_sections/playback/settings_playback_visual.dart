// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

extension _PlaybackVisualSections on _PlaybackSectionState {
  Widget _buildExperienceSection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsSectionExperience,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.fullscreen,
          title: l10n.settingsAutoImmersive,
          subtitle: l10n.settingsAutoImmersiveDesc,
          value: prefs.autoImmersive,
          onChanged: (value) =>
              ref.read(appPrefsProvider.notifier).setAutoImmersive(value),
        ),
        SettingSwitchTile(
          icon: EtaIcons.music,
          title: l10n.settingsCrossfade,
          subtitle: l10n.settingsCrossfadeDesc,
          value: prefs.crossfadeEnabled,
          onChanged: (value) =>
              ref.read(appPrefsProvider.notifier).setCrossfade(enabled: value),
        ),
        if (prefs.crossfadeEnabled)
          SettingSliderTile(
            icon: EtaIcons.stopwatchOutline,
            title: l10n.settingsCrossfadeDuration,
            subtitle:
                '${(prefs.crossfadeDurationMs / 1000).toStringAsFixed(1)} s',
            value: prefs.crossfadeDurationMs.toDouble(),
            min: 100,
            max: 2000,
            divisions: 38,
            label: '${prefs.crossfadeDurationMs} ms',
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setCrossfade(durationMs: v.round()),
          ),
      ],
    );
  }

  Widget _buildSystemSection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsSectionSystem,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.serverOutline,
          title: l10n.settingsMediaSession,
          subtitle: l10n.settingsMediaSessionDesc,
          value: prefs.mediaSessionEnabled,
          onChanged: (value) =>
              ref.read(appPrefsProvider.notifier).setMediaSession(value),
        ),
        const _ProtocolRegisterTile(),
      ],
    );
  }

  Widget _buildTransitionSection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsTransitionStyle,
      children: [
        SettingTile(
          icon: EtaIcons.magic2Outline,
          title: l10n.settingsTransitionStyle,
          subtitle: l10n.settingsTransitionStyleDesc,
          trailing: DropdownButton<String>(
            value: prefs.transitionStyle,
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
              ref.read(appPrefsProvider.notifier).setTransitionStyle(v);
            },
            items: [
              DropdownMenuItem(
                value: 'scale',
                child: Text(l10n.settingsTransitionStyleScale),
              ),
              DropdownMenuItem(
                value: 'slide',
                child: Text(l10n.settingsTransitionStyleSlide),
              ),
              DropdownMenuItem(
                value: 'fade',
                child: Text(l10n.settingsTransitionStyleFade),
              ),
              DropdownMenuItem(
                value: 'zoom',
                child: Text(l10n.settingsTransitionStyleZoom),
              ),
              DropdownMenuItem(
                value: 'blur',
                child: Text(l10n.settingsTransitionStyleBlur),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPlayerBackgroundTypeTile(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
  ) {
    return SettingTile(
      icon: EtaIcons.drop,
      title: l10n.settingsPlayerBackground,
      subtitle: l10n.settingsPlayerBackgroundDesc,
      trailing: DropdownButton<String>(
        value: prefs.playerBgType,
        isDense: true,
        underline: const SizedBox.shrink(),
        borderRadius: BorderRadius.circular(10),
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
        ),
        icon: Icon(EtaIcons.downSmall, color: scheme.onSurfaceVariant),
        onChanged: (v) {
          if (v == null) return;
          ref.read(appPrefsProvider.notifier).setPlayerBackground(type: v);
        },
        items: [
          DropdownMenuItem(
            value: 'gradient',
            child: Text(l10n.settingsPlayerBgGradient),
          ),
          DropdownMenuItem(
            value: 'blur',
            child: Text(l10n.settingsPlayerBgBlur),
          ),
          DropdownMenuItem(
            value: 'solid',
            child: Text(l10n.settingsPlayerBgSolid),
          ),
          DropdownMenuItem(
            value: 'ripple',
            child: Text(l10n.settingsPlayerBgRipple),
          ),
          DropdownMenuItem(
            value: 'fluid',
            child: Text(l10n.settingsPlayerBgFluid),
          ),
          DropdownMenuItem(
            value: 'titanium',
            child: Text(l10n.settingsPlayerBgTitanium),
          ),
          DropdownMenuItem(
            value: 'coverTone',
            child: Text(l10n.settingsPlayerBgCoverTone),
          ),
          DropdownMenuItem(
            value: 'coverGradient',
            child: Text(l10n.settingsPlayerBgCoverGradient),
          ),
          DropdownMenuItem(
            value: 'hybrid',
            child: Text(l10n.settingsPlayerBgHybrid),
          ),
        ],
      ),
    );
  }

  Widget _buildPlayerBackgroundSection(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
  ) {
    return SettingSection(
      title: l10n.settingsPlayerBackground,
      children: [
        _buildPlayerBackgroundTypeTile(scheme, l10n, prefs),
        if (prefs.playerBgType == 'ripple') ...[
          SettingSliderTile(
            icon: EtaIcons.drop,
            title: l10n.settingsPlayerBgRippleSpeed,
            subtitle: l10n.settingsPlayerBgRippleSpeedDesc(
              speed: prefs.playerBgRippleSpeed.toStringAsFixed(1),
            ),
            value: prefs.playerBgRippleSpeed,
            min: 1,
            max: 6,
            divisions: 10,
            label: prefs.playerBgRippleSpeed.toStringAsFixed(1),
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(rippleSpeed: v),
          ),
          SettingSwitchTile(
            icon: prefs.adaptiveRenderQuality
                ? EtaIcons.dashboard4Outline
                : EtaIcons.dashboard3,
            title: l10n.settingsAdaptiveRenderQuality,
            subtitle: prefs.adaptiveRenderQuality
                ? l10n.settingsAdaptiveRenderQualityOn
                : l10n.settingsAdaptiveRenderQualityOff,
            value: prefs.adaptiveRenderQuality,
            onChanged: (value) => ref
                .read(appPrefsProvider.notifier)
                .setAdaptiveRenderQuality(value),
          ),
        ],
        if (prefs.playerBgType == 'fluid' ||
            prefs.playerBgType == 'titanium' ||
            prefs.playerBgType == 'hybrid') ...[
          SettingSliderTile(
            icon: EtaIcons.transfer,
            title: l10n.settingsPlayerBgFlowSpeed,
            subtitle: l10n.settingsPlayerBgFlowSpeedDesc(
              speed: prefs.playerBgFlowSpeed.toStringAsFixed(1),
            ),
            value: prefs.playerBgFlowSpeed,
            min: 0.1,
            max: 10,
            divisions: 99,
            label: prefs.playerBgFlowSpeed.toStringAsFixed(1),
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(flowSpeed: v),
          ),
          SettingSliderTile(
            icon: EtaIcons.dashboard4Outline,
            title: l10n.settingsPlayerBgRenderScale,
            subtitle: l10n.settingsPlayerBgRenderScaleDesc(
              scale: prefs.playerBgRenderScale.toStringAsFixed(1),
            ),
            value: prefs.playerBgRenderScale,
            min: 0.5,
            max: 2,
            divisions: 15,
            label: '${prefs.playerBgRenderScale.toStringAsFixed(1)}×',
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(renderScale: v),
          ),
          SettingSliderTile(
            icon: EtaIcons.stopwatchOutline,
            title: l10n.settingsPlayerBgFps,
            subtitle: l10n.settingsPlayerBgFpsDesc(
              fps: prefs.playerBgFps.toString(),
            ),
            value: prefs.playerBgFps.toDouble(),
            min: 24,
            max: 120,
            divisions: 48,
            label: '${prefs.playerBgFps} FPS',
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(fps: v.round()),
          ),
          SettingSwitchTile(
            icon: EtaIcons.bedtimeOffOutline,
            title: l10n.settingsPlayerBgFreezeOnPause,
            subtitle: prefs.playerBgFreezeOnPause
                ? l10n.settingsPlayerBgFreezeOnPauseOn
                : l10n.settingsPlayerBgFreezeOnPauseOff,
            value: prefs.playerBgFreezeOnPause,
            onChanged: (value) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(freezeOnPause: value),
          ),
          SettingSwitchTile(
            icon: prefs.playerBgBeat
                ? EtaIcons.soundLine
                : EtaIcons.soundLineOutline,
            title: l10n.settingsPlayerBgBeat,
            subtitle: prefs.playerBgBeat
                ? l10n.settingsPlayerBgBeatOn
                : l10n.settingsPlayerBgBeatOff,
            value: prefs.playerBgBeat,
            onChanged: (value) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(beat: value),
          ),
        ],
        if (prefs.playerBgType == 'titanium') ...[
          SettingTile(
            icon: EtaIcons.paletteOutline,
            title: l10n.settingsPlayerBgTitaniumPaletteAlgorithm,
            subtitle: l10n.settingsPlayerBgTitaniumPaletteAlgorithmDesc,
            trailing: DropdownButton<String>(
              value: prefs.playerBgTitaniumPaletteAlgorithm,
              isDense: true,
              underline: const SizedBox.shrink(),
              borderRadius: BorderRadius.circular(10),
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
              icon: Icon(EtaIcons.downSmall, color: scheme.onSurfaceVariant),
              onChanged: (v) {
                if (v == null) return;
                ref
                    .read(appPrefsProvider.notifier)
                    .setPlayerBackground(titaniumPaletteAlgorithm: v);
              },
              items: [
                DropdownMenuItem(
                  value: 'auto',
                  child: Text(l10n.settingsPlayerBgTitaniumPaletteAuto),
                ),
                DropdownMenuItem(
                  value: 'kmeans',
                  child: Text(l10n.settingsPlayerBgTitaniumPaletteKMeans),
                ),
                DropdownMenuItem(
                  value: 'octtree',
                  child: Text(l10n.settingsPlayerBgTitaniumPaletteOctTree),
                ),
              ],
            ),
          ),
          SettingSliderTile(
            icon: EtaIcons.magic2Outline,
            title: l10n.settingsPlayerBgTitaniumGrain,
            subtitle: '${(prefs.playerBgTitaniumGrain * 100).round()}%',
            value: prefs.playerBgTitaniumGrain,
            min: 0,
            max: 1,
            divisions: 100,
            label: '${(prefs.playerBgTitaniumGrain * 100).round()}%',
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(titaniumGrain: v),
          ),
          SettingSliderTile(
            icon: EtaIcons.starOutline,
            title: l10n.settingsPlayerBgTitaniumSparkle,
            subtitle: '${(prefs.playerBgTitaniumSparkle * 100).round()}%',
            value: prefs.playerBgTitaniumSparkle,
            min: 0,
            max: 1,
            divisions: 100,
            label: '${(prefs.playerBgTitaniumSparkle * 100).round()}%',
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(titaniumSparkle: v),
          ),
          SettingSliderTile(
            icon: EtaIcons.sunOutline,
            title: l10n.settingsPlayerBgTitaniumSheen,
            subtitle: '${(prefs.playerBgTitaniumSheen * 100).round()}%',
            value: prefs.playerBgTitaniumSheen,
            min: 0,
            max: 1,
            divisions: 100,
            label: '${(prefs.playerBgTitaniumSheen * 100).round()}%',
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(titaniumSheen: v),
          ),
          SettingSliderTile(
            icon: EtaIcons.drop,
            title: l10n.settingsPlayerBgTitaniumMetalness,
            subtitle: '${(prefs.playerBgTitaniumMetalness * 100).round()}%',
            value: prefs.playerBgTitaniumMetalness,
            min: 0,
            max: 1,
            divisions: 100,
            label: '${(prefs.playerBgTitaniumMetalness * 100).round()}%',
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(titaniumMetalness: v),
          ),
          SettingSliderTile(
            icon: EtaIcons.stopwatchOutline,
            title: l10n.settingsPlayerBgTitaniumCrestShiftMs,
            subtitle: l10n.settingsPlayerBgTitaniumCrestShiftMsDesc(
              ms: prefs.playerBgTitaniumCrestShiftMs,
            ),
            value: prefs.playerBgTitaniumCrestShiftMs.toDouble(),
            min: 300,
            max: 6000,
            divisions: 57,
            label: '${prefs.playerBgTitaniumCrestShiftMs} ms',
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(titaniumCrestShiftMs: v.round()),
          ),
          SettingSwitchTile(
            icon: EtaIcons.magic2Outline,
            title: l10n.settingsPlayerBgTitaniumDithering,
            subtitle: l10n.settingsPlayerBgTitaniumDitheringDesc,
            value: prefs.playerBgTitaniumDithering,
            onChanged: (value) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(titaniumDithering: value),
          ),
        ],
        if (prefs.playerBgType == 'fluid') ...[
          SettingTile(
            icon: EtaIcons.paletteOutline,
            title: l10n.settingsPlayerBgFluidRenderer,
            subtitle: switch (prefs.playerBgFluidRenderer) {
              'isolation' => l10n.settingsPlayerBgFluidRendererIsolation,
              'twist' => l10n.settingsPlayerBgFluidRendererTwist,
              'aurora' => l10n.settingsPlayerBgFluidRendererAurora,
              'metaball' => l10n.settingsPlayerBgFluidRendererMetaball,
              'marbling' => l10n.settingsPlayerBgFluidRendererMarbling,
              _ => l10n.settingsPlayerBgFluidRendererMesh,
            },
            trailing: DropdownButton<String>(
              value: prefs.playerBgFluidRenderer,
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
                ref
                    .read(appPrefsProvider.notifier)
                    .setPlayerBackground(fluidRenderer: v);
              },
              items: [
                DropdownMenuItem(
                  value: 'mesh',
                  child: Text(l10n.settingsPlayerBgFluidRendererMesh),
                ),
                DropdownMenuItem(
                  value: 'isolation',
                  child: Text(l10n.settingsPlayerBgFluidRendererIsolation),
                ),
                DropdownMenuItem(
                  value: 'twist',
                  child: Text(l10n.settingsPlayerBgFluidRendererTwist),
                ),
                DropdownMenuItem(
                  value: 'aurora',
                  child: Text(l10n.settingsPlayerBgFluidRendererAurora),
                ),
                DropdownMenuItem(
                  value: 'metaball',
                  child: Text(l10n.settingsPlayerBgFluidRendererMetaball),
                ),
                DropdownMenuItem(
                  value: 'marbling',
                  child: Text(l10n.settingsPlayerBgFluidRendererMarbling),
                ),
              ],
            ),
          ),
        ],
        if (prefs.playerBgType == 'hybrid') ...[
          SettingTile(
            icon: EtaIcons.drop,
            title: l10n.settingsPlayerBgHybridEffect,
            subtitle: l10n.settingsPlayerBgHybrid,
            trailing: DropdownButton<String>(
              value: prefs.playerBgHybridEffect,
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
                ref
                    .read(appPrefsProvider.notifier)
                    .setPlayerBackground(hybridEffect: v);
              },
              items: [
                DropdownMenuItem(
                  value: 'titanium',
                  child: Text(l10n.settingsPlayerBgHybridEffectTitanium),
                ),
                DropdownMenuItem(
                  value: 'fluid',
                  child: Text(l10n.settingsPlayerBgHybridEffectFluid),
                ),
                DropdownMenuItem(
                  value: 'ripple',
                  child: Text(l10n.settingsPlayerBgHybridEffectRipple),
                ),
              ],
            ),
          ),
          SettingSliderTile(
            icon: EtaIcons.moonOutline,
            title: l10n.settingsPlayerBgHybridOpacity,
            subtitle:
                '${(prefs.playerBgHybridOpacity * 100).round()}%',
            value: prefs.playerBgHybridOpacity,
            min: 0.1,
            max: 1,
            divisions: 90,
            label: '${(prefs.playerBgHybridOpacity * 100).round()}%',
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(hybridOpacity: v),
          ),
        ],
        if (prefs.playerBgType == 'blur' ||
            prefs.playerBgType == 'hybrid' ||
            prefs.playerBgType == 'fluid' ||
            prefs.playerBgType == 'titanium' ||
            prefs.playerBgType == 'ripple') ...[
          SettingSliderTile(
            icon: EtaIcons.moonOutline,
            title: l10n.settingsPlayerBgDim,
            subtitle: '${(prefs.playerBgDim * 100).round()}%',
            value: prefs.playerBgDim,
            min: 0,
            max: 0.9,
            divisions: 90,
            label: '${(prefs.playerBgDim * 100).round()}%',
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(dim: v),
          ),
          SettingSliderTile(
            icon: EtaIcons.blurOnOutline,
            title: l10n.settingsPlayerBgBlurRadius,
            subtitle: '${prefs.playerBgBlurRadius.round()} px',
            value: prefs.playerBgBlurRadius,
            min: 0,
            max: 80,
            divisions: 80,
            label: '${prefs.playerBgBlurRadius.round()} px',
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(blurRadius: v),
          ),
          SettingSliderTile(
            icon: EtaIcons.sunOutline,
            title: l10n.settingsPlayerBgSaturation,
            subtitle: prefs.playerBgSaturation.toStringAsFixed(2),
            value: prefs.playerBgSaturation,
            min: 0,
            max: 2,
            divisions: 40,
            label: prefs.playerBgSaturation.toStringAsFixed(2),
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(saturation: v),
          ),
        ],
        if (prefs.playerBgType == 'coverTone') ...[
          SettingSliderTile(
            icon: EtaIcons.sunOutline,
            title: l10n.settingsPlayerBgCoverToneContrast,
            subtitle: '${(prefs.playerBgCoverToneContrast * 100).round()}%',
            value: prefs.playerBgCoverToneContrast,
            min: 0,
            max: 1,
            divisions: 100,
            label: '${(prefs.playerBgCoverToneContrast * 100).round()}%',
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setPlayerBackground(coverToneContrast: v),
          ),
        ],
        SettingSliderTile(
          icon: EtaIcons.stopwatchOutline,
          title: l10n.settingsPlayerBgFadeMs,
          subtitle: '${prefs.playerBgFadeMs} ms',
          value: prefs.playerBgFadeMs.toDouble(),
          min: 0,
          max: 1000,
          divisions: 50,
          label: '${prefs.playerBgFadeMs} ms',
          onChanged: (v) => ref
              .read(appPrefsProvider.notifier)
              .setPlayerBackground(fadeMs: v.round()),
        ),
        SettingTile(
          icon: EtaIcons.magic2Outline,
          title: l10n.settingsPlayerBgFadeCurve,
          subtitle: prefs.playerBgFadeCurve,
          trailing: DropdownButton<String>(
            value: prefs.playerBgFadeCurve,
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
              ref
                  .read(appPrefsProvider.notifier)
                  .setPlayerBackground(fadeCurve: v);
            },
            items: [
              DropdownMenuItem(
                value: 'ease',
                child: Text(l10n.settingsPlayerBgFadeCurveEase),
              ),
              DropdownMenuItem(
                value: 'linear',
                child: Text(l10n.settingsPlayerBgFadeCurveLinear),
              ),
              DropdownMenuItem(
                value: 'easeIn',
                child: Text(l10n.settingsPlayerBgFadeCurveEaseIn),
              ),
              DropdownMenuItem(
                value: 'easeOut',
                child: Text(l10n.settingsPlayerBgFadeCurveEaseOut),
              ),
              DropdownMenuItem(
                value: 'easeInOut',
                child: Text(l10n.settingsPlayerBgFadeCurveEaseInOut),
              ),
            ],
          ),
        ),
        SettingTile(
          icon: EtaIcons.drop,
          title: l10n.settingsPlayerScrimPreset,
          subtitle: prefs.playerScrimPreset,
          trailing: DropdownButton<String>(
            value: prefs.playerScrimPreset,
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
              ref
                  .read(appPrefsProvider.notifier)
                  .setPlayerBackground(scrimPreset: v);
            },
            items: [
              DropdownMenuItem(
                value: 'auto',
                child: Text(l10n.settingsPlayerScrimPresetAuto),
              ),
              DropdownMenuItem(
                value: 'none',
                child: Text(l10n.settingsPlayerScrimPresetNone),
              ),
              DropdownMenuItem(
                value: 'subtle',
                child: Text(l10n.settingsPlayerScrimPresetSubtle),
              ),
              DropdownMenuItem(
                value: 'strong',
                child: Text(l10n.settingsPlayerScrimPresetStrong),
              ),
            ],
          ),
        ),
        SettingTile(
          icon: EtaIcons.square,
          title: l10n.settingsPlayerBgCoverStyle,
          subtitle: prefs.playerCoverStyle,
          trailing: DropdownButton<String>(
            value: prefs.playerCoverStyle,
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
              ref
                  .read(appPrefsProvider.notifier)
                  .setPlayerBackground(coverStyle: v);
            },
            items: [
              DropdownMenuItem(
                value: 'normal',
                child: Text(l10n.settingsPlayerBgCoverStyleNormal),
              ),
              DropdownMenuItem(
                value: 'vinyl',
                child: Text(l10n.settingsPlayerBgCoverStyleVinyl),
              ),
              DropdownMenuItem(
                value: 'cassette',
                child: Text(l10n.settingsPlayerBgCoverStyleCassette),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCoverLayoutSection(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
  ) {
    return SettingSection(
      title: l10n.settingsCoverLayout,
      note: l10n.settingsCoverLayoutDesc,
      children: [
        SettingTile(
          icon: EtaIcons.square,
          title: l10n.settingsCoverLayout,
          subtitle: l10n.settingsCoverLayoutDesc,
          // 三种布局起分段控件会过宽，改为与「播放页背景」一致的紧凑下拉。
          trailing: DropdownButton<String>(
            value: prefs.coverLayout,
            isDense: true,
            underline: const SizedBox.shrink(),
            borderRadius: BorderRadius.circular(10),
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
            icon: Icon(EtaIcons.downSmall, color: scheme.onSurfaceVariant),
            onChanged: (v) {
              if (v == null) return;
              ref.read(appPrefsProvider.notifier).setCoverLayout(layout: v);
            },
            items: [
              DropdownMenuItem(
                value: 'default',
                child: Text(l10n.settingsCoverLayoutDefault),
              ),
              DropdownMenuItem(
                value: 'fullscreen',
                child: Text(l10n.settingsCoverLayoutFullscreen),
              ),
              DropdownMenuItem(
                value: 'vutron',
                child: Text(l10n.settingsCoverLayoutVutron),
              ),
            ],
          ),
        ),
        SettingSliderTile(
          icon: EtaIcons.transferHorizontal,
          title: l10n.settingsCoverLyricRatio,
          subtitle: l10n.settingsCoverLyricRatioDesc,
          value: prefs.coverLyricRatio,
          min: 0.3,
          max: 0.6,
          divisions: 6,
          label: '${(prefs.coverLyricRatio * 100).round()}%',
          onChanged: (v) =>
              ref.read(appPrefsProvider.notifier).setCoverLayout(ratio: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.fullscreen,
          title: l10n.settingsAutoCenterCover,
          subtitle: l10n.settingsAutoCenterCoverDesc,
          value: prefs.autoCenterCover,
          onChanged: (v) =>
              ref.read(appPrefsProvider.notifier).setCoverLayout(autoCenter: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.paletteOutline,
          title: l10n.settingsFollowCoverColor,
          subtitle: l10n.settingsFollowCoverColorDesc,
          value: prefs.followCoverColor,
          onChanged: (v) => ref
              .read(appPrefsProvider.notifier)
              .setCoverLayout(followCoverColor: v),
        ),
      ],
    );
  }

  Widget _buildProgressSection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsSectionProgress,
      children: [
        SettingTile(
          icon: EtaIcons.chartVerticalOutline,
          title: l10n.settingsBarProgressStyle,
          subtitle: l10n.settingsBarProgressStyleDesc,
          trailing: SSegmented<String>(
            options: [
              SSegmentedOption('track', l10n.settingsBarProgressStyleTrack),
              SSegmentedOption('fill', l10n.settingsBarProgressStyleFill),
            ],
            selected: prefs.barProgressStyle,
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setProgressDisplay(barProgressStyle: v),
          ),
        ),
        SettingSwitchTile(
          icon: EtaIcons.informationOutline,
          title: l10n.settingsShowProgressTooltip,
          subtitle: l10n.settingsShowProgressTooltipDesc,
          value: prefs.showProgressTooltip,
          onChanged: (v) => ref
              .read(appPrefsProvider.notifier)
              .setProgressDisplay(showTooltip: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.fileMusicOutline,
          title: l10n.settingsShowProgressLyric,
          subtitle: l10n.settingsShowProgressLyricDesc,
          value: prefs.showProgressLyric,
          onChanged: (v) => ref
              .read(appPrefsProvider.notifier)
              .setProgressDisplay(showLyric: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.aimingOutline,
          title: l10n.settingsSnapToLyric,
          subtitle: l10n.settingsSnapToLyricDesc,
          value: prefs.snapToLyric,
          onChanged: (v) => ref
              .read(appPrefsProvider.notifier)
              .setProgressDisplay(snapToLyric: v),
        ),
        SettingTile(
          icon: EtaIcons.stopwatchOutline,
          title: l10n.settingsTimeFormat,
          subtitle: l10n.settingsTimeFormatDesc,
          trailing: SSegmented<String>(
            options: [
              SSegmentedOption(
                'current-total',
                l10n.settingsTimeFormatCurrentTotal,
              ),
              SSegmentedOption(
                'remaining-total',
                l10n.settingsTimeFormatRemainingTotal,
              ),
              SSegmentedOption(
                'current-remaining',
                l10n.settingsTimeFormatCurrentRemaining,
              ),
            ],
            selected: prefs.timeFormat,
            onChanged: (v) => ref
                .read(appPrefsProvider.notifier)
                .setProgressDisplay(timeFormat: v),
          ),
        ),
        SettingSwitchTile(
          icon: EtaIcons.serverOutline,
          title: l10n.settingsShowPlaybackSource,
          subtitle: l10n.settingsShowPlaybackSourceDesc,
          value: prefs.showPlaybackSource,
          onChanged: (v) => ref
              .read(appPrefsProvider.notifier)
              .setProgressDisplay(showSource: v),
        ),
      ],
    );
  }
}
