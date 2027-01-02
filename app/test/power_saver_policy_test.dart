// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 节能档位 → 渲染策略：最小化 / 隐藏到托盘直接停帧（0 帧），其余档位降频。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/platform/system_window.dart';
import 'package:archoera_mvsync/services/power/power_saver.dart';

void main() {
  test('minimized / tray -> stops rendering immediately', () {
    final p = powerSaverRenderPolicy(PowerSaverReason.minimized);
    expect(p.stopRendering, isTrue);
    expect(p.interval, Duration.zero);
  });

  test('unfocused / screen off -> 1 FPS instead of a full stop', () {
    for (final r in [PowerSaverReason.unfocused, PowerSaverReason.screenOff]) {
      final p = powerSaverRenderPolicy(r);
      expect(p.stopRendering, isFalse, reason: '$r should not stop frames');
      expect(p.interval, const Duration(seconds: 1), reason: '$r should be 1 FPS');
    }
  });

  test('normal foreground -> full frame rate', () {
    final p = powerSaverRenderPolicy(PowerSaverReason.none);
    expect(p.stopRendering, isFalse);
    expect(p.interval, Duration.zero);
  });

  group('bridged window state merging', () {
    test('minimized=false clears the residue and the foreground is no longer throttled', () {
      final next = mergeBridgeWindowState(
        const SystemWindowState(minimized: false, focused: true),
        minimized: true,
        focused: false,
        screenOff: true,
        hidden: false,
      );
      expect(next.minimized, isFalse);
      expect(next.focused, isTrue);
      expect(next.screenOff, isFalse);
    });

    test('minimized=false is ignored while the tray hides the window (the background stop is not wrongly restored)', () {
      final next = mergeBridgeWindowState(
        const SystemWindowState(minimized: false, focused: false),
        minimized: true,
        focused: true,
        screenOff: false,
        hidden: true,
      );
      expect(next.minimized, isTrue);
    });

    test('bridged hidden=true matches an explicit tray hide (background stop)', () {
      final next = mergeBridgeWindowState(
        const SystemWindowState(minimized: false, focused: false, hidden: true),
        minimized: false,
        focused: true,
        screenOff: false,
        hidden: false,
      );
      expect(next.minimized, isTrue);
      expect(next.focused, isFalse);
      expect(next.screenOff, isFalse);
    });

    test('bridged hidden=false does not keep treating a shown window as hidden', () {
      final next = mergeBridgeWindowState(
        const SystemWindowState(minimized: false, focused: true),
        minimized: true,
        focused: false,
        screenOff: true,
        hidden: false,
      );
      expect(next.minimized, isFalse);
      expect(next.screenOff, isFalse);
    });

    test('minimized=true sets the flag and blur keeps the screen-off state', () {
      final next = mergeBridgeWindowState(
        const SystemWindowState(minimized: true, focused: false),
        minimized: false,
        focused: true,
        screenOff: true,
        hidden: false,
      );
      expect(next.minimized, isTrue);
      expect(next.focused, isFalse);
      expect(next.screenOff, isTrue);
    });
  });
}
