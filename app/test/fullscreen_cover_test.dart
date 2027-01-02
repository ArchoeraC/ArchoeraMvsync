// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// [PlayerFullscreenCover] 冒烟测试：整幅封面铺满给定区域，无封面时走
/// 占位分支且右缘渐隐遮罩正常挂载。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/widgets/player/player_cover.dart';

Widget _wrap(String? cover, {bool vertical = false}) => MaterialApp(
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: 240,
        height: 320,
        child: PlayerFullscreenCover(cover: cover, vertical: vertical),
      ),
    ),
  ),
);

void main() {
  testWidgets('fills the panel without artwork and mounts the fade mask', (tester) async {
    await tester.pumpWidget(_wrap(null));
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(PlayerFullscreenCover)),
      const Size(240, 320),
    );
    // 遮罩保持 ShaderMask（dstIn）：dstOut 免离屏方案在真机会擦穿背景，已回退。
    expect(find.byType(ShaderMask), findsOneWidget);
  });

  testWidgets('the vertical layout also fills the panel with a vertical fade mask', (tester) async {
    await tester.pumpWidget(_wrap(null, vertical: true));
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(PlayerFullscreenCover)),
      const Size(240, 320),
    );
    expect(find.byType(ShaderMask), findsOneWidget);
  });
}
