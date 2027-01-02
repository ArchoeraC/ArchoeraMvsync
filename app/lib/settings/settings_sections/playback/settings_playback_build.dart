// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

extension _PlaybackBuildSections on _PlaybackSectionState {
  Widget _buildAudioSection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsSectionAudio,
      children: [
        SettingSwitchTile(
          icon: prefs.passthrough
              ? EtaIcons.highQualityOutline
              : EtaIcons.transfer,
          title: l10n.settingsPassthrough,
          subtitle: prefs.passthrough
              ? l10n.settingsPassthroughOn
              : l10n.settingsPassthroughOff,
          value: prefs.passthrough,
          onChanged: (value) {
            ref.read(appPrefsProvider.notifier).setPassthrough(value);
            ref.read(playbackProvider.notifier).reload();
          },
        ),
      ],
    );
  }

  Widget _buildSinkSection(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
  ) {
    return SettingSection(
      title: l10n.settingsOutputDevice,
      note: l10n.settingsOutputDeviceSectionNote,
      children: _buildSinkRows(scheme, l10n, prefs),
    );
  }

  Widget _buildEngineSection(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
  ) {
    return SettingSection(
      title: l10n.settingsEngine,
      note: l10n.settingsEngineNote,
      children: [
        _EngineOptionTile(
          icon: EtaIcons.stopwatchOutline,
          title: 'FFmpeg',
          desc: l10n.settingsEngineFfmpegDesc,
          selected: prefs.engine == 'stable',
          busy: _engineBusy,
          onTap: () => _selectEngine('stable'),
        ),
        _EngineOptionTile(
          icon: EtaIcons.flaskOutline,
          title: 'EraAudio',
          desc: l10n.settingsEngineEraAudioDesc,
          badges: [
            (text: l10n.settingsEngineBeta, color: scheme.error),
          ],
          selected: prefs.engine == 'eraudio',
          busy: _engineBusy,
          onTap: () => _selectEngine('eraudio'),
        ),
        if (prefs.engine == 'eraudio')
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(EtaIcons.asterisk, size: 14, color: scheme.error),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    l10n.settingsEngineEraAudioNote,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildMemorySection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsMemoryPlaySection,
      note: prefs.engineMemoryPlay ? null : l10n.settingsMemoryFileModeNote,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.memoryStickOutline,
          title: l10n.settingsMemoryPlayTitle,
          subtitle: prefs.engineMemoryPlay
              ? l10n.settingsMemoryPlayOn
              : l10n.settingsMemoryPlayOff,
          value: prefs.engineMemoryPlay,
          onChanged: (value) => ref
              .read(appPrefsProvider.notifier)
              .setEngineMemory(enabled: value),
        ),
        if (prefs.engineMemoryPlay) ...[
          _MemoryPolicyTile(
            label: l10n.settingsMemoryPolicyAuto,
            subtitle: l10n.settingsMemoryPolicyAutoSub,
            selected: prefs.pcmMemPolicy == 'auto',
            onTap: () => ref
                .read(appPrefsProvider.notifier)
                .setEngineMemory(policy: 'auto'),
          ),
          _MemoryPolicyTile(
            label: l10n.settingsMemoryPolicyLimit,
            subtitle:
                '${prefs.pcmMemLimitMb} MB · '
                '${l10n.settingsMemoryLimitHint}',
            selected: prefs.pcmMemPolicy == 'limit',
            onTap: () => _pickMemoryLimitMb(prefs.pcmMemLimitMb),
          ),
          _MemoryPolicyTile(
            label: l10n.settingsMemoryPolicyUnlimited,
            subtitle: l10n.settingsMemoryPolicyUnlimitedSub,
            selected: prefs.pcmMemPolicy == 'unlimited',
            onTap: _pickMemoryUnlimited,
          ),
        ],
      ],
    );
  }

  Widget _buildSessionMemorySection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsSectionMemory,
      children: [
        SettingSwitchTile(
          icon: prefs.sessionMemory ? EtaIcons.history : EtaIcons.history,
          title: l10n.settingsSessionMemory,
          subtitle: prefs.sessionMemory
              ? l10n.settingsSessionMemoryOn
              : l10n.settingsSessionMemoryOff,
          value: prefs.sessionMemory,
          onChanged: (value) =>
              ref.read(appPrefsProvider.notifier).setMemoryEnabled(value),
        ),
        SettingSwitchTile(
          icon: prefs.autoPlayOnLaunch
              ? EtaIcons.playCircleOutline
              : EtaIcons.pauseCircleOutline,
          title: l10n.settingsAutoPlay,
          subtitle: !prefs.sessionMemory
              ? l10n.settingsAutoPlayNeedMemory
              : prefs.autoPlayOnLaunch
              ? l10n.settingsAutoPlayOn
              : l10n.settingsAutoPlayOff,
          value: prefs.sessionMemory && prefs.autoPlayOnLaunch,
          onChanged: prefs.sessionMemory
              ? (value) => ref
                    .read(appPrefsProvider.notifier)
                    .setAutoPlayOnLaunch(value)
              : null,
        ),
      ],
    );
  }

  Widget _buildCloseSection(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
  ) {
    return SettingSection(
      title: l10n.settingsSectionClose,
      children: [
        SettingTile(
          icon: EtaIcons.powerOutline,
          title: l10n.settingsCloseBehavior,
          subtitle: switch (prefs.closeBehavior) {
            'background' => l10n.settingsCloseBehaviorBackground,
            'quit' => l10n.settingsCloseBehaviorQuit,
            _ => l10n.settingsCloseBehaviorAsk,
          },
          trailing: DropdownButton<String>(
            value: prefs.closeBehavior,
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
              ref.read(appPrefsProvider.notifier).setCloseBehavior(v);
            },
            items: [
              DropdownMenuItem(
                value: 'ask',
                child: Text(l10n.settingsCloseBehaviorAsk),
              ),
              DropdownMenuItem(
                value: 'background',
                child: Text(l10n.settingsCloseBehaviorBackground),
              ),
              DropdownMenuItem(
                value: 'quit',
                child: Text(l10n.settingsCloseBehaviorQuit),
              ),
            ],
          ),
        ),
        SettingSliderTile(
          icon: EtaIcons.stopwatchOutline,
          title: l10n.settingsShutdownNotice,
          subtitle: l10n.settingsShutdownNoticeDesc,
          value: prefs.shutdownNoticeSeconds.toDouble(),
          min: kShutdownNoticeMin.toDouble(),
          max: kShutdownNoticeMax.toDouble(),
          divisions: kShutdownNoticeMax - kShutdownNoticeMin,
          label: l10n.settingsShutdownNoticeValue(
            seconds: prefs.shutdownNoticeSeconds,
          ),
          onChanged: (v) => ref
              .read(appPrefsProvider.notifier)
              .setShutdownNoticeSeconds(v.round()),
        ),
      ],
    );
  }

  Widget _buildSleepSection(AppLocalizations l10n, AppPrefs prefs) {
    return SettingSection(
      title: l10n.settingsSectionSleepTimer,
      children: [
        SettingTile(
          icon: EtaIcons.stopwatchOutline,
          title: l10n.sleepTimerPresets,
          subtitle: prefs.sleepTimerPresets.isEmpty
              ? l10n.sleepTimerPresetsEmpty
              : prefs.sleepTimerPresets
                    .map((m) => l10n.sleepTimerMinutes(minutes: m))
                    .join(' · '),
          trailing: TextButton(
            onPressed: _editSleepTimerPresets,
            child: Text(l10n.sleepTimerPresetsEdit),
          ),
        ),
      ],
    );
  }
}
