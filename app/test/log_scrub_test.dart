// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';
import 'package:archoera_mvsync/services/log/log.dart';

void main() {
  test('scrub masks long sensitive keys in name=value form', () {
    final out = Log.scrub('GET /x?access_token=SECRET123&foo=bar');
    expect(out.contains('SECRET123'), isFalse);
    expect(out.contains('foo=bar'), isTrue);
    expect(out.contains('access_token='), isTrue);
  });

  test('scrub masks header style key: value up to end of line', () {
    final out = Log.scrub('Authorization: Bearer TOPSEKRIT');
    expect(out.contains('TOPSEKRIT'), isFalse);
    expect(out.contains('Bearer'), isFalse);
    expect(out.startsWith('Authorization: '), isTrue);
  });

  test('scrub masks Subsonic single-letter query keys t/s/p', () {
    final out = Log.scrub(
      'GET /rest/stream?u=alice&t=deadbeef&s=cafe&v=1.16.1',
    );
    expect(out.contains('deadbeef'), isFalse);
    expect(out.contains('cafe'), isFalse);
    expect(out.contains('u=alice'), isTrue);
    expect(out.contains('v=1.16.1'), isTrue);
    expect(out.contains('?u=alice&t='), isTrue);
  });

  test('scrub masks the ?p= value', () {
    final out = Log.scrub('?p=hunter2');
    expect(out.contains('hunter2'), isFalse);
    expect(out.contains('p='), isTrue);
  });

  test('scrub masks the URL-encoded &s= value', () {
    final out = Log.scrub('x=1&s=A%2Bc');
    expect(out.contains('A%2Bc'), isFalse);
    expect(out.contains('x=1'), isTrue);
    expect(out.contains('&s='), isTrue);
  });

  test('scrub does not touch single-letter keys in plain text', () {
    const prose = 'step=1 top=2 map=3 t=4';
    expect(Log.scrub(prose), prose);
  });

  test('scrub keeps left boundary semantics (mytoken not masked)', () {
    final out = Log.scrub('mytoken=keepme');
    expect(out.contains('keepme'), isTrue);
  });

  test('scrub is idempotent', () {
    final once = Log.scrub('?p=hunter2&t=deadbeef');
    expect(Log.scrub(once), once);
  });

  // ── 对抗性用例（注入攻击：绕过尝试不得泄露）──
  group('short-key masking adversarial cases', () {
    test('space / tab separated bypass is still masked', () {
      expect(Log.scrub('?t =pw123').contains('pw123'), isFalse);
      expect(Log.scrub('?t\t=pw123').contains('pw123'), isFalse);
    });

    test('uppercase keys are still masked', () {
      final out = Log.scrub('?T=ABCdef&S=salt42');
      expect(out.contains('ABCdef'), isFalse);
      expect(out.contains('salt42'), isFalse);
    });

    test('mid-URL (not line start) is still masked', () {
      final out = Log.scrub('open https://h/rest?u=u&t=deadbeef&s=cafe ok');
      expect(out.contains('deadbeef'), isFalse);
      expect(out.contains('cafe'), isFalse);
    });

    test('two-letter keys ts/ps do not match (non single-letter keys are not masked)', () {
      expect(Log.scrub('x-ts=abc'), 'x-ts=abc');
    });

    test('plain text is not touched', () {
      const prose = 'the t value is 1 and s value is 2';
      expect(Log.scrub(prose), prose);
    });
  });
}
