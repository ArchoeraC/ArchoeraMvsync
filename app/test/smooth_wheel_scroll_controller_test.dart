// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 列表滚轮弹簧（[SmoothWheelScrollController]）回归：
/// - 单个滚轮事件不是瞬移，多帧渐进并精确到达目标；
/// - **快速连滚**：目标累加、速度连续，不掉队（旧 animateTo 实现在这里失败）；
/// - **位置重建**（主题变化等祖先依赖变化会重建 `ScrollPosition`）后连滚
///   目标不归零，不得把列表拉回顶部；
/// - 性能模式（`MediaQuery.disableAnimations`）保持原生瞬时滚动；
/// - 触摸拖拽不受影响（走 `drag()`，且会打断弹簧）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/widgets/common/smooth_wheel_scroll_controller.dart';

/// 被测列表：树形**恒定**（`Builder > Theme > MediaQuery > ListView`），
/// 只改继承数据——与真实主题动画（封面主色变化）同一路径：
/// `Theme` 变化会让 `Scrollable.didChangeDependencies` 无条件重建
/// `ScrollPosition`（每帧一次，但树不重建、像素经 `absorb` 保留）。
Widget _list(
  ScrollController controller, {
  double textScale = 1.0,
  Color seed = Colors.blue,
}) => MaterialApp(
  home: Builder(
    builder: (context) => Theme(
      data: Theme.of(context)
          .copyWith(colorScheme: ColorScheme.fromSeed(seedColor: seed)),
      child: MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: ListView.builder(
          controller: controller,
          itemCount: 400,
          itemBuilder: (_, i) => SizedBox(height: 40, child: Text('row $i')),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('one wheel notch: progresses over frames and lands exactly on the target', (tester) async {
    final ctrl = SmoothWheelScrollController();
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(_list(ctrl));
    await tester.pumpAndSettle();

    ctrl.position.pointerScroll(300);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 24));
    final early = ctrl.position.pixels;
    await tester.pump(const Duration(milliseconds: 40));
    final mid = ctrl.position.pixels;
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final end = ctrl.position.pixels;

    expect(early, greaterThan(0));
    expect(early, lessThan(300), reason: 'the first frame must not already jump to the target');
    expect(mid, greaterThan(early), reason: 'the spring advances frame by frame');
    expect(end, closeTo(300, 0.5));
  });

  testWidgets('rapid repeated scrolling: offsets accumulate and velocity stays continuous without lag', (tester) async {
    final ctrl = SmoothWheelScrollController();
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(_list(ctrl));
    await tester.pumpAndSettle();

    // 模拟快速连滚：6 个事件、每 16ms 一档 100px。
    for (var i = 0; i < 6; i++) {
      ctrl.position.pointerScroll(100);
      await tester.pump(const Duration(milliseconds: 16));
    }
    final duringBurst = ctrl.position.pixels;
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final end = ctrl.position.pixels;

    expect(
      duringBurst,
      greaterThan(200),
      reason: 'most of the offset is covered during repeated scrolling (animateTo only covers a few dozen pixels here)',
    );
    expect(end, closeTo(600, 1), reason: 'all 6 steps of 100 px land, no offsets lost');
  });

  testWidgets('the scroll target must not reset to zero after the position rebuilds on dependency change (jump-to-top regression)', (tester) async {
    final ctrl = SmoothWheelScrollController();
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(_list(ctrl));
    await tester.pumpAndSettle();

    // 一档滚轮：弹簧开始运动（目标 300），此刻仍在途中。
    ctrl.position.pointerScroll(300);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final posBefore = ctrl.position;
    expect(ctrl.position.pixels, greaterThan(0));
    expect(ctrl.position.pixels, lessThan(300));

    // 祖先依赖变化（等价于播放开始后封面取色完成 → 主题逐帧变化）：
    // `Scrollable.didChangeDependencies` 会重建 ScrollPosition，活动经
    // `absorb` 迁移到新位置。
    await tester.pumpWidget(_list(ctrl, textScale: 1.2, seed: Colors.red));
    await tester.pump();
    expect(
      ctrl.position,
      isNot(same(posBefore)),
      reason: 'a dependency change rebuilds the ScrollPosition (precondition of this case)',
    );
    expect(ctrl.position.pixels, greaterThan(0), reason: 'pixels are not lost after the rebuild');

    // 同一轮连滚里再滚一档：目标应从 300 累加到 400。
    // 旧实现把累加目标存在 ScrollPosition 上，重建后归零 → 目标变成 100，
    // 列表被弹簧拉回顶部。
    ctrl.position.pointerScroll(100);
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      ctrl.position.pixels,
      closeTo(400, 1),
      reason: 'the scroll target migrates with the activity and must not reset on position rebuild',
    );
  });

  testWidgets('performance mode (disableAnimations) scrolls instantly', (tester) async {
    final ctrl = SmoothWheelScrollController();
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: _list(ctrl),
      ),
    );
    await tester.pumpAndSettle();

    ctrl.position.pointerScroll(300);
    await tester.pump();
    expect(ctrl.position.pixels, closeTo(300, 0.5));
  });

  testWidgets('touch drags are unaffected and interrupt the spring', (tester) async {
    final ctrl = SmoothWheelScrollController();
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(_list(ctrl));
    await tester.pumpAndSettle();

    ctrl.position.pointerScroll(100);
    await tester.pump(const Duration(milliseconds: 16));

    final gesture = await tester.startGesture(const Offset(200, 300));
    await gesture.moveBy(const Offset(0, -140));
    await tester.pump();
    final dragged = ctrl.position.pixels;
    await gesture.up();
    await tester.pumpAndSettle();

    expect(dragged, greaterThan(0), reason: 'the position follows the finger while dragging');
    // 松手后不应继续被弹簧拖走（弹簧已被拖拽打断）。
    final afterRelease = ctrl.position.pixels;
    await tester.pump(const Duration(milliseconds: 300));
    expect(ctrl.position.pixels, closeTo(afterRelease, 60));
  });

  testWidgets('trackpad inertia cancellation (delta==0) ends without throwing', (tester) async {
    final ctrl = SmoothWheelScrollController();
    addTearDown(ctrl.dispose);
    await tester.pumpWidget(_list(ctrl));
    await tester.pumpAndSettle();

    ctrl.position.pointerScroll(200);
    await tester.pump(const Duration(milliseconds: 30));
    ctrl.position.pointerScroll(0);
    await tester.pumpAndSettle();

    expect(ctrl.position.pixels, greaterThanOrEqualTo(0));
    expect(ctrl.position.pixels, lessThanOrEqualTo(200));
  });
}
