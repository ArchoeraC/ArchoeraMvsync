// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili 实际音质回填：播放解析后写内存缓存，不额外发请求。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/apis/bilibili/core/request.dart';
import 'package:archoera_mvsync/services/bilibili/bilibili_api.dart';
import 'package:archoera_mvsync/services/netease/track.dart';

/// 只回放固定 playurl 响应的请求层替身。
class _FakeRequest extends BilibiliRequest {
  _FakeRequest(this.response);

  final Map<String, dynamic> response;

  @override
  Future<Map<String, dynamic>> getJson(
    String path, {
    Map<String, String> params = const {},
    bool signed = false,
    bool passport = false,
  }) async => response;
}

void main() {
  group('Bilibili actual quality backfill', () {
    test('caches the top tier after the playback resolve; null before it', () async {
      final request = _FakeRequest({
        'code': 0,
        'data': {
          'dash': {
            'audio': [
              {
                'id': 30216,
                'baseUrl': 'https://upos-sz.cdn/a.m4s',
                'bandwidth': 64000,
                'codecs': 'mp4a.40.2',
              },
              {
                'id': 30232,
                'baseUrl': 'https://upos-sz.cdn/b.m4s',
                'bandwidth': 132000,
                'codecs': 'mp4a.40.2',
              },
              {
                'id': 30280,
                'baseUrl': 'https://upos-sz.cdn/c.m4s',
                'bandwidth': 192000,
                'codecs': 'mp4a.40.2',
              },
            ],
          },
        },
      });
      final api = BilibiliApi(request: request);
      const track = Track(
        id: 'BV1xx411c7mD:123',
        title: '视频',
        source: 'bilibili',
        bilibili: BilibiliTrackInfo(bvid: 'BV1xx411c7mD', cid: '123'),
      );

      expect(api.cachedQuality('BV1xx411c7mD'), isNull);

      final url = await api.resolvePlayUrl(track, quality: 'hq');
      expect(url, isNotEmpty);
      expect(api.cachedQuality('BV1xx411c7mD'), 'hq');
    });
  });
}
