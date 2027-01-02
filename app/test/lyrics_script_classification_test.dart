// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/services/lyrics/lyric_script.dart';
import 'package:archoera_mvsync/services/lyrics/ttml_parser.dart';

void main() {
  group('lyricScriptOf', () {
    test('kana / hangul / han / latin', () {
      expect(lyricScriptOf('僕は強く'), LyricScript.kana);
      expect(lyricScriptOf('東京'), LyricScript.han);
      expect(lyricScriptOf('我要变强'), LyricScript.han);
      expect(lyricScriptOf('안녕하세요'), LyricScript.hangul);
      expect(lyricScriptOf('hello world'), LyricScript.latin);
      expect(lyricScriptOf('123 !?'), LyricScript.empty);
    });
  });

  group('parseLyricGroups assigns lines sharing a timestamp', () {
    test('original first: the second line becomes the translation', () {
      final groups = parseLyricGroups(
        content:
            '[00:01.000]僕は強くならなきゃいけない\n'
            '[00:01.000]必须要让自己变得强大起来\n',
        format: 'lrc',
      );
      expect(groups, hasLength(1));
      expect(groups.single.original.text, '僕は強くならなきゃいけない');
      expect(groups.single.translation, '必须要让自己变得强大起来');
    });

    test('translation first: the line with kana stays original and the Chinese line becomes the translation', () {
      final groups = parseLyricGroups(
        content:
            '[00:01.000]必须要让自己变得强大起来\n'
            '[00:01.000]僕は強くならなきゃいけない\n',
        format: 'lrc',
      );
      expect(groups, hasLength(1));
      expect(groups.single.original.text, '僕は強くならなきゃいけない');
      expect(groups.single.translation, '必须要让自己变得强大起来');
    });

    test('original + translation + romaji: all three lines are assigned with no extra main lyric', () {
      final groups = parseLyricGroups(
        content:
            '[00:01.000]僕は強くならなきゃいけない\n'
            '[00:01.000]I must become stronger\n'
            '[00:01.000]boku wa tsuyoku naranakya ikenai\n',
        format: 'lrc',
      );
      expect(groups, hasLength(1));
      expect(groups.single.original.text, '僕は強くならなきゃいけない');
      expect(groups.single.translation, 'I must become stronger');
      expect(groups.single.romaji, 'boku wa tsuyoku naranakya ikenai');
    });

    test('Chinese song + English translation: the Chinese original is not replaced by English', () {
      final groups = parseLyricGroups(
        content: '[00:01.000]你好世界\n[00:01.000]hello world\n',
        format: 'lrc',
      );
      expect(groups, hasLength(1));
      expect(groups.single.original.text, '你好世界');
      expect(groups.single.translation, 'hello world');
    });

    test('a duplicated translation line in the body is no longer a main lyric when translation is supplied separately', () {
      final groups = parseLyricGroups(
        content:
            '[00:01.000]僕は強くならなきゃいけない\n'
            '[00:01.000]必须要让自己变得强大起来\n'
            '[00:05.000]空を見上げた\n',
        format: 'lrc',
        translation: '[00:01.000]必须要让自己变得强大起来\n',
      );
      expect(groups, hasLength(2));
      expect(groups[0].original.text, '僕は強くならなきゃいけない');
      expect(groups[0].translation, '必须要让自己变得强大起来');
    });

    test('with translation supplied separately and romaji in the body, the latin line counts as romanization instead of replacing the translation', () {
      final groups = parseLyricGroups(
        content:
            '[00:01.000]僕は強くならなきゃいけない\n'
            '[00:01.000]boku wa tsuyoku naranakya ikenai\n',
        format: 'lrc',
        translation: '[00:01.000]必须要让自己变得强大起来\n',
      );
      expect(groups, hasLength(1));
      expect(groups.single.original.text, '僕は強くならなきゃいけない');
      expect(groups.single.translation, '必须要让自己变得强大起来');
      expect(groups.single.romaji, 'boku wa tsuyoku naranakya ikenai');
    });

    test('two Japanese originals at the same timestamp (duet) both stay main lines', () {
      final groups = parseLyricGroups(
        content: '[00:01.000]僕は強く\n[00:01.000]君を守る\n',
        format: 'lrc',
      );
      expect(groups, hasLength(2));
      expect(groups[0].original.text, '僕は強く');
      expect(groups[0].translation, isNull);
      expect(groups[1].original.text, '君を守る');
      expect(groups[1].translation, isNull);
    });

    test('background vocal lines are not assigned', () {
      final groups = parseLyricGroups(
        content:
            '[00:01.000]僕は強く（和声）\n'
            '[00:01.000]必须要让自己变得强大起来\n',
        format: 'lrc',
      );
      expect(groups, hasLength(2));
      expect(groups[0].original.text, '僕は強く');
      expect(groups[0].translation, '必须要让自己变得强大起来');
      expect(groups[1].isBG, isTrue);
      expect(groups[1].original.text, '和声');
    });
  });

  group('parseTtmlLyrics assigns multiple paragraphs sharing a timestamp', () {
    String wrap(String body) =>
        '<tt xmlns="http://www.w3.org/ns/ttml"><body><div>$body</div></body></tt>';

    test('a paragraph-level x-translation (placed before the body) attaches to the body line', () {
      final groups = parseTtmlLyrics(
        wrap(
          '<p begin="1s" end="3s" ttm:role="x-translation">我要变强</p>'
          '<p begin="1s" end="3s">僕は強く</p>',
        ),
      );
      expect(groups, hasLength(1));
      expect(groups.single.original.text, '僕は強く');
      expect(groups.single.translation, '我要变强');
    });

    test('two role-less <p> elements (Chinese first): the one with kana is still the original', () {
      final groups = parseTtmlLyrics(
        wrap(
          '<p begin="1s" end="3s">我要变强</p>'
          '<p begin="1s" end="3s">僕は強く</p>',
        ),
      );
      expect(groups, hasLength(1));
      expect(groups.single.original.text, '僕は強く');
      expect(groups.single.translation, '我要变强');
    });

    test('two Japanese <p> at the same timestamp both stay main lines', () {
      final groups = parseTtmlLyrics(
        wrap(
          '<p begin="1s" end="3s">僕は強く</p>'
          '<p begin="1s" end="3s">君を守る</p>',
        ),
      );
      expect(groups, hasLength(2));
      expect(groups[0].original.text, '僕は強く');
      expect(groups[1].original.text, '君を守る');
    });

    test('a <p> holding only an x-translation sub-span produces no empty main line', () {
      final groups = parseTtmlLyrics(
        wrap(
          '<p begin="1s" end="3s">'
          '<span ttm:role="x-translation">我要变强</span></p>'
          '<p begin="1s" end="3s">僕は強く</p>',
        ),
      );
      expect(groups, hasLength(1));
      expect(groups.single.original.text, '僕は強く');
      expect(groups.single.translation, '我要变强');
    });

    test('a paragraph-level x-bg becomes a background line without a translation', () {
      final groups = parseTtmlLyrics(
        wrap(
          '<p begin="1s" end="3s">僕は強く</p>'
          '<p begin="1s" end="3s" ttm:role="x-bg">（和声）</p>',
        ),
      );
      expect(groups, hasLength(2));
      expect(groups[0].isBG, isFalse);
      expect(groups[1].isBG, isTrue);
      expect(groups[1].translation, isNull);
    });
  });
}
