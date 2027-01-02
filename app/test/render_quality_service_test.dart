// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 自适应画质服务回归测试：档位→renderScale 纯映射、默认停用、启停安全。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/render/quality_governor.dart';
import 'package:archoera_mvsync/services/render/render_quality_service.dart';
import 'package:archoera_mvsync/stores/app_prefs.dart';

/// 内存偏好 Notifier（不落盘）：仅覆盖自适应画质 setter 以免测试写盘。
class _TestPrefsNotifier extends AppPrefsNotifier {
  @override
  AppPrefs build() => AppPrefs();

  @override
  void setAdaptiveRenderQuality(bool value) {
    state = state.copyWithAdaptiveRenderQuality(value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('renderScaleForTier (pure mapping)', () {
    test('full → 1.0 / balanced → 0.85 / performance → 0.7', () {
      expect(renderScaleForTier(RenderQualityTier.full), 1.0);
      expect(renderScaleForTier(RenderQualityTier.balanced), 0.85);
      expect(renderScaleForTier(RenderQualityTier.performance), 0.7);
    });
  });

  group('spectrumFrameStrideForTier (pure mapping)', () {
    test('full -> every frame / balanced -> 30 fps / performance -> 20 fps', () {
      expect(spectrumFrameStrideForTier(RenderQualityTier.full), 1);
      expect(spectrumFrameStrideForTier(RenderQualityTier.balanced), 2);
      expect(spectrumFrameStrideForTier(RenderQualityTier.performance), 3);
    });

    test('shouldRepaintOnFrame: stride 1 every frame, stride 2/3 by remainder', () {
      expect(shouldRepaintOnFrame(1, 1), isTrue);
      expect(shouldRepaintOnFrame(7, 1), isTrue);
      // 步长 2：偶数帧重绘。
      expect(shouldRepaintOnFrame(1, 2), isFalse);
      expect(shouldRepaintOnFrame(2, 2), isTrue);
      expect(shouldRepaintOnFrame(4, 2), isTrue);
      // 步长 3：每 3 帧一次。
      expect(shouldRepaintOnFrame(1, 3), isFalse);
      expect(shouldRepaintOnFrame(2, 3), isFalse);
      expect(shouldRepaintOnFrame(3, 3), isTrue);
    });
  });

  group('RenderQualityService', () {
    test('disabled by default at tier full (no callbacks registered)', () {
      final service = RenderQualityService();
      expect(service.enabled, isFalse);
      expect(service.tier, RenderQualityTier.full);
      service.dispose();
    });

    test('enable then disable: resets to full and unregisters the callback', () {
      final service = RenderQualityService();
      service.setEnabled(true);
      expect(service.enabled, isTrue);
      service.setEnabled(false);
      expect(service.enabled, isFalse);
      expect(service.tier, RenderQualityTier.full);
      service.dispose();
    });

    test('repeated setEnabled is idempotent and dispose is safe', () {
      final service = RenderQualityService();
      service.setEnabled(false);
      service.setEnabled(true);
      service.setEnabled(true);
      service.dispose();
    });
  });

  group('renderQualityProvider', () {
    ProviderContainer container() {
      final c = ProviderContainer(
        overrides: [appPrefsProvider.overrideWith(_TestPrefsNotifier.new)],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('on by default: service enabled at tier full', () {
      final c = container();
      expect(c.read(renderQualityProvider), RenderQualityTier.full);
      expect(c.read(renderQualityProvider.notifier).service.enabled, isTrue);
    });

    test('toggling the pref enables / disables the service immediately', () {
      final c = container();
      final controller = c.read(renderQualityProvider.notifier);
      final prefs = c.read(appPrefsProvider.notifier);
      expect(controller.service.enabled, isTrue);

      prefs.setAdaptiveRenderQuality(false);
      expect(controller.service.enabled, isFalse);
      expect(c.read(renderQualityProvider), RenderQualityTier.full);

      prefs.setAdaptiveRenderQuality(true);
      expect(controller.service.enabled, isTrue);
    });
  });
}
