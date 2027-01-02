// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 视频源（B 站）歌词跨平台补全：标题清洗 + 候选匹配放宽。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/apis/lyric/types.dart';
import 'package:archoera_mvsync/apis/lyric/utils.dart';
import 'package:archoera_mvsync/services/netease/track.dart';

Track _bili(String title, {String artist = '某UP主', int duration = 0}) => Track(
  id: 'BV1Cjxy68EKv',
  title: title,
  source: 'bilibili',
  duration: duration,
  artists: [TrackArtist(name: artist)],
);

LyricCandidate<Map<String, String>> _candidate(
  String name, {
  String artist = '',
  int? duration,
}) => LyricCandidate(
  name: name,
  artist: artist,
  duration: duration,
  extra: const {},
);

void main() {
  group('bilibiliLyricTitle', () {
    test('prefers the song name inside book-title marks', () {
      expect(bilibiliLyricTitle('【原创曲】为女则刚！原创歌曲《女也》完整版来了'), '女也');
      expect(bilibiliLyricTitle('【4K修复】《晴天》官方MV'), '晴天');
      expect(bilibiliLyricTitle('《电影名》主题曲《歌名》'), '歌名');
    });

    test('strips packaging and modifiers when there are no book-title marks', () {
      expect(bilibiliLyricTitle('【MV】七里香（完整版）'), '七里香');
      expect(bilibiliLyricTitle('【高音质】夜曲 官方MV'), '夜曲');
      expect(bilibiliLyricTitle('[4K] 稻香 1080P'), '稻香');
      expect(bilibiliLyricTitle('  - 晴天 -  '), '晴天');
    });

    test('non-video sources keep the original title', () {
      final track = Track(id: '1', title: '【测试】歌名', source: 'netease');
      expect(lyricSearchTitle(track), '【测试】歌名');
    });
  });

  group('video source lyrics keywords', () {
    test('uses only the cleaned title without the uploader name', () {
      expect(buildLyricSearchKeyword(_bili('【原创】《女也》完整版')), '女也');
    });

    test('regular sources still combine title + artist', () {
      const track = Track(
        id: '1',
        title: '晴天',
        source: 'netease',
        artists: [TrackArtist(name: '周杰伦')],
      );
      expect(buildLyricSearchKeyword(track), '晴天 周杰伦');
    });
  });

  group('video source candidate matching', () {
    test('matches by title even when the uploader is not the singer', () {
      final best = pickBestCandidate([
        _candidate('女也', artist: '楼亭君', duration: 300000),
        _candidate('别的歌', artist: '楼亭君', duration: 300000),
      ], _bili('《女也》完整版', duration: 300000));
      expect(best?.name, '女也');
    });

    test('a same-name candidate with a very different duration is still dropped', () {
      final best = pickBestCandidate([
        _candidate('女也', artist: '别人', duration: 90000),
      ], _bili('《女也》', duration: 300000));
      expect(best, isNull);
    });

    test('prefers the better matching candidate when the artist matches', () {
      final best = pickBestCandidate([
        _candidate('女也', artist: '别人', duration: 300000),
        _candidate('女也', artist: '楼亭君', duration: 300000),
      ], _bili('《女也》', artist: '楼亭君', duration: 300000));
      expect(best?.artist, '楼亭君');
    });
  });
}
