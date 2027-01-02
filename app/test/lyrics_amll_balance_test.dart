// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// AMLL 歌词墙平衡换行回归：主行 / 译文按行数不变重新分配断点，
/// 逐字行只在片段之间插入换行且保留时间轴。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_shared/lyrics_balance_cache.dart';

const _fontSize = 14.0;
const _width = 140.0; // Ahem：每字 14px，一行 10 字。

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  LyricGroup groupOf(
    String text, {
    String? translation,
    List<LyricFragment>? fragments,
  }) => LyricGroup(
    original: LyricLine(timeMs: 0, text: text),
    translation: translation,
    fragments: fragments,
    endMs: 5000,
  );

  LyricsBalancedGroup balance(LyricGroup group, {bool showTranslation = false}) =>
      buildLyricsBalance(
        group,
        fontSize: _fontSize,
        fontFamily: null,
        fontWeight: FontWeight.w600,
        maxWidth: _width,
        showTranslation: showTranslation,
        showRomanization: false,
      );

  test('short last line is split evenly and does not leave a single character', () {
    final result = balance(groupOf('一二三四五六七八九十一二'));
    final rows = result.main.text.split('\n');
    expect(rows, hasLength(2));
    expect(rows.map((e) => e.length).toList(), [6, 6]);
    expect(rows.every((e) => e.length <= 10), isTrue);
  });

  test('natural wrapping is kept when the last line is not too short', () {
    final result = balance(groupOf('一二三四五六七八九十一二三四'));
    expect(result.main.text, '一二三四五六七八九十一二三四');
  });

  test('syllable line inserts breaks between segments and keeps the start time', () {
    const text = '一二三四五六七八九十一二';
    final fragments = <LyricFragment>[
      for (var i = 0; i < text.length; i++)
        LyricFragment(text: text[i], startMs: i * 200, durationMs: 200),
    ];
    final result = balance(groupOf(text, fragments: fragments));

    expect(result.main.text.split('\n').map((e) => e.length), [6, 6]);
    final out = result.main.fragments!;
    expect(out.where((f) => f.text == '\n'), hasLength(1));
    expect(
      [
        for (final f in out)
          if (f.text != '\n') f.startMs,
      ],
      [for (var i = 0; i < text.length; i++) i * 200],
    );
  });

  test('translation is balanced separately from the main line and no sub-line is produced when explicitly off', () {
    const text = '一二三四五六七八九十一二';
    // 译文用小字号，自然折行是 14 + 1，末行过短才会触发平衡。
    const translation = '一二三四五六七八九十一二三四五';
    final group = groupOf(text, translation: translation);
    final shown = balance(group, showTranslation: true);
    expect(shown.main.text.split('\n').map((e) => e.length), [6, 6]);
    expect(shown.translation, isNotNull);
    expect(shown.translation!.text.split('\n'), hasLength(2));

    final hidden = balance(group);
    expect(hidden.translation, isNull);
  });

  test('lines that fit and explicit breaks skip balancing', () {
    expect(balance(groupOf('一二三四五')).main.text, '一二三四五');
    expect(balance(groupOf('一二三四五六七八九十\n二三四五')).main.text, '一二三四五六七八九十\n二三四五');
  });

  test('cache is reused by key and evicted by visible window', () {
    final cache = LyricsBalanceCache();
    final group = groupOf('一二三四五六七八九十一二三四五');
    const key = 'same-key';
    final first = cache.obtain(0, key, () => balance(group));
    final again = cache.obtain(0, key, () => balance(group));
    expect(identical(first, again), isTrue);
    expect(cache.entryCount, 1);

    cache.pruneTo({1});
    expect(cache.entryCount, 0);
  });
}
