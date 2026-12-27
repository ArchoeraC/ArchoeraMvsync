// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../collection_platform.dart';

// ── KW（「我喜欢」+ 收藏的歌单） ───────────────────────────────────────

/// 酷我收藏适配器。
///
/// 依据拆包静态分析：
/// - 「我喜欢」：**新云同步**（`KwModNewCloudSync.dll`）——`pl3_getuserlists`
///   找 `type=MYFAVORITE` 的列表，再 `pl3_getlist&pid=&sig=&pn=` 逐页取歌；
/// - 收藏的歌单：旧接口 `pl.svc?op=getlikeinfo`（明文 `uid`/`sid`）；
/// - 歌单曲目：`pl.svc?op=getlistinfo`（`pid` 即上两处拿到的 id）。
///
/// 红心写入：`pl3_add` / `pl3_delete`（POST + 紧凑 JSON，`pos` 仅新增时携带）。
/// 歌单管理写操作（`pl3_addlist` / `pl3_editlist` 等）报文尚未逐项复核，
/// 仍按「不支持」处理。
class _KuwoCollection extends CollectionPlatform {
  @override
  String get source => 'kuwo';

  @override
  String label(AppLocalizations l10n) => l10n.platformKuwo;

  @override
  ProviderListenable<Object?>? get authSignal =>
      kuwoApiProvider.select<Object?>((s) => s.isLoggedIn);

  @override
  bool loggedIn(dynamic ref) => ref.read(kuwoApiProvider).isLoggedIn;

  @override
  Future<void> login(BuildContext context) async {
    await showKuwoLoginDialog(context);
  }

  @override
  String likeFailedText(AppLocalizations l10n) =>
      l10n.commentLoginRequired(platform: l10n.brandKuwo);

  // ── 我喜欢 ──────────────────────────────────────────────────────

  @override
  bool get supportsLiked => true;

  /// 红心读写都走新云同步：读 `pl3_getuserlists` + `pl3_getlist`，
  /// 写 `pl3_add` / `pl3_delete`（POST + 紧凑 JSON，见 `analysis-heart-write.md`）。
  @override
  bool get likedLocalDelta => true;

  @override
  bool get reconcileLiked => true;

  @override
  String likeKey(Track t) => t.kuwo?.rid ?? t.id;

  @override
  String? likedUserKey(dynamic ref) {
    final uid = ref.read(kuwoApiProvider).uid;
    return uid.isEmpty ? null : uid;
  }

  @override
  Future<Set<String>> fetchLikedIds(dynamic ref) async {
    final tracks = await ref.read(kuwoApiProvider).likedTracks();
    return {for (final t in tracks) likeKey(t)};
  }

  @override
  Future<List<Track>> fetchLikedTracks(dynamic ref) =>
      ref.read(kuwoApiProvider).likedTracks();

  @override
  Future<void> setLiked(dynamic ref, Track t, bool like) async {
    final l10n = currentL10n();
    if (!loggedIn(ref)) {
      throw KwApiException(
        l10n.kwErrLikedNotLoggedIn,
        path: 'cloud/pl3_add',
      );
    }
    final rid = t.kuwo?.rid ?? (t.source == 'kuwo' ? t.id : '');
    if (rid.isEmpty) {
      throw KwApiException(
        l10n.kwErrMissingRid,
        path: 'cloud/pl3_add',
      );
    }
    await ref.read(kuwoApiProvider).setFavorite(rid, like: like);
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
      : l10n.pageLikedKwLoginHint;

  @override
  String likedLoginDesc(AppLocalizations l10n) => l10n.pageLikedKwLoginHint;

  @override
  String likedEmptyHint(AppLocalizations l10n) => l10n.pageLikedKwEmptyHint;

  // ── 收藏页 ──────────────────────────────────────────────────────

  @override
  NotifierProvider<ShellPageSelection<String>, String?> get tabSelection =>
      favoritesKuwoTabProvider;

  @override
  String get defaultTabId => 'collectedPlaylist';

  @override
  List<CollectionTabSpec> get tabSpecs => [
    CollectionTabSpec(
      'collectedPlaylist',
      (l) => l.pageFavKwCollectedPlaylist,
      EtaIcons.music2Outline,
      loginHint: (l) => l.pageFavKwCollectedPlaylistLoginHint,
      countLabel: (l, n) => l.pageFavKwCollectedPlaylistCount(count: n),
    ),
  ];

  @override
  Future<Map<String, List<CoverItem>>> fetchFavorites(
    dynamic ref,
    String tabId,
  ) async {
    if (!loggedIn(ref)) return {tabKey(tabId): const []};
    final l10n = currentL10n();
    final result = await ref.read(kuwoApiProvider).likedPlaylistCovers();
    if (result.error.isNotEmpty) {
      // `USER_INVALID` = sid 已失效，但本地仍有 uid/sid（页面看到的是「已登录」）。
      // 静默成空列表会让用户以为「收藏没了」；抛错让页面走错误态 + 重试，
      // 并保留登录入口让用户重新扫码。
      throw KwApiException(
        result.error == 'USER_INVALID'
            ? l10n.kwErrLoginExpired
            : l10n.kwErrFavPlaylistFetch(error: result.error),
        path: 'playlist/liked',
      );
    }
    return {tabKey(tabId): result.items};
  }

  @override
  void openFavorite(
    BuildContext context,
    dynamic ref,
    String tabId,
    CoverItem item,
  ) => showKuwoPlaylistDetailDialog(context, item);

  @override
  String favLoginDesc(AppLocalizations l10n) => l10n.pageFavKwLoginDesc;

  @override
  String favEmptyHint(AppLocalizations l10n) => l10n.pageFavKwEmptyHint;
}
