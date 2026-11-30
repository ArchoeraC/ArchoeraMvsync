// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../collection_platform.dart';

// ── KG ─────────────────────────────────────────────────────────────────

class _KugouCollection extends CollectionPlatform {
  /// 最近一次 `/v7/get_all_list` 的条目索引（`CoverItem.id` → 条目），
  /// 收藏页打开时据此取 `listid` 做公开接口失败后的个人接口兜底。
  Map<String, KugouLibraryItem> _libraryItems = const {};

  @override
  String get source => 'kugou';

  @override
  String label(AppLocalizations l10n) => l10n.platformKugou;

  @override
  ProviderListenable<Object?>? get authSignal =>
      kugouApiProvider.select<Object?>((s) => s.session?.userid);

  @override
  String likeFailedText(AppLocalizations l10n) => l10n.toastLoginRequiredKugou;

  @override
  NotifierProvider<ShellPageSelection<String>, String?> get tabSelection =>
      favoritesKugouTabProvider;

  @override
  List<String> get tabIds => const [
    'created',
    'collectedPlaylist',
    'collectedAlbum',
  ];

  @override
  bool loggedIn(dynamic ref) => ref.read(kugouApiProvider).session != null;

  @override
  Future<void> login(BuildContext context) async {
    await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.5),
      barrierDismissible: false,
      builder: (_) => const KgQrLoginDialog(),
    );
  }

  @override
  String likeKey(Track t) => (t.kugou?.hash ?? t.id).toLowerCase();

  @override
  bool get likedLocalDelta => true;

  @override
  String? likedUserKey(dynamic ref) =>
      ref.read(kugouApiProvider).session?.userid;

  @override
  Future<Set<String>> fetchLikedIds(dynamic ref) =>
      ref.read(kugouApiProvider).likedHashSet();

  @override
  Future<List<Track>> fetchLikedTracks(dynamic ref) =>
      ref.read(kugouApiProvider).likedTracks();

  @override
  Future<void> setLiked(dynamic ref, Track t, bool like) {
    final api = ref.read(kugouApiProvider);
    return like ? api.addToLike(t) : api.removeFromLike(t);
  }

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
      : l10n.pageLikedKugouLoginHint;

  @override
  String likedLoginDesc(AppLocalizations l10n) => l10n.pageLikedKugouLoginDesc;

  @override
  String likedEmptyHint(AppLocalizations l10n) => l10n.pageLikedKugouEmptyHint;

  @override
  List<CollectionTab> tabs(AppLocalizations l10n) => [
    CollectionTab('created', (l) => l.pageFavKgCreated, EtaIcons.music2Outline),
    CollectionTab(
      'collectedPlaylist',
      (l) => l.pageFavKgCollectedPlaylist,
      EtaIcons.music2Outline,
    ),
    CollectionTab(
      'collectedAlbum',
      (l) => l.pageFavKgCollectedAlbum,
      EtaIcons.music2Outline,
    ),
  ];

  @override
  String get defaultTabId => 'created';

  @override
  Future<Map<String, List<CoverItem>>> fetchFavorites(
    dynamic ref,
    String tabId,
  ) async {
    // 同 NT：显式类型避免动态派发把 map 结果退化成 List<dynamic>
    // （List<dynamic> 不是 List<CoverItem> 的子类型 → 运行时类型错误）。
    final KugouApi api = ref.read(kugouApiProvider);
    final lib = await api.userLibrary();
    // 收藏页打开条目时要拿 listid（个人接口兜底），按 gid 建索引。
    _libraryItems = {for (final i in lib.items) i.id: i};
    // 一次 `/v7/get_all_list` 拉全部分类（切 tab 不再重复请求）。
    return {
      tabKey('created'): lib.createdPlaylists
          .map((i) => i.toCoverItem())
          .toList(),
      tabKey('collectedPlaylist'): lib.collectedPlaylists
          .map((i) => i.toCoverItem())
          .toList(),
      tabKey('collectedAlbum'): lib.collectedAlbums
          .map((i) => i.toCoverItem())
          .toList(),
    };
  }

  @override
  void openFavorite(
    BuildContext context,
    dynamic ref,
    String tabId,
    CoverItem item,
  ) {
    final lib = _libraryItems[item.id];
    if (lib?.isLiked ?? item.title == '我喜欢') {
      showKugouTracksDialog(
        context,
        title: item.title,
        cover: item.cover,
        loadTracks: (r) => r.read(kugouApiProvider).likedTracks(),
      );
      return;
    }
    // 个人接口（listid）优先：私有/收藏歌单也能量到全量、带 fileid，并统一
    // 反转成「最新在前」；没有 listid 才用 gid 公开接口（本身已是最新在前）。
    // 只有非 listid 的 id 才当 gid 传，避免把用户本地 listid 误当数字 specialid。
    final gid = (lib != null && lib.id == lib.listid) ? null : item.id;
    showKugouTracksDialog(
      context,
      title: item.title,
      subtitle: item.subtitle,
      cover: item.cover,
      loadTracks: (r) =>
          r.read(kugouApiProvider).userPlaylistTracks(lib?.listid, gid: gid),
    );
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
        'collectedAlbum' => l10n.pageFavKgCollectedAlbumLoginHint,
        _ => l10n.pageFavKgCreatedLoginHint,
      };
    }
    return switch (tabId) {
      'collectedPlaylist' => l10n.pageFavKgCollectedPlaylistCount(count: count),
      'collectedAlbum' => l10n.pageFavKgCollectedAlbumCount(count: count),
      _ => l10n.pageFavKgCreatedCount(count: count),
    };
  }

  @override
  String favLoginDesc(AppLocalizations l10n) => l10n.pageFavKugouLoginDesc;

  @override
  String favEmptyHint(AppLocalizations l10n) => l10n.pageFavKugouEmptyHint;
}
