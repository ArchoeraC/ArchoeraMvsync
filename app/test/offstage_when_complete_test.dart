// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// `OffstageWhenComplete` 回归测试：
/// - 未完成时正常显示；
/// - 完成（value ≥ 阈值）后停绘，但**保留子树状态**（返回时无重建闪烁）；
/// - 回退（value < 阈值）后重新显示，状态连续。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/widgets/common/offstage_when_complete.dart';

void main() {
  testWidgets('painting stops around the completion threshold and subtree state is preserved', (tester) async {
    final controller = AnimationController(
      vsync: const TestVSync(),
      duration: const Duration(milliseconds: 300),
    );

    var built = 0;
    Widget host() => Directionality(
      textDirection: TextDirection.ltr,
      child: OffstageWhenComplete(
        animation: controller,
        child: Builder(
          builder: (_) {
            built += 1;
            return const SizedBox(width: 100, height: 100);
          },
        ),
      ),
    );

    await tester.pumpWidget(host());
    Offstage offstageOf() => tester.widget<Offstage>(find.byType(Offstage));
    TickerMode tickerModeOf() =>
        tester.widget<TickerMode>(find.byType(TickerMode, skipOffstage: false));
    expect(offstageOf().offstage, isFalse);
    expect(tickerModeOf().enabled, isTrue);

    // 动画中途：仍在绘制。
    controller.value = 0.5;
    await tester.pump();
    expect(offstageOf().offstage, isFalse);

    // 完成：停绘，但 child 未重建（element 保留）。
    final buildsBefore = built;
    controller.value = 1.0;
    await tester.pump();
    expect(offstageOf().offstage, isTrue);
    expect(tickerModeOf().enabled, isFalse, reason: 'subtree animations should pause while occluded');
    expect(built, buildsBefore, reason: 'stopping paint should not rebuild the child (state preserved)');

    // 回退：重新显示，仍是同一份子树。
    controller.value = 0.2;
    await tester.pump();
    expect(offstageOf().offstage, isFalse);
    expect(tickerModeOf().enabled, isTrue);
    expect(built, buildsBefore, reason: 'restoring visibility should not rebuild the child');

    controller.dispose();
  });

  testWidgets('threshold boundary: 0.999 counts as complete while 0.998 still paints', (tester) async {
    final controller = AnimationController(
      vsync: const TestVSync(),
      duration: const Duration(milliseconds: 300),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: OffstageWhenComplete(
          animation: controller,
          child: const SizedBox(width: 10, height: 10),
        ),
      ),
    );
    Offstage offstageOf() => tester.widget<Offstage>(find.byType(Offstage));

    controller.value = 0.998;
    await tester.pump();
    expect(offstageOf().offstage, isFalse);

    controller.value = 0.999;
    await tester.pump();
    expect(offstageOf().offstage, isTrue);

    controller.dispose();
  });
}
