// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// v7 歌词墙平衡换行回归：主行 / 译文按行数不变重新分配断点，
/// 逐字行只在片段之间插入换行且保留时间轴。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_v7/lyrics_balance_cache.dart';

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

  V7BalancedGroup balance(LyricGroup group, {bool showTranslation = false}) =>
      buildV7Balance(
        group,
        fontSize: _fontSize,
        fontFamily: null,
        fontWeight: FontWeight.w600,
        maxWidth: _width,
        showTranslation: showTranslation,
        showRomanization: false,
      );

  test('超长主行均分且末行不只剩一个字', () {
    final result = balance(groupOf('一二三四五六七八九十一二三四五'));
    final rows = result.main.text.split('\n');
    expect(rows, hasLength(2));
    expect(rows.map((e) => e.length).toList(), [7, 8]);
    expect(rows.every((e) => e.length <= 10), isTrue);
  });

  test('逐字行在片段之间插入换行并保留起始时间', () {
    const text = '一二三四五六七八九十一二三四五';
    final fragments = <LyricFragment>[
      for (var i = 0; i < text.length; i++)
        LyricFragment(text: text[i], startMs: i * 200, durationMs: 200),
    ];
    final result = balance(groupOf(text, fragments: fragments));

    expect(result.main.text.split('\n').map((e) => e.length), [7, 8]);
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

  test('译文与主行分别平衡，显式关闭时不产出子行', () {
    const text = '一二三四五六七八九十一二三四五';
    final group = groupOf(text, translation: text);
    final shown = balance(group, showTranslation: true);
    expect(shown.translation, isNotNull);
    expect(shown.translation!.text.split('\n').map((e) => e.length), [7, 8]);

    final hidden = balance(group);
    expect(hidden.translation, isNull);
  });

  test('放得下的行与显式换行不参与平衡', () {
    expect(balance(groupOf('一二三四五')).main.text, '一二三四五');
    expect(balance(groupOf('一二三四五六七八九十\n二三四五')).main.text, '一二三四五六七八九十\n二三四五');
  });

  test('缓存按 key 复用并按可见窗口淘汰', () {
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
