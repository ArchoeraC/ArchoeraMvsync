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

  test('default (no marker file) = auto', () {
    expect(linuxBackendPreference(dataDir: dir.path), linuxBackendAuto);
  });

  test('write x11: file content is readable and preference is x11', () {
    expect(setLinuxBackendPreference(linuxBackendX11, dataDir: dir.path), isTrue);
    final path = linuxBackendMarkerPath(dir.path);
    expect(File(path).readAsStringSync().trim(), linuxBackendX11);
    expect(linuxBackendPreference(dataDir: dir.path), linuxBackendX11);
  });

  test('write back auto: marker file removed and preference returns to auto', () {
    setLinuxBackendPreference(linuxBackendX11, dataDir: dir.path);
    expect(setLinuxBackendPreference(linuxBackendAuto, dataDir: dir.path), isTrue);
    expect(File(linuxBackendMarkerPath(dir.path)).existsSync(), isFalse);
    expect(linuxBackendPreference(dataDir: dir.path), linuxBackendAuto);
  });

  test('unknown content treated as auto (a dirty file does not force X11)', () {
    File(linuxBackendMarkerPath(dir.path)).writeAsStringSync('wayland\n');
    expect(linuxBackendPreference(dataDir: dir.path), linuxBackendAuto);
  });

  test('tolerates case / trailing whitespace', () {
    File(linuxBackendMarkerPath(dir.path)).writeAsStringSync('  X11  \n');
    expect(linuxBackendPreference(dataDir: dir.path), linuxBackendX11);
  });

  test('auto also returns true when the file never existed (idempotent)', () {
    expect(setLinuxBackendPreference(linuxBackendAuto, dataDir: dir.path), isTrue);
  });

  test('write failure returns false instead of throwing', () {
    // 标记路径被同名目录占住：原子写必然失败。
    Directory(linuxBackendMarkerPath(dir.path)).createSync(recursive: true);
    expect(setLinuxBackendPreference(linuxBackendX11, dataDir: dir.path), isFalse);
    expect(linuxBackendPreference(dataDir: dir.path), linuxBackendAuto);
  });

  test('current backend resolution only yields x11 / wayland / null', () {
    expect(linuxActiveBackend(), anyOf(isNull, 'x11', 'wayland'));
  });
}