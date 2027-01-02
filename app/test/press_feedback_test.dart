// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 按压反馈回归：统一状态层（hover 5% / pressed 8%）在正常与性能模式下都可见，
/// 禁用态无反馈；全局主题在性能模式下保留静态按下色（不再把 highlight 设透明）。
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/theme/app_theme.dart';
import 'package:archoera_mvsync/widgets/common/press_feedback.dart';
import 'package:archoera_mvsync/widgets/player/s_controls.dart';

Color _overlayColor(WidgetTester tester, Finder scope) {
  final box = tester.widget<ColoredBox>(
    find
        .descendant(of: scope, matching: find.byKey(kStateLayerOverlayKey))
        .last,
  );
  return box.color;
}

Widget _host(Widget child, {bool disableAnimations = false}) => MaterialApp(
  theme: buildAppTheme(
    AppPalette.dark,
    Brightness.dark,
    performanceMode: disableAnimations,
  ),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: disableAnimations),
    child: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  testWidgets('SStateLayer: hover 5%, pressed 8%, restored on release', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 120,
          height: 40,
          child: SStateLayer(
            onTap: () => taps++,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
    final layer = find.byType(SStateLayer);
    expect(_overlayColor(tester, layer).a, 0);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: tester.getCenter(layer));
    await tester.pumpAndSettle();
    expect(
      _overlayColor(tester, layer).a,
      closeTo(kStateHoverAlpha, 0.005),
      reason: 'hover should show a 5% state layer',
    );

    final gesture = await tester.startGesture(
      tester.getCenter(layer),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(
      _overlayColor(tester, layer).a,
      closeTo(kStatePressedAlpha, 0.005),
      reason: 'pressed should show an 8% state layer',
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  testWidgets('SStateLayer: no state feedback while disabled or without a callback', (tester) async {
    await tester.pumpWidget(
      _host(
        const SizedBox(
          width: 120,
          height: 40,
          child: SStateLayer(child: SizedBox.expand()),
        ),
      ),
    );
    final layer = find.byType(SStateLayer);
    final gesture = await tester.startGesture(tester.getCenter(layer));
    await tester.pumpAndSettle();
    expect(_overlayColor(tester, layer).a, 0);
    await gesture.up();
  });

  testWidgets('performance mode (disableAnimations) keeps the static pressed feedback', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 120,
          height: 40,
          child: SStateLayer(
            onTap: () => taps++,
            child: const SizedBox.expand(),
          ),
        ),
        disableAnimations: true,
      ),
    );
    final layer = find.byType(SStateLayer);
    final gesture = await tester.startGesture(tester.getCenter(layer));
    await tester.pump(); // 无过渡：首帧即出现静态按下色
    expect(
      _overlayColor(tester, layer).a,
      closeTo(kStatePressedAlpha, 0.005),
      reason: 'performance mode must not remove the pressed feedback as well',
    );
    await gesture.up();
    await tester.pump();
    expect(_overlayColor(tester, layer).a, 0);
    expect(taps, 1);
  });

  testWidgets('SStateLayer: keyboard focus 10% with Enter / Space activation', (tester) async {
    var taps = 0;
    final node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 120,
          height: 40,
          child: SStateLayer(
            focusNode: node,
            onTap: () => taps++,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
    node.requestFocus();
    await tester.pumpAndSettle();
    final layer = find.byType(SStateLayer);
    expect(
      _overlayColor(tester, layer).a,
      closeTo(kStateFocusAlpha, 0.005),
      reason: 'focus should show a 10% state layer',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(taps, 2, reason: 'both Enter and Space should activate');
  });

  testWidgets('nested state layers: tapping an inline button lights the child only, not the whole row', (tester) async {
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 160,
          height: 40,
          child: SStateLayer(
            onTap: () {},
            child: Align(
              alignment: Alignment.centerLeft,
              child: SStateLayer(
                onTap: () {},
                child: const SizedBox(width: 40, height: 40),
              ),
            ),
          ),
        ),
      ),
    );
    final layers = find.byType(SStateLayer);
    final gesture = await tester.startGesture(tester.getCenter(layers.last));
    await tester.pumpAndSettle();
    expect(
      _overlayColor(tester, layers.last).a,
      closeTo(kStatePressedAlpha, 0.005),
      reason: 'the child should give feedback when pressed',
    );
    expect(_overlayColor(tester, layers.first).a, 0, reason: 'tapping an inline button should not dim the whole row');
    await gesture.up();
  });

  testWidgets('SButton shows a visible state layer when pressed and none while disabled', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _host(SButton(label: '确定', onPressed: () => taps++)),
    );
    final button = find.byType(SButton);
    final gesture = await tester.startGesture(tester.getCenter(button));
    await tester.pumpAndSettle();
    expect(
      _overlayColor(tester, button).a,
      greaterThan(0),
      reason: 'a pressed button should show the overlay feedback (not hidden by the base color)',
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(taps, 1);

    await tester.pumpWidget(_host(const SButton(label: '确定')));
    final disabled = find.byType(SButton);
    final g2 = await tester.startGesture(tester.getCenter(disabled));
    await tester.pumpAndSettle();
    expect(_overlayColor(tester, disabled).a, 0);
    await g2.up();
  });

  testWidgets('SSegmented options show a state layer when pressed', (tester) async {
    var selected = 'a';
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) => SSegmented<String>(
            selected: selected,
            onChanged: (v) => setState(() => selected = v),
            options: const [
              SSegmentedOption('a', 'A'),
              SSegmentedOption('b', 'B'),
            ],
          ),
        ),
      ),
    );
    final second = find.byType(SStateLayer).last;
    final gesture = await tester.startGesture(tester.getCenter(second));
    await tester.pumpAndSettle();
    expect(_overlayColor(tester, second).a, greaterThan(0));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(selected, 'b');
  });

  test('theme: performance mode keeps the static pressed color and only drops the ripple', () {
    final normal = buildAppTheme(AppPalette.dark, Brightness.dark);
    final perf = buildAppTheme(
      AppPalette.dark,
      Brightness.dark,
      performanceMode: true,
    );
    expect(normal.highlightColor.a, closeTo(kStatePressedAlpha, 0.005));
    expect(perf.highlightColor.a, closeTo(kStatePressedAlpha, 0.005));
    expect(perf.highlightColor.a, isNot(0), reason: 'performance mode must not make the pressed color transparent');
    expect(perf.splashColor.a, 0);
    expect(perf.splashFactory, NoSplash.splashFactory);
    expect(normal.hoverColor.a, closeTo(kStateHoverAlpha, 0.005));
  });
}
