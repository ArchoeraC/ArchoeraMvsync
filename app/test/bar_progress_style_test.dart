// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 播放条「整条填充」进度样式：偏好归一化、播放条高度与交互回归。
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/services/playback/playback_notifier.dart';
import 'package:archoera_mvsync/services/playback/playback_state.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/stores/lyrics_provider.dart';
import 'package:archoera_mvsync/theme/app_theme.dart';
import 'package:archoera_mvsync/widgets/layout/player_bar.dart';
import 'package:archoera_mvsync/widgets/player/bar_progress_fill.dart';
import 'package:archoera_mvsync/widgets/player/bar_seek_area.dart';
import 'package:archoera_mvsync/widgets/player/playback_progress_slider.dart';

/// 固定播放态：20s 时长、位于 10s（不启动引擎）；记录 seek 目标。
class _FillPlayback extends PlaybackNotifier {
  Duration? seeked;

  @override
  PlaybackState build() => const PlaybackState(
    source: 'test',
    title: 'T',
    position: Duration(seconds: 10),
    duration: Duration(seconds: 20),
  );

  @override
  Future<void> seek(Duration offset) async => seeked = offset;
}

class _FillPrefs extends AppPrefsNotifier {
  @override
  AppPrefs build() =>
      AppPrefs(initialData: const {barProgressStyleKey: 'fill'});
}

Future<_FillPlayback> _pumpFillBar(WidgetTester tester) async {
  final playback = _FillPlayback();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appPrefsProvider.overrideWith(_FillPrefs.new),
        playbackProvider.overrideWith(() => playback),
        currentLyricsProvider.overrideWith(
          (ref) => const AsyncData(<LyricGroup>[]),
        ),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData.dark().copyWith(
          extensions: const [
            AppChromeColors(
              playerBarBackground: Color(0xFF202020),
              playerBackground: Color(0xFF101010),
            ),
          ],
        ),
        home: const Scaffold(
          body: Center(
            child: SizedBox(width: 1200, height: 60, child: PlayerBar()),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 500));
  return playback;
}

void main() {
  group('player bar progress style prefs', () {
    test('thin bar by default; illegal values fall back; legal values persist', () {
      expect(AppPrefs().barProgressStyle, 'track');
      expect(
        AppPrefs(initialData: const {barProgressStyleKey: 'fill'})
            .barProgressStyle,
        'fill',
      );
      expect(
        AppPrefs(initialData: const {barProgressStyleKey: 'nope'})
            .barProgressStyle,
        'track',
      );
    });

    test('copyWithProgressDisplay writes legal values only and null does not overwrite', () {
      expect(
        AppPrefs()
            .copyWithProgressDisplay(barProgressStyle: 'fill')
            .barProgressStyle,
        'fill',
      );
      expect(
        AppPrefs()
            .copyWithProgressDisplay(barProgressStyle: 'nope')
            .barProgressStyle,
        'track',
      );
      expect(
        AppPrefs(initialData: const {barProgressStyleKey: 'fill'})
            .copyWithProgressDisplay(showTooltip: true)
            .barProgressStyle,
        'fill',
      );
    });

    test('player bar height: thin = progress row + body row, full fill = body row', () {
      expect(
        kDockedPlayerBarHeight,
        kPlayerBarProgressHeight + kPlayerBarMainRowHeight,
      );
      expect(playerBarContentHeight('track'), kDockedPlayerBarHeight);
      expect(playerBarContentHeight('fill'), kPlayerBarMainRowHeight);
    });
  });

  group('full fill style', () {
    testWidgets('drops the thin progress row and renders full fill (body row only)', (tester) async {
      await _pumpFillBar(tester);

      expect(find.byType(PlaybackProgressSlider), findsNothing);
      expect(find.byType(BarSeekArea), findsOneWidget);
      expect(find.byType(BarProgressFill), findsOneWidget);
      expect(
        tester.getSize(find.byType(PlayerBar)).height,
        kPlayerBarMainRowHeight,
      );

      // 10s / 20s → 填充宽度 = 播放条宽度的一半。
      final bar = tester.getRect(find.byType(PlayerBar));
      final fill = tester.getSize(
        find
            .descendant(
              of: find.byType(BarProgressFill),
              matching: find.byType(ColoredBox),
            )
            .first,
      );
      expect(fill.width, closeTo(bar.width / 2, 1));
      expect(fill.height, closeTo(bar.height, 1));
    });

    testWidgets('tapping empty space in the bar seeks to that point', (tester) async {
      final playback = await _pumpFillBar(tester);
      final bar = tester.getRect(find.byType(PlayerBar));

      // 左侧标题区（非控件）点按：落点 25% → 5s。
      await tester.tapAt(Offset(bar.left + bar.width * 0.25, bar.center.dy));
      await tester.pump();

      expect(playback.seeked, const Duration(seconds: 5));
    });

    testWidgets('hover shows the time bubble (shared style with the thin bar)', (tester) async {
      await _pumpFillBar(tester);
      final bar = tester.getRect(find.byType(PlayerBar));
      final target = Offset(bar.left + bar.width * 0.5, bar.center.dy);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: target);
      await tester.pump();
      await mouse.moveTo(target);
      await tester.pumpAndSettle();

      final tip = tester.getRect(find.text('00:10'));
      expect(tip.bottom, lessThan(bar.top), reason: 'the bubble must render above the player bar');
      await mouse.removePointer();
    });
  });
}
