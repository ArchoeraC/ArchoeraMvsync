// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Fuck DJ Mode 识别单元测试。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/netease/track.dart';
import 'package:archoera_mvsync/services/playback/dj_mode.dart';

Track _t(String title, {String artist = 'X', String? album}) => Track(
  id: '1',
  title: title,
  artists: [TrackArtist(name: artist)],
  album: album == null ? null : TrackAlbum(name: album),
);

void main() {
  group('shouldSkipDjTrack base keywords (always applied)', () {
    test('DJ / Chinese / version tags', () {
      expect(shouldSkipDjTrack(_t('DJ版')), isTrue);
      expect(shouldSkipDjTrack(_t('My DJ')), isTrue);
      expect(shouldSkipDjTrack(_t('晴天 (抖音热歌)')), isTrue);
      expect(shouldSkipDjTrack(_t('慢摇串烧')), isTrue);
      expect(shouldSkipDjTrack(_t('Song 0.8x')), isTrue);
      expect(shouldSkipDjTrack(_t('Song (0.9)')), isTrue);
    });

    test('enhanced keywords are off by default', () {
      expect(shouldSkipDjTrack(_t('Song (Remix)')), isFalse);
      expect(shouldSkipDjTrack(_t('Nightcore - Song')), isFalse);
      expect(shouldSkipDjTrack(_t('喊麦之王')), isFalse);
      expect(shouldSkipDjTrack(_t('Bounce Track')), isFalse);
      expect(shouldSkipDjTrack(_t('Hardstyle Anthem')), isFalse);
      expect(shouldSkipDjTrack(_t('Song (Mix)')), isFalse);
    });
  });

  group('shouldSkipDjTrack enhanced keywords (enhanced)', () {
    test('ASCII enhanced keywords', () {
      expect(shouldSkipDjTrack(_t('Song (Remix)'), enhanced: true), isTrue);
      expect(shouldSkipDjTrack(_t('Song (Club Mix)'), enhanced: true), isTrue);
      expect(shouldSkipDjTrack(_t('Nightcore - Song'), enhanced: true), isTrue);
      expect(shouldSkipDjTrack(_t('Song (Sped Up)'), enhanced: true), isTrue);
      expect(shouldSkipDjTrack(_t('Bounce Track'), enhanced: true), isTrue);
      expect(shouldSkipDjTrack(_t('Hardstyle Anthem'), enhanced: true), isTrue);
    });

    test('Chinese enhanced keywords', () {
      expect(shouldSkipDjTrack(_t('喊麦之王'), enhanced: true), isTrue);
      expect(shouldSkipDjTrack(_t('电音串烧'), enhanced: true), isTrue);
      expect(shouldSkipDjTrack(_t('车载口水歌'), enhanced: true), isTrue);
    });
  });

  group('shouldSkipDjTrack custom keywords', () {
    test('comma / semicolon / newline separators', () {
      expect(shouldSkipDjTrack(_t('My Cover Song'), custom: 'cover'), isTrue);
      expect(shouldSkipDjTrack(_t('Song (伴奏)'), custom: '翻唱，伴奏'), isTrue);
      expect(
        shouldSkipDjTrack(_t('Karaoke Night'), custom: 'cover;karaoke'),
        isTrue,
      );
      expect(shouldSkipDjTrack(_t('普通歌曲'), custom: 'cover, karaoke'), isFalse);
    });
  });

  group('shouldSkipDjTrack false positives', () {
    test('ordinary words containing dj / plain numbers', () {
      expect(shouldSkipDjTrack(_t('Adjust'), enhanced: true), isFalse);
      expect(shouldSkipDjTrack(_t('Adjacent'), enhanced: true), isFalse);
      expect(shouldSkipDjTrack(_t('Version 10.8'), enhanced: true), isFalse);
      expect(shouldSkipDjTrack(_t('普通歌曲'), enhanced: true), isFalse);
    });

    test('artist / album take part too', () {
      expect(shouldSkipDjTrack(_t('Song', artist: 'DJ Mike')), isTrue);
      expect(
        shouldSkipDjTrack(_t('Song', album: '车载大碟'), enhanced: true),
        isTrue,
      );
    });
  });
}
