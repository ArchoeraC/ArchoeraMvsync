// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放页顶栏布局切换回归：
/// - 菜单选项来自 `playerLayouts` 注册表，选中写回 `player.coverLayout`；
/// - 新布局的真实共享元素（封面 / 曲目信息 / 歌词）从旧布局矩形变换到
///   自身矩形，不是整页滑动，也不是旧布局截图；
/// - 目标矩形来自布局实际的 `RenderBox`，在非默认窗口尺寸下也成立；
/// - 动画结束后旧布局卸载，新布局元素落在自身位置。
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/eta/icon/eta_icons.dart';
import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/pages/player_page.dart';
import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/services/playback/playback_notifier.dart';
import 'package:archoera_mvsync/services/playback/playback_state.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/stores/lyrics_provider.dart';
import 'package:archoera_mvsync/widgets/player/playback_progress_slider.dart';
import 'package:archoera_mvsync/widgets/player/player_cover.dart';
import 'package:archoera_mvsync/widgets/player/player_lyrics_block.dart';

class _StubPrefs extends AppPrefsNotifier {
  @override
  AppPrefs build() => AppPrefs();

  /// 测试里改布局只更新内存，避免把用户真实的 prefs.json 写坏。
  @override
  void setCoverLayout({
    String? layout,
    double? ratio,
    bool? autoCenter,
    bool? followCoverColor,
  }) {
    state = state.copyWithCoverLayout(
      layout: layout,
      ratio: ratio,
      autoCenter: autoCenter,
      followCoverColor: followCoverColor,
    );
  }

  @override
  void setAutoImmersive(bool value) {
    state = state.copyWithAutoImmersive(value);
  }
}

class _StubPlayback extends PlaybackNotifier {
  @override
  PlaybackState build() => const PlaybackState(
    source: 'test-source',
    title: '测试曲目',
    subtitle: '测试歌手',
    duration: Duration(minutes: 4),
  );
}

final List<LyricGroup> _groups = <LyricGroup>[
  LyricGroup(original: const LyricLine(timeMs: 0, text: '第一行歌词')),
  LyricGroup(original: const LyricLine(timeMs: 2000, text: '第二行歌词')),
  LyricGroup(original: const LyricLine(timeMs: 4000, text: '第三行歌词')),
];

ProviderContainer _container({bool withLyrics = false}) => ProviderContainer(
  overrides: [
    appPrefsProvider.overrideWith(_StubPrefs.new),
    playbackProvider.overrideWith(_StubPlayback.new),
    currentLyricsProvider.overrideWith(
      (ref) => withLyrics ? AsyncData(_groups) : const AsyncData([]),
    ),
  ],
);

Future<void> _pumpPage(WidgetTester tester, ProviderContainer container) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const PlayerPage(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 900));
}

Future<void> _selectLayout(WidgetTester tester, String label) async {
  await tester.tap(find.byIcon(EtaIcons.columnsOutline));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, label));
  await tester.pump();
}

void main() {
  testWidgets('shared elements move from the old rect to their own rect in the new layout', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = _container();
    addTearDown(container.dispose);
    await _pumpPage(tester, container);
    expect(tester.takeException(), isNull);
    expect(find.byType(PlayerCoverBlock), findsOneWidget);
    expect(find.byType(PlayerFullscreenCover), findsNothing);

    await _selectLayout(tester, 'Fullscreen cover');
    expect(container.read(appPrefsProvider).coverLayout, 'fullscreen');
    // 切换首帧：旧布局仍在，新布局已挂载（共享元素先隐藏等待测量）。
    expect(find.byType(PlayerCoverBlock), findsOneWidget);
    expect(find.byType(PlayerFullscreenCover), findsOneWidget);

    // 控制器在首帧后启动：先推进一次建立时间基准，此时新封面仍叠在旧位置。
    await tester.pump();
    final coverStart = tester.getRect(find.byType(PlayerFullscreenCover));
    final infoStart = tester.getRect(find.text('测试歌手').last);

    // 中段：新封面在变大、信息在离开旧信息位。
    await tester.pump(const Duration(milliseconds: 220));
    final coverMid = tester.getRect(find.byType(PlayerFullscreenCover));
    final infoMid = tester.getRect(find.text('测试歌手').last);
    expect(
      coverMid.width,
      greaterThan(coverStart.width + 40),
      reason: 'the new cover should scale up from the old position to the full artwork position',
    );
    expect(
      (infoMid.center.dx - infoStart.center.dx).abs(),
      greaterThan(40),
      reason: 'track info should move to the info slot of the new layout',
    );

    // 结束：旧布局卸载，新布局元素落在自身位置。
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(PlayerCoverBlock), findsNothing);
    final coverEnd = tester.getRect(find.byType(PlayerFullscreenCover));
    expect(coverEnd.width, greaterThan(coverMid.width));
    expect(tester.takeException(), isNull);
  });

  testWidgets('lyrics land from the old rect onto the real rect of the new layout (not hardcoded)', (tester) async {
    // 非默认窗口尺寸：目标位置必须由新布局实时测量，而不是写死坐标。
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1366, 768);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final container = _container(withLyrics: true);
    addTearDown(container.dispose);
    await _pumpPage(tester, container);
    expect(tester.takeException(), isNull);
    expect(find.byType(PlayerLyricsBlock), findsOneWidget);
    final start = tester.getRect(find.byType(PlayerLyricsBlock));

    await _selectLayout(tester, 'Vutron classic');
    // 首帧建立时间基准：新布局的歌词此时应还在旧矩形附近。
    await tester.pump();
    final newLyrics = find.byType(PlayerLyricsBlock).last;
    final movedFrom = tester.getRect(newLyrics);
    expect(movedFrom.left, closeTo(start.left, 2));
    expect(movedFrom.top, closeTo(start.top, 2));
    expect(movedFrom.right, closeTo(start.right, 2));
    expect(movedFrom.bottom, closeTo(start.bottom, 2));

    // 接近终点：新布局歌词应已到自身矩形。
    await tester.pump(const Duration(milliseconds: 470));
    final nearEnd = tester.getRect(newLyrics);
    expect(
      (nearEnd.left - start.left).abs(),
      greaterThan(20),
      reason: 'lyrics should really move from the old layout position',
    );

    await tester.pump(const Duration(milliseconds: 100));
    final live = tester.getRect(find.byType(PlayerLyricsBlock));
    // 动画终点与新布局真实歌词矩形一致（允许亚像素/动画末帧误差）。
    expect(live.left, closeTo(nearEnd.left, 2));
    expect(live.top, closeTo(nearEnd.top, 2));
    expect(live.right, closeTo(nearEnd.right, 2));
    expect(live.bottom, closeTo(nearEnd.bottom, 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('vertical window: the player switches to a single-column vertical layout without overflow', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 960));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = _container();
    addTearDown(container.dispose);
    await _pumpPage(tester, container);
    expect(tester.takeException(), isNull);
    final cover = tester.getRect(find.byType(PlayerCoverBlock));
    expect(cover.center.dx, closeTo(320, 1));
    // 顶栏布局切换按钮在竖向窗口下仍可打开。
    expect(find.byIcon(EtaIcons.columnsOutline), findsOneWidget);
    // 窄窗底栏悬停展开音量滑条也不能把右侧组挤溢出。
    final volume = find.byIcon(EtaIcons.volume);
    expect(volume, findsOneWidget);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(volume));
    await mouse.moveTo(tester.getCenter(volume));
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    await mouse.removePointer();
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('shared elements still work when switching across all three layouts in a vertical window', (tester) async {
    await tester.binding.setSurfaceSize(const Size(640, 960));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = _container();
    addTearDown(container.dispose);
    await _pumpPage(tester, container);

    await _selectLayout(tester, 'Fullscreen cover');
    // 先让弹出菜单收起并触发选中回调，再推进布局切换过渡到结束。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(tester.takeException(), isNull);
    expect(find.byType(PlayerFullscreenCover), findsOneWidget);

    await _selectLayout(tester, 'Vutron classic');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(tester.takeException(), isNull);
    // 经典布局使用自己的封面块，不应再出现默认布局的 PlayerCoverBlock。
    expect(find.byType(PlayerCoverBlock), findsNothing);
    expect(find.byType(PlayerFullscreenCover), findsNothing);
  });

  testWidgets('dragging the progress bar under auto immersion: controls do not follow the hide timeout', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = _container();
    addTearDown(container.dispose);
    container.read(appPrefsProvider.notifier).setAutoImmersive(true);
    await _pumpPage(tester, container);

    // 基线：不操作，5 秒后底栏控件应淡出。
    await tester.pump(const Duration(seconds: 6));
    final baseline = find.byType(PlaybackProgressSlider);
    expect(baseline, findsOneWidget);

    // 指针抖动唤起控件并开始拖动进度条。
    final slider = tester.getCenter(baseline);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: slider);
    await tester.pump();
    await mouse.moveTo(slider + const Offset(4, 0));
    await tester.pump();
    final drag = await tester.startGesture(slider);
    await drag.moveBy(const Offset(60, 0));
    await tester.pump();

    // 拖动期间长时间不操作：控件仍可见（不触发 5 秒隐藏超时）。
    await tester.pump(const Duration(seconds: 8));
    expect(
      tester
          .widget<IgnorePointer>(
            find
                .ancestor(of: baseline, matching: find.byType(IgnorePointer))
                .first,
          )
          .ignoring,
      isFalse,
      reason: 'controls must stay interactive while dragging (not hidden)',
    );

    await drag.up();
    await tester.pump();
    await mouse.removePointer();
    await tester.pump(const Duration(seconds: 6));
    expect(
      tester
          .widget<IgnorePointer>(
            find
                .ancestor(of: baseline, matching: find.byType(IgnorePointer))
                .first,
          )
          .ignoring,
      isTrue,
      reason: 'controls should hide again after release and timeout',
    );
  });
}
