// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Linux「以 X11 启动」偏好：标记文件读写与容错。
///
/// 该偏好由原生 runner 在 GTK 初始化**之前**读取，写坏了就等于「下次起不来」，
/// 因此这里覆盖：正常写入、清除、未知内容、不可写目录。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/platform/linux_backend.dart';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('archoera-linux-backend-');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('默认（无标记文件）= auto', () {
    expect(linuxBackendPreference(dataDir: dir.path), linuxBackendAuto);
  });

  test('写入 x11：文件内容可读且偏好为 x11', () {
    expect(setLinuxBackendPreference(linuxBackendX11, dataDir: dir.path), isTrue);
    final path = linuxBackendMarkerPath(dir.path);
    expect(File(path).readAsStringSync().trim(), linuxBackendX11);
    expect(linuxBackendPreference(dataDir: dir.path), linuxBackendX11);
  });

  test('写回 auto：标记文件被删除，偏好回到 auto', () {
    setLinuxBackendPreference(linuxBackendX11, dataDir: dir.path);
    expect(setLinuxBackendPreference(linuxBackendAuto, dataDir: dir.path), isTrue);
    expect(File(linuxBackendMarkerPath(dir.path)).existsSync(), isFalse);
    expect(linuxBackendPreference(dataDir: dir.path), linuxBackendAuto);
  });

  test('未知内容按 auto 处理（不因为脏文件强制 X11）', () {
    File(linuxBackendMarkerPath(dir.path)).writeAsStringSync('wayland\n');
    expect(linuxBackendPreference(dataDir: dir.path), linuxBackendAuto);
  });

  test('大小写 / 尾随空白容错', () {
    File(linuxBackendMarkerPath(dir.path)).writeAsStringSync('  X11  \n');
    expect(linuxBackendPreference(dataDir: dir.path), linuxBackendX11);
  });

  test('auto 在文件本就不存在时也返回 true（幂等）', () {
    expect(setLinuxBackendPreference(linuxBackendAuto, dataDir: dir.path), isTrue);
  });

  test('写入失败时返回 false 而不是抛异常', () {
    // 标记路径被同名目录占住：原子写必然失败。
    Directory(linuxBackendMarkerPath(dir.path)).createSync(recursive: true);
    expect(setLinuxBackendPreference(linuxBackendX11, dataDir: dir.path), isFalse);
    expect(linuxBackendPreference(dataDir: dir.path), linuxBackendAuto);
  });

  test('当前后端判定只给出 x11 / wayland / null', () {
    expect(linuxActiveBackend(), anyOf(isNull, 'x11', 'wayland'));
  });
}