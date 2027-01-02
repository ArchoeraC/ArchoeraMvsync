// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili 视频详情：分P解析与 `/x/player/pagelist` 兜底（本地夹具）。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/apis/bilibili/core/request.dart';
import 'package:archoera_mvsync/apis/bilibili/modules/view.dart';

/// 不发网络请求的请求层替身：按路径返回固定响应，并记录调用参数。
class _FakeRequest extends BilibiliRequest {
  _FakeRequest(this.responses, {this.throwPaths = const {}});

  final Map<String, Map<String, dynamic>> responses;
  final Set<String> throwPaths;
  final List<({String path, Map<String, String> params, bool signed})> gets =
      [];

  @override
  Future<Map<String, dynamic>> getJson(
    String path, {
    Map<String, String> params = const {},
    bool signed = false,
    bool passport = false,
  }) async {
    gets.add((path: path, params: params, signed: signed));
    if (throwPaths.contains(path)) {
      throw const BilibiliApiException(
        'fixture network failure',
        kind: BilibiliErrorKind.network,
      );
    }
    final payload = responses[path];
    if (payload == null) {
      throw const BilibiliApiException(
        'fixture response is missing',
        kind: BilibiliErrorKind.invalidResponse,
      );
    }
    return payload;
  }
}

const _bvid = 'BV1xx411c7mD';

/// `/x/web-interface/view` 固定响应；[pages] 为 null 时省略该字段。
Map<String, dynamic> _viewData({List<Map<String, dynamic>>? pages}) => {
  'code': 0,
  'data': {
    'aid': 170001,
    'bvid': _bvid,
    'title': '测试视频',
    'owner': {'name': 'UP主'},
    'pic': '//i0.hdslb.com/cover.jpg',
    'duration': 300,
    'cid': 111,
    'pages': ?pages,
  },
};

void main() {
  group('Bilibili video detail: parts', () {
    test('pages present: parsed directly without a pagelist request', () async {
      final request = _FakeRequest({
        '/x/web-interface/view': _viewData(
          pages: [
            {'cid': 111, 'page': 1, 'part': 'P1 开场', 'duration': 65},
            {'cid': 222, 'page': 2, 'part': '', 'duration': 120},
          ],
        ),
      });

      final detail = await bilibiliVideoDetail(request, _bvid);

      expect(request.gets.map((e) => e.path), ['/x/web-interface/view']);
      expect(detail.bvid, _bvid);
      expect(detail.parts.length, 2);
      expect(detail.parts.first.cid, 111);
      expect(detail.parts.first.page, 1);
      expect(detail.parts.first.title, 'P1 开场');
      expect(detail.parts.first.durationMs, 65000);
      expect(detail.parts.last.title, 'P2');
      expect(detail.parts.last.durationMs, 120000);
    });

    test('pages missing: requests /x/player/pagelist and parses multiple parts', () async {
      final request = _FakeRequest({
        '/x/web-interface/view': _viewData(),
        '/x/player/pagelist': const {
          'code': 0,
          'data': [
            {'cid': 111, 'page': 1, 'part': 'P1 第一段', 'duration': 20},
            {'cid': 222, 'page': 2, 'part': 'P2 第二段', 'duration': 95},
          ],
        },
      });

      final detail = await bilibiliVideoDetail(request, _bvid);

      expect(request.gets.length, 2);
      expect(request.gets.last.path, '/x/player/pagelist');
      expect(request.gets.last.params, {'bvid': _bvid});
      expect(request.gets.last.signed, isFalse);
      expect(detail.parts.map((p) => p.cid), [111, 222]);
      expect(detail.parts.map((p) => p.page), [1, 2]);
      expect(detail.parts.map((p) => p.title), ['P1 第一段', 'P2 第二段']);
      expect(detail.parts.map((p) => p.durationMs), [20000, 95000]);
    });

    test('empty pagelist: falls back to the single top-level cid segment without throwing', () async {
      final request = _FakeRequest({
        '/x/web-interface/view': _viewData(),
        '/x/player/pagelist': const {'code': 0, 'data': <Object?>[]},
      });

      final detail = await bilibiliVideoDetail(request, _bvid);

      expect(request.gets.map((e) => e.path), [
        '/x/web-interface/view',
        '/x/player/pagelist',
      ]);
      final part = detail.parts.single;
      expect(part.cid, 111);
      expect(part.page, 1);
      expect(part.title, '测试视频');
      expect(part.durationMs, 300000);
    });

    test('pagelist throws: swallowed and falls back to the single top-level cid segment', () async {
      final request = _FakeRequest(
        {'/x/web-interface/view': _viewData()},
        throwPaths: {'/x/player/pagelist'},
      );

      final detail = await bilibiliVideoDetail(request, _bvid);

      expect(request.gets.length, 2);
      expect(detail.parts.single.cid, 111);
      expect(detail.parts.single.title, '测试视频');
    });

    test('a pagelist failure without a top-level cid still throws unsupported instead of returning an empty part list', () async {
      final request = _FakeRequest(
        {
          '/x/web-interface/view': const {
            'code': 0,
            'data': {'bvid': _bvid, 'title': '测试视频', 'duration': 300},
          },
        },
        throwPaths: {'/x/player/pagelist'},
      );

      await expectLater(
        bilibiliVideoDetail(request, _bvid),
        throwsA(
          isA<BilibiliApiException>().having(
            (e) => e.kind,
            'kind',
            BilibiliErrorKind.unavailable,
          ),
        ),
      );
    });
  });
}
