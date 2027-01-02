// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';

void main() {
  group('downloadDynamicFingerprint toggle', () {
    test('off by default (persistent fingerprint)', () {
      final prefs = AppPrefs();
      expect(prefs.downloadDynamicFingerprint, isFalse);
    });

    test('copyWithDownloadDynamicFingerprint round-trip', () {
      final on = AppPrefs().copyWithDownloadDynamicFingerprint(true);
      expect(on.downloadDynamicFingerprint, isTrue);
      final off = on.copyWithDownloadDynamicFingerprint(false);
      expect(off.downloadDynamicFingerprint, isFalse);
      // 其余下载字段不受影响
      expect(on.downloadMaxConcurrent, 3);
      expect(on.downloadQuality, 'hq');
    });

    test('coexists with the device fingerprint (the toggle leaves downloaderIdentity alone)', () {
      final prefs = AppPrefs()
          .copyWithDownloaderIdentity('{"kgMid":"1"}')
          .copyWithDownloadDynamicFingerprint(true);
      expect(prefs.downloadDynamicFingerprint, isTrue);
      expect(prefs.downloaderIdentity, '{"kgMid":"1"}');
    });
  });
}
