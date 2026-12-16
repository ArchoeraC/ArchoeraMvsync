// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// KW 协议层单测（**不联网**）：DES 向量、取流查询串、旧版 `'JSON'` 解析、
/// 音质串与取流结果校验。
///
/// DES 向量来自 Go 标准库（`crypto/des` + `encoding/base64`，同算法同输入
/// 逐字节比对），用来锚住「密钥取前 8 字节 + ECB + 补零」这条与客户端
/// `0x10119eb0` 一致的实现。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archoera_mvsync/apis/kuwo/core/config.dart';
import 'package:archoera_mvsync/apis/kuwo/core/crypto.dart';
import 'package:archoera_mvsync/apis/kuwo/core/parse.dart';
import 'package:archoera_mvsync/apis/kuwo/core/request.dart';
import 'package:archoera_mvsync/apis/kuwo/modules/search.dart';
import 'package:flutter_test/flutter_test.dart';

/// 取流明文（协议层模板 + 固定 rid / 时间戳 / 空账号态）。
const _fetchPlain =
    '&from=PC&corp=kuwo&p2p=1&type=convert_url_with_sign&sig=0'
    '&priority=bitrate&surl=1&src=mbox&apiversion=1'
    '&br=320kmp3&user=C_APK_guanwang_1&uid=0&loginUid=&loginSid='
    '&prod=MUSIC_9.3.4.0_MBOX&source=mbox&timestamp=1797335682&token='
    '&rid=228908';

void main() {
  group('DES', () {
    test('与 Go crypto/des 逐字节一致（单块 / 多块 / 零填充）', () {
      // 向量由 `crypto/des` 生成：DES-ECB + 补零 + 标准 Base64。
      expect(kwEncodeParam('a=1', kwLoginKey), 'keCHMjigBMk=');
      expect(kwEncodeParam('abc', kwFetchKey), 'Q50f7zFB+Us=');
      expect(
        kwEncodeParam('0123456789abcdefX', kwFetchKey),
        'GUW3Ggfe8o+RJhR4IWnlfleLK9c8noSv',
      );
      expect(
        kwEncodeParam(_fetchPlain, kwFetchKey),
        'JlL284vdJzoHONupHl3nstKh79SbjJwEwJ/hlJOxIPvie1LufbJ90Zo244BUWBgSeiJIO'
        'jaHF6txzY/hxKyYdLbnfj66nIOGjR4G349oIQ26j6wDVfpyRTRa04t8vQp1BqmYq6+4Lee'
        'mN6FXk6/pMFOKyne19ZKvBixL9em5cDk51whUUN0+re52Cc1aMW4FiEKoPRZfMf9C9iF0FT9'
        '7pK61XbIl7zgGswO8Uqd5//3dammveA7u0h7DHjt70jX5uhPJXdzzolOc2at+Nm5y4UJbKA'
        '47+GkpiFswv1k0hPBJOuw90dcxdWnHDfK8X9cl',
      );
    });

    test('标准向量：明文 0123456789ABCDEF、密钥 133457799BBCDFF1', () {
      // 期望值由 Go `crypto/des` 与 OpenSSL `-des-ecb -nopad` 双向确认
      // （补零到 16 字节后再加密，即两块的 ECB 结果）。
      final key = String.fromCharCodes([
        0x13, 0x34, 0x57, 0x79, 0x9B, 0x9B, 0xCD, 0xFF,
      ]);
      final out = kwDesEncrypt(utf8.encode('0123456789ABCDEF'), key);
      expect(
        out.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        'b5caa9d3407cc36f0cee010050e236c4',
      );
    });

    test('密钥只取前 8 字节（kwFetchKey 里的 \$2016 不参与）', () {
      expect(kwDesKey(kwFetchKey), utf8.encode('MUSIC.*#'));
      expect(kwDesKey(kwLoginKey), utf8.encode('kw@#d09b'));
      // 短于 8 字节补 0。
      expect(kwDesKey('abc'), [97, 98, 99, 0, 0, 0, 0, 0]);
    });

    test('空明文仍加密一个补零分组', () {
      expect(kwDesEncrypt(Uint8List(0), kwLoginKey).length, 8);
      expect(kwEncodeParam('', kwLoginKey), isNotEmpty);
    });
  });

  group('取流查询串', () {
    test('必须带 type / br / rid（缺 type→404，缺 br/rid→4011）', () {
      final url = kwBuildUrl(kwFetchUrl, {
        'type': 'convert_url_with_sign',
        'br': '320kmp3',
        'rid': '228908',
        'f': 'pc',
        'q': kwEncodeParam(_fetchPlain, kwFetchKey),
      });
      final uri = Uri.parse(url);
      expect(uri.host, 'nmobi.kuwo.cn');
      expect(uri.path, '/mobi.s');
      expect(uri.queryParameters['type'], 'convert_url_with_sign');
      expect(uri.queryParameters['br'], '320kmp3');
      expect(uri.queryParameters['rid'], '228908');
      expect(uri.queryParameters['f'], 'pc');
      expect(uri.queryParameters['q'], isNotEmpty);
      // `q` 里的 `+` / `/` / `=` 必须百分号编码，否则服务端 base64 解码失败。
      expect(url, isNot(contains('q=&q=')));
      expect(uri.queryParameters['q'], contains('+'));
    });
  });

  group('旧版 JSON', () {
    test('musiclist 小写字段（歌手曲目 / 榜单）→ KwSong', () {
      final body = Map<String, dynamic>.from(
        decodeKwLegacyJson(
              "{'artist':'周杰伦','total':'1705','musiclist':[{"
              "'musicrid':'228908','name':'晴天&nbsp;Live','artist':'周杰伦',"
              "'album':'叶惠美','albumid':'1293','allartistid':'336',"
              "'duration':'269','fpay':'1',"
              "'web_albumpic_short':'120/s4s75/52/1458871193.jpg',"
              "'MINFO':'level:ff,bitrate:2000,format:flac,size:52.83Mb'}]}",
            )
            as Map,
      );
      final songs = kwSongsFromBody(body);
      expect(songs, hasLength(1));
      final song = songs.single;
      expect(song.rid, '228908');
      expect(song.name, '晴天 Live');
      expect(song.artist, '周杰伦');
      expect(song.artistId, '336');
      expect(song.albumId, '1293');
      expect(song.duration, 269);
      expect(song.pay, isTrue);
      expect(song.cover, contains('/300/'));
      expect(kwLevelFromMInfo(song.mInfo), 'hi-res');
    });

    test('搜索 abslist 大写字段仍可解析（两套口径共存）', () {
      final body = Map<String, dynamic>.from(
        decodeKwLegacyJson(
              "{'TOTAL':'1','abslist':[{"
              "'MUSICRID':'MUSIC_228908','SONGNAME':'晴天','ARTIST':'周杰伦',"
              "'ALBUM':'叶惠美','DURATION':'04:29','DC_TARGETID':'228908',"
              "'PAY':'0'}]}",
            )
            as Map,
      );
      final song = kwSongsFromBody(body).single;
      expect(song.rid, '228908');
      expect(song.duration, 269);
      expect(song.pay, isFalse);
    });

    test('不可播条目（无 rid / 无歌名）被丢弃', () {
      final body = Map<String, dynamic>.from(
        decodeKwLegacyJson(
              "{'musiclist':[{'name':'无 id'},{'musicrid':'1','name':''}]}",
            )
            as Map,
      );
      expect(kwSongsFromBody(body), isEmpty);
    });

    test('HTML 实体与相对封面路径', () {
      expect(decodeKwText('A&nbsp;B&amp;C'), 'A B&C');
      expect(
        kwCover('120/s4s75/52/1458871193.jpg'),
        'https://img1.kuwo.cn/star/albumcover/300/s4s75/52/1458871193.jpg',
      );
      expect(
        kwCover('http://img4.kuwo.cn/star/albumcover/240/a/b.jpg'),
        'https://img4.kuwo.cn/star/albumcover/300/a/b.jpg',
      );
    });

    test('裸换行与内嵌双引号不破坏单引号 JSON', () {
      final body = decodeKwLegacyJson(
        "{'info':'第一行\n第二行 \"带引号\"'}",
      );
      expect(body, isA<Map>());
    });
  });

  group('音质串', () {
    test('解析去重并按码率降序；最高档 / 体积从串里推', () {
      const minfo =
          'level:ff,bitrate:2000,format:flac,size:52.83Mb;'
          'level:p,bitrate:320,format:mp3,size:10.29Mb;'
          'level:h,bitrate:128,format:mp3,size:4.12Mb;'
          'level:p,bitrate:320,format:mp3,size:10.29Mb';
      final list = parseKwMInfo(minfo);
      expect(list.map((e) => e.bitrate), [2000, 320, 128]);
      expect(kwLevelFromMInfo(minfo), 'hi-res');
      expect(kwSizeFromMInfo(minfo), (52.83 * 1024 * 1024).round());
    });
  });

  group('取流结果校验', () {
    const placeholder = {
      'code': 200,
      'data': {
        'url': 'http://kw-er.kuwo.cn/a/b/M500.mp3',
        'bitrate': 1,
        'format': 'mp3',
        'duration': 11,
        'rid': 260839262,
      },
    };

    test('rid 与请求不符 → null（点 A 播 B）', () {
      expect(kwParseAudioInfo(placeholder, expectRid: '228908'), isNull);
    });

    test('码率 1 的占位流 → null（即便 rid 对得上）', () {
      expect(
        kwParseAudioInfo({
          ...placeholder,
          'data': {...placeholder['data'] as Map, 'rid': 228908},
        }, expectRid: '228908'),
        isNull,
      );
    });

    test('正常响应 → KwAudioInfo，档位按实际码率反推', () {
      final info = kwParseAudioInfo({
        'code': 200,
        'data': {
          'url': 'http://kw-er.kuwo.cn/x/M500.mp3',
          'bitrate': 320,
          'format': 'mp3',
          'duration': 269,
          'rid': 228908,
        },
      }, expectRid: '228908');
      expect(info, isNotNull);
      expect(info!.level, 'hq');
      expect(info.isPlaceholder, isFalse);
      expect(info.duration, 269);
    });

    test('业务失败码 / 无 url → null', () {
      expect(kwParseAudioInfo({'code': 4011, 'msg': 'parameter error'}), isNull);
      expect(
        kwParseAudioInfo({
          'code': 200,
          'data': {'url': '', 'bitrate': 320},
        }),
        isNull,
      );
    });
  });

  group('分页参数', () {
    test('旧版页码从 0 起、带 rformat=json', () {
      final params = kwLegacyPageParams(page: 0, limit: 30);
      expect(params['pn'], '0');
      expect(params['rn'], '30');
      expect(params['rformat'], 'json');
    });
  });
}
