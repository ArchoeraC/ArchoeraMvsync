// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KG 品质链解析回归（**不联网**，夹具取自 2026-11 真实响应）。
///
/// 酷狗不同接口把品质 hash 放在不同位置：
/// - 公开歌单 `/pubsongs/v2/get_other_list_file_nofilt`：`relate_goods`
///   （只有 `level`/`bitrate`，没有 `quality` 字符串）；
/// - 榜单 / 每日推荐：嵌套 `audio_info`（`hash_128`/`hash_320`/`hash_flac`/`hash_high`）；
/// - 歌手单曲 / 专辑：平铺或 `audio_info`。
///
/// 任一形状漏解析都只会剩 128k hash，UI 侧便一律显示 `SQ`。
library;

import 'package:archoera_mvsync/services/kugou/kugou_parse.dart'
    show kgTrackFromKgPlain;
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('KG quality chain: relate_goods parsed by level (public playlists)', () {
    Map<String, dynamic> playlistItem() => {
      'name': '李佳薇 - 一万零一次沉溺',
      'hash': '1334ED91D7828C5BBE098FADBFD16CD0',
      'size': 3053401,
      'timelen': 236000,
      'album_id': 216090078,
      'mixsongid': 990486083,
      'singerinfo': [
        {'id': 1, 'name': '李佳薇'},
      ],
      'albuminfo': {'name': '一万零一次沉溺'},
      'relate_goods': [
        // 实测条目：hash / size / bitrate / privilege / level，无 quality
        {
          'hash': '1334ED91D7828C5BBE098FADBFD16CD0',
          'size': 3053401,
          'bitrate': 128,
          'privilege': 8,
          'level': 2,
        },
        {
          'hash': 'E20845C8FA9BE24B924B66B685DBFF95',
          'size': 7633189,
          'bitrate': 320,
          'privilege': 10,
          'level': 4,
        },
        {
          'hash': '29665767B5469825F8F5E4DC64B07D85',
          'size': 20171271,
          'bitrate': 846,
          'privilege': 10,
          'level': 5,
        },
        {
          'hash': 'F08F48F113D0B8A94D1C8FEB7C19F230',
          'size': 39532223,
          'bitrate': 1658,
          'privilege': 10,
          'level': 6,
        },
      ],
    };

    test('all four tiers keep hash / size (no longer only 128k)', () {
      final t = kgTrackFromKgPlain(playlistItem(), preferMergedName: true);
      final k = t.kugou!;
      expect(k.hashes.keys, containsAll(['128k', '320k', 'flac', 'flac24bit']));
      expect(k.hashes['320k'], 'E20845C8FA9BE24B924B66B685DBFF95');
      expect(k.hashes['flac'], '29665767B5469825F8F5E4DC64B07D85');
      expect(k.hashes['flac24bit'], 'F08F48F113D0B8A94D1C8FEB7C19F230');
      expect(k.sizes['flac24bit'], 39532223);
      expect(k.hashFor('hi-res'), 'F08F48F113D0B8A94D1C8FEB7C19F230');
      expect(k.hashFor('lossless'), '29665767B5469825F8F5E4DC64B07D85');
    });

    test('level 0 (unavailable) and illegal hashes are skipped', () {
      final item = playlistItem();
      (item['relate_goods'] as List).add({
        'hash': 'BADLEVEL',
        'size': 1,
        'bitrate': 320,
        'level': 0,
      });
      (item['relate_goods'] as List).add({
        'hash': '',
        'size': 1,
        'bitrate': 320,
        'level': 4,
      });
      final t = kgTrackFromKgPlain(item, preferMergedName: true);
      expect(t.kugou!.hashes.values, isNot(contains('BADLEVEL')));
      expect(t.kugou!.hashes.length, 4);
    });

    test('legacy data carrying a quality string still works', () {
      final t = kgTrackFromKgPlain({
        'name': 'A - B',
        'hash': 'H128',
        'relate_goods': [
          {'hash': 'H320', 'size': 2, 'quality': '320'},
          {'hash': 'HF', 'size': 3, 'quality': 'flac'},
        ],
      }, preferMergedName: true);
      expect(t.kugou!.hashFor('hq'), 'H320');
      expect(t.kugou!.hashFor('lossless'), 'HF');
    });
  });

  group('KG quality chain: gateway songlist audio_info (charts / daily recommendation)', () {
    test('audio_info + album_info + authors all parse', () {
      final t = kgTrackFromKgPlain({
        'songname': '白日梦醒',
        'author_name': '周太初',
        'authors': [
          {'author_id': 23504132, 'author_name': '周太初'},
        ],
        'album_id': 216090078,
        'album_audio_id': 990486083,
        'audio_id': 679120810,
        'album_info': {
          'album_name': '白日梦醒',
          'sizable_cover':
              'http://imge.kugou.com/stdmusic/{size}/20261127/x.jpg',
        },
        'audio_info': {
          'hash': 'FB6C0A7EC637ECFA8438A4B4475F0170',
          'hash_128': 'FB6C0A7EC637ECFA8438A4B4475F0170',
          'hash_320': 'B5E343C27A064BDC20B3617F9CFCFC2A',
          'hash_flac': 'B95729B9AD06BF9D8FF95F57715D8BAA',
          'hash_high': '',
          'filesize_128': 3386085,
          'filesize_320': 10181713,
          'filesize_flac': 25946752,
          'duration_128': 211000,
          'duration_320': 211000,
          'duration_flac': 211000,
        },
        'deprecated': {
          'hash': 'FB6C0A7EC637ECFA8438A4B4475F0170',
          'filesize': 3386085,
        },
        'trans_param': {
          'union_cover': 'http://imge.kugou.com/stdmusic/{size}/20261127/x.jpg',
        },
      });
      expect(t.title, '白日梦醒');
      expect(t.artistNames, '周太初');
      expect(t.album?.name, '白日梦醒');
      expect(t.cover, 'http://imge.kugou.com/stdmusic/300/20261127/x.jpg');
      expect(t.duration, 211000);
      expect(t.kugou!.albumId, 216090078);
      expect(t.kugou!.mixSongId, 990486083);
      expect(t.kugou!.hashFor('sq'), 'FB6C0A7EC637ECFA8438A4B4475F0170');
      expect(t.kugou!.hashFor('hq'), 'B5E343C27A064BDC20B3617F9CFCFC2A');
      expect(t.kugou!.hashFor('lossless'), 'B95729B9AD06BF9D8FF95F57715D8BAA');
      expect(t.kugou!.hashFor('hi-res'), isNull);
    });
  });

  group('KG quality chain: flat / album gateway shapes', () {
    test('artist singles: hash_high -> Hi-Res', () {
      final t = kgTrackFromKgPlain({
        'audio_name': '发如雪',
        'author_name': '周杰伦',
        'album_name': '十一月的萧邦',
        'album_id': 973001,
        'album_audio_id': 32155307,
        'audio_id': 3261014,
        'hash': '1F7E7659B9FFF4FB6F71562A61BBC25F',
        'hash_128': '1F7E7659B9FFF4FB6F71562A61BBC25F',
        'hash_320': 'CE2F056CA8CDC1027942C6067C532D87',
        'hash_flac': 'ED63BDB17B06B6F31ACDD7A18A0C0503',
        'hash_high': 'E794A76A484C22429D1FAC16D1B3715C',
        'hash_super': '',
        'filesize': 4789176,
        'filesize_320': 11972641,
        'filesize_flac': 36226753,
        'filesize_high': 37017096,
        'timelength': 299000,
      });
      expect(t.title, '发如雪');
      expect(t.kugou!.hashFor('hi-res'), 'E794A76A484C22429D1FAC16D1B3715C');
      expect(t.kugou!.sizes['flac24bit'], 37017096);
    });

    test('album gateway: nested base / audio_info / album_info', () {
      final t = kgTrackFromKgPlain({
        'base': {
          'audio_id': 261918,
          'album_audio_id': 32155302,
          'audio_name': '我是愤怒',
          'author_name': 'BEYOND',
          'album_id': 973001,
        },
        'audio_info': {
          'hash': '5B1AF19DFCEA1B704902CE6575537E1F',
          'hash_128': '5B1AF19DFCEA1B704902CE6575537E1F',
          'hash_320': '02BDEE1E0FF25C4B5469AE27498C9A64',
          'hash_flac': 'E7B1A52A64A92F05E0A1E1C1F9F5C5D4',
          'hash_high': '42BD21F48C43190DB9733F30B429F5C6',
          'filesize_320': 10088691,
          'filesize_flac': 32080370,
          'filesize_high': 33308743,
          'duration': 252186,
          'duration_128': 252186,
        },
        'album_info': {
          'album_name': '乐与怒',
          'cover': 'http://imge.kugou.com/stdmusic/{size}/20240428/x.jpg',
        },
        'authors': [
          {'author_id': 7249, 'author_name': 'BEYOND'},
        ],
        'copyright': {'privilege': 10},
        'trans_param': {
          'union_cover': 'http://imge.kugou.com/stdmusic/{size}/20240428/x.jpg',
        },
      });
      expect(t.title, '我是愤怒');
      expect(t.artistNames, 'BEYOND');
      expect(t.album?.name, '乐与怒');
      expect(t.duration, 252186);
      expect(t.kugou!.albumId, 973001);
      expect(t.kugou!.mixSongId, 32155302);
      expect(t.id, '5B1AF19DFCEA1B704902CE6575537E1F');
      expect(t.kugou!.hashes.keys, containsAll(['320k', 'flac', 'flac24bit']));
    });
  });
}
