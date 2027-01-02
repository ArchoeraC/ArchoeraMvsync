// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 请求层回归：把「搜索异常 / 收藏获取失败」根因（请求头缺失、地址不正确、
/// 响应清洗缺失）钉成确定性单测，避免再次回归。
library;

import 'dart:io';

import 'package:archoera_mvsync/apis/netease/core/config.dart';
import 'package:archoera_mvsync/apis/netease/core/crypto.dart';
import 'package:archoera_mvsync/apis/netease/core/device.dart';
import 'package:archoera_mvsync/apis/netease/core/request.dart';
import 'package:archoera_mvsync/apis/netease/modules/index.dart';
import 'package:archoera_mvsync/apis/qqmusic/core/credential.dart';
import 'package:archoera_mvsync/apis/qqmusic/core/request.dart';
import 'package:archoera_mvsync/services/kugou/kugou_request.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('NT form-urlencode keeps empty values', () {
    test('empty values are not collapsed into bare keys (anti-crawl endpoints key off k= and a missing = returns 400)', () {
      final encoded = nmFormUrlEncode({
        'appVersion': '9.1.65',
        'currentKeyVersion': '',
        't1': '',
        't2': '',
        'uid': '',
        'os': 'android',
      });
      expect(encoded, contains('currentKeyVersion='));
      expect(encoded, contains('t1='));
      expect(encoded, contains('t2='));
      expect(encoded, contains('uid='));
      // 不能出现裸键（无 =）
      expect(encoded.split('&').every((p) => p.contains('=')), isTrue);
    });

    test('special characters are encoded correctly', () {
      expect(nmFormUrlEncode({'k': 'a+b/c='}), 'k=a%2Bb%2Fc%3D');
    });
  });

  test('NT deviceId is 52 uppercase hex chars (matches the server device id)', () {
    final id = nmGetDeviceId();
    expect(id.length, 52);
    expect(RegExp(r'^[0-9A-F]{52}$').hasMatch(id), isTrue);
  });

  test('the NT client OS flag follows the host platform (the config table overrides the real platform)', () {
    expect(nmHostOsKey, anyOf('linux', 'osx', 'pc'));
    expect(nmOsMap[nmHostOsKey], isNotNull);
    expect(nmHostOsVersion, isNotEmpty);
    final prefix = Platform.isMacOS
        ? 'Darwin '
        : Platform.isLinux
        ? 'Linux '
        : Platform.isWindows
        ? 'Windows_NT '
        : '';
    if (prefix.isNotEmpty) expect(nmHostOsVersion, startsWith(prefix));
  });

  test('NT song_url uses xeapi (eapi returns -460 while probing NMTID and needs repeated clicks)', () async {
    String? uri;
    NeteaseRequestOptions? options;
    await modules['song_url']!({'id': '1330348068', 'level': 'exhigh'}, (
      u,
      data,
      o,
    ) async {
      uri = u;
      options = o;
      return NeteaseResponse(
        status: 200,
        body: const {'code': 200, 'data': <dynamic>[]},
        cookie: const [],
      );
    });
    expect(uri, '/api/song/enhance/player/url/v1');
    expect(
      options!.crypto,
      'xeapi',
      reason: 'song_url must use the client anti-crawl channel to avoid eapi -460 risk control',
    );
  });

  group('KG response cleanup', () {
    test('strips the KG_TAG wrapper comment before JSON parsing', () {
      const raw =
          '<!--KG_TAG_RES_START-->{"status":1,"data":{}}<!--KG_TAG_RES_END-->';
      expect(kgCleanResponse(raw), '{"status":1,"data":{}}');
      // 无包裹时原样返回（trim 后）
      expect(kgCleanResponse('  {"a":1}  '), '{"a":1}');
    });
  });

  group('QQ login type and credential mapping', () {
    test('qmLoginType prefers the cookie, then the musickey prefix', () {
      qmMergeQQMusicCookies({
        'tmeLoginType': '1',
        'qm_keyst': 'W_Xabc',
        'qqmusic_key': 'W_Xabc',
      });
      expect(qmLoginType(), 1);

      qmMergeQQMusicCookies({
        'tmeLoginType': '',
        'qm_keyst': 'W_Xabc',
        'qqmusic_key': 'W_Xabc',
      });
      expect(qmLoginType(), 1);

      qmMergeQQMusicCookies({
        'tmeLoginType': '',
        'qm_keyst': 'plainkey',
        'qqmusic_key': 'plainkey',
      });
      expect(qmLoginType(), 2);
    });

    test('WeChat login (loginType=1) maps to the wx* fields', () {
      final session = qmCredentialToSession({
        'musickey': 'W_Xkey',
        'str_musicid': 'o12345',
        'openid': 'openid-1',
        'refresh_token': 'rt-1',
        'unionid': 'union-1',
        'loginType': 1,
      });
      expect(session['uin'], '12345');
      expect(session['wxuin'], '12345');
      expect(session['wxopenid'], 'openid-1');
      expect(session['wxrefresh_token'], 'rt-1');
      expect(session.containsKey('psrf_qqopenid'), isFalse);
      expect(session['tmeLoginType'], '1');
    });

    test('QQ login (loginType=2) maps to the psrf_qq* fields', () {
      final session = qmCredentialToSession({
        'musickey': 'key',
        'str_musicid': '67890',
        'openid': 'openid-2',
        'refresh_token': 'rt-2',
        'loginType': 2,
      });
      expect(session['uin'], '67890');
      expect(session['psrf_qqopenid'], 'openid-2');
      expect(session['psrf_qqrefresh_token'], 'rt-2');
      expect(session.containsKey('wxuin'), isFalse);
      expect(session['tmeLoginType'], '2');
    });
  });
}
