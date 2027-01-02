// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 数据目录隔离回归：flutter test 下必须重定向到系统临时目录，
/// 禁止测试（含偏好桩触发 save()）覆盖用户真实 prefs.json。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/stores/data_dir.dart';

void main() {
  test('under flutter test the data directory redirects to the system temp directory', () {
    expect(
      Platform.environment.containsKey('FLUTTER_TEST'),
      isTrue,
      reason: 'the test environment must carry the FLUTTER_TEST marker',
    );
    final dir = resolveDataDir();
    expect(dir, startsWith(Directory.systemTemp.path));
    expect(dir, isNot(contains('${Platform.pathSeparator}ArchoeraMvsync')));

    // save() 落在临时目录，load() 可往返，且不会写到真实用户目录。
    AppPrefs(initialData: {'player.autoImmersive': true}).save();
    final file = File('${resolveDataDir()}/prefs.json');
    expect(file.existsSync(), isTrue);
    expect(AppPrefs.load().autoImmersive, isTrue);
  });

  test('the data directory stays stable within one test process', () {
    expect(resolveDataDir(), resolveDataDir());
  });
}
