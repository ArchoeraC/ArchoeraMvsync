// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 进度条「简洁细条 ↔ 拖动展开」的过渡动效回归：
/// - 拖动时轨道平滑加粗（存在中间帧），松手后平滑缩回；
/// - 不再出现细条与拖动粗条之间瞬间硬切跳变；
/// - 展开态圆点与细条拖动态圆点同源（基础直径 × t），收起时只缩不涨，
///   不会出现「收缩时圆点反而比展开态更大」。
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/widgets/player/playback_slider.dart';

Future<void> _pump(WidgetTester tester, {bool showThumb = false}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 600,
            height: 48,
            child: PlaybackSlider(
              value: 5,
              max: 20,
              buffering: false,
              showThumb: showThumb,
              trackHeight: 4,
              onChanged: (_) {},
              onChangeEnd: (_) {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// 轨道（首个 ColoredBox，即底色轨道）的高度。
double _trackHeight(WidgetTester tester) {
  final box = find
      .descendant(
        of: find.byType(PlaybackSlider),
        matching: find.byType(ColoredBox),
      )
      .first;
  return tester.getSize(box).height;
}

/// 当前最外层圆点直径（展开态取 Slider thumb，细条拖动态取跟随圆点）。
double _thumbDiameter(WidgetTester tester) {
  final slider = find.byType(Slider);
  if (slider.evaluate().isNotEmpty) {
    final st = SliderTheme.of(tester.element(slider));
    final shape = st.thumbShape;
    if (shape is RoundSliderThumbShape) return shape.enabledThumbRadius * 2;
  }
  final circle = find.descendant(
    of: find.byType(PlaybackSlider),
    matching: find.byWidgetPredicate(
      (w) =>
          w is Container &&
          w.decoration is BoxDecoration &&
          (w.decoration! as BoxDecoration).shape == BoxShape.circle,
    ),
  );
  if (circle.evaluate().isEmpty) return 0;
  return tester.getSize(circle.first).width;
}

void main() {
  testWidgets('the track thickens smoothly while dragging and eases back on release (no hard cut)', (tester) async {
    await _pump(tester);
    final rest = _trackHeight(tester);
    expect(rest, closeTo(4, 0.01));

    final center = tester.getCenter(find.byType(PlaybackSlider));
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    // 中途帧：已开始加粗但尚未到满（过渡存在中间态）。
    await tester.pump(const Duration(milliseconds: 90));
    final midExpand = _trackHeight(tester);
    expect(midExpand, greaterThan(rest));
    expect(midExpand, lessThan(rest * 2));

    await tester.pumpAndSettle();
    final expanded = _trackHeight(tester);
    expect(expanded, closeTo(rest * 2, 0.01));

    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final midCollapse = _trackHeight(tester);
    expect(midCollapse, greaterThan(rest));
    expect(midCollapse, lessThan(expanded));

    await tester.pumpAndSettle();
    expect(_trackHeight(tester), closeTo(rest, 0.01));
  });

  testWidgets('the dot only shrinks while collapsing after hover leaves (never larger than the expanded state)', (tester) async {
    await _pump(tester, showThumb: true);
    final target = tester.getCenter(find.byType(PlaybackSlider));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: target);
    await tester.pump();
    await mouse.moveTo(target);
    await tester.pumpAndSettle();

    // 展开态圆点直径（基础半径 6 → 12）。
    final expanded = _thumbDiameter(tester);
    expect(expanded, closeTo(12, 0.01));

    // 悬停离开：逐帧检查收缩过程中圆点直径始终不超过展开态。
    await mouse.moveTo(const Offset(-100, -100));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      final d = _thumbDiameter(tester);
      expect(
        d,
        lessThanOrEqualTo(expanded + 0.01),
        reason: 'the dot must not exceed the expanded state on shrink frame $i (current $d > $expanded)',
      );
    }
    await tester.pumpAndSettle();
    expect(_thumbDiameter(tester), closeTo(0, 0.01));
  });
}
