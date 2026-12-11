// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_dialog.dart';

/// 左侧分类导航：分类列表项与分类内容体。
extension _SettingsDialogCategoryNav on _SettingsDialogState {
  Widget _buildCategoryItem(
    SettingsCategory cat,
    AppLocalizations l10n,
    SidebarNavStyle navStyle,
  ) {
    return NavItemRow(
      spec: NavItemRowSpec(
        label: cat.label(l10n),
        icon: cat.icon,
        selected: _category == cat,
        onTap: () => _setCategory(cat),
        anchorKey: _catKeys[cat] ??= GlobalKey(),
      ),
      indicatorHidden: navStyle.slidingIndicator,
      iconSize: 18,
      leadingPadding: 16,
      labelStyle: const TextStyle(fontSize: 13.5),
      duration: const Duration(milliseconds: 150),
      indicatorCurve: Curves.linear,
    );
  }

  Widget _buildCategoryBody(
    ColorScheme scheme,
    AppLocalizations l10n,
    String phase,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _category.label(l10n),
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: scheme.onSurface,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          _category.subtitle(l10n),
          style: TextStyle(
            fontSize: 12,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
          ),
        ),
        const SizedBox(height: 18),
        Expanded(
          child: InkClip(
            child: SingleChildScrollView(
              controller: _contentScrollFor(phase),
              child: switch (_category) {
                SettingsCategory.appearance => const AppearanceSection(),
                SettingsCategory.playback => const PlaybackSection(),
                SettingsCategory.audioEffects => const AudioEffectsSection(),
                SettingsCategory.shortcuts => const ShortcutsSection(),
                SettingsCategory.lyrics => const LyricsSection(),
                SettingsCategory.preset => const PresetSection(),
                SettingsCategory.render => RenderSection(),
                SettingsCategory.download => const DownloadSection(),
                SettingsCategory.storage => const Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    CacheSection(),
                    HistorySection(),
                    StorageSection(),
                    SecuritySection(),
                  ],
                ),
                SettingsCategory.scrape => const ScrapeSection(),
                SettingsCategory.scanner => const ScansSection(),
                SettingsCategory.searchIndex => const SearchSection(),
                SettingsCategory.mediaSource => StreamingServerList(),
                SettingsCategory.mcp => const McpSection(),
                SettingsCategory.about => AboutSection(
                  version: _version,
                  devHolding: _devHolding,
                  devHoldProgress: _devHoldProgress,
                  eggUnlocked: _eggUnlocked,
                  onDevHoldStart: _startDevHold,
                  onDevHoldCancel: _cancelDevHold,
                ),
                SettingsCategory.developer => DeveloperSection(
                  onDeveloperDisabled: () {
                    if (mounted) _setCategory(SettingsCategory.about);
                  },
                ),
              },
            ),
          ),
        ),
      ],
    );
  }
}
