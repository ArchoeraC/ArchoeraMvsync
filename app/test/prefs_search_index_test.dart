// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/stores/app_prefs.dart';

/// 本地曲库搜索索引偏好（总开关 / `.lrc` 子开关）默认值与写入。
void main() {
  group('local search index switches (off by default, design doc §2.4)', () {
    test('default: master switch off and the .lrc sub-switch off', () {
      final prefs = AppPrefs();
      expect(prefs.enableLocalSearchIndex, isFalse);
      expect(prefs.indexLrc, isFalse);
      expect(prefs.romajiLyrics, isFalse);
      expect(prefs.initialsLyrics, isFalse, reason: 'lyrics initials are off by default (T3.4 V4)');
    });

    test('copyWithSearchIndex round-trips the master switch', () {
      final on = AppPrefs().copyWithSearchIndex(enabled: true);
      expect(on.enableLocalSearchIndex, isTrue);
      expect(on.indexLrc, isFalse, reason: 'unaffected when indexLrc is omitted');
      final off = on.copyWithSearchIndex(enabled: false);
      expect(off.enableLocalSearchIndex, isFalse);
    });

    test('copyWithSearchIndex round-trips the .lrc sub-switch', () {
      final prefs = AppPrefs().copyWithSearchIndex(
        enabled: true,
        indexLrc: true,
      );
      expect(prefs.enableLocalSearchIndex, isTrue);
      expect(prefs.indexLrc, isTrue);
    });

    test('copyWithSearchIndex round-trips the lyrics romaji sub-switch', () {
      final prefs = AppPrefs().copyWithSearchIndex(
        enabled: true,
        romajiLyrics: true,
      );
      expect(prefs.romajiLyrics, isTrue);
      expect(prefs.indexLrc, isFalse, reason: 'unaffected when indexLrc is omitted');
      final same = prefs.copyWithSearchIndex();
      expect(same.romajiLyrics, isTrue, reason: 'omitted fields stay unchanged');
    });

    test('copyWithSearchIndex round-trips the lyrics initials sub-switch', () {
      final prefs = AppPrefs().copyWithSearchIndex(
        enabled: true,
        initialsLyrics: true,
      );
      expect(prefs.initialsLyrics, isTrue);
      expect(prefs.romajiLyrics, isFalse, reason: 'unaffected when romajiLyrics is omitted');
      final same = prefs.copyWithSearchIndex();
      expect(same.initialsLyrics, isTrue, reason: 'omitted fields stay unchanged');
      final off = prefs.copyWithSearchIndex(initialsLyrics: false);
      expect(off.initialsLyrics, isFalse);
      expect(off.enableLocalSearchIndex, isTrue, reason: 'the remaining fields stay unchanged');
    });

    test('copyWithSearchIndex round-trip: omitted fields stay unchanged', () {
      final on = AppPrefs().copyWithSearchIndex(enabled: true, indexLrc: true);
      final same = on.copyWithSearchIndex();
      expect(same.enableLocalSearchIndex, isTrue);
      expect(same.indexLrc, isTrue);
      // 关总开关不应清空 .lrc 子开关（子开关值独立保留；UI 侧仅在总开关
      // 开启时可用，见 search_section_test）。
      final off = on.copyWithSearchIndex(enabled: false);
      expect(off.enableLocalSearchIndex, isFalse);
      expect(off.indexLrc, isTrue);
    });

    test('key semantics (search.index.*)', () {
      expect(enableLocalSearchIndexKey, 'search.index.enabled');
      expect(indexLrcKey, 'search.index.lrc');
      expect(romajiLyricsKey, 'search.index.romaji_lyrics');
      expect(initialsLyricsKey, 'search.index.initials_lyrics');
      final prefs = AppPrefs(
        initialData: {enableLocalSearchIndexKey: true, indexLrcKey: true},
      );
      expect(prefs.enableLocalSearchIndex, isTrue);
      expect(prefs.indexLrc, isTrue);
    });

    test('illegal values fall back to off', () {
      final prefs = AppPrefs(
        initialData: {enableLocalSearchIndexKey: 'yes', indexLrcKey: 1},
      );
      expect(prefs.enableLocalSearchIndex, isFalse);
      expect(prefs.indexLrc, isFalse);
    });

    test('coexists with search history (no interference)', () {
      final prefs = AppPrefs()
          .copyWithSearchHistory(const ['周杰伦'])
          .copyWithSearchIndex(enabled: true);
      expect(prefs.enableLocalSearchIndex, isTrue);
      expect(prefs.searchHistory, const ['周杰伦']);
    });
  });
}
