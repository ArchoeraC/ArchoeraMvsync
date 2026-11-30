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
  group('Bilibili 搜索：结果过滤', () {
    test('重复 bvid 去重（保留首次出现）', () async {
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

    test('type 存在且不是 video 的混排结果被过滤', () async {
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

    test('非 BV 号（av 号 / 空串）被过滤', () async {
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

    test('空关键词直接返回空页，不发请求', () async {
      final request = _FakeRequest();

      final result = await bilibiliSearchVideos(request, '   ');

      expect(result.items, isEmpty);
      expect(result.total, 0);
      expect(result.hasMore, isFalse);
      expect(request.gets, isEmpty);
    });
  });

  group('Bilibili 搜索：标题清洗', () {
    test('只剥 <em> 高亮标签，解码实体，保留合法 <3', () async {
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

    test('大写的 <EM> 与带属性的开标签都被剥掉', () async {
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

    test('空白规范化：换行 / 连续空格 / &nbsp; 归一为单空格', () async {
      final request = _FakeRequest(
        response: _page([
          _row(bvid: 'BV1xx411c7mD', title: '  晴天\n\t&nbsp; 之后  '),
        ]),
      );

      final result = await bilibiliSearchVideos(request, '晴天');

      expect(result.items.single.title, '晴天 之后');
    });
  });

  group('Bilibili 搜索：请求参数', () {
    test('默认请求：视频搜索 + 分页，不含可选筛选参数', () async {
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

    test('order / tids / duration 非空时写入参数', () async {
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

    test('空白 order 视为未传', () async {
      final request = _FakeRequest(response: _page(const []));

      await bilibiliSearchVideos(request, '晴天', order: '   ');

      expect(request.gets.single.params.containsKey('order'), isFalse);
      expect(request.gets.single.params.containsKey('tids'), isFalse);
      expect(request.gets.single.params.containsKey('duration'), isFalse);
    });
  });

  group('Bilibili 搜索：分页与总数', () {
    test('page / numResults / numPages 解析，hasMore = current < pages', () async {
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

    test('最后一页没有更多；结果为空时也没有更多', () async {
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

    test('缺少分页字段时回退到请求参数与条目数', () async {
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
