// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 聚合搜索「各源独立容错 + 失败退避」纯逻辑测试（不联网）。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/netease/netease_api.dart';
import 'package:archoera_mvsync/widgets/search/search_source_state.dart';

SearchResult<String> _ok(List<String> items) =>
    SearchResult(items: items, total: items.length, hasMore: false);

void main() {
  group('fetchSourcesIndependently keeps sources independent', () {
    test('one failing source does not block the others; errors carry source and cause', () async {
      final attempts = await fetchSourcesIndependently<String>(
        const ['netease', 'kugou', 'qqmusic'],
        (source) async {
          if (source == 'qqmusic') throw Exception('QQ 风控 inner=2001');
          return _ok(['a-$source', 'b-$source']);
        },
      );

      expect(attempts, hasLength(3));
      final qq = attempts.singleWhere((a) => a.source == 'qqmusic');
      expect(qq.ok, isFalse);
      expect(qq.error, isA<Exception>());
      expect('${qq.error}', contains('2001'));
      for (final ok in attempts.where((a) => a.source != 'qqmusic')) {
        expect(ok.ok, isTrue);
        expect(ok.result!.items, hasLength(2));
      }
    });

    test('total failure still yields per-item entries instead of throwing', () async {
      final attempts = await fetchSourcesIndependently<String>(const [
        'netease',
        'qqmusic',
      ], (source) async => throw StateError('down'));
      expect(attempts.every((a) => !a.ok && a.source.isNotEmpty), isTrue);
    });

    test('all ok when everything succeeds', () async {
      final attempts = await fetchSourcesIndependently<String>(const [
        'netease',
        'kugou',
      ], (source) async => _ok([source]));
      expect(attempts.every((a) => a.ok), isTrue);
    });
  });

  group('interleaveSources interleaves round-robin', () {
    test('sources rotate by rank, shorter ones continue at the tail', () {
      final out = interleaveSources<String>([
        ['n1', 'n2', 'n3'],
        ['k1', 'k2'],
        ['q1'],
      ]);
      expect(out, ['n1', 'k1', 'q1', 'n2', 'k2', 'n3']);
    });

    test('empty groups and a single source', () {
      expect(interleaveSources<String>([]), isEmpty);
      expect(
        interleaveSources<String>([
          ['a', 'b'],
        ]),
        ['a', 'b'],
      );
      expect(
        interleaveSources<String>([
          [],
          ['x'],
        ]),
        ['x'],
      );
    });
  });

  group('SearchSourceCooldown failure backoff', () {
    final t0 = DateTime(2026, 1, 1, 12, 0, 0);
    final cooldown = SearchSourceCooldown(
      cooldown: const Duration(seconds: 20),
    );

    test('retries are blocked during the cooldown after a failure and allowed once it expires', () {
      cooldown.markFailed('qqmusic', now: t0);
      expect(cooldown.cooling('qqmusic', now: t0), isTrue);
      expect(
        cooldown.cooling('qqmusic', now: t0.add(const Duration(seconds: 5))),
        isTrue,
      );
      expect(
        cooldown.remaining('qqmusic', now: t0),
        const Duration(seconds: 20),
      );
      // 20s 整可重试（>= 冷却）
      expect(
        cooldown.cooling('qqmusic', now: t0.add(const Duration(seconds: 20))),
        isFalse,
      );
    });

    test('retry is possible right after clear; sources without failures are not cooled down', () {
      expect(cooldown.cooling('netease', now: t0), isFalse);
      cooldown.markFailed('qqmusic', now: t0);
      cooldown.clear('qqmusic');
      expect(cooldown.cooling('qqmusic', now: t0), isFalse);
    });
  });
}
