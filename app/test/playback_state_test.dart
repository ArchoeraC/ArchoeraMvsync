// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

library;

import 'package:archoera_mvsync/services/playback/playback_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('copyWith(source: null) explicitly clears source (prerequisite for the player bar collapsing after stop)', () {
    const s = PlaybackState(source: 'http://x', sessionId: 's1');
    final cleared = s.copyWith(source: null);
    expect(cleared.source, isNull);
    // 其他字段不受影响
    expect(cleared.sessionId, 's1');
  });

  test('copyWith keeps the old value when source is omitted', () {
    const s = PlaybackState(source: 'http://x');
    expect(s.copyWith().source, 'http://x');
    expect(s.copyWith(playing: true).source, 'http://x');
    expect(s.copyWith(source: 'http://y').source, 'http://y');
  });

  test('copyWith(sessionId: null) explicitly clears sessionId', () {
    const s = PlaybackState(sessionId: 's1');
    expect(s.copyWith(sessionId: null).sessionId, isNull);
    expect(s.copyWith().sessionId, 's1');
  });
}
