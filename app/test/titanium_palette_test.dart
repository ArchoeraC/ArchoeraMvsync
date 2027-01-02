// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 流沙取色（直方图 / K-Means / 八叉树 / 自动择优 / OkLab）纯函数测试。
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/widgets/player/background/titanium_palette.dart';

Uint8List _stripedCover({int w = 16, int h = 16}) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      if (x < w / 4) {
        rgba[i] = 220; // 红
        rgba[i + 1] = 40;
        rgba[i + 2] = 50;
      } else if (x < w / 2) {
        rgba[i] = 40; // 绿
        rgba[i + 1] = 190;
        rgba[i + 2] = 80;
      } else if (x < w * 3 / 4) {
        rgba[i] = 50; // 蓝
        rgba[i + 1] = 80;
        rgba[i + 2] = 220;
      } else {
        rgba[i] = 230; // 黄
        rgba[i + 1] = 210;
        rgba[i + 2] = 40;
      }
      rgba[i + 3] = 255;
    }
  }
  return rgba;
}

void main() {
  group('color space helpers', () {
    test('srgbToOkLab: black is 0, white lightness is about 1', () {
      final black = srgbToOkLab([0, 0, 0]);
      expect(black[0].abs(), lessThan(1e-6));
      expect(black[1].abs(), lessThan(1e-6));
      expect(black[2].abs(), lessThan(1e-6));

      final white = srgbToOkLab([1, 1, 1]);
      expect(white[0], closeTo(1.0, 1e-3));
      expect(white[1].abs(), lessThan(1e-3));
      expect(white[2].abs(), lessThan(1e-3));
    });

    test('rgbToLab / labToRgb round-trip consistently', () {
      final rgb = <double>[120, 80, 200];
      final round = labToRgb(rgbToLab(rgb));
      for (var i = 0; i < 3; i++) {
        expect(round[i], closeTo(rgb[i], 0.01));
      }
    });
  });

  group('color histogram', () {
    test('skips fully transparent pixels and counts by RGB', () {
      final rgba = Uint8List.fromList([
        10, 20, 30, 255, //
        10, 20, 30, 128, //
        200, 100, 50, 0, //
      ]);
      final entries = buildColorHistogramFromRgba(rgba, 3, 1);
      expect(entries.length, 1);
      expect(entries.first.color, [10, 20, 30]);
      expect(entries.first.count, 2);
    });

    test('a blank image yields an empty histogram', () {
      expect(buildColorHistogramFromRgba(Uint8List(0), 0, 0), isEmpty);
    });
  });

  group('palette generation', () {
    test('all three algorithms return 4 colors within 0..255', () {
      final entries = buildColorHistogramFromRgba(_stripedCover(), 16, 16);
      for (final algo in [
        kPaletteAlgorithmAuto,
        kPaletteAlgorithmKMeans,
        kPaletteAlgorithmOctTree,
      ]) {
        final result = createTitaniumPalette(entries, algo);
        expect(result.palette.length, kTitaniumColorCount, reason: algo);
        for (final color in result.palette) {
          for (final c in color) {
            expect(c, inInclusiveRange(0, 255), reason: algo);
            expect(c.isFinite, isTrue);
          }
        }
      }
    });

    test('the same cover yields a deterministic result per algorithm', () {
      final entries = buildColorHistogramFromRgba(_stripedCover(), 16, 16);
      for (final algo in [
        kPaletteAlgorithmAuto,
        kPaletteAlgorithmKMeans,
        kPaletteAlgorithmOctTree,
      ]) {
        final a = createTitaniumPalette(entries, algo).palette;
        final b = createTitaniumPalette(entries, algo).palette;
        expect(a, equals(b), reason: algo);
      }
    });

    test('a monochrome cover does not crash and yields 4 identical colors', () {
      final rgba = Uint8List.fromList(
        List.generate(4 * 4 * 4, (i) => i % 4 == 3 ? 255 : 90),
      );
      final entries = buildColorHistogramFromRgba(rgba, 4, 4);
      for (final algo in [
        kPaletteAlgorithmAuto,
        kPaletteAlgorithmKMeans,
        kPaletteAlgorithmOctTree,
      ]) {
        final result = createTitaniumPalette(entries, algo);
        expect(result.palette.length, kTitaniumColorCount);
        for (final color in result.palette) {
          expect(color[0], closeTo(90, 1e-6));
          expect(color[1], closeTo(90, 1e-6));
          expect(color[2], closeTo(90, 1e-6));
        }
      }
    });

    test('an empty histogram falls back to zero colors without throwing', () {
      final result = createTitaniumPalette([], kPaletteAlgorithmAuto);
      expect(result.palette.length, kTitaniumColorCount);
      expect(result.palette.first, [0, 0, 0]);
    });
  });

  group('OkLab output', () {
    test('the default palette flattens to 12 floats', () {
      final defaults = titaniumDefaultOkLab();
      expect(defaults.length, 12);
      expect(defaults.every((v) => v.isFinite), isTrue);

      final entries = buildColorHistogramFromRgba(_stripedCover(), 16, 16);
      final palette = createTitaniumPalette(
        entries,
        kPaletteAlgorithmAuto,
      ).palette;
      final ok = titaniumPaletteToOkLab(palette, [0, 1, 2, 3]);
      expect(ok.length, 12);
      expect(ok.every((v) => v.isFinite), isTrue);
    });

    test('paletteOrder decides the color slot order', () {
      final palette = <ColorVec3>[
        [255, 0, 0],
        [0, 255, 0],
        [0, 0, 255],
        [255, 255, 255],
      ];
      final a = titaniumPaletteToOkLab(palette, [0, 1, 2, 3]);
      final b = titaniumPaletteToOkLab(palette, [3, 2, 1, 0]);
      expect(a.sublist(0, 3), equals(titaniumPaletteToOkLab(palette, [0, 1, 2, 3]).sublist(0, 3)));
      expect(b.sublist(0, 3), equals(a.sublist(9, 12)));
    });
  });
}
