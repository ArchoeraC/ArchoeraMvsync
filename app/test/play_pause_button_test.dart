// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放/暂停键（[PlayPauseButton]）的观感与交互契约：
/// - 暂停态 = 圆角方形（1:1，方圆角），播放态 = 横向椭圆（1.45:1，胶囊）；
/// - 插槽随形状收紧/展开、按钮居中 → 两侧控件跟随让位且左右间距对称；
/// - 字形随播放状态切换（三角 / 双竖线），缓冲时换成进度圈；
/// - 无内容时不可点，有内容时点击回调 toggle。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/widgets/player/play_pause_button.dart';
import 'package:archoera_mvsync/eta/icon/eta_icons.dart';

Future<void> _pump(
  WidgetTester tester, {
  required bool playing,
  bool buffering = false,
  VoidCallback? onPressed,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: PlayPauseButton(
            playing: playing,
            buffering: buffering,
            onPressed: onPressed,
            tooltip: '播放/暂停',
          ),
        ),
      ),
    ),
  );
  // 缓冲态含无限循环的进度圈，不能用 pumpAndSettle。
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// 按钮本体（带底色与边框的容器）的矩形；槽位是外层 [AnimatedSize]。
Rect _pillRect(WidgetTester tester) {
  final container = find.descendant(
    of: find.byType(PlayPauseButton),
    matching: find.byType(Container),
  );
  return tester.getRect(container.first);
}

/// 按钮本体的底色/圆角装饰。
BoxDecoration _pillDecoration(WidgetTester tester) {
  final container = find.descendant(
    of: find.byType(PlayPauseButton),
    matching: find.byType(Container),
  );
  return tester.widget<Container>(container.first).decoration! as BoxDecoration;
}

void main() {
  testWidgets('paused state is a rounded square and playing state a wide ellipse, both filled with the theme color', (tester) async {
    await _pump(tester, playing: false, onPressed: () {});
    final paused = _pillRect(tester);
    expect(paused.width, closeTo(paused.height, 0.001), reason: 'should be a 1:1 square while paused');
    final pausedRadius =
        (_pillDecoration(tester).borderRadius! as BorderRadius).topLeft.x;
    expect(
      pausedRadius,
      closeTo(paused.height * PlayPauseButton.radiusFactor, 0.001),
      reason: 'the paused state uses square-rounded corners, not a half circle (full circle)',
    );
    expect(pausedRadius, lessThan(paused.height / 2));

    await _pump(tester, playing: true, onPressed: () {});
    final playing = _pillRect(tester);
    expect(playing.width, greaterThan(playing.height), reason: 'should be a wide ellipse while playing');
    expect(
      playing.width / playing.height,
      closeTo(PlayPauseButton.ellipseFactor, 0.001),
    );
    expect(
      playing.width,
      closeTo(
        PlayPauseButton.widthOf(playing: true, height: playing.height),
        0.001,
      ),
    );
    final playingRadius =
        (_pillDecoration(tester).borderRadius! as BorderRadius).topLeft.x;
    expect(playingRadius, greaterThan(pausedRadius), reason: 'the playing state radius expands to a capsule half circle');

    final scheme = Theme.of(tester.element(find.byType(PlayPauseButton)))
        .colorScheme;
    expect(_pillDecoration(tester).color, scheme.primary);
  });

  testWidgets('the slot tightens / expands with the shape and both side controls yield symmetrically', (tester) async {
    Widget build(bool playing) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(width: 20, height: 20, key: ValueKey('left')),
              PlayPauseButton(playing: playing, onPressed: () {}),
              const SizedBox(width: 20, height: 20, key: ValueKey('right')),
            ],
          ),
        ),
      ),
    );

    await tester.pumpWidget(build(false));
    await tester.pump(const Duration(milliseconds: 400));
    final leftPaused = tester.getRect(find.byKey(const ValueKey('left')));
    final rightPaused = tester.getRect(find.byKey(const ValueKey('right')));
    final slotPaused = tester.getRect(find.byType(PlayPauseButton));
    expect(
      slotPaused.width,
      closeTo(slotPaused.height, 0.001),
      reason: 'paused slot = full circle',
    );

    await tester.pumpWidget(build(true));
    // 首帧：didUpdateWidget 启动动画（尺寸尚未变化）；次帧开始推进。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pump(const Duration(milliseconds: 60));
    final leftMid = tester.getRect(find.byKey(const ValueKey('left')));
    final rightMid = tester.getRect(find.byKey(const ValueKey('right')));
    // 中途：两侧控件已在跟随移动（插槽正在展开）。
    expect(leftMid.left, lessThan(leftPaused.left));
    expect(rightMid.left, greaterThan(rightPaused.left));

    await tester.pump(const Duration(milliseconds: 400));
    final leftPlay = tester.getRect(find.byKey(const ValueKey('left')));
    final rightPlay = tester.getRect(find.byKey(const ValueKey('right')));
    final slotPlay = tester.getRect(find.byType(PlayPauseButton));
    expect(
      slotPlay.width,
      closeTo(slotPlay.height * PlayPauseButton.ellipseFactor, 0.001),
      reason: 'playing slot = ellipse width',
    );
    // 左右控件各让出相同距离 → 按钮始终居中。
    final leftDelta = leftPaused.left - leftPlay.left;
    final rightDelta = rightPlay.left - rightPaused.left;
    expect(leftDelta, greaterThan(0));
    expect(leftDelta, closeTo(rightDelta, 0.001));
    expect(
      slotPlay.center.dx,
      closeTo((leftPlay.right + rightPlay.left) / 2, 0.001),
      reason: 'the button slot centers between the side controls',
    );
  });

  testWidgets('shape switching animates: the mid-frame width lies between square and ellipse', (tester) async {
    Widget build(bool playing) => MaterialApp(
      home: Scaffold(
        body: Center(
          child: PlayPauseButton(playing: playing, onPressed: () {}),
        ),
      ),
    );
    await tester.pumpWidget(build(false));
    await tester.pump(const Duration(milliseconds: 400));
    final circle = _pillRect(tester).width;

    await tester.pumpWidget(build(true));
    // 首帧：didUpdateWidget 启动动画（尺寸尚未变化）；次帧开始推进。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final mid = _pillRect(tester).width;
    expect(mid, greaterThan(circle), reason: 'should start expanding from the square');
    expect(
      mid,
      lessThan(
        PlayPauseButton.widthOf(
          playing: true,
          height: _pillRect(tester).height,
        ),
      ),
    );

    await tester.pump(const Duration(milliseconds: 400));
    final ellipse = _pillRect(tester).width;
    expect(ellipse, greaterThan(mid), reason: 'finally expands into an ellipse');
  });

  testWidgets('shows a progress ring while buffering and is not tappable', (tester) async {
    var taps = 0;
    await _pump(
      tester,
      playing: true,
      buffering: true,
      onPressed: () => taps++,
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(EtaIcons.pause), findsNothing);
    await tester.tap(find.byType(PlayPauseButton));
    expect(taps, 0);
  });

  testWidgets('tapping fires the callback when there is content and is disabled without it', (tester) async {
    var taps = 0;
    await _pump(tester, playing: false, onPressed: () => taps++);
    await tester.tap(find.byType(PlayPauseButton));
    expect(taps, 1);

    await _pump(tester, playing: false);
    await tester.tap(find.byType(PlayPauseButton));
    expect(taps, 1);
    // 禁用态压成低对比，避免看起来像可点的实心主色按钮。
    final decoration =
        tester
                .widget<Container>(
                  find.descendant(
                    of: find.byType(PlayPauseButton),
                    matching: find.byType(Container),
                  ),
                )
                .decoration!
            as BoxDecoration;
    final scheme = Theme.of(tester.element(find.byType(PlayPauseButton)))
        .colorScheme;
    expect(decoration.color, isNot(scheme.primary));
  });
}
