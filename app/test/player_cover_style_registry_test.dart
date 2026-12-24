// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 封面样式注册表守卫与声明式行为测试。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/widgets/player/player_cover_styles.dart';

void main() {
  test('未知封面样式回退 normal', () {
    expect(playerCoverStyleFor('vinyl').id, 'vinyl');
    expect(playerCoverStyleFor('cassette').id, 'cassette');
    expect(playerCoverStyleFor('not-a-style').id, 'normal');
    expect(playerCoverStyleFor('').id, 'normal');
  });

  test('normal 响应鼓点，vinyl/cassette 不响应（declare beatResponsive）', () {
    expect(playerCoverStyleFor('normal').beatResponsive, isTrue);
    expect(playerCoverStyleFor('vinyl').beatResponsive, isFalse);
    expect(playerCoverStyleFor('cassette').beatResponsive, isFalse);
  });

  test('封面样式 id 与偏好白名单一致', () {
    expect(
      playerCoverStyleList.map((s) => s.id).toSet(),
      equals(playerCoverStyles),
    );
  });
}
