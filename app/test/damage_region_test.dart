// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 脏区累加器回归测试：包含消解、上限合并、并交运算与包围盒。
library;

import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/render/damage_region.dart';

void main() {
  test('add keeps disjoint rects and the insertion order', () {
    final region = DamageRegion();
    region.add(const Rect.fromLTWH(0, 0, 10, 10));
    region.add(const Rect.fromLTWH(20, 0, 10, 10));
    expect(region.rects, [
      const Rect.fromLTWH(0, 0, 10, 10),
      const Rect.fromLTWH(20, 0, 10, 10),
    ]);
    expect(region.isEmpty, isFalse);
    expect(region.isNotEmpty, isTrue);
  });

  test('add ignores empty rects', () {
    final region = DamageRegion();
    region.add(const Rect.fromLTWH(0, 0, 0, 5));
    region.add(const Rect.fromLTWH(3, 3, 4, 0));
    expect(region.isEmpty, isTrue);
    expect(region.rects, isEmpty);
  });

  test('add is a no-op for new rects already contained', () {
    final region = DamageRegion();
    region.add(const Rect.fromLTWH(0, 0, 10, 10));
    region.add(const Rect.fromLTWH(2, 2, 3, 3));
    expect(region.rects, [const Rect.fromLTWH(0, 0, 10, 10)]);
  });

  test('add drops old rects fully contained by the new one', () {
    final region = DamageRegion();
    region.add(const Rect.fromLTWH(2, 2, 3, 3));
    region.add(const Rect.fromLTWH(0, 0, 20, 20));
    expect(region.rects, [const Rect.fromLTWH(0, 0, 20, 20)]);
  });

  test('add merges by the smallest growth when the cap is reached', () {
    final region = DamageRegion(maxRects: 3);
    region.add(const Rect.fromLTWH(0, 0, 1, 1));
    region.add(const Rect.fromLTWH(10, 0, 1, 1));
    region.add(const Rect.fromLTWH(20, 0, 1, 1));
    region.add(const Rect.fromLTWH(20, 2, 1, 1));
    expect(region.rects.length, 3);
    expect(region.rects, [
      const Rect.fromLTWH(0, 0, 1, 1),
      const Rect.fromLTWH(10, 0, 1, 1),
      const Rect.fromLTRB(20, 0, 21, 3),
    ]);
  });

  test('intersects hit and miss', () {
    final region = DamageRegion();
    region.add(const Rect.fromLTWH(0, 0, 10, 10));
    expect(region.intersects(const Rect.fromLTWH(5, 5, 10, 10)), isTrue);
    expect(region.intersects(const Rect.fromLTWH(20, 20, 5, 5)), isFalse);
  });

  test('union merges every rect of another instance', () {
    final a = DamageRegion()..add(const Rect.fromLTWH(0, 0, 10, 10));
    final b = DamageRegion()
      ..add(const Rect.fromLTWH(20, 20, 5, 5))
      ..add(const Rect.fromLTWH(30, 30, 5, 5));
    a.union(b);
    expect(a.rects, [
      const Rect.fromLTWH(0, 0, 10, 10),
      const Rect.fromLTWH(20, 20, 5, 5),
      const Rect.fromLTWH(30, 30, 5, 5),
    ]);
  });

  test('intersect clips and drops empty results', () {
    final region = DamageRegion();
    region.add(const Rect.fromLTWH(0, 0, 10, 10));
    region.add(const Rect.fromLTWH(20, 20, 5, 5));
    region.intersect(const Rect.fromLTWH(0, 0, 5, 5));
    expect(region.rects, [const Rect.fromLTWH(0, 0, 5, 5)]);
  });

  test('boundingRect is null when empty and the minimal bounding box otherwise', () {
    final region = DamageRegion();
    expect(region.boundingRect, isNull);
    region.add(const Rect.fromLTWH(0, 0, 10, 10));
    region.add(const Rect.fromLTWH(20, 30, 5, 5));
    expect(region.boundingRect, const Rect.fromLTWH(0, 0, 25, 35));
  });

  test('clear wipes all state', () {
    final region = DamageRegion()..add(const Rect.fromLTWH(0, 0, 10, 10));
    region.clear();
    expect(region.isEmpty, isTrue);
    expect(region.boundingRect, isNull);
  });

  test('rects is an unmodifiable view', () {
    final region = DamageRegion()..add(const Rect.fromLTWH(0, 0, 10, 10));
    expect(
      () => region.rects.add(const Rect.fromLTWH(0, 0, 1, 1)),
      throwsUnsupportedError,
    );
  });

  test('maxRects must be >= 1', () {
    expect(() => DamageRegion(maxRects: 0), throwsA(isA<AssertionError>()));
  });
}
