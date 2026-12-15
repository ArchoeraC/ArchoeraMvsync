// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 「收藏 / 我喜欢」平台注册表。
///
/// 我喜欢页、收藏页、`LikedStore`、`LikeController` 都只面向本文件的
/// [CollectionPlatform] 接口，不再出现具体平台分支。**新增音源 = 实现一个
/// [CollectionPlatform] 并放进 [_registry]**，两个页面与数据面无需改动。
///
/// 每个适配器负责该源的全部差异：
/// - 平台元信息：标签、是否启用（实验源开关）、登录态、登录动作；
/// - 我喜欢（红心）：红心键归一、id 集合、全量列表、收藏/取消、对账、
///   本机库（QM）等；
/// - 收藏页：分类 Tab、拉取、点击打开、副标题/空态/登录文案。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../apis/bilibili/core/types.dart' show BilibiliFavFolder;
import '../../l10n/generated/app_localizations.dart';
import '../../l10n/l10n.dart';
import '../../services/kugou/kugou_api.dart';
import '../../services/kuwo/kuwo_api.dart' show KwApiException;
import '../../services/bilibili/bilibili_api.dart';
import '../../services/netease/netease_api.dart';
import '../../services/netease/track.dart';
import '../../services/qqmusic/qq_liked_store.dart';
import '../../services/qqmusic/qqmusic_api.dart';
import '../../stores/app_prefs.dart';
import '../../stores/providers.dart';
import '../../stores/shell_page_state.dart';
import '../../stores/user_playlists.dart';
import '../common/toast.dart';
import 'bilibili_login_dialog.dart';
import 'kugou_login_button.dart';
import 'kuwo_login_dialog.dart';
import 'netease_login_dialog.dart';
import 'platform_adapter_registry.dart';
import 'qqmusic_login_dialog.dart';
import 'track_list_dialog.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';

part 'collection_platform/netease_collection.dart';
part 'collection_platform/kugou_collection.dart';
part 'collection_platform/kuwo_collection.dart';
part 'collection_platform/qq_collection.dart';
part 'collection_platform/bilibili_collection.dart';

/// 收藏页的一个分类 Tab。
class CollectionTab {
  const CollectionTab(this.id, this.label, this.icon, {this.extent = 180});

  final String id;
  final String Function(AppLocalizations l10n) label;
  final IconData icon;

  /// 网格最大列宽（NT 歌手用小封面）。
  final double extent;
}

/// 收藏页分类 Tab 的声明式规格。
///
/// 一份规格同时喂给 [CollectionPlatform.tabs]（本地化文案 / 图标 / 列宽）、
/// [CollectionPlatform.tabIds]（恢复选择时的无 l10n 校验）与
/// [CollectionPlatform.favTabSubtitle]（登录提示 / 计数），因此适配器不必再
/// 把同一组 Tab 声明两遍（历史上 `tabs()` 与 `tabIds` 各写一份，易漂移）。
class CollectionTabSpec {
  const CollectionTabSpec(
    this.id,
    this.label,
    this.icon, {
    this.extent = 180,
    this.loginHint,
    this.countLabel,
  });

  final String id;
  final String Function(AppLocalizations l10n) label;
  final IconData icon;
  final double extent;

  /// 未登录时的分类副标题（如「登录后可查看收藏的歌单」）。
  final String Function(AppLocalizations l10n)? loginHint;

  /// 已登录时的分类副标题，参数为条目数。
  final String Function(AppLocalizations l10n, int count)? countLabel;

  CollectionTab toTab(AppLocalizations l10n) =>
      CollectionTab(id, label, icon, extent: extent);
}

/// 我喜欢页当前平台的数据视图（屏蔽服务端 store / 本机库差异）。
class LikedView {
  const LikedView({
    required this.tracks,
    required this.total,
    required this.loaded,
    required this.loading,
    required this.error,
    required this.likeIds,
  });

  final List<Track> tracks;
  final int total;
  final bool loaded;
  final bool loading;
  final String error;

  /// 红心填充态判定用的键集。
  final Set<String> likeIds;
}

/// 单个音源的「收藏 / 我喜欢」适配器。
abstract class CollectionPlatform {
  /// 平台标识（与 `Track.source` 对齐）。
  String get source;

  /// 平台展示名（本地化）。
  String label(AppLocalizations l10n);

  /// 是否提供「我喜欢」（红心）能力；false = 只做收藏页（如 BL）。
  ///
  /// 红心入口（曲目右键 / 播放页 / 搜索行）与 `LikeController` 都以本能力位
  /// 为准；[likedAvailable] 只表达运行期状态（登录态 / 本机库）。
  bool get supportsLiked => true;

  /// 是否提供「收藏」页能力（分类 Tab / 收藏内容）。
  bool get supportsFavorites => true;

  /// 是否启用（实验源由设置开关控制；默认恒启用）。
  bool enabled(dynamic ref) => true;

  /// 是否已登录（收藏页 / 我喜欢页的登录门槛）。
  bool loggedIn(dynamic ref);

  /// 登录动作（弹对应平台登录框）。
  Future<void> login(BuildContext context);

  /// 登录态信号（页面据此监听并在变化时重置/重载）；无登录态的源返回 null。
  ///
  /// 类型明确为 [ProviderListenable]（而非 dynamic）：dynamic 实参会让
  /// `ref.listen` 以 `T=dynamic` 调用，Riverpod 内部的订阅实现类型判定失败 →
  /// 运行时 NoSuchMethodError（收藏/我喜欢页白屏）。
  ProviderListenable<Object?>? get authSignal;

  /// 红心操作失败时的提示文案。
  String likeFailedText(AppLocalizations l10n);

  /// 「我喜欢」是否可用（QM 本机红心无需登录 → true；默认同 [loggedIn]）。
  bool likedAvailable(dynamic ref) => loggedIn(ref);

  // ── 我喜欢（红心） ────────────────────────────────────────────────

  /// 本机红心库（QM）：列表/状态不经服务端，离线可用。
  bool get localLikedStore => false;

  /// 红心键（跨端稳定标识；NT=id，KG=hash，QM=songmid）。
  String likeKey(Track t);

  /// 是否参与权威列表对账（QM 本机列表不走对账）。
  bool get reconcileLiked => !localLikedStore;

  /// 收藏成功 / 取消后是否维护共享「我喜欢」列表增量（NT / KG 覆写为 true）。
  bool get likedLocalDelta => false;

  /// 缓存 user key（NT uid / KG userid / QM 'local'）。
  String? likedUserKey(dynamic ref);

  /// 轻量红心 id 集合（启动同步用）。
  Future<Set<String>> fetchLikedIds(dynamic ref);

  /// 全量「我喜欢的」曲目（`LikedStore` 用）。
  Future<List<Track>> fetchLikedTracks(dynamic ref);

  /// 收藏 / 取消收藏（乐观更新由 `LikeController` 负责，这里只做调用）。
  Future<void> setLiked(dynamic ref, Track t, bool like);

  /// 我喜欢页展示视图（服务端 store / 本机库）。
  LikedView likedView(dynamic ref);

  /// 登录态变化时的处理（重置；QM 本机库无需处理）。
  void resetLiked(dynamic ref) {}

  /// 进入页面时的加载（QM 会顺带并入在线收藏）。
  void ensureLikedLoaded(dynamic ref);

  /// 刷新按钮文案（QM 为「同步在线收藏」）。
  String likedRefreshLabel(AppLocalizations l10n) => l10n.commonRefresh;

  /// 刷新按钮是否显示。
  bool likedShowRefresh(dynamic ref, LikedView view) =>
      view.loaded && view.tracks.isNotEmpty;

  /// 刷新动作。
  Future<void> likedRefresh(BuildContext context, dynamic ref);

  /// 空态额外动作（QM 登录/同步）；无 → null。
  ({String label, Future<void> Function(BuildContext, dynamic) run})?
  likedEmptyAction(AppLocalizations l10n, dynamic ref) => null;

  /// 副标题（未登录提示 / 歌曲数）；需要 ref 以读取本平台可用性。
  String likedSubtitle(dynamic ref, AppLocalizations l10n, LikedView view);

  String likedLoginDesc(AppLocalizations l10n);
  String likedEmptyTitle(AppLocalizations l10n) => l10n.pageLikedEmpty;
  String likedEmptyHint(AppLocalizations l10n);

  // ── 收藏页 ──────────────────────────────────────────────────────

  /// 该平台的分类 Tab 声明（顺序即展示顺序）；[tabs] / [tabIds] 由它派生。
  ///
  /// 覆写本项即可，两个派生成员不必各自维护。
  List<CollectionTabSpec> get tabSpecs => const [];

  /// 分类 Tab（由 [tabSpecs] 按当前语言生成）。
  List<CollectionTab> tabs(AppLocalizations l10n) => [
    for (final spec in tabSpecs) spec.toTab(l10n),
  ];

  /// 分类 id 列表（无 l10n 依赖；恢复选择时校验用）。
  List<String> get tabIds => [for (final spec in tabSpecs) spec.id];

  /// 按 id 取分类规格；未注册返回 null。
  CollectionTabSpec? tabSpec(String id) {
    for (final spec in tabSpecs) {
      if (spec.id == id) return spec;
    }
    return null;
  }

  /// [tabId] 未命中时沿用的副标题来源（对齐各平台历史 switch 的 default 分支）；
  /// null = 取 [tabSpecs] 首项。
  CollectionTabSpec? get fallbackTabSpec => null;

  /// 该平台在收藏页的分类选择（跨壳内容卸载/重挂载保留）。
  NotifierProvider<ShellPageSelection<String>, String?> get tabSelection;

  String get defaultTabId;

  /// 拉取某分类；返回「tabKey → 数据」映射（一次请求可填充多个分类，
  /// 如 KG/QQ 的曲库接口）。key 形如 `'$source.$tabId'`。
  Future<Map<String, List<CoverItem>>> fetchFavorites(
    dynamic ref,
    String tabId,
  );

  /// 点击某个封面项的打开动作。
  void openFavorite(
    BuildContext context,
    dynamic ref,
    String tabId,
    CoverItem item,
  );

  /// 分类副标题（登录提示 / 计数）；文案声明在 [CollectionTabSpec] 上。
  String favTabSubtitle(
    AppLocalizations l10n,
    String tabId,
    int count,
    bool loggedIn,
  ) {
    final spec = tabSpec(tabId) ?? fallbackTabSpec ?? tabSpecs.first;
    return loggedIn
        ? spec.countLabel?.call(l10n, count) ?? ''
        : spec.loginHint?.call(l10n) ?? '';
  }

  String favLoginDesc(AppLocalizations l10n);
  String favEmptyHint(AppLocalizations l10n);

  // ── 歌单管理（收藏 / 新建 / 编辑 / 删除 / 增删歌曲）──────────────
  //
  // 仅支持用户歌单管理的音源实现（如 NT）；其余默认「不支持」，UI 自动
  // 隐藏相关入口。**新增音源只需实现这些方法**，UI 与数据面无需改动。

  /// 是否支持用户歌单管理。
  bool playlistManageSupported(dynamic ref) => false;

  /// 新建歌单是否支持「私密」（privacy）选项。
  bool playlistPrivacySupported(dynamic ref) => false;

  /// 拉取用户歌单（自建 + 收藏）；不支持时返回空快照。
  Future<UserPlaylists> fetchUserPlaylists(dynamic ref) async =>
      const UserPlaylists(loaded: true);

  /// 收藏 / 取消收藏歌单。
  Future<void> setPlaylistCollected(
    dynamic ref,
    String id, {
    required bool collected,
  }) => throw UnsupportedError('$source 不支持收藏歌单');

  /// 新建歌单；返回新歌单 id。
  Future<String?> createPlaylist(
    dynamic ref,
    String name, {
    String? description,
    int privacy = 0,
  }) => throw UnsupportedError('$source 不支持新建歌单');

  /// 更新歌单名称 / 简介。
  Future<void> updatePlaylist(
    dynamic ref,
    String id, {
    String? name,
    String? description,
  }) => throw UnsupportedError('$source 不支持编辑歌单');

  /// 删除歌单。
  Future<void> deletePlaylist(dynamic ref, String id) =>
      throw UnsupportedError('$source 不支持删除歌单');

  /// 添加歌曲；返回服务端确认加入数（未知为 null）。
  Future<int?> addTracksToPlaylist(
    dynamic ref,
    String id,
    List<String> trackIds,
  ) => throw UnsupportedError('$source 不支持歌单加歌');

  /// 移除歌曲。
  Future<void> removeTracksFromPlaylist(
    dynamic ref,
    String id,
    List<String> trackIds,
  ) => throw UnsupportedError('$source 不支持歌单移歌');

  /// 该分类的缓存键。
  String tabKey(String tabId) => '$source.$tabId';
}

/// 仅提供「收藏」页、不提供「我喜欢」的适配器基类。
///
/// 红心相关入口由 [supportsLiked] = false 隐藏；这里给出安全默认，避免
/// 收藏型音源（如 BL）被迫实现一套用不到的红心 I/O。收藏页成员仍为抽象，
/// 由具体适配器实现。
abstract class FavoritesOnlyCollectionPlatform extends CollectionPlatform {
  @override
  bool get supportsLiked => false;

  @override
  bool get supportsFavorites => true;

  @override
  bool likedAvailable(dynamic ref) => false;

  @override
  String likeKey(Track t) => t.id;

  @override
  String? likedUserKey(dynamic ref) => null;

  @override
  Future<Set<String>> fetchLikedIds(dynamic ref) async => const {};

  @override
  Future<List<Track>> fetchLikedTracks(dynamic ref) async => const [];

  @override
  Future<void> setLiked(dynamic ref, Track t, bool like) =>
      throw UnsupportedError('$source 不支持红心');

  @override
  LikedView likedView(dynamic ref) => const LikedView(
    tracks: [],
    total: 0,
    loaded: true,
    loading: false,
    error: '',
    likeIds: <String>{},
  );

  @override
  void ensureLikedLoaded(dynamic ref) {}

  @override
  Future<void> likedRefresh(BuildContext context, dynamic ref) async {}

  @override
  String likedSubtitle(dynamic ref, AppLocalizations l10n, LikedView view) =>
      '';

  @override
  String likedLoginDesc(AppLocalizations l10n) => '';

  @override
  String likedEmptyHint(AppLocalizations l10n) => '';
}

/// 服务端「我喜欢」库适配器（NT / KG）：共享 `LikedStore` + `LikeController`
/// 的视图组装。
///
/// 这两个源的红心列表/状态都来自服务端库，页面视图、重载、刷新与登录态重置
/// 完全同构；差异只在 I/O（[fetchLikedIds] / [fetchLikedTracks] / [setLiked]），
/// 由具体适配器实现。混入后各源无需再重复同一段 `LikedView` 组装。
mixin StoreBackedLiked on CollectionPlatform {
  /// 收藏 / 取消成功后维护共享「我喜欢」列表增量。
  @override
  bool get likedLocalDelta => true;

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
}

/// 按 `Track.source` 取适配器；未注册源回退 NT（与红心默认路由一致）。
CollectionPlatform collectionPlatform(String source) =>
    _registry.resolve(source);

/// 该源是否注册了自己的收藏适配器。
///
/// [collectionPlatform] 对未注册源会回退 NT，因此**所有写操作（红心 / 歌单）
/// 必须先判断本函数**：否则 B 站等无收藏能力的曲目会被写进NT 红心或歌单。
bool hasCollectionAdapter(String source) => _registry.contains(source);

/// 已启用平台的适配器（顺序即下拉顺序）。
List<CollectionPlatform> collectionPlatforms(dynamic ref) =>
    _registry.all.where((p) => p.enabled(ref)).toList(growable: false);

/// 参与「我喜欢」页的平台（已启用且有红心能力）。
List<CollectionPlatform> likedCollectionPlatforms(dynamic ref) => _registry.all
    .where((p) => p.supportsLiked && p.enabled(ref))
    .toList(growable: false);

/// 参与「收藏」页的平台（已启用且有收藏能力）。
List<CollectionPlatform> favoritesCollectionPlatforms(dynamic ref) => _registry
    .all
    .where((p) => p.supportsFavorites && p.enabled(ref))
    .toList(growable: false);

/// 全部已注册平台的适配器（红心同步等全量遍历用）。
List<CollectionPlatform> allCollectionPlatforms() => _registry.all;

/// 用户显式设置的默认收藏音源；`auto` / 未启用 / 未注册 / 能力不符时返回
/// [fallback]。
///
/// [requireLiked] / [requireFavorites] 让两个页面共用同一偏好，但只在平台
/// 具备对应能力时才采用（例如用户把默认音源设为只有收藏页的 BL，则「我
/// 喜欢」页继续走登录态默认值）。
String preferredCollectionSource(
  dynamic ref, {
  String fallback = 'netease',
  bool requireLiked = false,
  bool requireFavorites = false,
}) {
  final prefs = ref.read(appPrefsProvider) as AppPrefs;
  final preferred = prefs.defaultSource;
  if (preferred == autoDefaultSource) return fallback;
  final adapter = _registry[preferred];
  if (adapter == null || !adapter.enabled(ref)) return fallback;
  if (requireLiked && !adapter.supportsLiked) return fallback;
  if (requireFavorites && !adapter.supportsFavorites) return fallback;
  return preferred;
}

/// 默认「我喜欢」平台：用户设置了默认音源则优先使用；否则按登录态
/// 优先 NT → KG → QM，均未登录时回 NT（与历史一致；QM 虽「本机可用」，
/// 但未登录时默认仍回 NT 引导登录）。
String defaultLikedPlatform(dynamic ref) {
  final preferred = preferredCollectionSource(
    ref,
    fallback: '',
    requireLiked: true,
  );
  if (preferred.isNotEmpty) return preferred;
  final nt = collectionPlatform('netease');
  final kg = collectionPlatform('kugou');
  final qq = collectionPlatform('qqmusic');
  final ntIn = nt.loggedIn(ref);
  final kgIn = kg.loggedIn(ref);
  if (!ntIn && kgIn) return 'kugou';
  if (!ntIn && !kgIn && qq.loggedIn(ref)) return 'qqmusic';
  return 'netease';
}

final PlatformAdapterRegistry<CollectionPlatform> _registry =
    PlatformAdapterRegistry<CollectionPlatform>(
      adapters: [
        _NeteaseCollection(),
        _KugouCollection(),
        _KuwoCollection(),
        _QqCollection(),
        _BilibiliCollection(),
      ],
      keyOf: (p) => p.source,
      fallbackKey: 'netease',
    );
