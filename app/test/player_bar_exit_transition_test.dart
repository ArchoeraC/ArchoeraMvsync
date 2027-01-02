// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// [PlayerBarExitTransition] 独立测试：播放条只在路由动画的前
/// [kPlayerBarPhase] 段让出（展开先滑出、收起最后回位），相位之外保持
/// 完全隐藏；让出过程中不再截获点击；性能模式直切。
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/app/player_bar_exit_transition.dart';
import 'package:archoera_mvsync/app/player_route_curves.dart';

Widget _host(double value, {bool disableAnimations = false}) => Directionality(
  textDirection: TextDirection.ltr,
  child: Stack(
    children: [
      PlayerBarExitTransition(
        animation: AlwaysStoppedAnimation<double>(value),
        disableAnimations: disableAnimations,
        child: const SizedBox(height: 82, width: 100, child: Text('bar')),
      ),
    ],
  ),
);

void main() {
  group('playerBarExitProgress', () {
    test('outside the phase: fully visible at time 0 and fully yielded once the phase ends', () {
      expect(playerBarExitProgress(0), 0);
      expect(playerBarExitProgress(kPlayerBarPhase), 1);
      expect(playerBarExitProgress(1), 1);
      expect(
        playerBarExitProgress(kPlayerBarPhase / 2),
        inExclusiveRange(0, 1),
      );
    });

    test('the expand phase is indeed shorter than the whole transition (the player body moves in the second half)', () {
      expect(kPlayerBarPhase, inExclusiveRange(0, 0.5));
      expect(
        kPlayerRouteTransitionDuration,
        kPlayerBarExitDuration + kPlayerRouteSlideDuration,
        reason: 'the total duration must equal bar yield + player slide, otherwise the phase ratios drift',
      );
    });
  });

  group('PlayerBarExitTransition', () {
    testWidgets('collapsed state (animation value 0) is fully visible and tappable', (tester) async {
      await tester.pumpWidget(_host(0));
      expect(find.text('bar'), findsOneWidget);
      expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 1);
      expect(
        tester
            .widget<FractionalTranslation>(find.byType(FractionalTranslation))
            .translation,
        Offset.zero,
      );
      expect(
        tester.widget<IgnorePointer>(find.byType(IgnorePointer)).ignoring,
        isFalse,
      );
    });

    testWidgets('the player bar slides out and fades within the phase and no longer captures taps', (tester) async {
      await tester.pumpWidget(_host(kPlayerBarPhase));
      expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 0);
      expect(
        tester
            .widget<FractionalTranslation>(find.byType(FractionalTranslation))
            .translation,
        const Offset(0, 1),
      );
      expect(
        tester.widget<IgnorePointer>(find.byType(IgnorePointer)).ignoring,
        isTrue,
      );
    });

    testWidgets('the page slide segment (animation value 1) keeps the yielded state', (tester) async {
      await tester.pumpWidget(_host(1));
      expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 0);
      expect(
        tester.widget<IgnorePointer>(find.byType(IgnorePointer)).ignoring,
        isTrue,
      );
    });

    testWidgets('performance mode hard cut: no yield animation (the player already covers on the first frame)', (tester) async {
      await tester.pumpWidget(_host(1, disableAnimations: true));
      expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 1);
      expect(
        tester.widget<IgnorePointer>(find.byType(IgnorePointer)).ignoring,
        isFalse,
      );
    });
  });
}
