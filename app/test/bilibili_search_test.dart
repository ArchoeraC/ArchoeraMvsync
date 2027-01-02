// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili 视频搜索：结果过滤 / 标题清洗 / 请求参数 / 分页（固定夹具）。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/apis/bilibili/core/request.dart';
import 'package:archoera_mvsync/apis/bilibili/modules/search.dart';

/// 不发网络请求的请求层替身：记录查询参数并返回固定响应。
class _FakeRequest extends BilibiliRequest {
  _FakeRequest({
    this.response = const {
      'code': 0,
      'data': <String, dynamic>{'result': <dynamic>[]},
    },
  });

  Map<String, dynamic> response;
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
    return response;
  }
}

/// 一条搜索原始行；[type] 为 null 时省略该字段（老接口可能不带）。
Map<String, dynamic> _row({
  required String bvid,
  String title = '标题',
  String author = 'UP主',
  String? type = 'video',
  String duration = '03:20',
  String pic = '//i0.hdslb.com/cover.jpg',
}) => {
  'type': ?type,
  'bvid': bvid,
  'title': title,
  'author': author,
  'duration': duration,
  'pic': pic,
};

Map<String, dynamic> _page(
  List<Map<String, dynamic>> rows, {
  int page = 1,
  int numResults = 42,
  int numPages = 3,
}) => {
  'code': 0,
  'data': {
    'result': rows,
    'page': page,
    'numResults': numResults,
    'numPages': numPages,
  },
};

void main() {
  group('Bilibili search: result filtering', () {
    test('duplicate bvid deduplicated (first occurrence kept)', () async {
      final request = _FakeRequest(
        response: _page([
          _row(bvid: 'BV1xx411c7mD', title: '首次'),
          _row(bvid: 'BV1xx411c7mD', title: '重复'),
          _row(bvid: 'BV1yy411c7mD', title: '另一条'),
        ]),
      );

      final result = await bilibiliSearchVideos(request, '晴天');

      expect(result.items.length, 2);
      expect(result.items.first.bvid, 'BV1xx411c7mD');
      expect(result.items.first.title, '首次');
      expect(result.items.last.bvid, 'BV1yy411c7mD');
    });

    test('mixed results with a type other than video are filtered', () async {
      final request = _FakeRequest(
        response: _page([
          _row(bvid: 'BV1xx411c7mD'),
          _row(bvid: 'BV1yy411c7mD', type: 'article'),
          _row(bvid: 'BV1zz411c7mD', type: 'bili_user'),
          _row(bvid: 'BV1ww411c7mD', type: null),
        ]),
      );

      final result = await bilibiliSearchVideos(request, '晴天');

      expect(result.items.map((e) => e.bvid), ['BV1xx411c7mD', 'BV1ww411c7mD']);
    });

    test('non-BV ids (av ids / empty strings) are filtered', () async {
      final request = _FakeRequest(
        response: _page([
          _row(bvid: 'av123456'),
          _row(bvid: ''),
          _row(bvid: 'BV1xx411c7mD'),
        ]),
      );

      final result = await bilibiliSearchVideos(request, '晴天');

      expect(result.items.single.bvid, 'BV1xx411c7mD');
    });

    test('an empty keyword returns an empty page without a request', () async {
      final request = _FakeRequest();

      final result = await bilibiliSearchVideos(request, '   ');

      expect(result.items, isEmpty);
      expect(result.total, 0);
      expect(result.hasMore, isFalse);
      expect(request.gets, isEmpty);
    });
  });

  group('Bilibili search: title cleanup', () {
    test('strips only <em> highlight tags, decodes entities and keeps a legit <3', () async {
      final request = _FakeRequest(
        response: _page([
          _row(
            bvid: 'BV1xx411c7mD',
            title: '<em class="keyword">晴天</em> &amp; <3',
          ),
        ]),
      );

      final result = await bilibiliSearchVideos(request, '晴天');

      final title = result.items.single.title;
      expect(title, '晴天 & <3');
      expect(title.contains('<em'), isFalse);
      expect(title.contains('</em>'), isFalse);
    });

    test('uppercase <EM> and opening tags with attributes are stripped too', () async {
      final request = _FakeRequest(
        response: _page([
          _row(
            bvid: 'BV1xx411c7mD',
            title: '<EM data-x="1">夜曲</EM>',
            author: 'A&amp;B',
          ),
        ]),
      );

      final result = await bilibiliSearchVideos(request, '夜曲');

      expect(result.items.single.title, '夜曲');
      expect(result.items.single.author, 'A&B');
    });

    test('whitespace normalization: newlines / repeated spaces / &nbsp; collapse to one space', () async {
      final request = _FakeRequest(
        response: _page([
          _row(bvid: 'BV1xx411c7mD', title: '  晴天\n\t&nbsp; 之后  '),
        ]),
      );

      final result = await bilibiliSearchVideos(request, '晴天');

      expect(result.items.single.title, '晴天 之后');
    });
  });

  group('Bilibili search: request params', () {
    test('default request: video search + paging without the optional filters', () async {
      final request = _FakeRequest(response: _page(const []));

      await bilibiliSearchVideos(request, ' 晴天 ', page: 2, pageSize: 10);

      final call = request.gets.single;
      expect(call.path, '/x/web-interface/wbi/search/type');
      expect(call.signed, isTrue);
      expect(call.params, {
        'search_type': 'video',
        'keyword': '晴天',
        'page': '2',
        'page_size': '10',
      });
    });

    test('order / tids / duration are written when non-empty', () async {
      final request = _FakeRequest(response: _page(const []));

      await bilibiliSearchVideos(
        request,
        '晴天',
        order: 'pubdate',
        tids: 3,
        duration: 2,
      );

      final params = request.gets.single.params;
      expect(params['order'], 'pubdate');
      expect(params['tids'], '3');
      expect(params['duration'], '2');
      expect(params['search_type'], 'video');
    });

    test('a blank order is treated as absent', () async {
      final request = _FakeRequest(response: _page(const []));

      await bilibiliSearchVideos(request, '晴天', order: '   ');

      expect(request.gets.single.params.containsKey('order'), isFalse);
      expect(request.gets.single.params.containsKey('tids'), isFalse);
      expect(request.gets.single.params.containsKey('duration'), isFalse);
    });
  });

  group('Bilibili search: paging and totals', () {
    test('parses page / numResults / numPages with hasMore = current < pages', () async {
      final request = _FakeRequest(
        response: _page(
          [_row(bvid: 'BV1xx411c7mD')],
          page: 2,
          numResults: 42,
          numPages: 3,
        ),
      );

      final result = await bilibiliSearchVideos(request, '晴天', page: 2);

      expect(result.page, 2);
      expect(result.total, 42);
      expect(result.hasMore, isTrue);
    });

    test('no more on the last page; no more when the results are empty', () async {
      final lastPage = _FakeRequest(
        response: _page(
          [_row(bvid: 'BV1xx411c7mD')],
          page: 3,
          numResults: 42,
          numPages: 3,
        ),
      );
      final empty = _FakeRequest(
        response: _page(const [], page: 1, numPages: 3),
      );

      final last = await bilibiliSearchVideos(lastPage, '晴天', page: 3);
      final none = await bilibiliSearchVideos(empty, '晴天');

      expect(last.hasMore, isFalse);
      expect(none.items, isEmpty);
      expect(none.hasMore, isFalse);
    });

    test('falls back to the request params and item count when paging fields are missing', () async {
      final request = _FakeRequest(
        response: {
          'code': 0,
          'data': {
            'result': [_row(bvid: 'BV1xx411c7mD')],
          },
        },
      );

      final result = await bilibiliSearchVideos(request, '晴天', page: 4);

      expect(result.page, 4);
      expect(result.total, 1);
      expect(result.hasMore, isFalse);
    });
  });
}
