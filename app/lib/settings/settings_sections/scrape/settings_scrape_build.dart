// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

extension _ScrapeSectionBuild on _ScrapeSectionState {
  Widget _buildProgressContent(
    ColorScheme scheme,
    AppLocalizations l10n,
    ScrapeState scrape,
    bool dirsReady,
  ) {
    if (scrape.scraping) {
      return scrape.organize
          ? _buildOrganizeStatus(scheme, l10n, scrape)
          : _buildScrapeStatus(scheme, l10n, scrape, dirsReady);
    }
    if (scrape.hasActivity) {
      return scrape.organize
          ? _buildOrganizeStatus(scheme, l10n, scrape)
          : _buildScrapeStatus(scheme, l10n, scrape, dirsReady);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
      child: Text(
        dirsReady ? l10n.settingsScrapeIdle : l10n.settingsScrapeNoDirs,
        style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
      ),
    );
  }

  Widget _buildProgressActions(
    AppLocalizations l10n,
    ScrapeState scrape,
    ScrapeController scraper,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
      child: scrape.scraping
          ? Align(
              alignment: Alignment.centerRight,
              child: SButton(
                label: l10n.settingsScrapeCancel,
                icon: EtaIcons.stop,
                size: SButtonSize.small,
                variant: SButtonVariant.error,
                onPressed: scraper.cancel,
              ),
            )
          : Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                SButton(
                  label: l10n.settingsScrapeStart,
                  icon: EtaIcons.magic3,
                  size: SButtonSize.small,
                  variant: SButtonVariant.secondary,
                  onPressed: _startScrape,
                ),
                SButton(
                  label: l10n.settingsScrapeOrganizeStart,
                  icon: EtaIcons.fileImportOutline,
                  size: SButtonSize.small,
                  variant: SButtonVariant.secondary,
                  onPressed: () => _startOrganize(l10n),
                ),
              ],
            ),
    );
  }
}
