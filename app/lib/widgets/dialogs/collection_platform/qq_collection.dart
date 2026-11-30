// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../collection_platform.dart';

// ── QM ─────────────────────────────────────────────────────────────────

class _QqCollection extends CollectionPlatform {
  @override
  String get source => 'qqmusic';

  @override
  String label(AppLocalizations l10n) => l10n.platformQQMusic;

  @override
  ProviderListenable<Object?>? get authSignal =>
      qqMusicApiProvider.select<Object?>((s) => s.isLoggedIn);

  @override
  String likeFailedText(AppLocalizations l10n) => l10n.toastQqLikeSyncFailed;

  @override
  NotifierProvider<ShellPageSelection<String>, String?> get tabSelection =>
      favoritesQqTabProvider;

  @override
  List<String> get tabIds => const ['created', 'collectedPlaylist', 'liked'];

  @override
  bool loggedIn(dynamic ref) => ref.read(qqMusicApiProvider).isLoggedIn;

  @override
  bool likedAvailable(dynamic ref) => true; // 本机红心无需登录

  @override
  bool get localLikedStore => true;

  @override
  Future<void> login(BuildContext context) => showQqMusicLoginDialog(context);

  @override
  String likeKey(Track t) => qqLikeKey(t);

  @override
  String? likedUserKey(dynamic ref) => QqLikedStore.userKey;

  @override
  Future<Set<String>> fetchLikedIds(dynamic ref) async {
    final store = ref.read(qqLikedStoreProvider);
    await store.ensureLoaded();
    final local = store.midSet;
    if (!kQqFavExperimental || !loggedIn(ref)) return local;
    try {
      final online = await ref.read(qqMusicApiProvider).likedSongmids();
      return {...local, ...online};
    } catch (_) {
      return local;
    }
  }

  @override
  Future<List<Track>> fetchLikedTracks(dynamic ref) async {
    final store = ref.read(qqLikedStoreProvider);
    await store.ensureLoaded();
    return store.tracks;
  }

  @override
  Future<void> setLiked(dynamic ref, Track t, bool like) async {
    final key = qqLikeKey(t);
    if (key.isEmpty) return;
    final store = ref.read(qqLikedStoreProvider);
    if (kQqFavExperimental && loggedIn(ref)) {
      // 在线写失败 → 抛错（由 LikeController 回滚且不落本机库）。
      await ref.read(qqMusicApiProvider).like(key, like: like, songId: t.id);
    }
    if (like) {
      await store.add(t);
    } else {
      await store.removeByKey(key);
    }
  }

  @override
  LikedView likedView(dynamic ref) {
    final store = ref.read(qqLikedStoreProvider);
    return LikedView(
      tracks: store.tracks,
      total: store.tracks.length,
      loaded: store.loaded,
      loading: store.loading,
      error: store.error,
      likeIds: store.midSet,
    );
  }

  @override
  void ensureLikedLoaded(dynamic ref) {
    unawaited(ref.read(qqLikedStoreProvider).ensureLoaded());
    if (kQqFavExperimental && loggedIn(ref)) {
      unawaited(_mergeOnlineQuiet(ref));
    }
  }

  Future<void> _mergeOnlineQuiet(dynamic ref) async {
    try {
      final online = await ref.read(qqMusicApiProvider).likedSongs();
      await ref.read(qqLikedStoreProvider).mergeOnline(online);
      ref.read(likeControllerProvider).mergeOnlineQq(online);
    } catch (_) {
      // 静默：页内「同步在线收藏」按钮提供显式重试与提示
    }
  }

  @override
  String likedRefreshLabel(AppLocalizations l10n) => l10n.pageLikedQqSyncOnline;

  @override
  bool likedShowRefresh(dynamic ref, LikedView view) =>
      view.loaded && (view.tracks.isNotEmpty || loggedIn(ref));

  @override
  Future<void> likedRefresh(BuildContext context, dynamic ref) =>
      _syncOnline(context, ref);

  Future<void> _syncOnline(BuildContext context, dynamic ref) async {
    final l10n = context.l10n;
    if (!kQqFavExperimental) {
      toast(l10n.toastQqLikeSyncFailed);
      return;
    }
    if (!loggedIn(ref)) {
      final ok = await showQqMusicLoginDialog(context);
      if (ok != true) return;
    }
    try {
      final online = await ref.read(qqMusicApiProvider).likedSongs();
      final n = await ref.read(qqLikedStoreProvider).mergeOnline(online);
      ref.read(likeControllerProvider).mergeOnlineQq(online);
      toast(
        n > 0 ? l10n.pageLikedQqSynced(count: n) : l10n.pageLikedQqSyncedNone,
      );
    } catch (_) {
      toast(l10n.toastQqLikeSyncFailed);
    }
  }

  @override
  ({String label, Future<void> Function(BuildContext, dynamic) run})?
  likedEmptyAction(AppLocalizations l10n, dynamic ref) {
    if (!loggedIn(ref)) {
      return (
        label: l10n.pageLikedQqLoginSync,
        run: (ctx, r) async => showQqMusicLoginDialog(ctx),
      );
    }
    return (label: l10n.pageLikedQqSyncOnline, run: _syncOnline);
  }

  @override
  String likedSubtitle(dynamic ref, AppLocalizations l10n, LikedView view) =>
      view.tracks.isEmpty
      ? l10n.pageLikedQqHint
      : l10n.commonSongCountHint(count: view.tracks.length);

  @override
  String likedLoginDesc(AppLocalizations l10n) =>
      l10n.pageLikedNeteaseLoginDesc;

  @override
  String likedEmptyTitle(AppLocalizations l10n) => l10n.pageLikedQqEmptyTitle;

  @override
  String likedEmptyHint(AppLocalizations l10n) => l10n.pageLikedQqEmptyHint;

  @override
  List<CollectionTab> tabs(AppLocalizations l10n) => [
    CollectionTab('created', (l) => l.pageFavKgCreated, EtaIcons.music2Outline),
    CollectionTab(
      'collectedPlaylist',
      (l) => l.pageFavKgCollectedPlaylist,
      EtaIcons.music2Outline,
    ),
    CollectionTab('liked', (l) => l.sidebarLiked, EtaIcons.music2Outline),
  ];

  @override
  String get defaultTabId => 'created';

  @override
  Future<Map<String, List<CoverItem>>> fetchFavorites(
    dynamic ref,
    String tabId,
  ) async {
    // 同 NT/KG：显式类型，保持 userLibrary 返回的 List<CoverItem> 静态类型。
    final QqMusicApi api = ref.read(qqMusicApiProvider);
    final lib = await api.userLibrary();
    return {
      tabKey('created'): lib.created,
      tabKey('collectedPlaylist'): lib.collected,
      tabKey('liked'): lib.likedTotal <= 0
          ? const []
          : [
              CoverItem(
                id: 'profile:favorites',
                title: '我喜欢',
                cover: lib.likedCover.isEmpty ? null : lib.likedCover,
                trackCount: lib.likedTotal,
                source: 'qqmusic',
              ),
            ],
    };
  }

  @override
  void openFavorite(
    BuildContext context,
    dynamic ref,
    String tabId,
    CoverItem item,
  ) {
    if (tabId == 'liked') {
      showQqTracksDialog(
        context,
        title: item.title,
        subtitle: context.l10n.trackListArtistHotSongs,
        loadTracks: (r) => r.read(qqMusicApiProvider).likedSongs(),
      );
      return;
    }
    showQqPlaylistDetailDialog(context, item);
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
        'collectedPlaylist' => l10n.pageFavKgCollectedPlaylistLoginHint,
        'liked' => l10n.pageFavKgCollectedAlbumLoginHint,
        _ => l10n.pageFavKgCreatedLoginHint,
      };
    }
    return switch (tabId) {
      'collectedPlaylist' => l10n.pageFavKgCollectedPlaylistCount(count: count),
      'liked' => l10n.pageFavKgCollectedAlbumCount(count: count),
      _ => l10n.pageFavKgCreatedCount(count: count),
    };
  }

  @override
  String favLoginDesc(AppLocalizations l10n) => l10n.pageFavLoginDesc;

  @override
  String favEmptyHint(AppLocalizations l10n) => l10n.pageFavEmptyHint;
}
