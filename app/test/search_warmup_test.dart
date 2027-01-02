// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// `SearchService.warmUpOnStartup()`（应用启动后台预构建）门控 / 幂等回归：
//   - 总开关关闭：不触发构建、不触碰 search.db（零成本）；
//   - 总开关开启：触发一次 `ensureIndex`（经测试接缝，不触碰真实 FFI）；
//   - 幂等：重复 / 并发触发只生效一次。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/search/search_service.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';

void main() {
  final service = SearchService.instance;
  late Directory tmp;
  late String dbPath;

  setUp(() {
    service.debugReset();
    appPrefsSnapshot = null;
    tmp = Directory.systemTemp.createTempSync('search_warmup');
    dbPath = '${tmp.path}/search.db'; // 不存在 → 需要全量构建。
    SearchService.debugSearchDbPathOverride = dbPath;
  });

  tearDown(() {
    service.debugReset();
    appPrefsSnapshot = null;
    SearchService.debugSearchDbPathOverride = null;
    tmp.deleteSync(recursive: true);
  });

  test('master switch off: no build triggered and no search.db access', () async {
    var calls = 0;
    service.debugBuildExecutor = ({required bool full}) async {
      calls++;
      return null;
    };
    appPrefsSnapshot = AppPrefs(
      initialData: {enableLocalSearchIndexKey: false},
    );

    await service.warmUpOnStartup();
    await service.warmUpOnStartup();

    expect(calls, 0, reason: 'disabled state is free: no module load / no DB creation');
    expect(File(dbPath).existsSync(), isFalse, reason: 'the disabled state must not create search.db');
  });

  test('snapshot missing: also not triggered (off by default)', () async {
    var calls = 0;
    service.debugBuildExecutor = ({required bool full}) async {
      calls++;
      return null;
    };
    appPrefsSnapshot = null;

    await service.warmUpOnStartup();

    expect(calls, 0);
  });

  test('master switch on: triggers ensureIndex once and is idempotent', () async {
    var calls = 0;
    service.debugBuildExecutor = ({required bool full}) async {
      calls++;
      return null; // 测试接缝：不触碰真实 FFI / search.db 内容
    };
    appPrefsSnapshot = AppPrefs(initialData: {enableLocalSearchIndexKey: true});

    await service.warmUpOnStartup();
    expect(calls, 1, reason: 'the enabled state triggers one background prebuild');

    // 再次触发（如壳层重建 / 重入）不得重复构建。
    await service.warmUpOnStartup();
    expect(calls, 1, reason: 'idempotent: repeated triggers are absorbed by the gate');
  });

  test('concurrent triggers take effect once (the gate is set synchronously)', () async {
    var calls = 0;
    service.debugBuildExecutor = ({required bool full}) async {
      calls++;
      return null;
    };
    appPrefsSnapshot = AppPrefs(initialData: {enableLocalSearchIndexKey: true});

    await Future.wait<void>([
      service.warmUpOnStartup(),
      service.warmUpOnStartup(),
    ]);

    expect(calls, 1);
  });
}
