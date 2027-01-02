// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 回归：播放队列打开时定位到正在播放的曲目。
///
/// 覆盖：
///   1. 队列很长且当前曲在中后段 → 打开即显示当前曲（不从头开始）；
///   2. 当前曲在队首 → 仍停在顶部，不越界滚动；
///   3. 内容不足一屏 → 不产生额外滚动。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/services/netease/track.dart';
import 'package:archoera_mvsync/services/playback/playback_notifier.dart';
import 'package:archoera_mvsync/services/playback/playback_state.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/widgets/player/queue_panel.dart';

class _StubPrefs extends AppPrefsNotifier {
  @override
  AppPrefs build() => AppPrefs();
}

class _StubPlayback extends PlaybackNotifier {
  _StubPlayback(this.initial);

  final PlaybackState initial;

  @override
  PlaybackState build() => initial;
}

List<Track> _tracks(int count) => [
  for (var i = 0; i < count; i++)
    Track(id: 't$i', title: '曲目 $i', source: 'local', artists: const []),
];

Future<void> _pumpQueue(
  WidgetTester tester, {
  required int count,
  required int currentIndex,
  Size size = const Size(800, 1200),
  double panelWidth = 600,
  VisualDensity density = VisualDensity.standard,
  double textScale = 1.0,
  bool settle = true,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);

  final queue = _tracks(count);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appPrefsProvider.overrideWith(_StubPrefs.new),
        playbackProvider.overrideWith(
          () => _StubPlayback(
            PlaybackState(
              queue: queue,
              queueIndex: currentIndex,
              playing: true,
            ),
          ),
        ),
      ],
      child: MaterialApp(
        theme: ThemeData(useMaterial3: true, visualDensity: density),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: QueuePanel(
            style: QueuePanelStyle.slide,
            width: panelWidth,
            animation: const AlwaysStoppedAnimation<double>(1.0),
          ),
        ),
      ),
    ),
  );
  if (settle) await tester.pumpAndSettle();
}

void main() {
  testWidgets('opens scrolled to the playing track instead of the top', (
    tester,
  ) async {
    await _pumpQueue(tester, count: 80, currentIndex: 40);

    final current = find.text('曲目 40');
    expect(current, findsOneWidget);
    // 队首已经滚出懒加载窗口。
    expect(find.text('曲目 0'), findsNothing);

    final listRect = tester.getRect(find.byType(ReorderableListView));
    final currentRect = tester.getRect(current);
    expect(currentRect.top, greaterThanOrEqualTo(listRect.top));
    expect(currentRect.bottom, lessThanOrEqualTo(listRect.bottom));
    // 当前曲落在可视区域中部附近（居中定位，允许行高估算误差）。
    expect(
      (currentRect.center.dy - listRect.center.dy).abs(),
      lessThan(80),
    );
  });

  testWidgets('keeps the top when the playing track is the first one', (
    tester,
  ) async {
    await _pumpQueue(tester, count: 80, currentIndex: 0);

    expect(find.text('曲目 0'), findsOneWidget);
    final listRect = tester.getRect(find.byType(ReorderableListView));
    final firstRect = tester.getRect(find.text('曲目 0'));
    expect(firstRect.top, greaterThanOrEqualTo(listRect.top));
    expect(firstRect.top - listRect.top, lessThan(40));
  });

  testWidgets('long queue lands on the playing track on the first frame '
      '(no top-to-target layout walk)', (tester) async {
    await _pumpQueue(
      tester,
      count: 3000,
      currentIndex: 2500,
      settle: false,
    );

    // 先离屏量原型行高（不构建任何队列项），下一帧直接定位到当前曲目。
    expect(find.byType(ReorderableListView), findsNothing);
    expect(find.byType(ListTile), findsNothing);
    await tester.pump();
    // 列表外壳已挂载但尚未构建任何项（没有先建队首页）。
    expect(find.byType(ListTile), findsNothing);
    await tester.pump();

    // 列表第一次布局就落在当前曲目附近。
    expect(find.text('曲目 2500'), findsOneWidget);
    expect(find.text('曲目 0'), findsNothing);
    // 只构建可见的一屏左右，不扫过队首到目标之间的全部项。
    expect(find.byType(ListTile).evaluate().length, lessThan(60));

    // 固定行高（prototypeItem）是变高 SliverList 跳远时能只构建可见项的前提。
    final list = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    expect(list.prototypeItem, isNotNull);

    final listRect = tester.getRect(find.byType(ReorderableListView));
    final currentRect = tester.getRect(find.text('曲目 2500'));
    expect(
      (currentRect.center.dy - listRect.center.dy).abs(),
      lessThan(80),
    );

    await tester.pumpAndSettle();
    expect(find.text('曲目 2500'), findsOneWidget);
  });

  testWidgets('anchors accurately under compact density and scaled text', (
    tester,
  ) async {
    await _pumpQueue(
      tester,
      count: 3000,
      currentIndex: 2500,
      size: const Size(1200, 1400),
      panelWidth: 1000,
      density: VisualDensity.compact,
      textScale: 1.3,
    );

    expect(find.text('曲目 2500'), findsOneWidget);
    expect(find.text('曲目 0'), findsNothing);
    final listRect = tester.getRect(find.byType(ReorderableListView));
    final currentRect = tester.getRect(find.text('曲目 2500'));
    expect(
      (currentRect.center.dy - listRect.center.dy).abs(),
      lessThan(20),
    );
  });

  testWidgets('does not scroll when the whole queue fits on screen', (
    tester,
  ) async {
    await _pumpQueue(tester, count: 2, currentIndex: 1);

    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    expect(scrollable.position.pixels, 0);
    expect(scrollable.position.maxScrollExtent, 0);
  });
}
