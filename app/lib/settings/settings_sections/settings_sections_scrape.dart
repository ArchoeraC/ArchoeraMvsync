// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../settings_sections.dart';

// ── 刮削 ──────────────────────────────────────────────────────────────

/// 刮削分类：目录（留空跟随媒体库扫描目录）+ 数据源开关 + 进度统计 +
/// 立即刮削/取消。
class ScrapeSection extends ConsumerStatefulWidget {
  const ScrapeSection({super.key});

  @override
  ConsumerState<ScrapeSection> createState() => _ScrapeSectionState();
}

class _ScrapeSectionState extends ConsumerState<ScrapeSection> {
  late final TextEditingController _scrapeDirsCtrl;
  late final TextEditingController _organizeTargetCtrl;
  late final TextEditingController _organizePatternCtrl;

  @override
  void initState() {
    super.initState();
    final p = ref.read(appPrefsProvider);
    _scrapeDirsCtrl = TextEditingController(text: p.scrapeDirs.join('\n'));
    _organizeTargetCtrl = TextEditingController(
      text: p.scrapeOrganizeTargetDir,
    );
    _organizePatternCtrl = TextEditingController(text: p.scrapeOrganizePattern);
  }

  @override
  void dispose() {
    _scrapeDirsCtrl.dispose();
    _organizeTargetCtrl.dispose();
    _organizePatternCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    final prefs = ref.watch(appPrefsProvider);
    final notifier = ref.read(appPrefsProvider.notifier);
    final scrape = ref.watch(scrapeControllerProvider);
    final scraper = ref.read(scrapeControllerProvider.notifier);
    final dirs = prefs.scrapeDirs.isNotEmpty ? prefs.scrapeDirs : scanDirs();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildScrapeDirsSection(l10n, dirs),
        const SizedBox(height: 20),
        _buildScrapeSourcesSection(l10n, prefs, notifier),
        const SizedBox(height: 20),
        _buildScrapeWriteSection(l10n, prefs, notifier),
        const SizedBox(height: 20),
        _buildScrapeAdvancedSection(l10n, prefs, notifier),
        const SizedBox(height: 20),
        _buildOrganizeSection(scheme, l10n, prefs, notifier),
        const SizedBox(height: 20),
        // 统一进度区：刮削与「仅整理」共用同一处展示进度/结果与操作
        // （organize 完成或运行时，配置区不被覆盖，仍可改目录后再次整理）
        _buildScrapeProgressSection(
          scheme,
          l10n,
          scrape,
          scraper,
          dirs.isNotEmpty,
        ),
      ],
    );
  }

  Widget _buildScrapeDirsSection(AppLocalizations l10n, List<String> dirs) {
    return SettingSection(
      title: l10n.settingsSectionScrapeDirs,
      note: dirs.isEmpty
          ? l10n.settingsScrapeDirsEmptyNote
          : l10n.settingsScrapeDirsNote(dirs: dirs.join(' ; ')),
      children: [
        SettingPathFieldCard(
          icon: EtaIcons.folderOutline,
          ctrl: _scrapeDirsCtrl,
          hint: l10n.settingsScrapeDirsHint,
          save: (v) => _saveScrapeDirs(v, l10n),
          restoreDefault: () => '',
        ),
      ],
    );
  }

  Widget _buildScrapeSourcesSection(
    AppLocalizations l10n,
    AppPrefs prefs,
    AppPrefsNotifier notifier,
  ) {
    return SettingSection(
      title: l10n.settingsSectionScrapeSources,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.earth,
          title: l10n.settingsScrapeSourceMusicBrainz,
          subtitle: l10n.settingsScrapeSourceDesc,
          value: prefs.scrapeUseMusicBrainz,
          onChanged: (v) => notifier.setScrape(useMusicBrainz: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.playlist,
          title: l10n.settingsScrapeSourceDeezer,
          subtitle: l10n.settingsScrapeSourceDesc,
          value: prefs.scrapeUseDeezer,
          onChanged: (v) => notifier.setScrape(useDeezer: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.storeOutline,
          title: l10n.settingsScrapeSourceItunes,
          subtitle: l10n.settingsScrapeSourceDesc,
          value: prefs.scrapeUseItunes,
          onChanged: (v) => notifier.setScrape(useItunes: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.musicOutline,
          title: l10n.settingsScrapeSourceNetease,
          subtitle: l10n.settingsScrapeSourceDesc,
          value: prefs.scrapeUseNetease,
          onChanged: (v) => notifier.setScrape(useNetease: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.music2Outline,
          title: l10n.settingsScrapeSourceQQMusic,
          subtitle: l10n.settingsScrapeSourceDesc,
          value: prefs.scrapeUseQQMusic,
          onChanged: (v) => notifier.setScrape(useQQMusic: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.headphoneOutline,
          title: l10n.settingsScrapeSourceKugou,
          subtitle: l10n.settingsScrapeSourceDesc,
          value: prefs.scrapeUseKugou,
          onChanged: (v) => notifier.setScrape(useKugou: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.soundLineOutline,
          title: l10n.settingsScrapeSourceKuwo,
          subtitle: l10n.settingsScrapeSourceDesc,
          value: prefs.scrapeUseKuwo,
          onChanged: (v) => notifier.setScrape(useKuwo: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.shareForwardOutline,
          title: l10n.settingsScrapeSourceMigu,
          subtitle: l10n.settingsScrapeSourceDesc,
          value: prefs.scrapeUseMigu,
          onChanged: (v) => notifier.setScrape(useMigu: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.fingerprint,
          title: l10n.settingsScrapeSourceAcoustID,
          subtitle: l10n.settingsScrapeSourceDesc,
          value: prefs.scrapeUseAcoustID,
          onChanged: (v) => notifier.setScrape(useAcoustID: v),
        ),
      ],
    );
  }

  Widget _buildScrapeWriteSection(
    AppLocalizations l10n,
    AppPrefs prefs,
    AppPrefsNotifier notifier,
  ) {
    return SettingSection(
      title: l10n.settingsSectionScrapeWrite,
      children: [
        SettingSwitchTile(
          icon: EtaIcons.musicOutline,
          title: l10n.settingsScrapeEmbedMetadata,
          subtitle: l10n.settingsScrapeWriteDesc,
          value: prefs.scrapeEmbedMetadata,
          onChanged: (v) => notifier.setScrape(embedMetadata: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.picOutline,
          title: l10n.settingsScrapeEmbedCover,
          subtitle: l10n.settingsScrapeWriteDesc,
          value: prefs.scrapeEmbedCover,
          onChanged: (v) => notifier.setScrape(embedCover: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.fileMusicOutline,
          title: l10n.settingsScrapeEmbedLyrics,
          subtitle: l10n.settingsScrapeWriteDesc,
          value: prefs.scrapeEmbedLyrics,
          onChanged: (v) => notifier.setScrape(embedLyrics: v),
        ),
        SettingSwitchTile(
          icon: EtaIcons.listCheck3Outline,
          title: l10n.settingsScrapeSkipScraped,
          subtitle: l10n.settingsScrapeSkipScrapedDesc,
          value: prefs.scrapeSkipScraped,
          onChanged: (v) => notifier.setScrape(skipScraped: v),
        ),
      ],
    );
  }

  Widget _buildScrapeAdvancedSection(
    AppLocalizations l10n,
    AppPrefs prefs,
    AppPrefsNotifier notifier,
  ) {
    return SettingSection(
      title: l10n.settingsSectionScrapeAdvanced,
      children: [
        SettingSliderTile(
          icon: EtaIcons.chipOutline,
          title: l10n.settingsScrapeWorkers,
          subtitle: l10n.settingsScrapeWorkersDesc(
            value: prefs.scrapeWorkers <= 0
                ? l10n.settingsValueAuto
                : '${prefs.scrapeWorkers}',
          ),
          value: prefs.scrapeWorkers.toDouble().clamp(0, 8),
          min: 0,
          max: 8,
          divisions: 8,
          onChanged: (v) => notifier.setScrape(workers: v.round()),
        ),
        SettingSliderTile(
          icon: EtaIcons.menuOutline,
          title: l10n.settingsScrapeBatch,
          subtitle: l10n.settingsScrapeBatchDesc(
            value: '${prefs.scrapeBatchSize}',
          ),
          value: prefs.scrapeBatchSize.toDouble().clamp(1, 64),
          min: 1,
          max: 64,
          divisions: 63,
          onChanged: (v) => notifier.setScrape(batchSize: v.round()),
        ),
        SettingSliderTile(
          icon: EtaIcons.refresh,
          title: l10n.settingsScrapeRetries,
          subtitle: l10n.settingsScrapeRetriesDesc(
            value: '${prefs.scrapeMaxRetries}',
          ),
          value: prefs.scrapeMaxRetries.toDouble().clamp(0, 10),
          min: 0,
          max: 10,
          divisions: 10,
          onChanged: (v) => notifier.setScrape(maxRetries: v.round()),
        ),
      ],
    );
  }

  Widget _buildScrapeProgressSection(
    ColorScheme scheme,
    AppLocalizations l10n,
    ScrapeState scrape,
    ScrapeController scraper,
    bool dirsReady,
  ) {
    return SettingSection(
      title: l10n.settingsSectionScrapeProgress,
      children: [
        _buildProgressContent(scheme, l10n, scrape, dirsReady),
        _buildProgressActions(l10n, scrape, scraper),
      ],
    );
  }

  Widget _buildOrganizeSection(
    ColorScheme scheme,
    AppLocalizations l10n,
    AppPrefs prefs,
    AppPrefsNotifier notifier,
  ) {
    return SettingSection(
      title: l10n.settingsSectionScrapeOrganize,
      note: l10n.settingsScrapeOrganizeNote,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 2),
          child: Text(
            l10n.settingsScrapeOrganizeTargetDir,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
        ),
        SettingPathFieldCard(
          icon: EtaIcons.foldersOutline,
          ctrl: _organizeTargetCtrl,
          hint: l10n.settingsScrapeOrganizeTargetHint,
          save: (v) => notifier.setScrape(organizeTargetDir: v.trim()),
          restoreDefault: () => '',
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 2),
          child: Text(
            l10n.settingsScrapeOrganizePattern,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
        ),
        SettingPathFieldCard(
          icon: EtaIcons.sitemapOutline,
          ctrl: _organizePatternCtrl,
          hint: l10n.settingsScrapeOrganizePatternHint,
          save: (v) => notifier.setScrape(organizePattern: v.trim()),
          restoreDefault: () => kScrapeOrganizePatternDefault,
        ),
        _buildOrganizePresets(l10n, notifier),
      ],
    );
  }
}
