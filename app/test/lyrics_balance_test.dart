// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 普通歌词平衡换行回归：行数不变、各行长度均衡、逐字片段不丢时间轴。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/widgets/player/lyrics_shared/lyrics_balance.dart';

const _style = TextStyle(fontSize: 14);
const _width = 14.0 * 10; // Ahem：每字 14px，一行 10 字。

LyricGroup groupOf(String text, {List<LyricFragment>? fragments}) => LyricGroup(
  original: LyricLine(timeMs: 0, text: text),
  fragments: fragments,
  endMs: 5000,
);

BalancedLyric balance(LyricGroup group) => balanceLyricLine(
  group,
  maxWidth: _width,
  style: _style,
  textScaler: TextScaler.noScaling,
);

void main() {
  test('reallocates break points for a too-short last line without changing the line count', () {
    // 12 字 / 每行 10 字：自然折行是 10 + 2，平衡后应为 6 + 6。
    final group = groupOf('一二三四五六七八九十一二');
    final result = balance(group);

    expect(result.balanced, isTrue);
    final lines = result.text.split('\n');
    expect(lines, hasLength(2));
    expect(lines.map((e) => e.length).toList(), [6, 6]);
    expect(lines.every((e) => e.length <= 10), isTrue);
  });

  test('no rebalance when the last line has 3 characters but the average line width is large', () {
    // 13 字：自然折行 10 + 3，末行 3 / 平均 6.5 ≈ 46%，高于 35% 阈值。
    final group = groupOf('一二三四五六七八九十一二三');
    final result = balance(group);
    expect(result.balanced, isFalse);
  });

  test('natural wrapping is kept when the last line is not too short', () {
    // 14 字：自然折行 10 + 4，末行已超过平均行宽的一半，不再重排。
    final group = groupOf('一二三四五六七八九十一二三四');
    final result = balance(group);
    expect(result.balanced, isFalse);
    expect(result.text, group.original.text);
  });

  test('no change when the text already fits on one line', () {
    final group = groupOf('一二三四五');
    final result = balance(group);
    expect(result.balanced, isFalse);
    expect(result.text, '一二三四五');
  });

  test('latin text splits on words, never inside a word', () {
    // 自然折行末行只有一个 "f"，触发平衡；断点只能落在空格处。
    final group = groupOf('aaaa bbbb ccccc ddddd eeee f');
    final result = balance(group);
    expect(result.balanced, isTrue);
    // 断点只发生在单词之间：把换行还原成空格后与原词序列一致。
    expect(
      result.text.replaceAll('\n', ' ').split(RegExp(r'\s+')),
      group.original.text.split(' '),
    );
    for (final line in result.text.split('\n')) {
      expect(line.trim(), isNotEmpty);
    }
  });

  test('syllable line only breaks between segments and keeps the timeline', () {
    final fragments = <LyricFragment>[
      for (var i = 0; i < 12; i++)
        LyricFragment(
          text: '一二三四五六七八九十一二'[i],
          startMs: i * 200,
          durationMs: 200,
        ),
    ];
    final group = groupOf(
      fragments.map((f) => f.text).join(),
      fragments: fragments,
    );
    final result = balance(group);

    expect(result.balanced, isTrue);
    expect(result.fragments, isNotNull);
    final out = result.fragments!;
    expect(out.where((f) => f.text == '\n'), hasLength(1));
    // 原始 15 个字的起始时间都保留（换行片段除外）。
    final starts = [
      for (final f in out)
        if (f.text != '\n') f.startMs,
    ];
    expect(starts, [for (var i = 0; i < 12; i++) i * 200]);
    expect(result.text.split('\n').map((e) => e.length), [6, 6]);
  });

  test('no pointless hard break when break points match natural wrapping', () {
    // 9 字长单词放不进一行，平衡也无法重新分配，只能选回原断点。
    final group = groupOf('aaaaaaaaa bbbbbbbbb ccccccccc d');
    final result = balance(group);
    expect(result.balanced, isFalse);
    expect(result.text, group.original.text);
  });

  test('lyrics with explicit breaks skip balancing', () {
    final group = groupOf('一二三四五六七八九十\n二三四五');
    final result = balance(group);
    expect(result.balanced, isFalse);
    expect(result.text, group.original.text);
  });
}
