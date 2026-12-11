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

  /// 「仅整理」状态：进度 / 结果文案 + 移动 / 跳过 / 失败统计。
  Widget _buildOrganizeStatus(
    ColorScheme scheme,
    AppLocalizations l10n,
    ScrapeState scrape,
  ) {
    final running = scrape.scraping;
    return _ScrapeStatusPanel(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
      progressGap: 8,
      percent: running ? scrape.percent : null,
      maxLines: running ? 1 : null,
      message: running
          ? (scrape.current.isEmpty
                ? l10n.settingsOrganizeRunning
                : scrape.current)
          : scrape.error ??
                (scrape.canceled
                    ? l10n.settingsScrapeCanceled
                    : l10n.settingsOrganizeDone(
                        moved: scrape.success,
                        skipped: scrape.skipped,
                        failed: scrape.failed,
                      )),
      messageColor: !running && scrape.error != null
          ? scheme.error
          : scheme.onSurfaceVariant,
      stats: [
        (
          label: l10n.settingsOrganizeMoved,
          color: scheme.primary,
          value: scrape.success,
        ),
        (
          label: l10n.settingsOrganizeSkipped,
          color: scheme.onSurfaceVariant,
          value: scrape.skipped,
        ),
        (
          label: l10n.settingsOrganizeFailed,
          color: scheme.error,
          value: scrape.failed,
        ),
      ],
    );
  }

  /// 刮削状态：进度 / 结果文案 + 成功 / 失败 / 跳过 / 未找到统计。
  Widget _buildScrapeStatus(
    ColorScheme scheme,
    AppLocalizations l10n,
    ScrapeState scrape,
  ) {
    final running = scrape.scraping;
    return _ScrapeStatusPanel(
      padding: EdgeInsets.fromLTRB(14, 12, 14, running ? 10 : 4),
      progressGap: 10,
      statsGap: running ? 10 : 8,
      percent: running ? scrape.percent : null,
      maxLines: running ? 1 : null,
      message: running
          ? (scrape.current.isEmpty
                ? l10n.settingsScrapeScanning
                : l10n.settingsScrapeCurrent(file: scrape.current))
          : scrape.error ??
                (scrape.canceled
                    ? l10n.settingsScrapeCanceled
                    : l10n.settingsScrapeDone),
      messageColor: !running && scrape.error != null
          ? scheme.error
          : scheme.onSurfaceVariant,
      stats: [
        (
          label: l10n.settingsScrapeSuccess,
          color: scheme.primary,
          value: scrape.success,
        ),
        (
          label: l10n.settingsScrapeFailed,
          color: scheme.error,
          value: scrape.failed,
        ),
        (
          label: l10n.settingsScrapeSkipped,
          color: scheme.onSurfaceVariant,
          value: scrape.skipped,
        ),
        (
          label: l10n.settingsScrapeNotFound,
          color: scheme.tertiary,
          value: scrape.notFound,
        ),
      ],
    );
  }

  /// 空闲态：提示当前是否已有可刮削目录。
  Widget _buildIdleStatus(
    ColorScheme scheme,
    AppLocalizations l10n,
    bool dirsReady,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
      child: Text(
        dirsReady ? l10n.settingsScrapeIdle : l10n.settingsScrapeNoDirs,
        style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
      ),
    );
  }
}

/// 刮削 / 仅整理共用的状态面板：进度条（可选）+ 当前项 / 结果文案 + 统计条。
class _ScrapeStatusPanel extends StatelessWidget {
  const _ScrapeStatusPanel({
    required this.padding,
    required this.message,
    required this.messageColor,
    required this.stats,
    this.percent,
    this.maxLines,
    this.progressGap = 10,
    this.statsGap = 8,
  });

  final EdgeInsets padding;
  final String message;
  final Color messageColor;
  final List<SettingStat> stats;

  /// 进度（null = 无进度条，只显示文案）。
  final double? percent;

  /// 文案最大行数（运行中为 1 行 + 省略号，结果文案不截断）。
  final int? maxLines;

  /// 进度条与文案之间的间距。
  final double progressGap;

  /// 文案与统计条之间的间距。
  final double statsGap;

  @override
  Widget build(BuildContext context) {
    final percent = this.percent;
    final maxLines = this.maxLines;
    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (percent != null) ...[
            LinearProgressIndicator(
              value: percent,
              minHeight: 4,
              borderRadius: BorderRadius.circular(2),
            ),
            SizedBox(height: progressGap),
          ],
          Text(
            message,
            maxLines: maxLines,
            overflow: maxLines == null ? null : TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, color: messageColor),
          ),
          SizedBox(height: statsGap),
          SettingStatStrip(stats: stats),
        ],
      ),
    );
  }
}
