// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 聚合搜索匹配度排序单测。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/utils/search_relevance.dart';

void main() {
  test('exact title > prefix > contains > unrelated', () {
    final exact = searchRelevanceScore('晴天', '晴天', '周杰伦');
    final prefix = searchRelevanceScore('晴天', '晴天娃娃', '');
    final contains = searchRelevanceScore('晴天', '我的晴天', '');
    final unrelated = searchRelevanceScore('晴天', '阴天', '');
    expect(exact, greaterThan(prefix));
    expect(prefix, greaterThan(contains));
    expect(contains, greaterThan(unrelated));
  });

  test('an artist hit raises relevance', () {
    final withArtist = searchRelevanceScore('周杰伦 晴天', '晴天', '周杰伦');
    final otherArtist = searchRelevanceScore('周杰伦 晴天', '晴天', '蔡依林');
    expect(withArtist, greaterThan(otherArtist));
  });

  test('original first: versions/covers are downranked (live / instrumental / cover)', () {
    final original = searchRelevanceScore('晴天', '晴天', '周杰伦');
    final live = searchRelevanceScore('晴天', '晴天 (Live)', '周杰伦');
    final cover = searchRelevanceScore('晴天', '晴天 (翻唱)', '张三');
    final inst = searchRelevanceScore('晴天', '晴天 (伴奏)', '周杰伦');
    expect(original, greaterThan(live));
    expect(original, greaterThan(cover));
    expect(original, greaterThan(inst));
  });

  test('empty query -> 0', () {
    expect(searchRelevanceScore('', '晴天', '周杰伦'), 0);
    expect(searchRelevanceScore('   ', '晴天', '周杰伦'), 0);
  });

  test('sortByRelevance: reorders across sources by match score', () {
    // 模拟三平台结果：同曲不同来源，另有一条弱相关。
    final items = [
      ('kugou', '晴天', '周杰伦'),
      ('netease', '晴天', '周杰伦'),
      ('kugou', '阴天', '莫文蔚'),
      ('qqmusic', '晴天 (Live)', '周杰伦'),
    ];
    final sorted = sortByRelevance(
      '周杰伦 晴天',
      items,
      (e) => searchRelevanceScore('周杰伦 晴天', e.$2, e.$3),
    );
    // 前两位应是标题全等的「晴天」，弱相关的「阴天」垫底。
    expect(sorted.first.$2, '晴天');
    expect(sorted.last.$2, '阴天');
  });

  test('sortByRelevance: ties keep the original order (stable)', () {
    final items = ['b', 'a', 'c'];
    final sorted = sortByRelevance<String>('q', items, (_) => 1);
    expect(sorted, items);
  });

  test('title query: a longer artist name does not downrank the original (regression)', () {
    // 三拜红尘凉：原唱尹昔眠（3 字）vs 翻唱黄龄/酒禾（2 字），歌名全等时
    // 三者相关度应一致，不得让短歌手名压过原唱。
    final original = searchRelevanceScore('三拜红尘凉', '三拜红尘凉', '尹昔眠');
    final cover = searchRelevanceScore('三拜红尘凉', '三拜红尘凉', '黄龄');
    expect(original, equals(cover));
  });

  test('title query: ties keep the native rank of each source (the original stays first when it leads every source)', () {
    final items = [
      ('netease', '三拜红尘凉', '尹昔眠'),
      ('netease', '三拜红尘凉', '黄龄'),
      ('kugou', '三拜红尘凉', '尹昔眠'),
      ('qqmusic', '三拜红尘凉', '酒禾'),
    ];
    final sorted = sortByRelevance(
      '三拜红尘凉',
      items,
      (e) => searchRelevanceScore('三拜红尘凉', e.$2, e.$3),
    );
    expect(sorted.first.$3, '尹昔眠');
  });
}
