// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../source_platform.dart';

// ── QM ─────────────────────────────────────────────────────────────────

class _QqSource extends SourcePlatform {
  @override
  String get source => 'qqmusic';

  @override
  Future<List<Track>> fallbackCandidates(dynamic ref, Track t) async {
    final keyword = [
      t.title,
      if (t.artistNames.trim().isNotEmpty) t.artistNames.trim(),
    ].join(' ');
    return (await sourcePlatform(
      'netease',
    ).searchSongs(ref, keyword, append: false, loaded: 0, limit: 20)).items;
  }

  @override
  String label(AppLocalizations l10n) => l10n.platformQQMusic;

  @override
  String get badgeLabel => 'Q';

  @override
  Color get badgeColor => const Color(0xFF31C27C);

  @override
  bool get downloadable => true;

  @override
  bool get trackMenuArtistDownload => true;

  @override
  ({String label, bool lossless})? qualityBadge(
    Track t,
    AppLocalizations l10n, {
    String? maxQuality,
  }) {
    // QM：由搜索/专辑等返回的各档文件大小推断（hires/flac/320/128）。
    final q = t.qqmusic;
    if (q == null || q.sizes.isEmpty) return qualityLevelBadge(t.quality, l10n);
    if ((q.sizes['hires'] ?? 0) > 0) return (label: 'Hi-Res', lossless: true);
    if ((q.sizes['flac'] ?? 0) > 0) {
      return (label: 'Lossless', lossless: true);
    }
    if ((q.sizes['320'] ?? 0) > 0) return (label: 'HQ', lossless: false);
    if ((q.sizes['128'] ?? 0) > 0) return (label: 'SQ', lossless: false);
    return null;
  }

  @override
  ProviderListenable<Object?>? get authSignal =>
      qqMusicApiProvider.select<Object?>((s) => s.isLoggedIn);

  @override
  bool loggedIn(dynamic ref) => ref.read(qqMusicApiProvider).isLoggedIn;

  @override
  Future<void> login(BuildContext context) async {
    await showQqMusicLoginDialog(context);
  }

  @override
  bool get downloadFallbackSupported => false;

  @override
  String downloadUnsupportedLog(Track t) => '下载回退不支持 QQMusic: ${t.title}';

  @override
  bool get searchCoolable => true;

  @override
  String searchErrorDetail(AppLocalizations l10n, Object? err) {
    if (err is QqApiException) {
      final kind = err.kind;
      if (kind == QmErrorKind.risk) {
        return l10n.searchQqRiskDetail(code: err.code ?? 0);
      }
      if (kind == QmErrorKind.transient) return l10n.searchNetworkError;
      if (kind == QmErrorKind.code) {
        return l10n.searchPlatformError(code: '${err.code ?? '?'}');
      }
      return err.message;
    }
    return '$err';
  }

  @override
  CollectionPlatform? get collections => collectionPlatform(source);

  @override
  CommentPlatform? get comments => commentPlatformFor(source);

  @override
  List<LyricSource> lyricSources(dynamic ref) => const [QqmusicLyricSource()];

  @override
  bool get supportsTtml => true;

  @override
  String get ttmlPath => 'qq-lyrics';

  @override
  List<String> ttmlCandidateIds(Track t, String? trackId) {
    final ids = <String>[];
    // AMLL DB 里 mid 与数字 id 两种 key 都可能存在：mid 优先，再回落数字 id。
    final mid = t.qqmusic?.mid;
    if (mid != null && mid.isNotEmpty) ids.add(mid);
    if (trackId != null && trackId.isNotEmpty) ids.add(trackId);
    return ids;
  }

  @override
  Future<SearchResult<Track>> searchSongs(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) {
    final page = append ? (loaded ~/ limit) + 1 : 1;
    return ref
        .read(qqMusicApiProvider)
        .searchSongs(query, page: page, limit: limit);
  }

  @override
  Future<SearchResult<CoverItem>> searchAlbums(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) {
    final page = append ? (loaded ~/ limit) + 1 : 1;
    return ref
        .read(qqMusicApiProvider)
        .searchAlbums(query, page: page, limit: limit);
  }

  @override
  Future<SearchResult<CoverItem>> searchArtists(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) {
    // QM 歌手搜索单页上限 30（>30 服务端返回空）：分页除数跟随实际请求量，
    // 避免页号漂移。
    const size = 30;
    final page = append ? (loaded ~/ size) + 1 : 1;
    return ref
        .read(qqMusicApiProvider)
        .searchArtists(query, page: page, limit: size);
  }

  @override
  Future<SearchResult<CoverItem>> searchPlaylists(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) {
    final page = append ? (loaded ~/ limit) + 1 : 1;
    return ref
        .read(qqMusicApiProvider)
        .searchPlaylists(query, page: page, limit: limit);
  }

  @override
  Future<String?> resolvePlayUrl(
    dynamic ref,
    Track track, {
    required String quality,
    String? streamingQuality,
    void Function(String message)? log,
  }) => ref.read(qqMusicApiProvider).resolvePlayUrl(track, quality: quality);

  @override
  void openCover(
    BuildContext context,
    dynamic ref,
    SourceSearchKind kind,
    CoverItem item,
  ) {
    switch (kind) {
      case SourceSearchKind.album:
        showQqAlbumDetailDialog(context, item);
      case SourceSearchKind.artist:
        showQqArtistDetailDialog(context, item);
      default:
        showQqPlaylistDetailDialog(context, item);
    }
  }
}
