// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 默认布局（split）封面自动居中回归：
/// 无歌词时封面应居中于主体，而不是依赖写死的位移比例
/// （旧实现 `Offset(11/18)` 只在 `coverLyricRatio ≈ 0.45` 时正确）。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/pages/player/layouts/player_layout.dart';
import 'package:archoera_mvsync/pages/player/layouts/split_layout.dart';
import 'package:archoera_mvsync/services/playback/playback_notifier.dart';
import 'package:archoera_mvsync/services/playback/playback_state.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/stores/lyrics_provider.dart';
import 'package:archoera_mvsync/widgets/player/player_cover.dart';
import 'package:archoera_mvsync/widgets/player/player_lyrics_block.dart';
import 'package:archoera_mvsync/widgets/player/player_shared_elements.dart';

class _StubPrefs extends AppPrefsNotifier {
  @override
  AppPrefs build() => AppPrefs();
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

PlayerLayoutContext _ctx({
  required double ratio,
  required AnimationController pulse,
  required bool showLyrics,
  required bool hasLyrics,
  Size size = const Size(1200, 720),
}) => PlayerLayoutContext(
  current: null,
  coverKey: 'local:test',
  title: '测试曲目',
  subtitle: '测试歌手',
  playing: false,
  hasContent: true,
  hasLyrics: hasLyrics,
  showLyrics: showLyrics,
  contentMounted: true,
  transitionStyle: 'scale',
  coverLyricRatio: ratio,
  autoCenterCover: true,
  slideNext: true,
  coverPulse: pulse,
  beatStrength: 1,
  pageWidth: size.width,
  pageHeight: size.height,
  fullscreenCoverWidth: 0,
  chromeOpacity: 1,
  buffering: false,
  hasSource: true,
  onDragChanged: (_) {},
  onSeekEnd: (_) {},
  l10n: lookupAppLocalizations(const Locale('zh')),
  onSeekLyric: null,
  dragMs: null,
  sharedKeys: PlayerSharedElementKeys('split-test'),
);

Future<void> _pump(
  WidgetTester tester, {
  required double ratio,
  required bool showLyrics,
  required bool hasLyrics,
  Size size = const Size(1200, 720),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final pulse = AnimationController(
    vsync: const TestVSync(),
    duration: const Duration(milliseconds: 100),
  );
  addTearDown(pulse.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appPrefsProvider.overrideWith(_StubPrefs.new),
        playbackProvider.overrideWith(_StubPlayback.new),
        currentLyricsProvider.overrideWith((ref) => const AsyncData([])),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SizedBox(
            width: size.width,
            height: size.height,
            child: Builder(
              builder: (context) => const SplitPlayerLayout().buildBody(
                context,
                _ctx(
                  ratio: ratio,
                  pulse: pulse,
                  showLyrics: showLyrics,
                  hasLyrics: hasLyrics,
                  size: size,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('without lyrics the artwork centers proportionally (no hardcoded offset)', (tester) async {
    // 0.6 的占比：旧实现会用 11/18 的固定位移，明显偏离主体中心。
    await _pump(tester, ratio: 0.6, showLyrics: false, hasLyrics: false);
    expect(tester.takeException(), isNull);
    final cover = tester.getRect(find.byType(PlayerCoverBlock));
    expect(cover.center.dx, closeTo(600, 1));
  });

  testWidgets('the artwork stays in the left column when lyrics are shown', (tester) async {
    await _pump(tester, ratio: 0.6, showLyrics: true, hasLyrics: true);
    expect(tester.takeException(), isNull);
    final cover = tester.getRect(find.byType(PlayerCoverBlock));
    // 左栏宽度 = 1200 * 0.6，封面在栏内居中。
    expect(cover.center.dx, closeTo(360, 1));
  });

  testWidgets('portrait page: artwork on top and centered; everything centers when there are no lyrics', (tester) async {
    await _pump(
      tester,
      ratio: 0.45,
      showLyrics: false,
      hasLyrics: false,
      size: const Size(640, 960),
    );
    expect(tester.takeException(), isNull);
    final cover = tester.getRect(find.byType(PlayerCoverBlock));
    expect(cover.center.dx, closeTo(320, 1));
    expect(cover.center.dy, closeTo(480, 2));
  });

  testWidgets('portrait page: artwork on top and lyrics below when lyrics are shown', (tester) async {
    await _pump(
      tester,
      ratio: 0.45,
      showLyrics: true,
      hasLyrics: true,
      size: const Size(640, 960),
    );
    expect(tester.takeException(), isNull);
    final cover = tester.getRect(find.byType(PlayerCoverBlock));
    final lyrics = tester.getRect(find.byType(PlayerLyricsBlock));
    expect(cover.center.dx, closeTo(320, 1));
    expect(cover.center.dy, lessThan(480));
    expect(lyrics.top, greaterThanOrEqualTo(cover.bottom));
    expect(lyrics.bottom, closeTo(960, 1));
  });
}
