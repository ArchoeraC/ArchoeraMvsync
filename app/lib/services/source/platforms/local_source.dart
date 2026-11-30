// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../source_platform.dart';

// ── 本地文件 ────────────────────────────────────────────────────────────

class _LocalSource extends SourcePlatform {
  @override
  String get source => 'local';

  @override
  String label(AppLocalizations l10n) => l10n.trackSourceLocal;

  @override
  bool get autoFallback => false;

  @override
  bool get searchable => false;

  @override
  bool get inAggregate => false;

  /// 本地文件源唯一具备标签编辑能力（经 libarchoera_scraper 的 C ABI）。
  @override
  MetadataEditor? get metadataEditor => const LocalFileMetadataEditor();

  @override
  List<LyricSource> lyricSources(dynamic ref) => const [LocalLyricSource()];

  @override
  Future<String?> resolvePlayUrl(
    dynamic ref,
    Track track, {
    required String quality,
    String? streamingQuality,
    void Function(String message)? log,
  }) async {
    final p = track.localPath;
    if (p == null || p.isEmpty) {
      log?.call('缺少本地文件路径: ${track.title}');
      return null;
    }
    return p;
  }
}
