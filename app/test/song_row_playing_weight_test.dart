// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 歌曲行「正在播放」字重回归：当前曲目行标题用 w700，其余行保持 w500。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:archoera_mvsync/l10n/generated/app_localizations.dart';
import 'package:archoera_mvsync/services/netease/track.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/widgets/list/song_list.dart';

/// 测试用偏好：不落盘（避免测试写入真实 prefs.json）。
class _FakeAppPrefsNotifier extends AppPrefsNotifier {
  @override
  AppPrefs build() => AppPrefs();
}

const List<Track> _tracks = [
  Track(
    id: '1',
    title: 'Playing Track',
    artists: [TrackArtist(name: 'Artist A')],
    source: 'local',
  ),
  Track(
    id: '2',
    title: 'Idle Track',
    artists: [TrackArtist(name: 'Artist B')],
    source: 'local',
  ),
];

FontWeight? _titleWeight(WidgetTester tester, String title) {
  final text = tester.widget<Text>(find.text(title));
  return text.style?.fontWeight;
}

void main() {
  testWidgets('the playing track title is bolder while other rows stay regular', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appPrefsProvider.overrideWith(_FakeAppPrefsNotifier.new)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: SizedBox(
              width: 640,
              height: 400,
              // 播放中曲目 id=1，且「正在播放」。
              child: SongList(
                items: _tracks,
                playingId: '1',
                isPlaying: true,
                onPlay: _noop,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(_titleWeight(tester, 'Playing Track'), FontWeight.w700);
    expect(_titleWeight(tester, 'Idle Track'), FontWeight.w500);
  });
}

void _noop(Track _) {}
