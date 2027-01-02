// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 封面样式注册表守卫与声明式行为测试。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/widgets/player/player_cover_styles.dart';

void main() {
  test('an unknown cover style falls back to normal', () {
    expect(playerCoverStyleFor('vinyl').id, 'vinyl');
    expect(playerCoverStyleFor('cassette').id, 'cassette');
    expect(playerCoverStyleFor('not-a-style').id, 'normal');
    expect(playerCoverStyleFor('').id, 'normal');
  });

  test('normal reacts to the beat while vinyl / cassette do not (declare beatResponsive)', () {
    expect(playerCoverStyleFor('normal').beatResponsive, isTrue);
    expect(playerCoverStyleFor('vinyl').beatResponsive, isFalse);
    expect(playerCoverStyleFor('cassette').beatResponsive, isFalse);
  });

  test('cover style ids match the preference whitelist', () {
    expect(
      playerCoverStyleList.map((s) => s.id).toSet(),
      equals(playerCoverStyles),
    );
  });
}
