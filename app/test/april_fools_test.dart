// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 愚人节特供「奇怪的特效」回归测试：一次性开启语义 + 会话内激活 + 滚轮反向。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/easter_egg/april_fools_state.dart';
import 'package:archoera_mvsync/easter_egg/easter_egg.dart';
import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/widgets/common/toast.dart';

/// 位于 Navigator 之外的探针（与 ToastOverlay / 各启动门同层）。
///
/// 用于验证切换整活特效时不重建下游子树——否则这些非 Navigator 子树
/// （无 GlobalKey 保护）会被销毁重建，重置 toast 与启动门状态。
class _StateProbe extends StatefulWidget {
  const _StateProbe({required this.child});

  final Widget child;

  @override
  State<_StateProbe> createState() => _StateProbeState();
}

class _StateProbeState extends State<_StateProbe> {
  @override
  Widget build(BuildContext context) => widget.child;
}

/// 内存偏好桩：只改内存、不落盘（避免测试写真实 prefs.json）。
class _StubPrefs extends AppPrefsNotifier {
  _StubPrefs(this._initial);

  final AppPrefs _initial;

  @override
  AppPrefs build() => _initial;

  @override
  void setAprilFoolsUsedYear(int year) =>
      state = state.copyWithAprilFoolsUsedYear(year);
}

/// 构造一个带内存偏好的容器（自动释放）。
ProviderContainer _container([AppPrefs? prefs]) {
  final container = ProviderContainer(
    overrides: [
      appPrefsProvider.overrideWith(() => _StubPrefs(prefs ?? AppPrefs())),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  group('shouldOfferAprilFools (pure function)', () {
    test('offers the toggle only on 4/1 when unused this year', () {
      expect(
        shouldOfferAprilFools(now: DateTime(2030, 4, 1), usedYear: null),
        isTrue,
        reason: '4/1 and unused -> offered',
      );
      expect(
        shouldOfferAprilFools(now: DateTime(2030, 4, 2), usedYear: null),
        isFalse,
        reason: 'not offered outside 4/1',
      );
      expect(
        shouldOfferAprilFools(now: DateTime(2030, 4, 1), usedYear: 2030),
        isFalse,
        reason: 'already activated this year -> not offered',
      );
      expect(
        shouldOfferAprilFools(now: DateTime(2031, 4, 1), usedYear: 2030),
        isTrue,
        reason: 'offered again on 4/1 next year',
      );
    });

    test('disabled in safe mode; the env override takes priority', () {
      expect(
        shouldOfferAprilFools(
          now: DateTime(2030, 4, 1),
          usedYear: null,
          safeMode: true,
        ),
        isFalse,
        reason: 'always off in safe mode',
      );
      expect(
        shouldOfferAprilFools(
          now: DateTime(2030, 6, 1),
          usedYear: 2030,
          force: true,
        ),
        isTrue,
        reason: 'ARCHOERA_EGG_FOOL=1 forces offering (debug)',
      );
      expect(
        shouldOfferAprilFools(
          now: DateTime(2030, 4, 1),
          usedYear: null,
          force: false,
        ),
        isFalse,
        reason: 'ARCHOERA_EGG_FOOL=0 forces off with priority',
      );
    });
  });

  group('AprilFoolsNotifier (one-shot activation)', () {
    test('activating consumes this year\'s chance; not offered again until next year', () {
      final container = _container();
      final notifier = container.read(aprilFoolsProvider.notifier);

      expect(notifier.active, isFalse, reason: 'off by default');

      notifier.activate(2030);
      expect(notifier.active, isTrue, reason: 'active for this run after enabling');
      expect(
        container.read(appPrefsProvider).aprilFoolsUsedYear,
        2030,
        reason: 'enabling records the consumed year',
      );

      expect(
        notifier.shouldOffer(DateTime(2030, 4, 1)),
        isFalse,
        reason: 'consumed this year -> not offered',
      );
      expect(
        notifier.shouldOffer(DateTime(2031, 4, 1)),
        isTrue,
        reason: 'restored on 4/1 next year',
      );
    });

    test('surrender ends the effects but does not restore the chance', () {
      final container = _container();
      final notifier = container.read(aprilFoolsProvider.notifier);

      notifier.activate(2030);
      notifier.surrender();
      expect(notifier.active, isFalse, reason: 'restored immediately after surrender');
      expect(
        container.read(appPrefsProvider).aprilFoolsUsedYear,
        2030,
        reason: 'surrender does not restore the chance',
      );
      expect(notifier.shouldOffer(DateTime(2030, 4, 1)), isFalse);
    });

    test('effects are not persisted: a restart (new container) is inactive and the toggle is gone', () {
      final container = _container(AppPrefs().copyWithAprilFoolsUsedYear(2030));
      final notifier = container.read(aprilFoolsProvider.notifier);

      expect(notifier.active, isFalse, reason: 'session state does not survive a restart');
      expect(
        notifier.shouldOffer(DateTime(2030, 4, 1)),
        isFalse,
        reason: 'the toggle is not restored after restart',
      );
    });

    test('disable forces it off', () {
      final container = _container();
      final notifier = container.read(aprilFoolsProvider.notifier);

      notifier.activate(2030);
      notifier.disable();
      expect(notifier.active, isFalse);
      expect(
        container.read(appPrefsProvider).aprilFoolsUsedYear,
        2030,
        reason: 'hard disable keeps the consumed chance',
      );
    });
  });

  testWidgets('PrankScrollPosition: wheel direction inverted in prank mode', (WidgetTester tester) async {
    final controller = PrankScrollController(initialScrollOffset: 200);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PrimaryScrollController(
          controller: controller,
          automaticallyInheritForPlatforms: TargetPlatform.values.toSet(),
          scrollDirection: Axis.vertical,
          child: ListView(
            children: List<Widget>.generate(
              100,
              (int i) => SizedBox(height: 40, child: Text('row $i')),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(controller.offset, 200);

    final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
    pointer.hover(tester.getCenter(find.byType(ListView)));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 100)));
    await tester.pump();

    // 正常方向 200 + 100 = 300；取反后 200 - 100 = 100。
    expect(controller.offset, 100, reason: 'the wheel direction must be inverted in prank mode');
  });

  group('AprilFoolsHost', () {
    Future<void> pumpHost(WidgetTester tester, bool active) async {
      final container = _container();
      if (active) {
        container.read(aprilFoolsProvider.notifier).activate(2030);
      }
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('zh', 'CN'),
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            home: AprilFoolsHost(
              child: const Scaffold(body: Center(child: Text('主体'))),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('mirrors the whole screen and shows the white flag button when active', (WidgetTester tester) async {
      await pumpHost(tester, true);

      final Iterable<Transform> transforms = tester.widgetList<Transform>(
        find.ancestor(of: find.text('主体'), matching: find.byType(Transform)),
      );
      expect(
        transforms.any((Transform t) => t.transform.entry(0, 0) == -1.0),
        isTrue,
        reason: 'prank mode must apply a horizontal mirror',
      );
      final surrender = find.text('🏳️');
      expect(surrender, findsOneWidget);
      // 投降按钮应位于上半屏（顶部居中），不得压住底部播放条的播放/切歌键。
      final hostHeight = tester.getSize(find.byType(AprilFoolsHost)).height;
      expect(
        tester.getRect(surrender).center.dy,
        lessThan(hostHeight / 2),
        reason: 'the surrender button must avoid the bottom player bar and sit in the upper half',
      );
    });

    testWidgets('passes through when inactive (no mirror, no button)', (WidgetTester tester) async {
      await pumpHost(tester, false);

      final Iterable<Transform> transforms = tester.widgetList<Transform>(
        find.ancestor(of: find.text('主体'), matching: find.byType(Transform)),
      );
      expect(
        transforms.any((Transform t) => t.transform.entry(0, 0) == -1.0),
        isFalse,
        reason: 'no mirror when inactive',
      );
      expect(find.text('🏳️'), findsNothing);
    });

    testWidgets('clearing the prank does not rebuild the subtree (protects toast / startup gate state)', (WidgetTester tester) async {
      final container = _container();
      container.read(aprilFoolsProvider.notifier).activate(2030);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('zh', 'CN'),
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            // 宿主包在 MaterialApp.builder 中（Navigator 之外），与真实
            // app.dart 一致：探针与 ToastOverlay 同处非 Navigator 子树。
            builder: (BuildContext context, Widget? child) => AprilFoolsHost(
              child: _StateProbe(
                child: ToastOverlay(child: child ?? const SizedBox.shrink()),
              ),
            ),
            home: const Scaffold(body: Center(child: Text('主体'))),
          ),
        ),
      );
      await tester.pump();
      final probe = tester.state<_StateProbeState>(find.byType(_StateProbe));

      container.read(aprilFoolsProvider.notifier).surrender();
      await tester.pump();
      await tester.pump();

      expect(
        identical(
          tester.state<_StateProbeState>(find.byType(_StateProbe)),
          probe,
        ),
        isTrue,
        reason: 'clearing the prank must keep the same tree and must not rebuild the subtree (otherwise the toast reload is interrupted)',
      );
      // 冲掉 surrender 弹出的 toast 定时器。
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('inverts the wheel direction inside the route ScrollView when active', (WidgetTester tester) async {
      final controller = ScrollController(initialScrollOffset: 200);
      addTearDown(controller.dispose);
      final container = _container();
      container.read(aprilFoolsProvider.notifier).activate(2030);

      // 真实结构：AprilFoolsHost 在 MaterialApp.builder 中包住 Navigator。
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('zh', 'CN'),
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (BuildContext context, Widget? child) =>
                AprilFoolsHost(child: child ?? const SizedBox.shrink()),
            home: Scaffold(
              body: ListView(
                controller: controller,
                children: List<Widget>.generate(
                  100,
                  (int i) => SizedBox(height: 40, child: Text('row $i')),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(controller.offset, 200);

      final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
      pointer.hover(tester.getCenter(find.byType(ListView)));
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, 100)));
      await tester.pump();

      // 正常 200 + 100 = 300；整活反向 200 - 100 = 100。
      expect(controller.offset, 100, reason: 'the wheel inside the route must be inverted');
    });
  });
}
