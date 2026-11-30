// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../collection_platform.dart';

// ── NT ─────────────────────────────────────────────────────────────────

class _NeteaseCollection extends CollectionPlatform {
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
  List<String> get tabIds => const ['created', 'playlist', 'album', 'artist'];

  @override
  bool loggedIn(dynamic ref) => ref.read(neteaseAuthProvider) != null;

  @override
  Future<void> login(BuildContext context) => showNeteaseLoginDialog(context);

  @override
  String likeKey(Track t) => t.id;

  @override
  bool get likedLocalDelta => true;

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
  LikedView likedView(dynamic ref) {
    final store = ref.read(likedStoreProvider);
    return LikedView(
      tracks: store.tracks(source),
      total: store.total(source),
      loaded: store.loaded(source),
      loading: store.loading(source),
      error: store.error(source),
      likeIds: ref.read(likeControllerProvider).idsFor(source),
    );
  }

  @override
  void resetLiked(dynamic ref) => ref.read(likedStoreProvider).reset(source);

  @override
  void ensureLikedLoaded(dynamic ref) =>
      ref.read(likedStoreProvider).ensureLoaded(source);

  @override
  Future<void> likedRefresh(BuildContext context, dynamic ref) =>
      ref.read(likedStoreProvider).refresh(source, writeCache: true);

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
  List<CollectionTab> tabs(AppLocalizations l10n) => [
    // 自建歌单（可编辑 / 删除 / 加歌）+ 收藏的歌单（只读收藏视图）。
    CollectionTab('created', (l) => l.pageFavKgCreated, EtaIcons.music2Outline),
    CollectionTab(
      'playlist',
      (l) => l.pageFavKgCollectedPlaylist,
      EtaIcons.playlist,
    ),
    CollectionTab('album', (l) => l.commonAlbums, EtaIcons.albumOutline),
    CollectionTab(
      'artist',
      (l) => l.commonArtists,
      EtaIcons.userOutline,
      extent: 150,
    ),
  ];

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
  String favTabSubtitle(
    AppLocalizations l10n,
    String tabId,
    int count,
    bool loggedIn,
  ) {
    if (!loggedIn) {
      return switch (tabId) {
        'created' => l10n.pageFavKgCreatedLoginHint,
        'album' => l10n.pageFavAlbumLoginHint,
        'artist' => l10n.pageFavArtistLoginHint,
        _ => l10n.pageFavPlaylistLoginHint,
      };
    }
    return switch (tabId) {
      'created' => l10n.pageFavKgCreatedCount(count: count),
      'album' => l10n.pageFavAlbumCount(count: count),
      'artist' => l10n.pageFavArtistCount(count: count),
      _ => l10n.pageFavPlaylistCount(count: count),
    };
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
