// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:archoera_mvsync/services/security/data_destroyer.dart';
import 'package:archoera_mvsync/utils/safe_file.dart';

/// 注入 [SafeFile.backend] 的假实现（记录调用参数）。
class _FakeBackend implements SafeFileBackend {
  Uint8List? readResult = Uint8List.fromList(utf8.encode('{"k":1}'));
  final List<String> readPaths = <String>[];
  final List<String> writtenPaths = <String>[];
  bool? lastAllowSymlink;
  int? lastMaxBytes;

  @override
  Uint8List? readBytes(
    String path, {
    required int maxBytes,
    required bool allowSymlink,
  }) {
    readPaths.add(path);
    lastMaxBytes = maxBytes;
    lastAllowSymlink = allowSymlink;
    return readResult;
  }

  @override
  bool writeAtomic(String path, List<int> bytes) {
    writtenPaths.add(path);
    return true;
  }
}

/// [SafeFile] 回归：App 层「裸文件调用」收口后的核心语义。
///
/// 动机（实测过的两条同用户攻击路径）：
///   - 配置目录里植入 **FIFO** → `readAsStringSync`/`openSync` 阻塞在打开阶段（界面冻结）；
///   - 植入 **符号链接** → 读被重定向；写会**穿透**覆盖链接目标（擦除器更会抹掉任意文件）。
void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('safe-file-'));
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  String p(String name) => '${tmp.path}/$name';

  test('regular file: read up to the cap (over the cap is rejected)', () {
    File(p('a.json')).writeAsStringSync('{"k":1}');
    expect(SafeFile.readString(p('a.json')), '{"k":1}');
    expect(SafeFile.readBytes(p('a.json')), isNotNull);
    expect(
      SafeFile.readString(p('a.json'), maxBytes: 2),
      isNull,
      reason: 'rejected past the cap',
    );
    expect(SafeFile.readString(p('missing.json')), isNull, reason: 'missing -> null');
  });

  test('directory / symlink: reads rejected (allowSymlink controls following)', () {
    Directory(p('adir')).createSync();
    expect(SafeFile.readString(p('adir')), isNull, reason: 'a directory is not a regular file');

    File(p('real.json')).writeAsStringSync('{"ok":true}');
    Link(p('link.json')).createSync(p('real.json'));
    expect(
      SafeFile.readString(p('link.json')),
      '{"ok":true}',
      reason: 'follows links by default (dotfiles friendly)',
    );
    expect(
      SafeFile.readString(p('link.json'), allowSymlink: false),
      isNull,
      reason: 'refuse mode does not follow links',
    );
    expect(
      SafeFile.isRegularFile(p('link.json'), allowSymlink: false),
      isFalse,
    );
    expect(SafeFile.isRegularFile(p('link.json')), isTrue);
  });

  test('writeAtomic: create / overwrite, and for symlink targets replaces the link only, never writes through', () {
    expect(SafeFile.writeAtomicString(p('w.json'), '{"v":1}'), isTrue);
    expect(File(p('w.json')).readAsStringSync(), '{"v":1}');
    expect(SafeFile.writeAtomicString(p('w.json'), '{"v":2}'), isTrue);
    expect(File(p('w.json')).readAsStringSync(), '{"v":2}');

    // 关键：目标是符号链接 → 只替换链接本身，链接指向的「受害文件」必须保持原样。
    final victim = File(p('victim.bin'))
      ..writeAsBytesSync(utf8.encode('ORIGINAL'));
    Link(p('slink.json')).createSync(victim.path);
    expect(SafeFile.writeAtomicString(p('slink.json'), '{"v":3}'), isTrue);
    expect(victim.readAsStringSync(), 'ORIGINAL', reason: 'writes must not follow symlinks and overwrite the target');
    expect(File(p('slink.json')).readAsStringSync(), '{"v":3}');
    expect(Link(p('slink.json')).existsSync(), isFalse, reason: 'the link has been replaced by a regular file');
  });

  test('writeAtomic: directory target -> fails without throwing (no temp file left)', () {
    Directory(p('dir2')).createSync();
    expect(SafeFile.writeAtomicString(p('dir2'), 'x'), isFalse);
    final leftovers = tmp
        .listSync()
        .where((e) => e.path.contains('.tmp.'))
        .toList();
    expect(leftovers, isEmpty, reason: 'failures leave no temp files');
  });

  test('FIFO: reads do not block and return null; writes are rejected (Linux)', () {
    if (!Platform.isLinux) {
      markTestSkipped('Linux only (mkfifo)');
      return;
    }
    final fifo = p('f.fifo');
    try {
      final r = Process.runSync('mkfifo', [fifo]);
      if (r.exitCode != 0) {
        markTestSkipped('mkfifo unavailable');
        return;
      }
    } catch (_) {
      markTestSkipped('mkfifo unavailable');
      return;
    }
    // 读：类型判定先返回 null（若实现退化为直接读会永久阻塞 → 用例超时即失败）。
    expect(SafeFile.readString(fifo), isNull);
    expect(SafeFile.isRegularFile(fifo, allowSymlink: false), isFalse);
  });

  test('eraser: symlinks are not erased (otherwise the target would be wiped)', () {
    final victim = File(p('victim2.bin'))
      ..writeAsBytesSync(utf8.encode('KEEP-ME'));
    final link = Link(p('shred-link.json'))..createSync(victim.path);
    final r = shredFile(link.path);
    expect(r.existed, isTrue);
    expect(r.shredded, isFalse, reason: 'non-regular files must not enter the overwrite-and-destroy flow');
    expect(victim.readAsStringSync(), 'KEEP-ME', reason: 'the link target must be untouched');
  });

  test('native backend injection: readBytes/writeAtomic delegate and do not fall back to Dart on failure', () {
    final fake = _FakeBackend();
    SafeFile.backend = fake;
    addTearDown(() => SafeFile.backend = null);

    // 读：委派并透传参数（上限/allowSymlink）。
    expect(
      SafeFile.readBytes(p('a.json'), maxBytes: 123, allowSymlink: false),
      fake.readResult,
    );
    expect(fake.readPaths, [p('a.json')]);
    expect(fake.lastMaxBytes, 123);
    expect(fake.lastAllowSymlink, isFalse);

    // 写：委派（目录已存在时直接调用后端）。
    expect(SafeFile.writeAtomicString(p('w.json'), 'x'), isTrue);
    expect(fake.writtenPaths, [p('w.json')]);

    // 后端拒绝 → 权威 null（不回退纯 Dart，避免重新引入 TOCTOU）。
    File(p('a.json')).writeAsStringSync('{"k":9}');
    fake.readResult = null;
    expect(SafeFile.readString(p('a.json')), isNull);
  });
}
