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
/// 写操作（红心增删 / 歌单增删改）走 `pl3_add` / `pl3_delete` /
/// `pl3_addlist` 等 POST op，报文形态尚未闭环，因此 `setLiked` 按
/// 「不支持」处理：红心按钮隐藏、同步只读。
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

  /// 读云端「我喜欢」，但**不写**：`pl3_add` / `pl3_delete` 的 body 形态未闭环。
  ///
  /// `supportsLiked` 为真让「我喜欢」页展示云端列表；写入口由红心控制器按
  /// [setLiked] 抛错兜底，UI 侧走「操作失败」提示而不是假装成功。
  @override
  bool get likedLocalDelta => false;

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
    // 异步抛（而非 `=> throw`）：与 `Future<void>` 契约一致，调用方的
    // `await` / `expectLater` 才能接住，不会变成未捕获的同步异常。
    throw KwApiException(
      'KW 的「我喜欢」目前只读同步（写接口未闭环）',
      path: 'cloud/pl3_add',
    );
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
    final result = await ref.read(kuwoApiProvider).likedPlaylistCovers();
    if (result.error.isNotEmpty) {
      // `USER_INVALID` = sid 已失效，但本地仍有 uid/sid（页面看到的是「已登录」）。
      // 静默成空列表会让用户以为「收藏没了」；抛错让页面走错误态 + 重试，
      // 并保留登录入口让用户重新扫码。
      throw KwApiException(
        result.error == 'USER_INVALID'
            ? '登录状态已失效，请重新登录'
            : '收藏歌单获取失败（${result.error}）',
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
