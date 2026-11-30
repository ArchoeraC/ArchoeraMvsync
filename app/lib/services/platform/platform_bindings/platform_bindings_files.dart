// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// 安全文件原语与路径定位（`apl_file_*`、`apl_reveal_path`）。
part of '../platform_bindings.dart';

// ── 函数签名 ──

typedef _AplRevealPathC = Int32 Function(Pointer<Utf8> path);
typedef _AplFileReadC = Int32 Function(
  Pointer<Utf8> path,
  Int32 allowSymlink,
  Int64 maxBytes,
  Pointer<Uint8> out,
  Pointer<Size> inoutLen,
);
typedef _AplFileWriteAtomicC = Int32 Function(
  Pointer<Utf8> path,
  Pointer<Uint8> data,
  Size len,
);
typedef _AplRevealPathD = int Function(Pointer<Utf8> path);
typedef _AplFileReadD = int Function(
  Pointer<Utf8> path,
  int allowSymlink,
  int maxBytes,
  Pointer<Uint8> out,
  Pointer<Size> inoutLen,
);
typedef _AplFileWriteAtomicD = int Function(
  Pointer<Utf8> path,
  Pointer<Uint8> data,
  int len,
);

// ── 正向调用 ──

extension AplFileCalls on PlatformBindings {
  /// 在系统文件管理器中定位路径（文件→打开所在目录并选中；目录→打开）。
  int revealPath(String path) {
    final p = path.toNativeUtf8();
    try {
      return _revealPath(p);
    } finally {
      malloc.free(p);
    }
  }

  /// 安全文件读取（原生 `open(2)`，`apl_file_*`）：探测大小 → 读满。
  /// 非普通文件 / 超限 / 不存在 / 失败返回 null；空文件返回空 [Uint8List]。
  Uint8List? fileReadBytes(
    String path, {
    required int maxBytes,
    required bool allowSymlink,
  }) {
    final p = path.toNativeUtf8();
    final len = calloc<Size>();
    try {
      final allow = allowSymlink ? 1 : 0;
      // 第一段：探测大小（out == nullptr）。
      if (_fileRead(p, allow, maxBytes, nullptr, len) != aplOk) return null;
      final size = len.value;
      if (size == 0) return Uint8List(0);
      final buf = malloc.allocate<Uint8>(size);
      try {
        len.value = size;
        if (_fileRead(p, allow, maxBytes, buf, len) != aplOk) return null;
        return Uint8List.fromList(buf.asTypedList(len.value));
      } finally {
        malloc.free(buf);
      }
    } finally {
      calloc.free(len);
      malloc.free(p);
    }
  }

  /// 安全原子写（原生临时名 + rename）；返回是否成功。
  bool fileWriteAtomic(String path, List<int> bytes) {
    final p = path.toNativeUtf8();
    final buf = bytes.isEmpty ? nullptr : malloc.allocate<Uint8>(bytes.length);
    try {
      if (buf != nullptr) buf.asTypedList(bytes.length).setAll(0, bytes);
      return _fileWriteAtomic(p, buf, bytes.length) == aplOk;
    } finally {
      if (buf != nullptr) malloc.free(buf);
      malloc.free(p);
    }
  }
}
