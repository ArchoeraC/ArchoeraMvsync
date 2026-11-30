// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// 系统主题色 / 深浅色（`apl_system_accent*` / `apl_system_theme*`）。
part of '../platform_bindings.dart';

// ── 结构体 / 事件 / 函数签名 ──

final class AplAccentPayload extends Struct {
  @Int32()
  external int r;

  @Int32()
  external int g;

  @Int32()
  external int b;
}

final class AplThemePayload extends Struct {
  @Int32()
  external int dark;
}

typedef _AplSystemAccentC = Int32 Function(
  Pointer<Int32> r,
  Pointer<Int32> g,
  Pointer<Int32> b,
);
typedef _AplSystemAccentSetEventsC = Int32 Function(Int32 on);
typedef _AplSystemThemeSetEventsC = Int32 Function(Int32 on);
typedef _AplSystemAccentD = int Function(
  Pointer<Int32> r,
  Pointer<Int32> g,
  Pointer<Int32> b,
);
typedef _AplSystemAccentSetEventsD = int Function(int on);
typedef _AplSystemThemeSetEventsD = int Function(int on);

/// 系统主题色（平台推送，r/g/b 0-255）。
final class AplAccentEvent extends AplNativeEvent {
  const AplAccentEvent({required this.r, required this.g, required this.b});
  final int r;
  final int g;
  final int b;
}

/// 系统深浅色（平台推送，dark=true 深色）。
final class AplThemeEvent extends AplNativeEvent {
  const AplThemeEvent(this.dark);
  final bool dark;
}

// ── 正向调用 ──

extension AplThemeCalls on PlatformBindings {
  /// 订阅系统主题色变更事件（变更时 accentEvents 推事件）。
  int setAccentEvents(bool on) => _systemAccentSetEvents(on ? 1 : 0);

  /// 订阅系统深浅色（订阅即收当前值，之后收变化）。
  int setThemeEvents(bool on) => _systemThemeSetEvents(on ? 1 : 0);

  /// 系统主题色（DE accent）；不可得返回 null。
  Color? systemAccent() {
    final r = calloc<Int32>();
    final g = calloc<Int32>();
    final b = calloc<Int32>();
    try {
      if (_systemAccent(r, g, b) != aplOk) return null;
      return Color.fromARGB(255, r.value, g.value, b.value);
    } finally {
      calloc.free(r);
      calloc.free(g);
      calloc.free(b);
    }
  }
}
