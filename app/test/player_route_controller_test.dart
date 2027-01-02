// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放页开关状态机（[PlayerRouteController]）回归：
/// - 阶段只由事件推进（打开/关闭命令 + 页面回报），不再靠监听动画值反推；
/// - 状态字段同步生效（守卫读到的永远是最新值），通知压到微任务（构建期
///   上报不会触发「build 期间修改状态」断言——旧实现正是在这里抛异常，把
///   壳层的清理逻辑打断，界面永久停在停绘态）；
/// - 关闭后迅速重开时，旧实例的卸载/收起事件不能清掉新实例的状态。
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/app/player_route_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final controller = PlayerRouteController.instance;
  setUp(controller.resetForTest);
  tearDown(controller.resetForTest);

  AnimationController newAnimation() => AnimationController(
    vsync: const TestVSync(),
    duration: const Duration(seconds: 1),
  );

  group('page event phases', () {
    test('animation bound -> opening, animation finished -> open, route unmounted -> closed', () {
      final route = newAnimation();
      addTearDown(route.dispose);

      expect(controller.phase, PlayerRoutePhase.closed);
      expect(controller.isOpen, isFalse);

      controller.routeAttached(route, null);
      expect(controller.phase, PlayerRoutePhase.opening);
      expect(controller.animation, same(route));
      expect(controller.isOpen, isTrue);

      controller.routeOpened(route);
      expect(controller.phase, PlayerRoutePhase.open);

      controller.routeDetached(route);
      expect(controller.phase, PlayerRoutePhase.closed);
      expect(controller.animation, isNull);
      expect(controller.isOpen, isFalse);
    });

    test('unmount / collapse events from the old instance do not clear the new one (identity guard)', () {
      final oldRoute = newAnimation();
      final newRoute = newAnimation();
      addTearDown(oldRoute.dispose);
      addTearDown(newRoute.dispose);

      controller.routeAttached(oldRoute, null);
      // 新实例挂载：写入自己的路由动画（旧实例尚未 dispose）。
      controller.routeAttached(newRoute, null);
      expect(controller.animation, same(newRoute));

      controller.routeDetached(oldRoute);
      expect(
        controller.animation,
        same(newRoute),
        reason: 'after the old instance clears the shell gets a zero animation and stays collapsed / stopped forever',
      );
      expect(controller.phase, PlayerRoutePhase.opening);

      controller.routeDismissed(oldRoute);
      expect(controller.phase, PlayerRoutePhase.opening);

      // 新实例自己卸载：正常收敛。
      controller.routeDetached(newRoute);
      expect(controller.phase, PlayerRoutePhase.closed);
    });

    test('binding the same animation twice notifies once (idempotent)', () async {
      final route = newAnimation();
      addTearDown(route.dispose);
      var notifications = 0;
      void listener() => notifications++;
      controller.addListener(listener);
      addTearDown(() => controller.removeListener(listener));

      controller.routeAttached(route, null);
      await pumpEventQueue();
      expect(notifications, 1);

      controller.routeAttached(route, null);
      await pumpEventQueue();
      expect(notifications, 1);
    });

    test('a pending open request from the collapse phase is replayed after the route unmounts', () async {
      // 事件顺序：打开 →（收起命令由路由测试覆盖）→ 卸载。
      // 这里只验证「卸载事件会把状态收敛干净」，挂起补发在
      // player_route_open_close_test 里做端到端验证。
      final route = newAnimation();
      addTearDown(route.dispose);
      controller.routeAttached(route, null);
      controller.routeOpened(route);
      controller.routeDetached(null); // 不带动画的卸载事件（旧实例兜底路径）
      expect(controller.phase, PlayerRoutePhase.closed);
    });
  });

  group('notification timing', () {
    test('state syncs immediately while the notification is deferred to a microtask', () async {
      final route = newAnimation();
      addTearDown(route.dispose);
      var seen = -1;
      controller.addListener(() => seen = controller.phase.index);

      controller.routeAttached(route, null);
      // 事件当帧即可读到最新阶段（命令守卫依赖这一点）。
      expect(controller.phase, PlayerRoutePhase.opening);
      expect(seen, -1, reason: 'the notification must leave the current stack (build-safe)');

      await pumpEventQueue();
      expect(seen, PlayerRoutePhase.opening.index);
    });

    testWidgets('reporting events during build does not throw a build-phase mutation error', (tester) async {
      final route = newAnimation();
      addTearDown(route.dispose);
      var reported = false;
      // 模拟 PlayerPage 在 didChangeDependencies（构建期）上报绑定事件。
      await tester.pumpWidget(
        Builder(
          builder: (context) {
            if (!reported) {
              reported = true;
              controller.routeAttached(route, null);
            }
            return const SizedBox.shrink();
          },
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(controller.phase, PlayerRoutePhase.opening);
    });
  });
}
