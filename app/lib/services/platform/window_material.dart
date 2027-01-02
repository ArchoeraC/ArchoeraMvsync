// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 窗口材质应用（Windows Mica/Acrylic、macOS vibrancy、Linux RGBA 透明）。
library;

import 'dart:io' show Platform;

import '../log/log.dart';
import 'platform_capabilities.dart';
import 'system_window.dart';

abstract final class WindowMaterialId {
  static const none = 'none';
  static const mica = 'mica';
  static const acrylic = 'acrylic';
}

bool get _isDesktop =>
    Platform.isLinux || Platform.isWindows || Platform.isMacOS;

WindowMaterial windowMaterialFromId(String id) => switch (id) {
  WindowMaterialId.mica => WindowMaterial.mica,
  WindowMaterialId.acrylic => WindowMaterial.acrylic,
  _ => WindowMaterial.none,
};

/// 应用窗口材质；桥接不可用/平台不支持时静默降级（不打断运行）。
void applyWindowMaterial(String id) {
  if (!_isDesktop || Platform.environment.containsKey('FLUTTER_TEST')) return;
  try {
    final window = PlatformCapabilities.instance().window;
    final material = windowMaterialFromId(id);
    if (!window.setMaterial(material)) {
      Log.d('window', 'window material did not take effect (bridge/platform unsupported): $id');
    }
  } catch (e) {
    Log.w('window', 'apply window material failed ($id): $e');
  }
}
