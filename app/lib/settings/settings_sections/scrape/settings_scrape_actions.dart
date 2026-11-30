// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../../settings_sections.dart';

extension _ScrapeSectionActions on _ScrapeSectionState {
  void _startOrganize(AppLocalizations l10n) {
    final prefs = ref.read(appPrefsProvider);
    var dirs = prefs.scrapeDirs;
    if (dirs.isEmpty) dirs = scanDirs();
    if (dirs.isEmpty) {
      toast(l10n.toastOrganizeNoDirs);
      return;
    }
    final customTarget = prefs.scrapeOrganizeTargetDir.trim();
    final target = customTarget.isEmpty ? defaultMusicDir() : customTarget;
    if (target.isEmpty) {
      toast(l10n.settingsOrganizeNoTarget);
      return;
    }
    ref
        .read(scrapeControllerProvider.notifier)
        .startOrganize(
          dirs: dirs,
          dbPath: '${resolveDataDir()}/scraper-state.db',
          targetDir: target,
          pattern: prefs.scrapeOrganizePattern,
        );
    if (customTarget.isEmpty) {
      toast(l10n.settingsOrganizeUsingDefault(dir: target));
    } else {
      toast(l10n.toastOrganizeStarted);
    }
  }

  void _startScrape() {
    final l10n = context.l10n;
    final prefs = ref.read(appPrefsProvider);
    var dirs = prefs.scrapeDirs;
    if (dirs.isEmpty) dirs = scanDirs();
    if (dirs.isEmpty) {
      toast(l10n.toastScrapeNoDirs);
      return;
    }
    ref
        .read(scrapeControllerProvider.notifier)
        .start(
          dirs: dirs,
          dbPath: '${resolveDataDir()}/scraper-state.db',
          sources: ScrapeSources(
            musicBrainz: prefs.scrapeUseMusicBrainz,
            deezer: prefs.scrapeUseDeezer,
            itunes: prefs.scrapeUseItunes,
            netease: prefs.scrapeUseNetease,
            qqMusic: prefs.scrapeUseQQMusic,
            kugou: prefs.scrapeUseKugou,
            kuwo: prefs.scrapeUseKuwo,
            migu: prefs.scrapeUseMigu,
            acoustId: prefs.scrapeUseAcoustID,
          ),
        );
  }

  void _saveScrapeDirs(String raw, AppLocalizations l10n) {
    final dirs = raw
        .split('\n')
        .map((d) => d.trim())
        .where((d) => d.isNotEmpty)
        .toList();
    ref.read(appPrefsProvider.notifier).setScrape(dirs: dirs);
    if (!mounted) return;
    toast(l10n.toastScrapeDirsUpdated);
  }
}
