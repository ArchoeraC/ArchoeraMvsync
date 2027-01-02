// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 「收藏 / 我喜欢」平台注册表测试：注册项、分类 Tab、红心键归一、能力位。
///
/// 两个页面与 `LikedStore`/`LikeController` 的行为都由本注册表驱动；这里锁定
/// 各平台声明，避免以后改注册项时悄悄改变页面形态或红心路由。
library;

import 'package:flutter/widgets.dart' show BuildContext, Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/services/kugou/kugou_api.dart';
import 'package:archoera_mvsync/services/netease/apis_netease_caller.dart';
import 'package:archoera_mvsync/services/netease/netease_api.dart';
import 'package:archoera_mvsync/services/netease/track.dart';
import 'package:archoera_mvsync/services/qqmusic/qqmusic_api.dart';
import 'package:archoera_mvsync/stores/shell_page_state.dart';
import 'package:archoera_mvsync/stores/providers.dart';
import 'package:archoera_mvsync/widgets/dialogs/collection_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final l10n = lookupAppLocalizations(const Locale('zh'));

  test('registered platforms and the unregistered NT fallback', () {
    for (final s in const ['netease', 'kugou', 'qqmusic', 'bilibili']) {
      expect(collectionPlatform(s).source, s, reason: '$s not registered or misplaced');
    }
    expect(collectionPlatform('streaming').source, 'netease');
    expect(collectionPlatform('subsonic').source, 'netease');
  });

  test('category tabs: tabs() matches tabIds and includes the default entry', () {
    expect(collectionPlatform('netease').tabIds, [
      'created',
      'playlist',
      'album',
      'artist',
    ]);
    expect(collectionPlatform('kugou').tabIds, [
      'created',
      'collectedPlaylist',
      'collectedAlbum',
    ]);
    expect(collectionPlatform('qqmusic').tabIds, [
      'created',
      'collectedPlaylist',
      'liked',
    ]);

    for (final s in const ['netease', 'kugou', 'qqmusic']) {
      final p = collectionPlatform(s);
      expect(p.tabs(l10n).map((t) => t.id).toList(), p.tabIds);
      expect(p.tabIds.contains(p.defaultTabId), isTrue);
      expect(p.tabKey(p.defaultTabId), '$s.${p.defaultTabId}');
    }

    final bl = collectionPlatform('bilibili');
    expect(bl.tabIds, ['created', 'collected']);
    expect(bl.tabs(l10n).map((t) => t.id).toList(), ['created', 'collected']);
    expect(bl.defaultTabId, 'created');
    expect(bl.tabKey('created'), 'bilibili.created');
  });

  test('liked key normalization (lowercase hash for KG / id otherwise)', () {
    Track t(String source) => Track(id: 'AbC', title: 'x', source: source);
    expect(collectionPlatform('netease').likeKey(t('netease')), 'AbC');
    expect(collectionPlatform('kugou').likeKey(t('kugou')), 'abc');
    expect(collectionPlatform('qqmusic').likeKey(t('qqmusic')), 'AbC');
  });

  test('local library / reconcile capabilities', () {
    expect(collectionPlatform('qqmusic').localLikedStore, isTrue);
    expect(collectionPlatform('qqmusic').reconcileLiked, isFalse);
    for (final s in const ['netease', 'kugou']) {
      expect(collectionPlatform(s).localLikedStore, isFalse);
      expect(collectionPlatform(s).reconcileLiked, isTrue);
    }
  });

  test('capabilities: existing music sources expose both liked and favorites', () {
    for (final s in const ['netease', 'kugou', 'qqmusic']) {
      expect(collectionPlatform(s).supportsLiked, isTrue, reason: s);
      expect(collectionPlatform(s).supportsFavorites, isTrue, reason: s);
    }
    // BL：只有收藏，没有我喜欢。
    final bl = collectionPlatform('bilibili');
    expect(bl.supportsLiked, isFalse);
    expect(bl.supportsFavorites, isTrue);
  });

  test('favorites-only base classes turn liked off and keep the favorites page capabilities', () async {
    final adapter = _FakeFavoritesOnly();
    expect(adapter.supportsLiked, isFalse);
    expect(adapter.supportsFavorites, isTrue);
    expect(adapter.likedAvailable(Object()), isFalse);
    expect(await adapter.fetchLikedIds(Object()), isEmpty);
    expect(await adapter.fetchLikedTracks(Object()), isEmpty);
    expect(adapter.likedView(Object()).tracks, isEmpty);
    expect(
      () => adapter.setLiked(
        Object(),
        Track(id: 'BV1Cjxy68EKv', title: 'x', source: 'bilibili'),
        true,
      ),
      throwsUnsupportedError,
    );
  });

  // 回归：`ref` 参数是 dynamic，`ref.read(...)` 返回 dynamic；若适配器里不把
  // API 取成有静态类型的局部变量，`.where`/`.map` 会走动态派发——闭包参数退化
  // 为 dynamic，`map(...).toList()` 产出 `List<dynamic>`。收藏页此前用「静默
  // 失败」把运行时类型错误当空列表吞掉，掩盖了缺陷；改为错误态后暴露。
  // 这里用假 Provider 真跑一遍 fetchFavorites，锁定返回值为 List<CoverItem>。
  test('fetchFavorites returns List<CoverItem> (guards against dynamic dispatch regressions)', () async {
    final container = ProviderContainer(
      overrides: [
        neteaseApiProvider.overrideWithValue(_FakeNeteaseApi()),
        neteaseAuthProvider.overrideWith(_FakeNeteaseAuth.new),
        kugouApiProvider.overrideWith((ref) => _FakeKugouApi()),
        qqMusicApiProvider.overrideWith((ref) => _FakeQqMusicApi()),
      ],
    );
    addTearDown(container.dispose);

    final nt = await collectionPlatform('netease')
        .fetchFavorites(container, 'playlist');
    expect(nt['netease.playlist'], isA<List<CoverItem>>());
    // 一次 user_playlist 同时填充两类：收藏（subscribed）与自建。
    expect(nt['netease.playlist']!.map((e) => e.id).toList(), ['1']);
    expect(nt['netease.created']!.map((e) => e.id).toList(), ['2']);

    final kg = await collectionPlatform('kugou')
        .fetchFavorites(container, 'created');
    expect(kg['kugou.created'], isA<List<CoverItem>>());
    expect(kg['kugou.created']!.single.title, 'c1');
    expect(kg['kugou.collectedPlaylist']!.single.title, 'p1');
    expect(kg['kugou.collectedAlbum']!.single.title, 'a1');

    final qq = await collectionPlatform('qqmusic')
        .fetchFavorites(container, 'created');
    expect(qq['qqmusic.created'], isA<List<CoverItem>>());
  });
}

// ── 假 API（仅覆盖 fetchFavorites 触及的方法） ──────────────────────

class _FakeNeteaseAuth extends NeteaseAuthNotifier {
  @override
  NeteaseAccount? build() =>
      const NeteaseAccount(userId: 'u1', nickname: 'tester');
}

class _FakeNeteaseApi extends NeteaseApi {
  _FakeNeteaseApi() : super(ApisNeteaseCaller());

  @override
  Future<List<PlaylistItem>> userPlaylists(
    String uid, {
    int limit = 200,
  }) async {
    return const [
      PlaylistItem(id: '1', name: 'sub', subscribed: true),
      PlaylistItem(id: '2', name: 'own'),
    ];
  }

  @override
  Future<List<CoverItem>> albumSublist({
    int limit = 100,
    int offset = 0,
  }) async {
    return const [];
  }

  @override
  Future<List<CoverItem>> artistSublist({
    int limit = 100,
    int offset = 0,
  }) async {
    return const [];
  }
}

class _FakeKugouApi extends KugouApi {
  @override
  Future<KugouLibrary> userLibrary() async {
    return const KugouLibrary(
      items: [
        KugouLibraryItem(
          type: KugouLibraryType.createdPlaylist,
          id: 'c1',
          title: 'c1',
        ),
        KugouLibraryItem(
          type: KugouLibraryType.collectedPlaylist,
          id: 'p1',
          title: 'p1',
        ),
        KugouLibraryItem(
          type: KugouLibraryType.collectedAlbum,
          id: 'a1',
          title: 'a1',
        ),
      ],
    );
  }
}

class _FakeQqMusicApi extends QqMusicApi {
  @override
  Future<
    ({
      List<CoverItem> created,
      List<CoverItem> collected,
      int likedTotal,
      String likedCover,
    })
  >
  userLibrary() async => (
    created: const <CoverItem>[],
    collected: const <CoverItem>[],
    likedTotal: 0,
    likedCover: '',
  );
}

/// 最小「只收藏」适配器：用于锁定 [FavoritesOnlyCollectionPlatform] 的红心默认。
class _FakeFavoritesOnly extends FavoritesOnlyCollectionPlatform {
  @override
  String get source => 'bilibili';

  @override
  String label(AppLocalizations l10n) => l10n.platformBilibili;

  @override
  bool loggedIn(dynamic ref) => true;

  @override
  Future<void> login(BuildContext context) async {}

  @override
  ProviderListenable<Object?>? get authSignal => null;

  @override
  String likeFailedText(AppLocalizations l10n) => '';

  @override
  List<CollectionTab> tabs(AppLocalizations l10n) => const [];

  @override
  List<String> get tabIds => const ['collected'];

  @override
  NotifierProvider<ShellPageSelection<String>, String?> get tabSelection =>
      favoritesNeteaseTabProvider;

  @override
  String get defaultTabId => 'collected';

  @override
  Future<Map<String, List<CoverItem>>> fetchFavorites(
    dynamic ref,
    String tabId,
  ) async => const <String, List<CoverItem>>{};

  @override
  void openFavorite(
    BuildContext context,
    dynamic ref,
    String tabId,
    CoverItem item,
  ) {}

  @override
  String favTabSubtitle(
    AppLocalizations l10n,
    String tabId,
    int count,
    bool loggedIn,
  ) => '';

  @override
  String favLoginDesc(AppLocalizations l10n) => '';

  @override
  String favEmptyHint(AppLocalizations l10n) => '';
}
