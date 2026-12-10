// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../collection_platform.dart';

// ── NT ─────────────────────────────────────────────────────────────────

class _NeteaseCollection extends CollectionPlatform with StoreBackedLiked {
  @override
  String get source => 'netease';

  @override
  String label(AppLocalizations l10n) => l10n.platformNetease;

  @override
  ProviderListenable<Object?>? get authSignal =>
      neteaseAuthProvider.select<Object?>((a) => a?.userId);

  @override
  String likeFailedText(AppLocalizations l10n) =>
      l10n.toastLoginRequiredNetease;

  @override
  NotifierProvider<ShellPageSelection<String>, String?> get tabSelection =>
      favoritesNeteaseTabProvider;

  @override
  Future<void> login(BuildContext context) => showNeteaseLoginDialog(context);

  @override
  bool loggedIn(dynamic ref) => ref.read(neteaseAuthProvider) != null;

  @override
  String likeKey(Track t) => t.id;

  @override
  String? likedUserKey(dynamic ref) => ref.read(neteaseAuthProvider)?.userId;

  @override
  Future<Set<String>> fetchLikedIds(dynamic ref) async {
    final account = ref.read(neteaseAuthProvider);
    if (account == null) return const {};
    return (await ref.read(neteaseApiProvider).likedIds(account.userId))
        .toSet();
  }

  @override
  Future<List<Track>> fetchLikedTracks(dynamic ref) async {
    final account = ref.read(neteaseAuthProvider);
    if (account == null) return const [];
    return ref.read(neteaseApiProvider).likedSongs(account.userId);
  }

  @override
  Future<void> setLiked(dynamic ref, Track t, bool like) =>
      ref.read(neteaseApiProvider).like(t.id, like: like);

  @override
  String likedSubtitle(dynamic ref, AppLocalizations l10n, LikedView view) =>
      likedAvailable(ref)
      ? l10n.commonSongCountHint(count: view.total)
      : l10n.pageLikedNeteaseLoginHint;

  @override
  String likedLoginDesc(AppLocalizations l10n) =>
      l10n.pageLikedNeteaseLoginDesc;

  @override
  String likedEmptyHint(AppLocalizations l10n) =>
      l10n.pageLikedNeteaseEmptyHint;

  @override
  List<CollectionTabSpec> get tabSpecs => [
    // 自建歌单（可编辑 / 删除 / 加歌）+ 收藏的歌单（只读收藏视图）。
    CollectionTabSpec(
      'created',
      (l) => l.pageFavKgCreated,
      EtaIcons.music2Outline,
      loginHint: (l) => l.pageFavKgCreatedLoginHint,
      countLabel: (l, n) => l.pageFavKgCreatedCount(count: n),
    ),
    CollectionTabSpec(
      'playlist',
      (l) => l.pageFavKgCollectedPlaylist,
      EtaIcons.playlist,
      loginHint: (l) => l.pageFavPlaylistLoginHint,
      countLabel: (l, n) => l.pageFavPlaylistCount(count: n),
    ),
    CollectionTabSpec(
      'album',
      (l) => l.commonAlbums,
      EtaIcons.albumOutline,
      loginHint: (l) => l.pageFavAlbumLoginHint,
      countLabel: (l, n) => l.pageFavAlbumCount(count: n),
    ),
    CollectionTabSpec(
      'artist',
      (l) => l.commonArtists,
      EtaIcons.userOutline,
      extent: 150,
      loginHint: (l) => l.pageFavArtistLoginHint,
      countLabel: (l, n) => l.pageFavArtistCount(count: n),
    ),
  ];

  /// 历史 switch 的 default 分支（未列出的 tabId）走「收藏的歌单」文案。
  @override
  CollectionTabSpec? get fallbackTabSpec => tabSpec('playlist');

  @override
  String get defaultTabId => 'created';

  @override
  Future<Map<String, List<CoverItem>>> fetchFavorites(
    dynamic ref,
    String tabId,
  ) async {
    final account = ref.read(neteaseAuthProvider);
    // ref 为 dynamic：必须显式标注 api 的静态类型，否则 read 返回 dynamic，
    // 后续 .where/.map 走动态派发，闭包参数退化为 dynamic → 运行时
    // `(dynamic) => dynamic` 不匹配 `(PlaylistItem) => bool` 而抛错。
    final NeteaseApi api = ref.read(neteaseApiProvider);
    // 歌单两类（自建 / 收藏）由一次 user_playlist 同时填充，切 tab 不再重复请求。
    if (tabId == 'created' || tabId == 'playlist') {
      final list = await api.userPlaylists(account!.userId);
      List<CoverItem> toItems(bool subscribed) => list
          .where((p) => p.subscribed == subscribed)
          .map(
            (p) => CoverItem(
              id: p.id,
              title: p.name,
              cover: p.cover,
              subtitle: p.owner ?? '',
              trackCount: p.trackCount,
            ),
          )
          .toList();
      return {
        tabKey('created'): toItems(false),
        tabKey('playlist'): toItems(true),
      };
    }
    final items = switch (tabId) {
      'album' => await api.albumSublist(),
      'artist' => await api.artistSublist(),
      _ => const <CoverItem>[],
    };
    return {tabKey(tabId): items};
  }

  @override
  void openFavorite(
    BuildContext context,
    dynamic ref,
    String tabId,
    CoverItem item,
  ) {
    switch (tabId) {
      case 'album':
        showNeteaseAlbumDialog(context, item);
      case 'artist':
        showNeteaseArtistDialog(context, item);
      default:
        showPlaylistDetailDialog(context, item);
    }
  }

  @override
  String favLoginDesc(AppLocalizations l10n) => l10n.pageFavLoginDesc;

  @override
  String favEmptyHint(AppLocalizations l10n) => l10n.pageFavEmptyHint;

  // ── 歌单管理 ──────────────────────────────────────────────────

  @override
  bool playlistManageSupported(dynamic ref) => true;

  @override
  bool playlistPrivacySupported(dynamic ref) => true;

  @override
  Future<UserPlaylists> fetchUserPlaylists(dynamic ref) async {
    final account = ref.read(neteaseAuthProvider);
    if (account == null) return const UserPlaylists(loaded: true);
    final NeteaseApi api = ref.read(neteaseApiProvider);
    final list = await api.userPlaylists(account.userId);
    final items = [
      for (final p in list)
        UserPlaylist(
          id: p.id,
          name: p.name,
          cover: p.cover,
          trackCount: p.trackCount,
          owner: p.owner,
          description: p.description,
          collected: p.subscribed,
        ),
    ];
    // 「我喜欢的音乐」= 首位且自建（与 likedTrackIds 的「首个歌单」约定一致）。
    final likedId = items.isNotEmpty && !items.first.collected
        ? items.first.id
        : null;
    return UserPlaylists(all: items, loaded: true, likedId: likedId);
  }

  @override
  Future<void> setPlaylistCollected(
    dynamic ref,
    String id, {
    required bool collected,
  }) {
    final NeteaseApi api = ref.read(neteaseApiProvider);
    return api.subscribePlaylist(id, subscribe: collected);
  }

  @override
  Future<String?> createPlaylist(
    dynamic ref,
    String name, {
    String? description,
    int privacy = 0,
  }) {
    final NeteaseApi api = ref.read(neteaseApiProvider);
    return api.createPlaylist(name, privacy: privacy);
  }

  @override
  Future<void> updatePlaylist(
    dynamic ref,
    String id, {
    String? name,
    String? description,
  }) async {
    final NeteaseApi api = ref.read(neteaseApiProvider);
    if (name != null) await api.updatePlaylistName(id, name);
    if (description != null) await api.updatePlaylistDesc(id, description);
  }

  @override
  Future<void> deletePlaylist(dynamic ref, String id) {
    final NeteaseApi api = ref.read(neteaseApiProvider);
    return api.deletePlaylist(id);
  }

  @override
  Future<int?> addTracksToPlaylist(
    dynamic ref,
    String id,
    List<String> trackIds,
  ) {
    final NeteaseApi api = ref.read(neteaseApiProvider);
    return api.playlistAddTracks(id, trackIds);
  }

  @override
  Future<void> removeTracksFromPlaylist(
    dynamic ref,
    String id,
    List<String> trackIds,
  ) {
    final NeteaseApi api = ref.read(neteaseApiProvider);
    return api.playlistRemoveTracks(id, trackIds);
  }
}
