// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_dialog.dart';

/// 左侧分类导航：分类列表项与分类内容体。
extension _SettingsDialogCategoryNav on _SettingsDialogState {
  Widget _buildCategoryItem(
    ColorScheme scheme,
    SettingsCategory cat,
    AppLocalizations l10n,
    SidebarNavStyle navStyle,
  ) {
    final selected = _category == cat;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: AnimatedContainer(
        key: _catKeys[cat] ??= GlobalKey(),
        duration: animDuration(context, const Duration(milliseconds: 150)),
        curve: Curves.easeOut,
        decoration: BoxDecoration(
          color: selected
              ? scheme.primary.withValues(alpha: 0.10)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            hoverColor: selected
                ? Colors.transparent
                : scheme.onSurface.withValues(alpha: 0.05),
            onTap: () => _setCategory(cat),
            child: SizedBox(
              height: 40,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Positioned(
                    left: 0,
                    top: 10,
                    bottom: 10,
                    child: AnimatedContainer(
                      duration: animDuration(
                        context,
                        const Duration(milliseconds: 150),
                      ),
                      width: 3,
                      decoration: BoxDecoration(
                        color: !navStyle.slidingIndicator && selected
                            ? scheme.primary
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 16),
                    child: Row(
                      children: [
                        Icon(
                          cat.icon,
                          size: 18,
                          color: selected ? scheme.primary : scheme.onSurface,
                        ),
                        const SizedBox(width: 12),
                        Flexible(
                          child: Text(
                            cat.label(l10n),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: selected
                                  ? scheme.primary
                                  : scheme.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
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
