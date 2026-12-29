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
  testWidgets('SStateLayer：悬停 5%、按下 8%、松开恢复', (tester) async {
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
      reason: '悬停应显示 5% 状态层',
    );

    final gesture = await tester.startGesture(
      tester.getCenter(layer),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(
      _overlayColor(tester, layer).a,
      closeTo(kStatePressedAlpha, 0.005),
      reason: '按下应显示 8% 状态层',
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(taps, 1);
  });

  testWidgets('SStateLayer：禁用/无回调时不显示任何状态反馈', (tester) async {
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

  testWidgets('性能模式（disableAnimations）仍保留静态按下反馈', (tester) async {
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
      reason: '性能模式不能把按下反馈一并去掉',
    );
    await gesture.up();
    await tester.pump();
    expect(_overlayColor(tester, layer).a, 0);
    expect(taps, 1);
  });

  testWidgets('SStateLayer：键盘聚焦 10% 且 Enter/Space 可激活', (tester) async {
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
      reason: '聚焦应显示 10% 状态层',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(taps, 2, reason: 'Enter/Space 都应触发激活');
  });

  testWidgets('嵌套状态层：点行内按钮只压亮子控件，不压暗整行', (tester) async {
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
      reason: '子控件按下应有反馈',
    );
    expect(_overlayColor(tester, layers.first).a, 0, reason: '点行内按钮不应把整行也压暗');
    await gesture.up();
  });

  testWidgets('SButton 按下有可见状态层，禁用时无反馈', (tester) async {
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
      reason: '按钮按下应有覆盖层反馈（不被底色遮挡）',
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

  testWidgets('SSegmented 选项按下有状态层', (tester) async {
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

  test('主题：性能模式保留静态按下色，仅去掉水波纹', () {
    final normal = buildAppTheme(AppPalette.dark, Brightness.dark);
    final perf = buildAppTheme(
      AppPalette.dark,
      Brightness.dark,
      performanceMode: true,
    );
    expect(normal.highlightColor.a, closeTo(kStatePressedAlpha, 0.005));
    expect(perf.highlightColor.a, closeTo(kStatePressedAlpha, 0.005));
    expect(perf.highlightColor.a, isNot(0), reason: '性能模式不能把按下色设透明');
    expect(perf.splashColor.a, 0);
    expect(perf.splashFactory, NoSplash.splashFactory);
    expect(normal.hoverColor.a, closeTo(kStateHoverAlpha, 0.005));
  });
}
