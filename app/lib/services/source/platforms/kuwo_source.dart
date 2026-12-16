// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../source_platform.dart';

// ── KW ─────────────────────────────────────────────────────────────────

/// 酷我（KW）适配器。
///
/// 协议层 `apis/kuwo` + 门面 [KuwoApi]；取流是「账号 DES 链路 → 免登录明文
/// 链路」两级降级，VIP / 无版权曲目最终返回 null（不绕过权益）。
class _KuwoSource extends SourcePlatform {
  @override
  String get source => 'kuwo';

  @override
  String label(AppLocalizations l10n) => l10n.platformKuwo;

  /// 聚合搜索里的来源小徽标。
  ///
  /// 取品牌名「酷**我**」的第二个字：酷狗（KG）已经占了「酷」，两源都用「酷」
  /// 时聚合列表分不清来源。底色用酷我图标同系的深蓝灰——原来的品牌黄
  /// （`#F5C518`）压白字对比度太低，16px 徽标里看不清。
  @override
  String get badgeLabel => '我';

  @override
  Color get badgeColor => const Color(0xFF1F6FB2);

  /// 聚合搜索建议里也标来源（KW 有建议能力，见 `resolveSuggestSong`）。
  @override
  bool get suggestBadge => true;

  @override
  bool get searchCoolable => true;

  @override
  bool get downloadable => true;

  @override
  bool get downloadRequiresLogin => true;

  @override
  bool get trackMenuLikeComment => true;

  @override
  bool get trackMenuArtistDownload => true;

  @override
  bool get songCacheable => true;

  @override
  String get songCacheReferer => 'https://www.kuwo.cn/';

  @override
  String songCacheId(Track t) => t.kuwo?.rid ?? t.id;

  /// 取流直链带时效签名（CDN 的 `sig` / `timestamp`），暂停较久后 seek 可能
  /// 报传输失败：允许运行期重新解析并从当前进度续播。
  @override
  bool get urlExpiryRecoverable => true;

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
  bool loggedIn(dynamic ref) => ref.read(kuwoApiProvider).isLoggedIn;

  @override
  ProviderListenable<Object?>? get authSignal =>
      kuwoApiProvider.select<Object?>((s) => s.isLoggedIn);

  @override
  Future<void> login(BuildContext context) => showKuwoLoginDialog(context);

  @override
  String? playbackErrorText(AppLocalizations l10n, Object? err) {
    if (err is KwApiException) return err.message;
    return null;
  }

  @override
  List<LyricSource> lyricSources(dynamic ref) => const [KuwoLyricSource()];

  @override
  Future<SearchResult<Track>> searchSongs(
    dynamic ref,
    String query, {
    required bool append,
    required int loaded,
    required int limit,
  }) {
    // KW 旧版搜索页号从 0 起。
    final page = append ? (loaded ~/ limit) : 0;
    return ref
        .read(kuwoApiProvider)
        .searchSongs(query, page: page, limit: limit);
  }

  Future<SearchResult<CoverItem>> _searchCover(
    dynamic ref,
    String query, {
    required String kind,
    required bool append,
    required int loaded,
    required int limit,
  }) {
    final api = ref.read(kuwoApiProvider);
    final page = append ? (loaded ~/ limit) : 0;
    return switch (kind) {
      'album' => api.searchAlbums(query, page: page, limit: limit),
      'artist' => api.searchArtists(query, page: page, limit: limit),
      _ => api.searchPlaylists(query, page: page, limit: limit),
    };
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
    kind: 'album',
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
    kind: 'artist',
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
    kind: 'playlist',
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
    try {
      return await ref
          .read(kuwoApiProvider)
          .resolvePlayUrl(track, quality: quality);
    } catch (e) {
      log?.call('KW 解析失败: $e');
      return null;
    }
  }

  @override
  ({String label, bool lossless})? qualityBadge(
    Track t,
    AppLocalizations l10n, {
    String? maxQuality,
  }) {
    final level = t.kuwo?.maxLevel;
    if (level == null) return qualityLevelBadge(t.quality, l10n);
    return (label: l10nQualityLabel(l10n, level), lossless: level != 'hq' &&
        level != 'sq' && level != 'lq');
  }

  @override
  List<String> availableQualities(Track t, {String? maxQuality}) {
    final info = t.kuwo;
    if (info == null || info.mInfo.isEmpty) return audioQualityLevels;
    final owned = audioQualityLevels
        .where((l) => info.hasLevel(l))
        .toList(growable: false);
    return owned.isEmpty ? audioQualityLevels : owned;
  }

  @override
  String? qualityLabel(AppLocalizations l10n, Track t, {String? maxQuality}) {
    final info = t.kuwo;
    if (info == null) return null;
    final level = info.maxLevel;
    if (level == null) return null;
    final label = l10nQualityLabel(l10n, level);
    final size = info.fileSize;
    return size == null ? label : '$label · ${formatBytes(size)}';
  }

  @override
  int? estimatedFileSize(Track t) => t.kuwo?.fileSize;

  @override
  void openCover(
    BuildContext context,
    dynamic ref,
    SourceSearchKind kind,
    CoverItem item,
  ) {
    switch (kind) {
      case SourceSearchKind.album:
        showKuwoAlbumDialog(context, item);
      case SourceSearchKind.artist:
        showKuwoArtistDialog(context, item);
      default:
        showKuwoPlaylistDetailDialog(context, item);
    }
  }

  @override
  Future<({Track track, String? url})?> resolveSuggestSong(
    dynamic ref,
    SuggestSongItem song,
  ) async {
    final keyword = [song.name, song.artist ?? '']
        .where((s) => s.trim().isNotEmpty)
        .join(' ');
    final page = await ref
        .read(kuwoApiProvider)
        .searchSongs(keyword, page: 0, limit: 5);
    if (page.items.isEmpty) return null;
    final Track track = page.items.first;
    final String? url = await ref
        .read(kuwoApiProvider)
        .resolvePlayUrl(track, quality: 'hq');
    if (url == null) return null;
    return (track: track, url: url);
  }
}
