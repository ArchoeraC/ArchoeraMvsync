// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 封面内存治理测试：
/// - 封面 ImageCache 上限**恒有界**（旧版「无上限」写入的 0 / 缺失一律回落最小值）；
/// - [coverImageProvider] 按所需最大位图在解码阶段降采样（[ResizeImage]）。
library;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';
import 'package:archoera_mvsync/widgets/list/cover_image.dart';

void main() {
  group('the artwork cache cap stays bounded', () {
    test('missing -> the minimum', () {
      expect(AppPrefs().imageCacheLimitMiB, imageCacheLimitMinMiB);
    });

    test('0 / negative values written by the legacy uncapped version -> clamp to the minimum', () {
      expect(
        AppPrefs().copyWithPreset(imageCacheLimitMiB: 0).imageCacheLimitMiB,
        imageCacheLimitMinMiB,
      );
      expect(
        AppPrefs().copyWithPreset(imageCacheLimitMiB: -8).imageCacheLimitMiB,
        imageCacheLimitMinMiB,
      );
    });

    test('above the cap -> clamped to the maximum; in range -> unchanged', () {
      expect(
        AppPrefs()
            .copyWithPreset(imageCacheLimitMiB: 1 << 20)
            .imageCacheLimitMiB,
        imageCacheLimitMaxMiB,
      );
      expect(
        AppPrefs().copyWithPreset(imageCacheLimitMiB: 64).imageCacheLimitMiB,
        64,
      );
    });
  });

  group('coverImageProvider downsamples on demand', () {
    test('empty url / missing local file -> null', () {
      expect(coverImageProvider(null), isNull);
      expect(coverImageProvider(''), isNull);
      expect(
        coverImageProvider('/no/such/cover/__archoera_missing__.jpg'),
        isNull,
      );
    });

    test('network image: a target size given -> ResizeImage (never upscales)', () {
      final p = coverImageProvider(
        'https://example.com/a.jpg',
        decodeWidth: 128,
      );
      expect(p, isA<ResizeImage>());
      final r = p! as ResizeImage;
      expect(r.imageProvider, isA<NetworkImage>());
      expect(r.width, 128);
      expect(r.allowUpscaling, isFalse);
    });

    test('network image: no size (or 0) -> plain NetworkImage (protocol-relative gets https)', () {
      final p = coverImageProvider('//example.com/a.jpg');
      expect(p, isA<NetworkImage>());
      expect((p! as NetworkImage).url, 'https://example.com/a.jpg');

      expect(
        coverImageProvider('https://e.com/b.jpg', decodeWidth: 0),
        isA<NetworkImage>(),
      );
    });
  });
}
