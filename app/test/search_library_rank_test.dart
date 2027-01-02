// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/scanner/library_search_rank.dart';
import 'package:archoera_mvsync/services/search/search_models.dart';

/// 本地索引排行接入的**纯策略单测**（无 FFI / 无 DB）。
///
/// 覆盖：总开关关闭 / 空查询一律回退 `LIKE`；命中 → 有序 id；
/// 失败（null）→ 回退；真实空结果（[]）→ 不回退。
void main() {
  group('shouldUseSearchIndex (disabled / empty query falls back to LIKE)', () {
    test('master switch off: even non-empty queries go through LIKE', () {
      expect(shouldUseSearchIndex('周杰伦', false), isFalse);
    });

    test('master switch on: only non-empty queries use the index', () {
      expect(shouldUseSearchIndex('周杰伦', true), isTrue);
    });

    test('empty / whitespace-only query: goes through LIKE (same as the original list)', () {
      expect(shouldUseSearchIndex('', true), isFalse);
      expect(shouldUseSearchIndex('   ', true), isFalse);
    });
  });

  group('resolveRankedSearch (hit -> ordered ids; failure -> null fallback)', () {
    test('keeps the hit order', () async {
      final ids = await resolveRankedSearch(
        'q',
        (q, {int limit = kSearchIndexRankLimit}) async => const [
          LocalSearchHit(trackId: 't9', score: -9),
          LocalSearchHit(trackId: 't1', score: -3),
          LocalSearchHit(trackId: 't5', score: -1),
        ],
      );
      expect(ids, ['t9', 't1', 't5']);
    });

    test('search returns null (disabled / not ready / failed) -> null falls back to LIKE', () async {
      final ids = await resolveRankedSearch(
        'q',
        (q, {int limit = kSearchIndexRankLimit}) async => null,
      );
      expect(ids, isNull);
    });

    test('search returns an empty list (a genuinely empty result) -> no fallback, empty ranking', () async {
      final ids = await resolveRankedSearch(
        'q',
        (q, {int limit = kSearchIndexRankLimit}) async => const [],
      );
      expect(ids, isNotNull);
      expect(ids, isEmpty);
    });

    test('limit is passed through', () async {
      int? seen;
      await resolveRankedSearch('q', (
        q, {
        int limit = kSearchIndexRankLimit,
      }) async {
        seen = limit;
        return const [];
      }, limit: 42);
      expect(seen, 42);
    });
  });
}
