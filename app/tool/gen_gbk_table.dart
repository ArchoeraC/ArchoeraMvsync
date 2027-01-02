// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 生成 GBK 解码表源文件 `lib/apis/kuwo/core/gbk_table.dart`。
///
/// Dart 标准库只有 UTF-8 / Latin-1，而酷我歌词正文是 GBK。这里在**开发机**上
/// 借助系统 `iconv` 把 GBK 码位表导出成纯 Dart 常量（运行时零依赖、零外部进程，
/// 也不引入第三方包）。用法（`app/` 目录）：
///
/// ```bash
/// dart run tool/gen_gbk_table.dart
/// ```
///
/// 表格式：`lead` 区（0x81–0xFE）× `trail` 区（0x40–0xFE）二维，行优先存
/// Unicode 码点；0 表示该位无字符。生成物勿手改。
library;

import 'dart:convert';
import 'dart:io';

const String _output = 'lib/apis/kuwo/core/gbk_table.dart';

final List<int> _leads = [for (var b = 0x81; b <= 0xFE; b++) b];
final List<int> _trails = [for (var b = 0x40; b <= 0xFE; b++) b];

Future<void> main(List<String> args) async {
  // 逐行喂 iconv：每个字节对一行，输出即对应字符（未定义码位输出原字节或空行）。
  final rows = <List<int>>[];
  for (final lead in _leads) {
    final row = List<int>.filled(_trails.length, 0);
    for (var i = 0; i < _trails.length; i++) {
      row[i] = await _lookup(lead, _trails[i]);
    }
    rows.add(row);
    if (lead % 16 == 0) stderr.writeln('…0x${lead.toRadixString(16)}');
  }

  final sb = StringBuffer()
    ..writeln('// ArchoeraMvsync UI')
    ..writeln('// Copyright (C) 2026 Archoera && BetaStudio2')
    ..writeln('// SPDX-License-Identifier: AGPL-3.0-or-later')
    ..writeln()
    ..writeln('/// GBK 码位表（生成物，**勿手改**）——见 `tool/gen_gbk_table.dart`。')
    ..writeln('library;')
    ..writeln()
    ..writeln('/// 首字节（lead）最小值。')
    ..writeln('const int kGbkLeadMin = 0x${_leads.first.toRadixString(16)};')
    ..writeln()
    ..writeln('/// 尾字节（trail）最小值。')
    ..writeln('const int kGbkTrailMin = 0x${_trails.first.toRadixString(16)};')
    ..writeln()
    ..writeln('/// 尾字节（trail）总数。')
    ..writeln('const int kGbkTrailCount = ${_trails.length};')
    ..writeln()
    ..writeln('/// 行优先存储的 Unicode 码点（0 = 未定义）。')
    ..writeln('const List<int> kGbkTable = <int>[');
  for (final row in rows) {
    sb
      ..write('  ')
      ..write(row.join(', '))
      ..writeln(',');
  }
  sb.writeln('];');
  File(_output).writeAsStringSync(sb.toString());
  stdout.writeln('wrote $_output (${rows.length} rows)');
}

/// 用 iconv 把一个 GBK 字节对转成 Unicode 码点（未定义 → 0）。
Future<int> _lookup(int lead, int trail) async {
  final proc = await Process.start('iconv', ['-f', 'GBK', '-t', 'UTF-8']);
  proc.stdin.add([lead, trail]);
  await proc.stdin.close();
  final out = await proc.stdout.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
  await proc.stderr.drain<void>();
  final code = await proc.exitCode;
  if (code != 0 || out.isEmpty) return 0;
  final text = utf8.decode(out, allowMalformed: true);
  if (text.isEmpty) return 0;
  return text.runes.first;
}
