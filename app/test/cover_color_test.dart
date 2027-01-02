// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 封面主色提取回归：浅色背景不再高频失败、复杂封面能出代表色、单调封面回退。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_color_utilities/material_color_utilities.dart';

import 'package:archoera_mvsync/theme/cover_color.dart';

/// 生成 64×64 封面 PNG（[argbAt] 返回 0xAARRGGBB）。
Future<String> _writeCover(int Function(int x, int y) argbAt) async {
  const n = 64;
  final bytes = Uint8List(n * n * 4);
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      final argb = argbAt(x, y);
      final i = (y * n + x) * 4;
      bytes[i] = (argb >> 16) & 0xFF;
      bytes[i + 1] = (argb >> 8) & 0xFF;
      bytes[i + 2] = argb & 0xFF;
      bytes[i + 3] = (argb >> 24) & 0xFF;
    }
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    bytes,
    n,
    n,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final img = await completer.future;
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  final f = File(
    '${Directory.systemTemp.path}/cover_test_${DateTime.now().microsecondsSinceEpoch}.png',
  );
  await f.writeAsBytes(png!.buffer.asUint8List());
  return f.path;
}

void main() {
  testWidgets('extracts a dominant color even from a light artwork', (tester) async {
    late final String path;
    await tester.runAsync(() async {
      // 近白底 + 中央饱和蓝主体（浅色封面此前易判失败）。
      path = await _writeCover(
        (x, y) =>
            (x > 20 && x < 44 && y > 20 && y < 44) ? 0xFF1E63FF : 0xFFF5F5F5,
      );
    });
    final color = await tester.runAsync(
      () => extractDominantColor('file://$path'),
    );
    expect(color, isNotNull, reason: 'a light artwork must not fail');
    final hct = Hct.fromInt(color!.toARGB32());
    expect(hct.hue, inInclusiveRange(200, 280), reason: 'must pick up the dominant blue hue');
    expect(hct.tone, inInclusiveRange(28, 72), reason: 'the base tone must stay constrained');
  });

  testWidgets('extracts a representative color from a busy multicolor artwork', (tester) async {
    late final String path;
    await tester.runAsync(() async {
      path = await _writeCover((x, y) {
        if (x < 21) return 0xFFE53935; // 红
        if (x < 42) return 0xFF43A047; // 绿
        return 0xFF1E88E5; // 蓝
      });
    });
    final color = await tester.runAsync(
      () => extractDominantColor('file://$path'),
    );
    expect(color, isNotNull, reason: 'a busy artwork must yield a representative color');
    expect(color!.toARGB32() & 0xFFFFFF, isNot(0), reason: 'not black');
  });

  testWidgets('a flat gray artwork stays near neutral (no longer treated as invalid)', (tester) async {
    late final String path;
    await tester.runAsync(() async {
      path = await _writeCover((x, y) => 0xFF808080);
    });
    final color = await tester.runAsync(
      () => extractDominantColor('file://$path'),
    );
    expect(color, isNotNull, reason: 'a pure gray artwork must still yield a base color (near neutral) instead of failing');
    final hct = Hct.fromInt(color!.toARGB32());
    expect(hct.chroma, lessThan(2), reason: 'pure gray stays near neutral');
    expect(hct.tone, inInclusiveRange(28, 72));
  });

  testWidgets('a tinted gray artwork keeps its hue (low chroma threshold _minChroma=2)', (tester) async {
    late final String path;
    await tester.runAsync(() async {
      path = await _writeCover((x, y) => 0xFF807C88); // 略偏紫的灰
    });
    final color = await tester.runAsync(
      () => extractDominantColor('file://$path'),
    );
    expect(color, isNotNull);
    final hct = Hct.fromInt(color!.toARGB32());
    expect(hct.chroma, greaterThanOrEqualTo(2), reason: 'tinted gray must keep its hue and be raised to a usable chroma');
    expect(hct.tone, inInclusiveRange(28, 72));
  });
}
