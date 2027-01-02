// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 首页「随机聚光」算法测试：可复现性、来源可用性、起始曲记忆。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/netease/track.dart';
import 'package:archoera_mvsync/services/spotlight/spotlight.dart';

Track _t(String id, [String source = 'netease']) =>
    Track(id: id, title: 'T$id', source: source, artists: const []);

void main() {
  group('SpotlightRng / spotlightSeed', () {
    test('the same seed gives the same sequence (reproducible)', () {
      final a = SpotlightRng(12345);
      final b = SpotlightRng(12345);
      for (var i = 0; i < 20; i++) {
        expect(a.nextInt(1000), b.nextInt(1000));
      }
    });

    test('different reroll counts give different seeds; nextInt stays in range', () {
      final s0 = spotlightSeed('2026-09-30', 0);
      final s1 = spotlightSeed('2026-09-30', 1);
      expect(s0, isNot(equals(s1)));
      final rng = SpotlightRng(s0);
      for (var i = 0; i < 50; i++) {
        final v = rng.nextInt(7);
        expect(v, inInclusiveRange(0, 6));
      }
    });
  });

  group('rollSpotlight', () {
    test('an empty pool returns null; draws only from non-empty sources', () {
      expect(rollSpotlight(pools: const {}, rng: SpotlightRng(1)), isNull);
      final pick = rollSpotlight(
        pools: {
          SpotlightSource.daily: const [],
          SpotlightSource.local: [_t('a', 'local'), _t('b', 'local')],
        },
        rng: SpotlightRng(1),
      )!;
      expect(pick.source, SpotlightSource.local);
      expect(pick.leadIndex, inInclusiveRange(0, 1));
    });

    test('the same seed and pool give the same result; the start track is within range', () {
      final pools = {
        SpotlightSource.daily: [_t('1'), _t('2'), _t('3')],
        SpotlightSource.liked: [_t('4'), _t('5')],
      };
      final p1 = rollSpotlight(pools: pools, rng: SpotlightRng(99))!;
      final p2 = rollSpotlight(pools: pools, rng: SpotlightRng(99))!;
      expect(p1.source, p2.source);
      expect(p1.leadIndex, p2.leadIndex);
      expect(p1.tracks, isNotEmpty);
      expect(p1.lead, isNotNull);
    });

    test('preview wraps from the start track and never exceeds the pool or the request count', () {
      final tracks = [_t('a'), _t('b'), _t('c'), _t('d')];
      final pick = SpotlightPick(
        source: SpotlightSource.local,
        tracks: tracks,
        leadIndex: 2,
      );
      final pv = pick.preview(3);
      expect(pv.map((t) => t.id).toList(), ['c', 'd', 'a']);
      expect(pick.preview(10).length, 4);
      expect(pick.preview(0), isEmpty);
    });
  });

  group('pushRecentLead', () {
    test('newest first, deduplicated, truncated to the recall length', () {
      var recent = <String>[];
      for (var i = 0; i < 6; i++) {
        recent = pushRecentLead(recent, _t('$i'));
      }
      expect(recent.length, kSpotlightLeadMemory);
      expect(recent.first, 'netease:5');
      expect(recent.toSet().length, recent.length);
      // 重推已存在的 key 会置顶且不重复。
      recent = pushRecentLead(recent, _t('3'));
      expect(recent.first, 'netease:3');
      expect(recent.where((k) => k == 'netease:3').length, 1);
    });
  });
}
