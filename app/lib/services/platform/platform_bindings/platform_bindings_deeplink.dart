// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// 深链 / URI scheme 注册（`apl_protocol_*`、`apl_deep_link_*`）。
part of '../platform_bindings.dart';

// ── 事件 / 函数签名 ──

typedef _AplProtocolRegisterC = Int32 Function(Pointer<Utf8> scheme);
typedef _AplProtocolUnregisterC = Int32 Function(Pointer<Utf8> scheme);
typedef _AplDeepLinkTakeC = Int32 Function(Pointer<AplStringFfi> out);
typedef _AplDeepLinkForwardC = Int32 Function();
typedef _AplProtocolRegisterD = int Function(Pointer<Utf8> scheme);
typedef _AplProtocolUnregisterD = int Function(Pointer<Utf8> scheme);
typedef _AplDeepLinkTakeD = int Function(Pointer<AplStringFfi> out);
typedef _AplDeepLinkForwardD = int Function();

/// deep link 到达信号（Dart 再调 [PlatformBindings.deepLinkTake] 取 URI）。
final class AplDeepLinkEvent extends AplNativeEvent {
  const AplDeepLinkEvent();
}

// ── 正向调用 ──

extension AplDeepLinkCalls on PlatformBindings {
  /// 注册/注销当前用户的 URI scheme 处理程序（免提权）；[aplOk]=成功。
  int protocolRegister(String scheme) {
    final s = scheme.toNativeUtf8();
    try {
      return _protocolRegister(s);
    } finally {
      malloc.free(s);
    }
  }

  int protocolUnregister(String scheme) {
    final s = scheme.toNativeUtf8();
    try {
      return _protocolUnregister(s);
    } finally {
      malloc.free(s);
    }
  }

  /// 取出一个待处理 deep link URI（无则 null；内部静态缓冲，已即时拷贝）。
  String? deepLinkTake() {
    final out = calloc<AplStringFfi>();
    try {
      if (_deepLinkTakeFn(out) <= 0) return null;
      final ref = out.ref;
      if (ref.data == nullptr || ref.len <= 0) return null;
      return ref.data.cast<Utf8>().toDartString(length: ref.len);
    } finally {
      calloc.free(out);
    }
  }

  /// 次实例转发自身 argv 中的 URI：1=已转发 / 0=无 / <0=错误。
  int deepLinkForward() => _deepLinkForwardFn();
}
