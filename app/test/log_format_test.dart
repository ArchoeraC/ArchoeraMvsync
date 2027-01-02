// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';
import 'package:archoera_mvsync/services/log/log.dart';

void main() {
  test('formatLine matches the spec (timestamp + level + tag)', () {
    final line = Log.formatLine(LogLevel.warn, 'resolver', 'x: y');
    expect(
      line,
      matches(RegExp(r'^\[\d\d:\d\d:\d\d WARN\] \[resolver\] x: y$')),
    );
  });

  test('formatLine omits [tag] when there is no tag', () {
    final line = Log.formatLine(LogLevel.info, null, 'initialize');
    expect(line, matches(RegExp(r'^\[\d\d:\d\d:\d\d INFO\] initialize$')));
  });

  test('an empty tag behaves like no tag in formatLine', () {
    final line = Log.formatLine(LogLevel.error, '', '429 too many requests');
    expect(
      line,
      matches(RegExp(r'^\[\d\d:\d\d:\d\d ERROR\] 429 too many requests$')),
    );
  });
}
