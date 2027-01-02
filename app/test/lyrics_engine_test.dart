// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:flutter_test/flutter_test.dart';

import 'package:archoera_mvsync/apis/lyric/format.dart';
import 'package:archoera_mvsync/apis/lyric/types.dart';
import 'package:archoera_mvsync/apis/runtime.dart';
import 'package:archoera_mvsync/services/lyrics/engine/lyric_pipeline.dart';
import 'package:archoera_mvsync/services/lyrics/engine/lyric_source.dart';
import 'package:archoera_mvsync/services/lyrics/engine/lyrics_engine.dart';
import 'package:archoera_mvsync/services/lyrics/lyric_line.dart';
import 'package:archoera_mvsync/services/netease/track.dart';

Track _track(String source, {String id = 't1'}) =>
    Track(id: id, title: 'Title', source: source, artists: const []);

LyricMatchResult _match(String content, {String format = 'lrc'}) =>
    LyricMatchResult(platform: 'test', format: format, content: content);

/// 可编程假来源：记录调用次数，可选抛异常。
class _FakeSource implements LyricSource {
  _FakeSource(
    this.id, {
    this.online = true,
    this.plainTextFallback = false,
    this.result,
    this.throws = false,
  });

  @override
  final String id;
  @override
  final bool online;
  @override
  final bool plainTextFallback;
  final LyricMatchResult? result;
  final bool throws;
  int calls = 0;

  @override
  Future<LyricMatchResult?> fetch(LyricRequest request) async {
    calls++;
    if (throws) throw StateError('boom');
    return result;
  }
}

void main() {
  group('pickLyricFormat', () {
    test('rich format chosen when syllable lyrics come first', () {
      final picked = pickLyricFormat([
        const LyricFormatCandidate(
          content: 'rich',
          format: 'yrc',
          wordByWord: true,
        ),
        const LyricFormatCandidate(content: 'plain', format: 'lrc'),
      ], preferRich: true);
      expect(picked?.content, 'rich');
      expect(picked?.format, 'yrc');
    });

    test('LRC chosen when standard lyrics come first', () {
      final picked = pickLyricFormat([
        const LyricFormatCandidate(
          content: 'rich',
          format: 'yrc',
          wordByWord: true,
        ),
        const LyricFormatCandidate(content: 'plain', format: 'lrc'),
      ], preferRich: false);
      expect(picked?.content, 'plain');
      expect(picked?.format, 'lrc');
    });

    test('falls back to the other kind when the preferred format is missing; null when all empty', () {
      final onlyPlain = pickLyricFormat([
        const LyricFormatCandidate(
          content: '  ',
          format: 'yrc',
          wordByWord: true,
        ),
        const LyricFormatCandidate(content: 'plain', format: 'lrc'),
      ], preferRich: true);
      expect(onlyPlain?.format, 'lrc');
      expect(pickLyricFormat(const [], preferRich: true), isNull);
    });

    test('cache platform key: standard-first uses a separate namespace', () {
      expect(lyricCachePlatform('netease', preferRich: true), 'netease');
      expect(lyricCachePlatform('netease', preferRich: false), 'netease#lrc');
    });
  });

  group('LyricsEngine.orderedSources', () {
    test('online platform track: own platform first, then the user source order', () {
      final engine = LyricsEngine([
        _FakeSource('netease'),
        _FakeSource('qqmusic'),
        _FakeSource('kugou'),
      ]);
      final order = engine
          .orderedSources('qqmusic', ['netease', 'kugou'])
          .map((s) => s.id)
          .toList();
      expect(order, ['qqmusic', 'netease', 'kugou']);
    });

    test('local / streaming track: own source only, no online fallback', () {
      final engine = LyricsEngine([
        _FakeSource('netease'),
        _FakeSource('local', online: false),
        _FakeSource('streaming', online: false),
      ]);
      expect(engine.orderedSources('local', ['netease']).map((s) => s.id), [
        'local',
      ]);
      expect(engine.orderedSources('streaming', ['netease']).map((s) => s.id), [
        'streaming',
      ]);
    });

    test('unknown source / video source without a dedicated lyrics source: filled online in user source order', () {
      final engine = LyricsEngine([
        _FakeSource('netease'),
        _FakeSource('kugou'),
      ]);
      expect(
        engine
            .orderedSources('bilibili', ['netease', 'kugou'])
            .map((s) => s.id),
        ['netease', 'kugou'],
      );
      expect(
        engine.orderedSources('unknown', ['kugou', 'netease']).map((s) => s.id),
        ['kugou', 'netease'],
      );
    });
  });

  group('LyricsEngine.resolve', () {
    test('falls back to the next source and decodes when the first returns nothing', () async {
      final empty = _FakeSource('netease');
      final hit = _FakeSource(
        'qqmusic',
        result: _match('[00:01.000]hello\n[00:02.000]world'),
      );
      final engine = LyricsEngine([empty, hit]);
      final groups = await engine.resolve(
        _track('netease'),
        sourceOrder: const ['qqmusic'],
        preferRich: true,
      );
      expect(groups.length, 2);
      expect(groups.first.original.text, 'hello');
      expect(empty.calls, 1);
      expect(hit.calls, 1);
    });

    test('a throwing source does not block the fallback', () async {
      final boom = _FakeSource('netease', throws: true);
      final hit = _FakeSource('qqmusic', result: _match('[00:01.000]ok'));
      final engine = LyricsEngine([boom, hit]);
      final groups = await engine.resolve(
        _track('qqmusic'),
        sourceOrder: const ['netease'],
        preferRich: true,
      );
      expect(groups.single.original.text, 'ok');
    });

    test('plain text degrades to a static line only for local sources, not for online sources', () async {
      final local = _FakeSource(
        'local',
        online: false,
        plainTextFallback: true,
        result: _match('line one\nline two'),
      );
      final online = _FakeSource(
        'netease',
        result: _match('line one\nline two'),
      );
      final engine = LyricsEngine([local, online]);
      final localGroups = await engine.resolve(
        _track('local'),
        sourceOrder: const [],
        preferRich: true,
      );
      expect(localGroups.length, 2);
      final onlineGroups = await engine.resolve(
        _track('netease'),
        sourceOrder: const [],
        preferRich: true,
      );
      expect(onlineGroups, isEmpty);
    });

    test('AMLL DB TTML override takes priority over platform sources once enabled (cache hit)', () async {
      final prev = getRuntime();
      setRuntime(
        runtime: ApisRuntime(
          getSetting: (k) => k == 'lyric.enableOnlineTTMLLyric' ? true : null,
        ),
      );
      const ttml =
          '<tt xmlns="http://www.w3.org/ns/ttml"><body><div>'
          '<p begin="00:01.000" end="00:02.000">'
          '<span begin="00:01.000" end="00:02.000">TTML</span></p>'
          '</div></body></tt>';
      getRuntime().lyricTtmlCache.set('netease', 't1', ttml);
      try {
        final src = _FakeSource(
          'netease',
          result: _match('[00:01.000]platform'),
        );
        final engine = LyricsEngine([src]);
        final groups = await engine.resolve(
          _track('netease'),
          trackId: 't1',
          sourceOrder: const [],
          preferRich: true,
          enableTtmlOverlay: true,
        );
        expect(groups.single.original.text, 'TTML');
        // 覆盖与平台歌词并行抓取（平台结果被 TTML 覆盖压过，但不阻塞）。
        expect(src.calls, 1);
      } finally {
        setRuntime(runtime: prev);
      }
    });

    test('ignores the TTML override and uses platform sources while disabled', () async {
      final prev = getRuntime();
      setRuntime(runtime: ApisRuntime(getSetting: (_) => null));
      getRuntime().lyricTtmlCache.set(
        'netease',
        't1',
        '<tt xmlns="http://www.w3.org/ns/ttml"><body><div>'
            '<p begin="00:01.000" end="00:02.000">TTML</p>'
            '</div></body></tt>',
      );
      try {
        final src = _FakeSource(
          'netease',
          result: _match('[00:01.000]platform'),
        );
        final engine = LyricsEngine([src]);
        final groups = await engine.resolve(
          _track('netease'),
          trackId: 't1',
          sourceOrder: const [],
          preferRich: true,
        );
        expect(groups.single.original.text, 'platform');
        expect(src.calls, 1);
      } finally {
        setRuntime(runtime: prev);
      }
    });

    test('calibrates vocal sides from TTML when platform lyrics carry speaker markers (metadata taken even while disabled, platform lyrics kept)', () async {
      final prev = getRuntime();
      setRuntime(runtime: ApisRuntime(getSetting: (_) => null));
      const ttml =
          '<tt xmlns="http://www.w3.org/ns/ttml" '
          'xmlns:ttm="http://www.w3.org/ns/ttml#metadata">'
          '<head><metadata>'
          '<ttm:agent type="person" xml:id="v1"/>'
          '<ttm:agent type="other" xml:id="v2"/>'
          '</metadata></head><body><div>'
          '<p begin="00:02.000" end="00:03.000" ttm:agent="v1">主唱</p>'
          '<p begin="00:04.000" end="00:05.000" ttm:agent="v2">对唱</p>'
          '</div></body></tt>';
      getRuntime().lyricTtmlCache.set('netease', 't1', ttml);
      try {
        final src = _FakeSource(
          'netease',
          result: _match(
            '[00:01.000]牧言：\n[00:02.000]主唱\n'
            '[00:03.000]胖虎：\n[00:04.000]对唱',
          ),
        );
        final engine = LyricsEngine([src]);
        final groups = await engine.resolve(
          _track('netease'),
          trackId: 't1',
          sourceOrder: const [],
          preferRich: true,
        );
        expect([for (final g in groups) g.original.text], ['主唱', '对唱']);
        expect([for (final g in groups) g.isDuet], [false, true]);
        expect([for (final g in groups) g.agentId], ['v1', 'v2']);
        expect(
          [for (final g in groups) g.agentType],
          [LyricAgentType.person, LyricAgentType.other],
        );
        expect(src.calls, 1);
      } finally {
        setRuntime(runtime: prev);
      }
    });

    test('a non-TTML platform borrows the QQ-matched mid to calibrate vocal sides from TTML', () async {
      final prev = getRuntime();
      setRuntime(runtime: ApisRuntime(getSetting: (_) => null));
      const ttml =
          '<tt xmlns="http://www.w3.org/ns/ttml" '
          'xmlns:ttm="http://www.w3.org/ns/ttml#metadata">'
          '<head><metadata>'
          '<ttm:agent type="person" xml:id="v1"/>'
          '<ttm:agent type="other" xml:id="v2"/>'
          '</metadata></head><body><div>'
          '<p begin="00:02.000" end="00:03.000" ttm:agent="v1">主唱</p>'
          '<p begin="00:04.000" end="00:05.000" ttm:agent="v2">对唱</p>'
          '</div></body></tt>';
      getRuntime().lyricTtmlCache.set('qqmusic', 'mid1', ttml);
      try {
        final kg = _FakeSource(
          'kugou',
          result: _match(
            '[00:01.000]牧言：\n[00:02.000]主唱\n'
            '[00:03.000]胖虎：\n[00:04.000]对唱',
          ),
        );
        final qq = _FakeSource(
          'qqmusic',
          result: const LyricMatchResult(
            platform: 'qqmusic',
            format: 'lrc',
            content: '',
            extra: {'mid': 'mid1'},
          ),
        );
        final engine = LyricsEngine([kg, qq]);
        final groups = await engine.resolve(
          _track('kugou'),
          trackId: 'k1',
          sourceOrder: const ['qqmusic'],
          preferRich: true,
        );
        expect([for (final g in groups) g.original.text], ['主唱', '对唱']);
        expect([for (final g in groups) g.isDuet], [false, true]);
        expect(kg.calls, 1);
        expect(qq.calls, 1);
      } finally {
        setRuntime(runtime: prev);
      }
    });

    test('passing amll:meta validation writes the cross-platform id alias cache back', () async {
      final prev = getRuntime();
      setRuntime(runtime: ApisRuntime(getSetting: (_) => null));
      const ttml =
          '<tt xmlns="http://www.w3.org/ns/ttml" '
          'xmlns:ttm="http://www.w3.org/ns/ttml#metadata" '
          'xmlns:amll="http://www.example.com/ns/amll">'
          '<head><metadata>'
          '<ttm:agent type="person" xml:id="v1"/>'
          '<ttm:agent type="person" xml:id="v2"/>'
          '<amll:meta key="musicName" value="春娇与志明"/>'
          '<amll:meta key="artists" value="欧阳耀莹"/>'
          '<amll:meta key="artists" value="街道办GDC"/>'
          '<amll:meta key="ncmMusicId" value="2648883319"/>'
          '<amll:meta key="qqMusicId" value="004Uln1G2Aunqw"/>'
          '</metadata></head><body><div>'
          '<p begin="00:02.000" end="00:03.000" ttm:agent="v1">主唱</p>'
          '<p begin="00:04.000" end="00:05.000" ttm:agent="v2">对唱</p>'
          '</div></body></tt>';
      getRuntime().lyricTtmlCache.set('qqmusic', 'mid1', ttml);
      try {
        final track = Track(
          id: 'k1',
          title: '春娇与志明',
          source: 'kugou',
          artists: const [
            TrackArtist(name: '街道办GDC'),
            TrackArtist(name: '欧阳耀莹'),
          ],
        );
        final kg = _FakeSource(
          'kugou',
          result: _match(
            '[00:01.000]牧言：\n[00:02.000]主唱\n'
            '[00:03.000]胖虎：\n[00:04.000]对唱',
          ),
        );
        final qq = _FakeSource(
          'qqmusic',
          result: const LyricMatchResult(
            platform: 'qqmusic',
            format: 'lrc',
            content: '',
            extra: {'mid': 'mid1'},
          ),
        );
        final engine = LyricsEngine([kg, qq]);
        final groups = await engine.resolve(
          track,
          trackId: 'k1',
          sourceOrder: const ['qqmusic'],
          preferRich: true,
        );
        expect([for (final g in groups) g.isDuet], [false, true]);
        expect(getRuntime().lyricTtmlCache.get('netease', '2648883319'), ttml);
        expect(
          getRuntime().lyricTtmlCache.get('qqmusic', '004Uln1G2Aunqw'),
          ttml,
        );
      } finally {
        setRuntime(runtime: prev);
      }
    });

    test('TTML whose amll:meta does not match the track is rejected and the correct vocal side is still fetched cross-source', () async {
      final prev = getRuntime();
      setRuntime(runtime: ApisRuntime(getSetting: (_) => null));
      const wrongTtml =
          '<tt xmlns="http://www.w3.org/ns/ttml" '
          'xmlns:ttm="http://www.w3.org/ns/ttml#metadata" '
          'xmlns:amll="http://www.example.com/ns/amll">'
          '<head><metadata>'
          '<ttm:agent type="person" xml:id="v1"/>'
          '<ttm:agent type="person" xml:id="v2"/>'
          '<amll:meta key="musicName" value="完全不同的歌"/>'
          '<amll:meta key="artists" value="别的歌手"/>'
          '</metadata></head><body><div>'
          '<p begin="00:02.000" end="00:03.000" ttm:agent="v1">主唱</p>'
          '<p begin="00:04.000" end="00:05.000" ttm:agent="v1">对唱</p>'
          '</div></body></tt>';
      const rightTtml =
          '<tt xmlns="http://www.w3.org/ns/ttml" '
          'xmlns:ttm="http://www.w3.org/ns/ttml#metadata" '
          'xmlns:amll="http://www.example.com/ns/amll">'
          '<head><metadata>'
          '<ttm:agent type="person" xml:id="v1"/>'
          '<ttm:agent type="person" xml:id="v2"/>'
          '<amll:meta key="musicName" value="春娇与志明"/>'
          '<amll:meta key="artists" value="街道办GDC"/>'
          '</metadata></head><body><div>'
          '<p begin="00:02.000" end="00:03.000" ttm:agent="v1">主唱</p>'
          '<p begin="00:04.000" end="00:05.000" ttm:agent="v2">对唱</p>'
          '</div></body></tt>';
      getRuntime().lyricTtmlCache.set('netease', 'n1', wrongTtml);
      getRuntime().lyricTtmlCache.set('qqmusic', 'mid2', rightTtml);
      try {
        final track = Track(
          id: 'n1',
          title: '春娇与志明',
          source: 'netease',
          artists: const [TrackArtist(name: '街道办GDC')],
        );
        final nt = _FakeSource(
          'netease',
          result: _match(
            '[00:01.000]牧言：\n[00:02.000]主唱\n'
            '[00:03.000]胖虎：\n[00:04.000]对唱',
          ),
        );
        final qq = _FakeSource(
          'qqmusic',
          result: const LyricMatchResult(
            platform: 'qqmusic',
            format: 'lrc',
            content: '',
            extra: {'mid': 'mid2'},
          ),
        );
        final engine = LyricsEngine([nt, qq]);
        final groups = await engine.resolve(
          track,
          trackId: 'n1',
          sourceOrder: const ['netease', 'qqmusic'],
          preferRich: true,
        );
        expect([for (final g in groups) g.isDuet], [false, true]);
        expect([for (final g in groups) g.agentId], ['v1', 'v2']);
        expect(nt.calls, 1);
        expect(qq.calls, 1);
      } finally {
        setRuntime(runtime: prev);
      }
    });

    test('a non-TTML platform does not request the override even when enabled (straight platform fallback)', () async {
      final prev = getRuntime();
      setRuntime(
        runtime: ApisRuntime(
          getSetting: (k) => k == 'lyric.enableOnlineTTMLLyric' ? true : null,
        ),
      );
      try {
        final src = _FakeSource('kugou', result: _match('[00:01.000]kg'));
        final engine = LyricsEngine([src]);
        final groups = await engine.resolve(
          _track('kugou'),
          trackId: 'k1',
          sourceOrder: const [],
          preferRich: true,
          enableTtmlOverlay: true,
        );
        expect(groups.single.original.text, 'kg');
        expect(src.calls, 1);
      } finally {
        setRuntime(runtime: prev);
      }
    });
  });

  group('LyricPipeline', () {
    List<LyricGroup> groups(List<String> texts) => [
      for (final t in texts)
        LyricGroup(original: LyricLine(timeMs: 0, text: t)),
    ];

    test('exclusion rules drop matching lines by keyword', () {
      final out = LyricPipeline.standard.process(
        groups(['keep', 'drop me', 'also keep']),
        const LyricProcessContext(
          excludeEnabled: true,
          excludeKeywords: ['drop'],
        ),
      );
      expect(out.map((g) => g.original.text).toList(), ['keep', 'also keep']);
    });

    test('nothing is filtered while exclusion is off', () {
      final input = groups(['a', 'b']);
      final out = LyricPipeline.standard.process(
        input,
        const LyricProcessContext(
          excludeEnabled: false,
          excludeKeywords: ['a'],
        ),
      );
      expect(out.length, 2);
    });

    test('profanity restore keeps the line count and end times and preserves the vocal side fields', () {
      final input = [
        LyricGroup(
          original: const LyricLine(timeMs: 100, text: 'f**k'),
          endMs: 200,
          agentId: 'v1 v2',
          agentType: LyricAgentType.group,
          vocalSide: LyricVocalSide.center,
        ),
      ];
      final out = LyricPipeline.standard.process(
        input,
        const LyricProcessContext(uncensor: true),
      );
      expect(out.length, 1);
      expect(out.single.endMs, 200);
      expect(out.single.agentId, 'v1 v2');
      expect(out.single.agentType, LyricAgentType.group);
      expect(out.single.vocalSide, LyricVocalSide.center);
    });
  });
}
