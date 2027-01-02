// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放页路由动画写入器回归：
/// - 关闭后迅速重开时新旧 `PlayerPage` 实例会短暂重叠，旧实例 `dispose` 清空
///   动画时**只能**清掉自己写入的那个，不能把新实例刚写入的动画抹掉；
/// - 否则壳层（`AppShell` 的停绘判定 / 顶栏下拉收起）会停在错误状态。
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/player_route_animation.dart';

void main() {
  test('cleaning up the old instance does not erase the route animation written by the new one', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(playerRouteAnimationProvider.notifier);

    final oldRoute = const AlwaysStoppedAnimation<double>(0.2);
    final newRoute = const AlwaysStoppedAnimation<double>(0.8);

    notifier.set(oldRoute);
    // 新实例挂载：写入自己的路由动画（旧实例尚未 dispose）。
    notifier.set(newRoute);
    expect(container.read(playerRouteAnimationProvider), same(newRoute));

    // 旧实例 dispose：只允许清掉自己那个。
    notifier.clear(oldRoute);
    expect(
      container.read(playerRouteAnimationProvider),
      same(newRoute),
      reason: 'after the old instance clears, the shell gets AlwaysStoppedAnimation(0) and sticks in the collapsed state',
    );

    // 新实例自己 dispose：正常清空。
    notifier.clear(newRoute);
    expect(container.read(playerRouteAnimationProvider), isNull);
  });

  test('writing the same animation twice does not notify and clear is a no-op without an animation', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(playerRouteAnimationProvider.notifier);

    final route = const AlwaysStoppedAnimation<double>(0.5);
    notifier.set(route);
    notifier.set(route);

    notifier.clear(null);
    expect(container.read(playerRouteAnimationProvider), same(route));
  });

  test('clearDeferred defers the write to the end of the frame and still only clears its own animation', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(playerRouteAnimationProvider.notifier);

    final oldRoute = const AlwaysStoppedAnimation<double>(0.2);
    final newRoute = const AlwaysStoppedAnimation<double>(0.8);
    notifier.set(oldRoute);
    notifier.set(newRoute);

    // 旧实例（dispose 路径）不得抹掉新实例的动画。
    notifier.clearDeferred(oldRoute);
    expect(container.read(playerRouteAnimationProvider), same(newRoute));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(playerRouteAnimationProvider), same(newRoute));

    // 新实例自己清空：写入推迟到帧末。
    notifier.clearDeferred(newRoute);
    expect(container.read(playerRouteAnimationProvider), same(newRoute));
    await Future<void>.delayed(Duration.zero);
    expect(container.read(playerRouteAnimationProvider), isNull);
  });
}
