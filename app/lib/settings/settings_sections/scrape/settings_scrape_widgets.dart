// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

extension _ScrapeSectionWidgets on _ScrapeSectionState {
  Widget _buildOrganizePresets(
    AppLocalizations l10n,
    AppPrefsNotifier notifier,
  ) {
    final presets = <(String, String)>[
      (
        l10n.settingsScrapeOrganizePresetArtistAlbum,
        '{artist}/{album}/{track}. {title}.{ext}',
      ),
      (l10n.settingsScrapeOrganizePresetArtistOnly, '{artist}/{title}.{ext}'),
      (
        l10n.settingsScrapeOrganizePresetGenreArtistAlbum,
        '{genre}/{artist}/{album}/{track}. {title}.{ext}',
      ),
      (
        l10n.settingsScrapeOrganizePresetYearArtistAlbum,
        '{year}/{artist}/{album}/{track}. {title}.{ext}',
      ),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final p in presets)
            ActionChip(
              visualDensity: VisualDensity.compact,
              label: Text(p.$1, style: const TextStyle(fontSize: 11)),
              onPressed: () {
                _organizePatternCtrl.text = p.$2;
                notifier.setScrape(organizePattern: p.$2);
              },
            ),
        ],
      ),
    );
  }

  Widget _buildOrganizeStatus(
    ColorScheme scheme,
    AppLocalizations l10n,
    ScrapeState scrape,
  ) {
    final running = scrape.scraping;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (running) ...[
            if (scrape.percent != null) ...[
              LinearProgressIndicator(
                value: scrape.percent,
                minHeight: 4,
                borderRadius: BorderRadius.circular(2),
              ),
              const SizedBox(height: 8),
            ],
            Text(
              scrape.current.isEmpty
                  ? l10n.settingsOrganizeRunning
                  : scrape.current,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
          ] else
            Text(
              scrape.error != null
                  ? scrape.error!
                  : scrape.canceled
                  ? l10n.settingsScrapeCanceled
                  : l10n.settingsOrganizeDone(
                      moved: scrape.success,
                      skipped: scrape.skipped,
                      failed: scrape.failed,
                    ),
              style: TextStyle(
                fontSize: 12.5,
                color: scrape.error != null
                    ? scheme.error
                    : scheme.onSurfaceVariant,
              ),
            ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              _statChip(
                scheme,
                scheme.primary,
                l10n.settingsOrganizeMoved,
                scrape.success,
              ),
              _statChip(
                scheme,
                scheme.onSurfaceVariant,
                l10n.settingsOrganizeSkipped,
                scrape.skipped,
              ),
              _statChip(
                scheme,
                scheme.error,
                l10n.settingsOrganizeFailed,
                scrape.failed,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildScrapeStatus(
    ColorScheme scheme,
    AppLocalizations l10n,
    ScrapeState scrape,
    bool dirsReady,
  ) {
    if (scrape.scraping) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (scrape.percent != null) ...[
              LinearProgressIndicator(
                value: scrape.percent,
                minHeight: 4,
                borderRadius: BorderRadius.circular(2),
              ),
              const SizedBox(height: 10),
            ],
            Text(
              scrape.current.isEmpty
                  ? l10n.settingsScrapeScanning
                  : l10n.settingsScrapeCurrent(file: scrape.current),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 14,
              runSpacing: 4,
              children: [
                _statChip(
                  scheme,
                  scheme.primary,
                  l10n.settingsScrapeSuccess,
                  scrape.success,
                ),
                _statChip(
                  scheme,
                  scheme.error,
                  l10n.settingsScrapeFailed,
                  scrape.failed,
                ),
                _statChip(
                  scheme,
                  scheme.onSurfaceVariant,
                  l10n.settingsScrapeSkipped,
                  scrape.skipped,
                ),
                _statChip(
                  scheme,
                  scheme.tertiary,
                  l10n.settingsScrapeNotFound,
                  scrape.notFound,
                ),
              ],
            ),
          ],
        ),
      );
    }
    if (scrape.hasActivity) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              scrape.error != null
                  ? scrape.error!
                  : scrape.canceled
                  ? l10n.settingsScrapeCanceled
                  : l10n.settingsScrapeDone,
              style: TextStyle(
                fontSize: 12.5,
                color: scrape.error != null
                    ? scheme.error
                    : scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 14,
              runSpacing: 4,
              children: [
                _statChip(
                  scheme,
                  scheme.primary,
                  l10n.settingsScrapeSuccess,
                  scrape.success,
                ),
                _statChip(
                  scheme,
                  scheme.error,
                  l10n.settingsScrapeFailed,
                  scrape.failed,
                ),
                _statChip(
                  scheme,
                  scheme.onSurfaceVariant,
                  l10n.settingsScrapeSkipped,
                  scrape.skipped,
                ),
                _statChip(
                  scheme,
                  scheme.tertiary,
                  l10n.settingsScrapeNotFound,
                  scrape.notFound,
                ),
              ],
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
      child: Text(
        dirsReady ? l10n.settingsScrapeIdle : l10n.settingsScrapeNoDirs,
        style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
      ),
    );
  }

  Widget _statChip(ColorScheme scheme, Color color, String label, int value) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(
          '$label $value',
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
      ],
    );
  }
}
