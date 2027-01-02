// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// GPU 读回兜底（flutter#196265 / #195402）：
/// 部分独显上 `Image.toByteData` 全 0，必须与「真正的纯黑封面」区分开。
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/render/gpu_readback.dart';

void main() {
  test('all zeros (including alpha) count as a readback failure', () {
    expect(isBlankReadback(Uint8List(64)), isTrue);
    expect(isBlankReadback(Uint8List.fromList(List.filled(16, 0))), isTrue);
  });

  test('a pure black artwork (alpha=255) is not a failure', () {
    expect(isBlankReadback(Uint8List.fromList([0, 0, 0, 255])), isFalse);
    expect(
      isBlankReadback(Uint8List.fromList([0, 0, 0, 255, 0, 0, 0, 255])),
      isFalse,
    );
  });

  test('any non-zero byte counts as valid', () {
    expect(
      isBlankReadback(Uint8List.fromList([0, 0, 0, 0, 1, 0, 0, 0])),
      isFalse,
    );
  });

  test('an empty array is not a failure (left to the caller\'s data == null branch)', () {
    expect(isBlankReadback(Uint8List(0)), isFalse);
  });
}
