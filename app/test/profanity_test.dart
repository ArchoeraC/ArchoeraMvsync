// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 解锁脏话（语义化重建）单元测试。
library;

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/services/lyrics/profanity.dart';

void main() {
  group('unmaskProfanity pattern rebuild', () {
    test('common masking shapes restore the original word', () {
      expect(unmaskProfanity('f**k'), 'fuck');
      expect(unmaskProfanity('s**t'), 'shit');
      expect(unmaskProfanity('sh*t'), 'shit');
      expect(unmaskProfanity('sh**'), 'shit');
      expect(unmaskProfanity('b***h'), 'bitch');
      expect(unmaskProfanity('c**t'), 'cunt');
      expect(unmaskProfanity('c**k'), 'cock');
      expect(unmaskProfanity('co**'), 'cock');
      expect(unmaskProfanity('d**k'), 'dick');
      expect(unmaskProfanity('d**n'), 'damn');
      expect(unmaskProfanity('as*'), 'ass');
      expect(unmaskProfanity('a**hole'), 'asshole');
      expect(unmaskProfanity('a**'), 'ass');
      expect(unmaskProfanity('w***e'), 'whore');
      expect(unmaskProfanity('n***a'), 'nigga');
      expect(unmaskProfanity('s**ker'), 'sucker');
      expect(unmaskProfanity('f**king'), 'fucking');
      expect(unmaskProfanity('motherf***er'), 'motherfucker');
    });

    test('an asterisk run covers the whole chunk (variable mask length)', () {
      expect(unmaskProfanity('as**le'), 'asshole');
      expect(unmaskProfanity('a**hole'), 'asshole');
      expect(unmaskProfanity('m*therf*cker'), 'motherfucker');
    });

    test('the more common candidate wins when a pattern has several', () {
      // s??t 同时匹配 shit / slut，词典顺序取 shit。
      expect(unmaskProfanity('s**t'), 'shit');
    });

    test('keeps the original segment casing', () {
      expect(unmaskProfanity('F**k'), 'Fuck');
      expect(unmaskProfanity('F**K'), 'FUCK');
      expect(unmaskProfanity('S**t happens'), 'Shit happens');
    });

    test('embedded in sentences / punctuation / syllable segments', () {
      expect(unmaskProfanity('What the f**k!'), 'What the fuck!');
      expect(unmaskProfanity('no sh*t, really?'), 'no shit, really?');
      expect(unmaskProfanity('b***h!'), 'bitch!');
    });

    test('ambiguous or non-profane text is left as-is', () {
      expect(unmaskProfanity('****'), '****');
      expect(unmaskProfanity('h***o'), 'h***o'); // hello 不在词典
      expect(unmaskProfanity('blah blah'), 'blah blah');
      expect(unmaskProfanity(''), '');
      expect(unmaskProfanity('no stars here'), 'no stars here');
    });

    test('idempotent: running the restore again changes nothing', () {
      expect(unmaskProfanity('fuck'), 'fuck');
      expect(
        unmaskProfanity(unmaskProfanity('What the f**k')),
        'What the fuck',
      );
    });
  });

  group('unmaskProfanity extensions: mask characters and dictionaries', () {
    test('full-width / variant mask characters', () {
      expect(unmaskProfanity('f＊＊k'), 'fuck');
      expect(unmaskProfanity('s＊＊t'), 'shit');
      expect(unmaskProfanity('f××k'), 'fuck');
      expect(unmaskProfanity('b＊＊＊h'), 'bitch');
      expect(unmaskProfanity('f∗∗k'), 'fuck'); // U+2217
      expect(unmaskProfanity('f✱✱k'), 'fuck'); // U+2731
    });

    test('full-width alphanumerics are normalized', () {
      expect(unmaskProfanity('ｆ＊ｃｋ'), 'fuck');
      expect(unmaskProfanity('Ｆ＊＊Ｋ'), 'FUCK');
    });

    test('extended dictionary', () {
      expect(unmaskProfanity('b*llocks'), 'bollocks');
      expect(unmaskProfanity('t*sser'), 'tosser');
      expect(unmaskProfanity('w*nker'), 'wanker');
      expect(unmaskProfanity('n*ghtcore'), 'n*ghtcore'); // 非脏话保持原样
    });
  });
}
