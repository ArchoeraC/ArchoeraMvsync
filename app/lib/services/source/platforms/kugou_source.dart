// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../source_platform.dart';

// ── KG ─────────────────────────────────────────────────────────────────

class _KugouSource extends SourcePlatform {
  @override
  String get source => 'kugou';

  @override
  bool get songCacheable => true;

  @override
  String songCacheId(Track t) => t.kugou?.hash ?? t.id;

  @override
  String get songCacheReferer => 'https://www.kugou.com/';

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
  String label(AppLocalizations l10n) => l10n.platformKugou;

  @override
  String get badgeLabel => '酷';

  @override
  Color get badgeColor => const Color(0xFF00A7E0);

  @override
  bool get downloadable => true;

  @override
  bool get downloadRequiresLogin => true;

  @override
  bool get trackMenuLikeComment => true;

  @override
  bool get trackMenuArtistDownload => true;

  @override
  bool downloadTrackReady(Track t) => t.kugou != null;

  @override
  bool get suggestBadge => true;

  @override
  Future<Track> prepareForDownload(dynamic ref, Track t) async {
    if (t.kugou == null) return t;
    final enriched = await ref.read(kugouApiProvider).enrichKugouHashes(t);
    return enriched ?? t;
  }

  @override
  ({String label, bool lossless})? qualityBadge(
    Track t,
    AppLocalizations l10n, {
    String? maxQuality,
  }) {
    final k = t.kugou;
    if (k == null) return qualityLevelBadge(t.quality, l10n);
    if (k.hashFor('hi-res') != null) return (label: 'Hi-Res', lossless: true);
    if (k.hashFor('lossless') != null) {
      return (label: 'Lossless', lossless: true);
    }
    if (k.hashFor('hq') != null) return (label: 'HQ', lossless: false);
    if (k.hashFor('sq') != null) return (label: 'SQ', lossless: false);
    if (k.hashFor('lq') != null) return (label: 'LQ', lossless: false);
    return null;
  }

  @override
  int? estimatedFileSize(Track t) {
    const order = ['flac24bit', 'flac', '320k', '128k'];
    final sizes = t.kugou?.sizes;
    if (sizes == null) return null;
    for (final q in order) {
      final s = sizes[q];
      if (s != null && s > 0) return s;
    }
    return null;
  }

  @override
  List<String> availableQualities(Track t, {String? maxQuality}) {
    final k = t.kugou;
    if (k == null) return audioQualityLevels;
    return audioQualityLevels
        .where((l) => k.hashFor(l) != null)
        .toList(growable: false);
  }

  @override
  String? qualityLabel(AppLocalizations l10n, Track t, {String? maxQuality}) {
    final k = t.kugou;
    if (k == null) return null;
    const chain = ['hi-res', 'lossless', 'hq', 'sq', 'lq'];
    String? label;
    for (final level in chain) {
      if (k.hashFor(level) != null) {
        label = l10nQualityLabel(l10n, level);
        break;
      }
    }
    if (label == null) return null;
    final size = estimatedFileSize(t);
    return size == null ? label : '$label · ${formatBytes(size)}';
  }

  @override
  ProviderListenable<Object?>? get authSignal =>
      kugouApiProvider.select<Object?>((s) => s.session?.userid);

  @override
  bool loggedIn(dynamic ref) => ref.read(kugouApiProvider).session != null;

  @override
  Future<void> login(BuildContext context) async {
    await showKugouLoginDialog(context);
  }

  @override
  CollectionPlatform? get collections => collectionPlatform(source);

  @override
  CommentPlatform? get comments => commentPlatformFor(source);

  @override
  List<LyricSource> lyricSources(dynamic ref) => const [KugouLyricSource()];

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
        .read(kugouApiProvider)
        .searchSongs(query, page: page, limit: limit);
  }

  Future<SearchResult<CoverItem>> _searchCover(
    dynamic ref,
    String query, {
    required String type,
    required bool append,
    required int loaded,
    required int limit,
  }) async {
    final page = append ? (loaded ~/ limit) + 1 : 1;
    final raw = await ref
        .read(kugouApiProvider)
        .searchByType(query, type: type, page: page, pagesize: limit);
    return SearchResult<CoverItem>(
      items: raw.items.whereType<CoverItem>().toList(),
      total: raw.total,
      hasMore: raw.hasMore,
    );
  }

  @override
  Future<SearchResult<CoverItem>> searchAlbums(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) => _searchCover(
    ref,
    query,
    type: 'album',
    append: append,
    loaded: loaded,
    limit: limit,
  );

  @override
  Future<SearchResult<CoverItem>> searchArtists(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) => _searchCover(
    ref,
    query,
    type: 'author',
    append: append,
    loaded: loaded,
    limit: limit,
  );

  @override
  Future<SearchResult<CoverItem>> searchPlaylists(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) => _searchCover(
    ref,
    query,
    type: 'special',
    append: append,
    loaded: loaded,
    limit: limit,
  );

  @override
  Future<String?> resolvePlayUrl(
    dynamic ref,
    Track track, {
    required String quality,
    String? streamingQuality,
    void Function(String message)? log,
  }) async {
    final info = track.kugou;
    if (info == null) {
      log?.call('缺少 KG 品质信息: ${track.title}');
      return null;
    }
    return ref.read(kugouApiProvider).resolvePlayUrl(info, quality: quality);
  }

  @override
  void openCover(
    BuildContext context,
    dynamic ref,
    SourceSearchKind kind,
    CoverItem item,
  ) {
    switch (kind) {
      case SourceSearchKind.album:
        showKugouAlbumDialog(context, item);
      case SourceSearchKind.artist:
        showKugouArtistDialog(context, item);
      default:
        showKugouPlaylistDetailDialog(context, item);
    }
  }

  @override
  Future<({Track track, String? url})?> resolveSuggestSong(
    dynamic ref,
    SuggestSongItem song,
  ) async {
    final KugouApi api = ref.read(kugouApiProvider);
    // 建议只有 songid：按歌名搜索取 hash + 封面（suggestSongToTrack）。
    final resolved = await api.suggestSongToTrack(
      song.name,
      singer: song.artist,
    );
    if (resolved == null || resolved.kugou == null) return null;
    final url = await api.resolvePlayUrl(resolved.kugou!);
    return (track: resolved, url: url);
  }
}
