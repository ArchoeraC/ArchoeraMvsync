// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:archoera_mvsync/app/shutdown_countdown.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('shutdown notice preference', () {
    test('defaults to the 3 second notice', () {
      expect(
        AppPrefs(initialData: const {}).shutdownNoticeSeconds,
        kShutdownNoticeDefault,
      );
      expect(kShutdownNoticeDefault, 3);
    });

    test('out of range values are clamped to 0..5', () {
      expect(
        AppPrefs(
          initialData: const {shutdownNoticeSecondsKey: 9},
        ).shutdownNoticeSeconds,
        kShutdownNoticeMax,
      );
      expect(
        AppPrefs(
          initialData: const {shutdownNoticeSecondsKey: -2},
        ).shutdownNoticeSeconds,
        kShutdownNoticeMin,
      );
      expect(kShutdownNoticeMin, 0);
      expect(kShutdownNoticeMax, 5);
    });

    test('copyWith clamps the stored value', () {
      final pref = AppPrefs(
        initialData: const {},
      ).copyWithShutdownNoticeSeconds(42);
      expect(pref.shutdownNoticeSeconds, 5);
    });
  });

  group('ShutdownCountdownBanner', () {
    testWidgets('counts down once per second and reports completion', (
      tester,
    ) async {
      var done = 0;
      await tester.pumpWidget(
        _host(
          ShutdownCountdownBanner(
            seconds: 2,
            label: (seconds) => '$seconds s',
            onDone: () => done++,
          ),
        ),
      );
      expect(find.text('2 s'), findsOneWidget);

      await tester.pump(const Duration(seconds: 1));
      expect(find.text('1 s'), findsOneWidget);
      expect(done, 0);

      await tester.pump(const Duration(seconds: 1));
      expect(done, 1);
      // 倒计时结束即让出界面（宿主随后移除提示条）。
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('zero seconds skips the notice and reports immediately', (
      tester,
    ) async {
      var done = 0;
      await tester.pumpWidget(
        _host(
          ShutdownCountdownBanner(
            seconds: 0,
            label: (seconds) => '$seconds s',
            onDone: () => done++,
          ),
        ),
      );
      // 0 秒走的是后置帧回调：首帧结束后即通知宿主（不在 build 期回调）。
      await tester.pump();
      expect(done, 1);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });
  });
}
