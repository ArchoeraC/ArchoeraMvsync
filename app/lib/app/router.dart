// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';

import '../pages/download_page.dart';
import '../pages/favorites_page.dart';
import '../pages/history_page.dart';
import '../pages/home_page.dart';
import '../pages/library_page.dart';
import '../pages/liked_page.dart';
import '../pages/player_page.dart';
import '../pages/search_page.dart';
import '../pages/streaming/album_detail_page.dart';
import '../pages/streaming/artist_detail_page.dart';
import '../pages/streaming/playlist_detail_page.dart';
import '../pages/streaming/streaming_page.dart';
import 'player_route_controller.dart';
import 'player_route_curves.dart';
import 'shell.dart';

/// 根导航器 key（供 MaterialApp 外的组件，如托盘确认弹窗，定位根 Navigator）。
final rootNavigatorKey = GlobalKey<NavigatorState>();

/// 壳内分支声明：根路径 + 根页面（+ 同分支附加路由）。
///
/// 分支顺序即 [StatefulNavigationShell] 的 IndexedStack 索引，与
/// `widgets/layout/side_bar.dart` 的导航项 index 一一对应——**只能追加，
/// 不要重排**（重排会让侧边栏跳到别的页面）。
class _ShellBranchSpec {
  const _ShellBranchSpec(this.path, this.page, {this.routes = const []});

  /// 分支根路由 path（分支首条路由，亦是深链目标）。
  final String path;

  /// 根页面；需要 route state 的页面（如搜索页读 `?q=`）在闭包里取。
  final Widget Function(BuildContext context, GoRouterState state) page;

  /// 同分支附加路由（与该分支根路由**平级**，path 写全）。
  final List<GoRoute> routes;
}

/// 流媒体详情页路由：`/streaming/<kind>/:id` 共用一个取参闭包。
GoRoute _streamingDetailRoute(String path, Widget Function(String id) page) =>
    GoRoute(
      path: path,
      builder: (context, state) =>
          page(Uri.decodeComponent(state.pathParameters['id'] ?? '')),
    );

/// 壳内分支数据表：新增页面只需加一行 [_ShellBranchSpec]。
///
/// 分支（带侧边栏 + 顶部栏 + 底部播放条）：首页 / 音乐库 / 我喜欢 /
/// 收藏 / 历史 / 下载 / 搜索（隐藏）/ 流媒体。搜索不进侧边栏（对齐原版：
/// 搜索不放侧边栏），由顶栏搜索框 / 快捷键 `go('/search?q=…')` 进入。
/// 设置改为顶栏齿轮弹窗（settings_dialog.dart），不占路由分支。
final List<_ShellBranchSpec> _shellBranches = [
  _ShellBranchSpec('/', (_, _) => const HomePage()),
  _ShellBranchSpec('/library', (_, _) => const LibraryPage()),
  _ShellBranchSpec('/liked', (_, _) => const LikedPage()),
  _ShellBranchSpec('/favorites', (_, _) => const FavoritesPage()),
  _ShellBranchSpec('/history', (_, _) => const HistoryPage()),
  _ShellBranchSpec('/download', (_, _) => const DownloadPage()),
  // 隐藏分支：搜索（不在侧边栏，顶栏搜索框 context.go 进入）
  _ShellBranchSpec(
    '/search',
    (_, state) =>
        SearchPage(initialQuery: state.uri.queryParameters['q'] ?? ''),
  ),
  // 流媒体分支：服务器媒体库（歌曲/专辑/歌手/歌单 + 详情页）
  _ShellBranchSpec(
    '/streaming',
    (_, _) => const StreamingPage(),
    routes: [
      _streamingDetailRoute(
        '/streaming/album/:id',
        (id) => StreamingAlbumDetailPage(id: id),
      ),
      _streamingDetailRoute(
        '/streaming/artist/:id',
        (id) => StreamingArtistDetailPage(id: id),
      ),
      _streamingDetailRoute(
        '/streaming/playlist/:id',
        (id) => StreamingPlaylistDetailPage(id: id),
      ),
    ],
  ),
];

/// 分支声明 → go_router 分支（根路由在前，附加路由平级跟随）。
StatefulShellBranch _buildBranch(_ShellBranchSpec spec) => StatefulShellBranch(
  routes: [
    GoRoute(
      path: spec.path,
      builder: (context, state) => spec.page(context, state),
    ),
    ...spec.routes,
  ],
);

/// 应用路由（对齐原项目 router：壳内分支 + 全屏播放器覆盖层）。
///
/// 壳内分支见 [_shellBranches] 数据表；顶层 `/player`：全屏播放器覆盖层
/// （点击播放条封面展开，盖住整个壳，含播放条——对齐原项目 FullPlayer 的
/// isPlayerExpanded 语义）。
final appRouter = GoRouter(
  navigatorKey: rootNavigatorKey,
  routes: [
    StatefulShellRoute.indexedStack(
      builder: (context, state, navigationShell) =>
          AppShell(navigationShell: navigationShell),
      branches: _shellBranches.map(_buildBranch).toList(),
    ),
    GoRoute(
      parentNavigatorKey: rootNavigatorKey,
      path: kPlayerRoutePath,
      pageBuilder: (context, state) => CustomTransitionPage(
        key: state.pageKey,
        // 非不透明：过渡期间 Overlay 仍绘制下方主页（主页保持原位，不做
        // 缩放/淡出，只被播放页上滑盖住）。展开动画结束后壳内容由
        // `OffstageWhenComplete` 停绘/停 ticker（State 保留），背后绘制开销为零。
        opaque: false,
        transitionDuration: kPlayerRouteTransitionDuration,
        reverseTransitionDuration: kPlayerRouteTransitionDuration,
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          // 性能模式（MediaQuery.disableAnimations）：播放页直切，无展开动效
          if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
            return child;
          }
          // 纯垂直上滑（对齐原版 FullPlayer 的 `translate-y-full → 0`）。
          // 曲线改成单峰：展开先快后慢、收起先慢后快（见
          // `player_route_curves.dart`）；收起走 reverseCurve，Flutter 直接把它
          // 作用在 1 → 0 的递减值上，因此两条曲线都用 ease-out 形状。
          //
          // `Interval(kPlayerBarPhase, 1)` 把转场切成两段：前段（播放条相位）
          // 播放页停在 `Offset(0, 1)` 不动，让播放条先滑出（见
          // `PlayerBarExitTransition`）；后段才整页上滑。收起时反向读同一个
          // Interval，于是页面先下去、播放条最后回来——正是展开的倒序。
          final curved = CurvedAnimation(
            parent: animation,
            curve: Interval(kPlayerBarPhase, 1.0, curve: kPlayerRouteOpenCurve),
            reverseCurve: Interval(
              kPlayerBarPhase,
              1.0,
              curve: kPlayerRouteCloseCurve,
            ),
          );
          return SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 1),
              end: Offset.zero,
            ).animate(curved),
            child: child,
          );
        },
        child: const PlayerPage(),
      ),
    ),
  ],
);

/// 展开全屏播放页（幂等）。
///
/// 只转发一条**打开事件**给 [PlayerRouteController]：开关状态、重复点击、
/// 收起期间的挂起请求、push 被吞的自愈全部由状态机负责，这里不再维护
/// inFlight / closing / deferred 之类的模块级布尔量与兜底定时器。
///
/// [router] 仅供测试注入；业务代码一律省略（使用全局 [appRouter]）。
void openPlayerPage({GoRouter? router}) =>
    PlayerRouteController.instance.open(router ?? appRouter);

/// 收起全屏播放页（幂等；收起动画期间重复调用忽略）。
void closePlayerPage({GoRouter? router}) =>
    PlayerRouteController.instance.close(router ?? appRouter);

/// 打开 / 关闭全屏播放页（快捷键 `ShortcutAction.openPlayer` 的切换入口）。
void togglePlayerPage({GoRouter? router}) =>
    PlayerRouteController.instance.toggle(router ?? appRouter);

/// 当前是否已展开全屏播放页（含展开中 / 收起中）。
///
/// 来自状态机事件，不再用路由栈或 push future 推断。
bool get isPlayerPageOpen => PlayerRouteController.instance.isOpen;

/// 测试用：复位开关状态（单例状态会跨用例泄漏；用例结束时常有页面未关闭）。
@visibleForTesting
void resetPlayerPageRouteStateForTest() =>
    PlayerRouteController.instance.resetForTest();
