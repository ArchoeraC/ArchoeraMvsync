// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// 播放页歌词槽动效/生命周期回归：
//   - 打开：自下而上滑入；
//   - 关闭：**向下滑出**，动画结束后**卸载**（不再保留不可见歌词墙）；
//   - 隐藏时不构建歌词（无占位闪烁）。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/widgets/player/player_lyrics_slot.dart';

void main() {
  const key = ValueKey<String>('lyrics-child');

  Widget host({required bool visible, bool enabled = true}) => MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 400,
        height: 400,
        child: PlayerLyricsSlot(
          visible: visible,
          enabled: enabled,
          builder: (_) => const SizedBox.expand(
            key: key,
            child: ColoredBox(color: Color(0xFFFF0000)),
          ),
        ),
      ),
    ),
  );

  testWidgets('open: slides in from below and finally settles', (tester) async {
    await tester.pumpWidget(host(visible: false));
    await tester.pump();
    expect(find.byKey(key), findsNothing);

    await tester.pumpWidget(host(visible: true));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(key), findsOneWidget);
    final mid = tester.getTopLeft(find.byKey(key)).dy;
    expect(mid, greaterThan(1), reason: 'entering should slide in from below (not yet settled)');

    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byKey(key)).dy,
      moreOrLessEquals(0, epsilon: 0.5),
    );
  });

  testWidgets('close: slides downward and unmounts when the animation ends', (tester) async {
    await tester.pumpWidget(host(visible: true));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byKey(key)).dy,
      moreOrLessEquals(0, epsilon: 0.5),
    );

    await tester.pumpWidget(host(visible: false));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(key), findsOneWidget, reason: 'still visible while sliding out');
    expect(
      tester.getTopLeft(find.byKey(key)).dy,
      greaterThan(1),
      reason: 'closing should slide downward instead of only fading out or vanishing',
    );

    await tester.pumpAndSettle();
    expect(find.byKey(key), findsNothing, reason: 'the lyrics widget should unmount after closing');
  });

  testWidgets('lyrics are not built while hidden (the builder is never called)', (tester) async {
    var built = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerLyricsSlot(
            visible: false,
            enabled: true,
            builder: (_) {
              built++;
              return const SizedBox.expand(key: key);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(key), findsNothing);
    expect(built, 0);
  });

  testWidgets('enabled=false hides immediately (no lyrics / not mounted)', (tester) async {
    await tester.pumpWidget(host(visible: true, enabled: false));
    await tester.pumpAndSettle();
    expect(find.byKey(key), findsNothing);
  });
}
