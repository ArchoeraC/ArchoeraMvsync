// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// M2.2 内存门禁决策纯函数测试：故意压低内存（ARCHOERA_MEMORY_CEIL_MB / FLOOR_MB）
// 观察决策（整首可驻留 ⇄ 回退 URL 路径），无需引擎/网络。
import 'package:archoera_mvsync/services/playback/store_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('default (not throttled): the whole-track residency cap is 64 MiB', () {
    // env 不注入 → 读取进程真实 env；未设置时回落默认。
    expect(
      memoryWholeTrackLimitBytes(env: const {}),
      kMemorySourceWholeTrackLimit,
    );
  });

  test('throttled on purpose: ceiling 8 MiB with the default 32 MiB floor -> zero cache (no online track fits in memory)', () {
    final limit = memoryWholeTrackLimitBytes(
      env: const {'ARCHOERA_MEMORY_CEIL_MB': '8'},
    );
    expect(limit, 0, reason: '8 MiB - 32 MiB (floor) <= 0 -> declared unusable');
    final explain = memoryGateExplain(
      1 << 20,
      env: const {'ARCHOERA_MEMORY_CEIL_MB': '8'},
    );
    expect(explain, contains('回退 URL 路径'));
  });

  test('throttled on purpose: ceiling 48 MiB - floor 32 MiB -> only tracks up to 16 MiB stay fully resident', () {
    final env = const {
      'ARCHOERA_MEMORY_CEIL_MB': '48',
      'ARCHOERA_MEMORY_FLOOR_MB': '32',
    };
    expect(memoryWholeTrackLimitBytes(env: env), 16 << 20);
    expect(memoryGateExplain(8 << 20, env: env), contains('整首可驻留'));
    expect(memoryGateExplain(20 << 20, env: env), contains('回退 URL 路径'));
  });

  test('floor override: ceiling 64 MiB + floor 1 MiB -> 63 MiB cache', () {
    final env = const {
      'ARCHOERA_MEMORY_CEIL_MB': '64',
      'ARCHOERA_MEMORY_FLOOR_MB': '1',
    };
    expect(memoryWholeTrackLimitBytes(env: env), 63 << 20);
  });

  test('M3 auto (engine available memory policy): 4 GiB available -> cache ~ avail x 0.1 - floor(32)', () {
    final cache = memoryPolicyCacheLimitBytes(availMb: 4096);
    expect(cache, greaterThan(377 << 20));
    expect(cache, lessThan(378 << 20));
  });

  test('M3 auto: very large availability -> cache clamped to 0.8 GiB - floor(32)', () {
    final cache = memoryPolicyCacheLimitBytes(availMb: 20000);
    expect(cache, kAutoCeilingBytes - (32 << 20));
  });

  test('M3 auto: avail x 0.1 < floor -> cache=0 (memory-only rejected)', () {
    expect(memoryPolicyCacheLimitBytes(availMb: 100), 0);
  });

  test('M3 auto: availability unknown -> falls back to the default 64 MiB', () {
    expect(
      memoryPolicyCacheLimitBytes(availMb: 0),
      kMemorySourceWholeTrackLimit,
    );
  });
}
