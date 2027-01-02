// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// macOS GPU 渲染守卫：
// - Flutter 3.47+ 在 macOS 默认走 Impeller（Metal）；本项目显式写
//   FLTEnableImpeller=true，避免模板复制 / 未来默认值变化把 GPU 路径关掉。
// - 双显卡 Intel Mac 上「走 Metal」不等于「走独显」：引擎的 SelectMetalDevice()
//   硬编码「优先集显」（flutter#164569），必须由 Runner 的 GPUSelection.m 用
//   dyld interpose 改写；开关落在设置页「独立显卡加速」。
// 纯文本静态检查，Linux/Windows CI 也能跑。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('macOS Info.plist enables Impeller explicitly (Metal)', () {
    final plist = File('macos/Runner/Info.plist').readAsStringSync();
    final enabled = RegExp(
      r'<key>\s*FLTEnableImpeller\s*</key>\s*<true\s*/>',
      multiLine: true,
    ).hasMatch(plist);
    expect(
      enabled,
      isTrue,
      reason: 'the macOS runner must set FLTEnableImpeller=true explicitly and never silently fall back to software rendering',
    );
  });

  test('Info.plist does not pin the app to the discrete GPU (the setting / system decides)', () {
    final plist = File('macos/Runner/Info.plist').readAsStringSync();
    final pinned = RegExp(
      r'<key>\s*NSSupportsAutomaticGraphicsSwitching\s*</key>\s*<false\s*/>',
      multiLine: true,
    ).hasMatch(plist);
    expect(
      pinned,
      isFalse,
      reason:
          'false keeps the discrete GPU driving the screen after discrete acceleration is turned off,'
          'making power saving a no-op; device choice belongs to the GPUSelection.m interpose plus the setting',
    );
  });

  test('macOS runner probes GPU devices through the Metal API', () {
    final runner = File('macos/Runner/MainFlutterWindow.swift')
        .readAsStringSync();
    expect(runner, contains('import Metal'));
    expect(runner, contains('MTLCreateSystemDefaultDevice'));
    expect(runner, contains('MTLCopyAllDevices'));
    expect(runner, contains('recommendedMaxWorkingSetSize'));
    expect(runner, contains('isLowPower'), reason: 'must tell apart a default integrated device and a default discrete device');
    expect(
      runner,
      contains('ArchoeraMacOSGPUModeDescription'),
      reason: 'the log must record whether the setting is on, otherwise the interpose cannot be verified',
    );
  });

  test('runner observes screen / GPU switches and logs them at runtime too', () {
    final runner = File('macos/Runner/MainFlutterWindow.swift')
        .readAsStringSync();
    expect(
      runner,
      contains('didChangeScreenParametersNotification'),
      reason: 'plugging or unplugging an external screen changes the GPU driving the screen and must be re-logged',
    );
    expect(
      runner,
      contains('didChangeScreenNotification'),
      reason: 'moving the window to another screen should also re-log',
    );
  });

  test('the engine hardcodes integrated-first -> the runner switches back to the high performance GPU via dyld interpose', () {
    final selection = File('macos/Runner/GPUSelection.m');
    expect(
      selection.existsSync(),
      isTrue,
      reason:
          'Flutter SelectMetalDevice() (flutter#164569) always picks hasUnifiedMemory '
          'devices, which is the integrated GPU on dual-GPU Intel Macs, so an in-process replacement is required to reach the discrete GPU',
    );
    final source = selection.readAsStringSync();
    expect(source, contains('__DATA,__interpose'));
    expect(source, contains('MTLCopyAllDevices'));
    expect(source, contains('MTLCreateSystemDefaultDevice'));
    expect(
      source,
      contains('ARCHOERA_MACOS_GPU'),
      reason: 'an env var escape hatch must be kept for on-site A/B',
    );
    expect(
      source,
      contains('isRemovable'),
      reason: 'eGPUs are excluded from forced selection (avoids reproducing the flutter#163218 hotplug crash)',
    );
    expect(
      source,
      contains('GPU interpose active'),
      reason: 'the startup log must prove dyld really applied the interpose (otherwise the fix is meaningless)',
    );
    expect(source, contains('supportsFamily'));
    expect(
      source,
      contains('MTLGPUFamilyMac2'),
      reason: 'only force devices whose family set satisfies Impeller, do not assume the discrete GPU covers every integrated family',
    );
    expect(
      source,
      contains('ArchoeraDescribeCapabilities'),
      reason: 'the first device selection must log family / buffer limit / read-write texture tier',
    );
    expect(source, contains('readWriteTextureSupport'));
    expect(source, contains('maxBufferLength'));
    expect(
      source,
      contains('ArchoeraSupportsAllFamilies'),
      reason: 'the auto tier requires the discrete GPU to cover every integrated family, avoiding a Metal 3 -> Metal 2 downgrade',
    );
    expect(source, contains('ArchoeraGPUModeAuto'));

    final pbxproj = File('macos/Runner.xcodeproj/project.pbxproj')
        .readAsStringSync();
    expect(
      pbxproj,
      contains('GPUSelection.m in Sources'),
      reason: 'a new .m file must be added to the Runner target Sources phase or it will not compile',
    );
  });

  test('the setting and the native side share one preference key', () {
    final prefs = File('lib/stores/prefs_render.dart').readAsStringSync();
    expect(
      prefs,
      contains("'render.macos_gpu'"),
      reason: 'Dart side keys must match the JSON keys read by GPUSelection.m exactly',
    );
    expect(prefs, contains('defaultMacosGPU'));
    expect(
      prefs,
      contains('legacyMacosDiscreteGPUKey'),
      reason: 'the early preview boolean key must migrate to the three tiers',
    );

    final native = File('macos/Runner/GPUSelection.m').readAsStringSync();
    expect(native, contains('render.macos_gpu'));
    expect(
      native,
      contains('render.macos_discrete_gpu'),
      reason: 'the legacy boolean key must be readable for the native-side migration',
    );
    expect(
      native,
      contains('prefs.json'),
      reason: 'the native side reads preferences before Flutter init, so it can only read prefs.json directly',
    );

    final bridging = File('macos/Runner/Runner-Bridging-Header.h')
        .readAsStringSync();
    expect(bridging, contains('ArchoeraMacOSGPUModeDescription'));
    expect(
      bridging,
      contains('const char *'),
      reason:
          'the bridging header is precompiled by Swift and cannot depend on Foundation'
          '(otherwise `unknown type name NSString`, already hit in CI)',
    );

    final runner = File('macos/Runner/MainFlutterWindow.swift')
        .readAsStringSync();
    expect(
      runner,
      contains('String(cString: ArchoeraMacOSGPUModeDescription())'),
    );
  });

  test('the known AMD all-zero readback on discrete GPUs has three fallbacks', () {
    final helper = File('lib/services/render/gpu_readback.dart');
    expect(
      helper.existsSync(),
      isTrue,
      reason: 'an all-zero readback verdict must be device independent and must not kill a pure black cover as well',
    );
    expect(helper.readAsStringSync(), contains('isBlankReadback'));

    for (final path in [
      'lib/theme/cover_color.dart',
      'lib/services/render/image_luminance.dart',
      'lib/widgets/player/background/fluid_background.dart',
    ]) {
      expect(
        File(path).readAsStringSync(),
        contains('isBlankReadback'),
        reason: '$path must fall back for the discrete GPU all-zero readback (flutter#196265 / #195402)',
      );
    }
  });
}
