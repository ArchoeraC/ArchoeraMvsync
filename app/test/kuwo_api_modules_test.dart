// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 门面 / 歌词 / 注册表单测（**不联网**）：条目归一、音质档位判定、
/// `newlyric.lrc` 载荷解码、注册表接入。
library;

import 'dart:convert';
import 'dart:io' show ZLibCodec;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/apis/kuwo/core/gbk.dart';
import 'package:archoera_mvsync/apis/kuwo/core/lyric.dart';
import 'package:archoera_mvsync/services/kuwo/kuwo_api.dart';
import 'package:archoera_mvsync/services/netease/track.dart';
import 'package:archoera_mvsync/services/source/source_platform.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';

/// 不读写磁盘偏好的测试用 prefs controller。
class _NoSideEffectsPrefsNotifier extends AppPrefsNotifier {
  @override
  AppPrefs build() => AppPrefs();
}

KwSong _song({
  String rid = '228908',
  String mInfo =
      'level:ff,bitrate:2000,format:flac,size:52.83Mb;'
      'level:p,bitrate:320,format:mp3,size:10.29Mb;'
      'level:h,bitrate:128,format:mp3,size:4.12Mb',
  bool pay = false,
}) => KwSong(
  rid: rid,
  name: '晴天',
  artist: '周杰伦/袁咏琳',
  album: '叶惠美',
  albumId: '1293',
  artistId: '336',
  duration: 269,
  cover: 'https://img1.kuwo.cn/star/albumcover/300/a/b.jpg',
  mInfo: mInfo,
  pay: pay,
);

/// 构造一段 `newlyric.lrc` 响应体（异或 + base64 + zlib，镜像服务端格式）。
List<int> _buildLyricBody(String lrcxText, {bool lyricx = true}) {
  const key = [0x79, 0x65, 0x65, 0x6C, 0x69, 0x6F, 0x6E];
  final plain = utf8.encode(lrcxText);
  final payload = lyricx
      ? utf8.encode(
          base64Encode([
            for (var i = 0; i < plain.length; i++)
              plain[i] ^ key[i % key.length],
          ]),
        )
      : plain;
  final head = utf8.encode('tp=content\r\nlrcx=${lyricx ? 1 : 0}\r\n\r\n');
  return [...head, ...ZLibCodec().encode(payload)];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('entry normalization', () {
    test('KwSong -> Track (multi-artist split / seconds to millis / tiers)', () {
      final track = kuwoSongToTrack(_song());
      expect(track.source, 'kuwo');
      expect(track.id, '228908');
      expect(track.title, '晴天');
      expect(track.artistNames, '周杰伦 / 袁咏琳');
      expect(track.artists.first.id, isNull, reason: 'multi-artist entries have an untrusted artistId');
      expect(track.album?.name, '叶惠美');
      expect(track.album?.id, '1293');
      expect(track.duration, 269000);
      expect(track.kuwo?.rid, '228908');
      expect(track.kuwo?.maxLevel, 'hi-res');
      expect(track.quality?.codec, 'flac');
    });

    test('no MINFO -> quality is null (lists do not guess quality)', () {
      final track = kuwoSongToTrack(_song(mInfo: ''));
      expect(track.quality, isNull);
      expect(track.kuwo?.maxLevel, isNull);
    });

    test('the paid flag passes through to fee', () {
      expect(kuwoSongToTrack(_song(pay: true)).fee, 1);
      expect(kuwoSongToTrack(_song()).fee, 0);
    });

    test('Track serialization round-trip keeps the kuwo info', () {
      final track = kuwoSongToTrack(_song());
      final restored = Track.fromJson(track.toJson());
      expect(restored.kuwo?.rid, '228908');
      expect(restored.kuwo?.mInfo, track.kuwo?.mInfo);
      expect(restored.source, 'kuwo');
    });
  });

  group('quality tier detection', () {
    test('hasLevel trims to the actual MINFO tiers', () {
      final info = KuwoTrackInfo.fromSong(_song());
      expect(info.hasLevel('hi-res'), isTrue);
      expect(info.hasLevel('lossless'), isTrue);
      expect(info.hasLevel('hq'), isTrue);
      // 没有单独的 192k mp3 档，但 320k 视作向下兼容 SQ。
      expect(info.hasLevel('sq'), isTrue);
      expect(info.hasLevel('lq'), isTrue);
    });

    test('no lossless tier when only mp3 320 exists', () {
      final info = KuwoTrackInfo.fromSong(
        _song(mInfo: 'level:p,bitrate:320,format:mp3,size:8Mb'),
      );
      expect(info.hasLevel('lossless'), isFalse);
      expect(info.hasLevel('hi-res'), isFalse);
      expect(info.maxLevel, 'hq');
    });
  });

  group('favorite playlists (getlikeinfo)', () {
    test('entry parsing: the server typo muiscnum / result=ok / total<1 counts as empty', () {
      final body = {
        'result': 'ok',
        'total': '2',
        'abslist': [
          {
            'id': '3689572335',
            'name': '晴天',
            'muiscnum': '649',
            'uid': '224584437',
            'uname': 'kw7610521421',
            'pic': '//img1.kuwo.cn/star/userpl2015/37/22/x_150.jpg',
            'intro': '此歌单没有具体描述',
            'state': '0',
          },
          // 无 id / 无歌名的条目丢弃
          {'name': '坏条目'},
        ],
      };
      final items = [
        for (final raw in body['abslist'] as List)
          kwLikedPlaylistFromJson(Map<String, dynamic>.from(raw as Map)),
      ].whereType<KwPlaylist>().toList();
      expect(items, hasLength(1));
      final playlist = items.single;
      expect(playlist.id, '3689572335');
      expect(playlist.name, '晴天');
      // `muiscnum`（服务端拼写）→ trackCount
      expect(playlist.trackCount, 649);
      expect(playlist.creator, 'kw7610521421');
      // 用户歌单封面是**后缀**尺寸：`//img1…/x_150.jpg` → `https://img1…/x_300.jpg`
      expect(
        playlist.cover,
        'https://img1.kuwo.cn/star/userpl2015/37/22/x_300.jpg',
      );
    });

    test('result!=ok hands the reason to the caller (USER_INVALID is not an empty list)', () {
      const result = KwLikedPlaylists(
        items: [],
        total: 0,
        error: 'USER_INVALID',
      );
      expect(result.ok, isFalse);
      expect(result.sessionInvalid, isTrue);
      const empty = KwLikedPlaylists(items: [], total: 0, error: '');
      expect(empty.ok, isTrue);
      expect(empty.sessionInvalid, isFalse);
    });
  });

  group('lyrics payload', () {
    test('the word-by-word format decodes into LRC with word-level marks', () {
      const raw =
          '[kuwo:127]\r\n[ti:晴天]\r\n[00:01.00]<1,2><3,4><5,6>\r\n';
      final body = _buildLyricBody(raw);
      final result = kwDecodeLyric(body);
      expect(result, isNotNull);
      expect(result!.isEmpty, isFalse);
      expect(result.lrc, contains('[ti:晴天]'));
      // 字级标记是 `<start,duration>`，行级文本不含原始 `<a,b>` 对。
      expect(result.rich, contains('<'));
    });

    test('the line-level format (lrcx=0) returns GBK/UTF-8 text directly', () {
      const lrc = '[00:01.00]第一行\n[00:05.00]第二行';
      final body = _buildLyricBody(lrc, lyricx: false);
      final result = kwDecodeLyric(body, lyricx: false);
      expect(result, isNotNull);
      expect(result!.lrc, contains('第一行'));
    });

    test('non-KW payload / truncated data -> null (no throw)', () {
      expect(kwDecodeLyric(utf8.encode('<html>404</html>')), isNull);
      expect(kwDecodeLyric(const []), isNull);
      final body = _buildLyricBody('[00:01.00]abc');
      expect(kwDecodeLyric(body.sublist(0, body.length - 6)), isNull);
    });

    test('the query param is base64 after the yeelion cyclic xor', () {
      final query = kwNewLyricQuery('228908');
      final decoded = base64Decode(query);
      const key = [0x79, 0x65, 0x65, 0x6C, 0x69, 0x6F, 0x6E];
      final plain = String.fromCharCodes([
        for (var i = 0; i < decoded.length; i++) decoded[i] ^ key[i % key.length],
      ]);
      expect(plain, contains('rid=MUSIC_228908'));
      expect(plain, contains('lrcx=1'));
    });
  });

  group('GBK decoding', () {
    test('UTF-8 first and GBK fallback (the "sunny day" sample = D9 E7 CC EC)', () {
      expect(decodeGb18030([0xE6, 0x99, 0xB4, 0xE5, 0xA4, 0xA9]), '晴天');
      expect(decodeGb18030([0xC7, 0xE7, 0xCC, 0xEC]), '晴天');
    });
  });

  group('registry', () {
    ProviderContainer scoped() => ProviderContainer.test(
      overrides: [
        appPrefsProvider.overrideWith(_NoSideEffectsPrefsNotifier.new),
      ],
    );

    test('kw registered: participates in aggregation, searchable, has a lyrics source', () {
      final c = scoped();
      final platform = sourcePlatform('kuwo');
      expect(platform.source, 'kuwo');
      expect(platform.searchable, isTrue);
      expect(platform.inAggregate, isTrue);
      expect(aggregateSources(c), contains('kuwo'));
      expect(platform.lyricSources(c).map((s) => s.id), contains('kuwo'));
    });

    test('the kw login state defaults to signed out and reads without throwing (dynamic ref + Provider)', () {
      final c = scoped();
      final platform = sourcePlatform('kuwo');
      expect(() => platform.loggedIn(c), returnsNormally);
      expect(platform.loggedIn(c), isFalse);
      expect(() => sourcePlatforms(c), returnsNormally);
      expect(sourcePlatforms(c).map((p) => p.source), contains('kuwo'));
    });

    test('tracks without MINFO show all tiers and with MINFO trim to the actual ones', () {
      final platform = sourcePlatform('kuwo');
      final bare = kuwoSongToTrack(_song(mInfo: ''));
      expect(platform.availableQualities(bare), audioQualityLevels);
      final full = kuwoSongToTrack(_song());
      expect(platform.availableQualities(full), audioQualityLevels);
      final mp3Only = kuwoSongToTrack(
        _song(mInfo: 'level:p,bitrate:320,format:mp3,size:8Mb'),
      );
      expect(platform.availableQualities(mp3Only), isNot(contains('lossless')));
      expect(platform.estimatedFileSize(full), (52.83 * 1024 * 1024).round());
    });
  });
}

