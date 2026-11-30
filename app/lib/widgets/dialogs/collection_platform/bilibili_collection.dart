// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

part of '../collection_platform.dart';

// ── BL（只收藏夹，不含「我喜欢」） ─────────────────────────────────────

class _BilibiliCollection extends FavoritesOnlyCollectionPlatform {
  @override
  String get source => 'bilibili';

  @override
  String label(AppLocalizations l10n) => l10n.platformBilibili;

  @override
  ProviderListenable<Object?>? get authSignal =>
      bilibiliApiProvider.select<Object?>((s) => s.isLoggedIn);

  @override
  bool loggedIn(dynamic ref) => ref.read(bilibiliApiProvider).isLoggedIn;

  @override
  Future<void> login(BuildContext context) => showBilibiliLoginDialog(context);

  @override
  String likeFailedText(AppLocalizations l10n) => l10n.bilibiliLoginRequired;

  @override
  NotifierProvider<ShellPageSelection<String>, String?> get tabSelection =>
      favoritesBilibiliTabProvider;

  @override
  List<String> get tabIds => const ['created', 'collected'];

  @override
  String get defaultTabId => 'created';

  @override
  List<CollectionTab> tabs(AppLocalizations l10n) => [
    CollectionTab(
      'created',
      (l) => l.pageFavBiliCreated,
      EtaIcons.music2Outline,
    ),
    CollectionTab(
      'collected',
      (l) => l.pageFavBiliCollected,
      EtaIcons.starOutline,
    ),
  ];

  @override
  Future<Map<String, List<CoverItem>>> fetchFavorites(
    dynamic ref,
    String tabId,
  ) async {
    final BilibiliApi api = ref.read(bilibiliApiProvider);
    final AppLocalizations l10n = ref.read(l10nProvider);
    // 收藏页没有「加载更多」：按 50/页循环拉满（上限 5 页，避免小号一次
    // 打开就发几十个请求）。
    final collected = tabId == 'collected';
    final folders = <BilibiliFavFolder>[];
    var page = 1;
    for (var i = 0; i < 5; i++) {
      final result = await api.favoriteFolders(
        page: page,
        collected: collected,
      );
      folders.addAll(result.items);
      final next = result.nextCursor;
      if (next == null) break;
      final parsed = int.tryParse(next);
      if (parsed == null || parsed <= page) break;
      page = parsed;
    }
    return {
      tabKey(tabId): [
        for (final folder in folders)
          CoverItem(
            id: folder.id,
            title: folder.title,
            cover: folder.cover,
            subtitle: folder.count > 0
                ? l10n.bilibiliVideoCount(count: folder.count)
                : '',
            trackCount: folder.count,
            source: source,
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
    final AppLocalizations l10n = ref.read(l10nProvider);
    final progress = ValueNotifier<String?>(null);
    showKugouTracksDialog(
      context,
      title: item.title,
      subtitle: item.subtitle,
      cover: item.cover,
      progress: progress,
      loadTracks: (r) async {
        final BilibiliApi api = r.read(bilibiliApiProvider);
        final tracks = <Track>[];
        var page = 1;
        // 与 NeriPlayer 一致：分页拉满，50 页（1000 条）为安全上限。
        for (var i = 0; i < 50; i++) {
          final result = await api.favoriteVideos(item.id, page: page);
          tracks.addAll(result.items);
          progress.value = l10n.bilibiliFavLoadingProgress(
            count: tracks.length,
          );
          final next = result.nextCursor;
          if (next == null) break;
          final parsed = int.tryParse(next);
          if (parsed == null || parsed <= page) break;
          page = parsed;
        }
        // 失效 / 私密 / 非视频条目会被协议层过滤：数量对不上时明确提示。
        if (item.trackCount > tracks.length && tracks.isNotEmpty) {
          toast(
            l10n.bilibiliFavSkipped(count: item.trackCount - tracks.length),
          );
        }
        return tracks;
      },
    ).whenComplete(progress.dispose);
  }

  @override
  String favTabSubtitle(
    AppLocalizations l10n,
    String tabId,
    int count,
    bool loggedIn,
  ) => loggedIn
      ? l10n.pageFavBiliFolderCount(count: count)
      : l10n.pageFavBiliLoginHint;

  @override
  String favLoginDesc(AppLocalizations l10n) => l10n.pageFavBiliLoginDesc;

  @override
  String favEmptyHint(AppLocalizations l10n) => l10n.pageFavBiliEmptyHint;
}
