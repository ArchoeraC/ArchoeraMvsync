// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Bilibili 收藏夹解析：文件夹列表 / 文件夹内容（纯函数，固定夹具）。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/apis/bilibili/modules/favorite.dart';

void main() {
  group('Bilibili 收藏夹列表', () {
    test('解析 id / 标题 / 封面 / 数量，跳过无效条目', () {
      final page = parseBilibiliFavoriteFolders({
        'list': [
          {
            'id': 101,
            'title': '默认收藏夹',
            'cover': '//i0.hdslb.com/a.jpg',
            'media_count': 12,
          },
          {
            'id': '102',
            'title': '音乐 &amp; 现场',
            'cover': 'https://i0.hdslb.com/b.jpg',
            'media_count': '3',
          },
          {'id': 0, 'title': 'bad'},
          {'id': 103, 'title': ''},
        ],
        'has_more': false,
      }, page: 1);

      expect(page.items.length, 2);
      expect(page.items.first.id, '101');
      expect(page.items.first.title, '默认收藏夹');
      expect(page.items.first.cover, 'https://i0.hdslb.com/a.jpg');
      expect(page.items.first.count, 12);
      expect(page.items[1].title, '音乐 & 现场');
      expect(page.items[1].count, 3);
      expect(page.nextCursor, isNull);
    });

    test('has_more 缺失时按页大小推断下一页', () {
      final page = parseBilibiliFavoriteFolders(
        {
          'list': [
            {'id': 1, 'title': 'a', 'media_count': 1},
          ],
        },
        page: 1,
        pageSize: 1,
      );
      expect(page.nextCursor, '2');
    });
  });

  group('Bilibili 收藏夹内容', () {
    test('只收正常视频，映射 bvid / 作者 / 时长 / cid', () {
      final page = parseBilibiliFavoriteVideos({
        'medias': [
          {
            'type': 2,
            'attr': 0,
            'bvid': 'BV1Cjxy68EKv',
            'cid': 123,
            'title': '【原创】<em>歌</em>',
            'duration': 240,
            'cover': '//i0.hdslb.com/c.jpg',
            'upper': {'name': 'UP 主'},
          },
          {'type': 2, 'attr': 9, 'bvid': 'BV1Cjxy68EKv', 'title': '已失效视频'},
          {'type': 1, 'attr': 0, 'bvid': 'BV1Cjxy68EKv', 'title': '音轨'},
          {'type': 2, 'attr': 0, 'bvid': 'bad', 'title': '坏 BV'},
        ],
        'has_more': true,
      }, page: 2);

      expect(page.items.length, 1);
      final item = page.items.single;
      expect(item.bvid, 'BV1Cjxy68EKv');
      expect(item.title, '【原创】歌');
      expect(item.author, 'UP 主');
      expect(item.durationMs, 240000);
      expect(item.cover, 'https://i0.hdslb.com/c.jpg');
      expect(item.cid, '123');
      expect(page.nextCursor, '3');
    });

    test('缺少 bvid 但有 bv_id 时仍可解析；无 cid 保持 null', () {
      final page = parseBilibiliFavoriteVideos({
        'medias': [
          {
            'type': 2,
            'attr': 0,
            'bv_id': 'BV1Cjxy68EKv',
            'title': 'x',
            'duration': '03:20',
          },
        ],
        'has_more': false,
      }, page: 1);
      expect(page.items.single.cid, isNull);
      expect(page.items.single.durationMs, 200000);
      expect(page.nextCursor, isNull);
    });
  });
}
