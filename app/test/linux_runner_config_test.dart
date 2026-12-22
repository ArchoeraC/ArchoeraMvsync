// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// Linux runner 渲染后端配置守卫（纯文本静态检查，三端 CI 也能跑）：
// Flutter 3.50 的软件渲染器（FLUTTER_LINUX_RENDERER=software）会创建 Skia
// backing store，但引擎仍默认开启 Impeller，Dart 侧录制 Impeller DisplayList
// 文本后落到 Skia canvas 会触发 FATAL（flutter#196905）；runner 必须在选中
// 软件渲染器时调用 fl_dart_project_set_enable_impeller(project, FALSE)。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Linux runner 在 software 渲染器下自动关闭 Impeller', () {
    final source = File('linux/runner/my_application.cc').readAsStringSync();
    expect(
      source,
      contains('FLUTTER_LINUX_RENDERER'),
      reason: 'runner 必须识别 FLUTTER_LINUX_RENDERER 以匹配 Flutter 的软件渲染器选择',
    );
    expect(
      source,
      contains('"software"'),
      reason: '仅 FLUTTER_LINUX_RENDERER=software 会走 kSoftware 的 Skia backing store',
    );
    expect(
      RegExp(
        r'fl_dart_project_set_enable_impeller\(project,\s*FALSE\)',
      ).hasMatch(source),
      isTrue,
      reason: '软件渲染器下必须保留项目级 Impeller opt-out（release 忽略 env switches）',
    );
    expect(
      RegExp(
        r'software_renderer\s*\|\|[\s\S]{0,160}ARCHOERA_IMPELLER'
        r'|ARCHOERA_IMPELLER[\s\S]{0,160}software_renderer\s*\|\|',
      ).hasMatch(source),
      isTrue,
      reason: 'software_renderer 必须与既有 ARCHOERA_IMPELLER=0 开关一起触发 opt-out',
    );
  });
}
