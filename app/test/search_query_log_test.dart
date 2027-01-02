// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:archoera_mvsync/services/search/query_log.dart';
import 'package:archoera_mvsync/services/search/query_log_file.dart';

/// 查询日志（T2-7 助词容错矩阵的数据前提）纯策略层测试。
///
/// 只测**纯函数与内存 sink**：文件 IO 由 `FileQueryLogSink` 覆盖（见下一组），
/// 这里不碰真实数据目录。
void main() {
  group('shouldLogQuery (filters noise but keeps the shapes particle analysis needs)', () {
    test('empty / whitespace-only / single Latin char are not recorded', () {
      expect(shouldLogQuery(''), isFalse);
      expect(shouldLogQuery('   '), isFalse);
      expect(shouldLogQuery('a'), isFalse, reason: 'per-keystroke intermediate state while typing');
      expect(shouldLogQuery('  w '), isFalse, reason: 'still a single Latin char after trim');
    });

    test('a single hanzi / kana is recorded (not an intermediate input state)', () {
      expect(shouldLogQuery(' 我 '), isTrue);
      expect(shouldLogQuery('愛'), isTrue);
      expect(shouldLogQuery('あ'), isTrue);
    });

    test('digit-only / punctuation is not recorded (no language information)', () {
      expect(shouldLogQuery('123'), isFalse);
      expect(shouldLogQuery('!!'), isFalse);
      expect(shouldLogQuery('12 34'), isFalse);
    });

    test('particle-shaped double kana / long words are still recorded', () {
      expect(shouldLogQuery('kimi wa'), isTrue);
      expect(shouldLogQuery('kimi ha'), isTrue);
      expect(shouldLogQuery('wo'), isTrue);
      expect(shouldLogQuery('ha'), isTrue);
      expect(shouldLogQuery('愛'), isTrue);
      expect(shouldLogQuery('米津'), isTrue);
      expect(shouldLogQuery('사랑'), isTrue, reason: 'Hangul counts as language information');
    });

    test('mixed CJK and Latin text is still recorded', () {
      expect(shouldLogQuery('月亮 love'), isTrue);
    });
  });

  group('PassCounts delta (cumulative counter -> passes of a single query)', () {
    test('the delta comes from subtraction', () {
      const before = PassCounts(pinyinLoose: 3, reading: 1, fuzzy: 2);
      const after = PassCounts(pinyinLoose: 4, reading: 1, fuzzy: 2);
      final delta = after - before;
      expect(delta.pinyinLoose, 1);
      expect(delta.reading, 0);
      expect(delta.fuzzy, 0);
    });

    test('no change -> empty pass list (the main pass already hit)', () {
      const counts = PassCounts();
      expect(passesOf(counts), isEmpty);
    });

    test('pass names follow the progressive order of the query layer', () {
      const counts = PassCounts(
        dropTokens: 1,
        pinyinLoose: 1,
        reading: 1,
        crossLingual: 0,
        fuzzy: 1,
        cjkFuzzy: 0,
      );
      expect(passesOf(counts), const [
        'dropTokens',
        'pinyinLoose',
        'reading',
        'fuzzy',
      ]);
    });

    test('dropped-term degradation also counts into the delta', () {
      const before = PassCounts(dropTokens: 2);
      const after = PassCounts(dropTokens: 3);
      expect((after - before).dropTokens, 1);
    });
  });

  group('normalizeQueryKey (aggregate key normalization)', () {
    test('lowercase + collapsed whitespace', () {
      expect(normalizeQueryKey('  Kimi   WA  '), 'kimi wa');
    });

    test('CJK unaffected', () {
      expect(normalizeQueryKey('米津 玄師'), '米津 玄師');
    });
  });

  group('MemoryQueryLogSink', () {
    test('append accumulates in order', () {
      final sink = MemoryQueryLogSink();
      sink.append(const QueryLogEntry(query: 'kimi wa', hitCount: 2));
      sink.append(const QueryLogEntry(query: 'kimi ha', hitCount: 2));
      expect(sink.entries.map((e) => e.query), const ['kimi wa', 'kimi ha']);
    });
  });

  group('QueryLogEntry serialization', () {
    test('empty optional fields are omitted (logs stay compact)', () {
      const entry = QueryLogEntry(query: 'wo', hitCount: 5);
      expect(entry.toJson(), {'q': 'wo', 'n': 5});
    });

    test('carries pass count / duration / scope', () {
      const entry = QueryLogEntry(
        query: 'kimi wa',
        hitCount: 1,
        passes: ['reading'],
        elapsedMs: 7,
        metadataOnly: true,
      );
      expect(entry.toJson(), {
        'q': 'kimi wa',
        'n': 1,
        'p': ['reading'],
        'ms': 7,
        'sc': 'm',
      });
    });

    test('a JSONL line parses back to the same fields', () {
      const entry = QueryLogEntry(
        query: '愛',
        hitCount: 3,
        passes: ['crossLingual'],
      );
      final line = jsonEncode(entry.toJson());
      expect(line.contains('\n'), isFalse, reason: 'JSONL must be a single line');
      final back = jsonDecode(line) as Map<String, dynamic>;
      expect(back['q'], '愛');
      expect(back['n'], 3);
      expect((back['p'] as List).cast<String>(), ['crossLingual']);
    });
  });

  group('FileQueryLogSink (real file, temp directory)', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('query_log_test'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('readable line by line after writing', () {
      final path = '${tmp.path}/logs/search_queries.jsonl';
      final sink = FileQueryLogSink(path: path);
      sink.append(const QueryLogEntry(query: 'kimi wa', hitCount: 1));
      sink.append(const QueryLogEntry(query: 'wo', hitCount: 9));

      final all = sink.readAll();
      expect(all.length, 2);
      expect(all[0].query, 'kimi wa');
      expect(all[1].hitCount, 9);
      expect(File(path).existsSync(), isTrue);
      expect(
        File(path).parent.path.endsWith('/logs'),
        isTrue,
        reason: 'directories are created automatically',
      );
    });

    test('past the cap it rotates to .1 without losing new records', () {
      final path = '${tmp.path}/search_queries.jsonl';
      final sink = FileQueryLogSink(path: path, maxBytes: 10);
      // 每次写都会触发体积检查（maxBytes 极小），轮转后继续追加。
      for (var i = 0; i < 5; i++) {
        sink.append(QueryLogEntry(query: 'query$i', hitCount: i));
      }
      expect(File('$path.1').existsSync(), isTrue, reason: 'wrapping occurred');
      final all = sink.readAll();
      expect(all.isNotEmpty, isTrue);
      expect(all.last.query, 'query4', reason: 'the newest record is kept');
    });

    test('clear deletes the current and previous generation', () {
      final path = '${tmp.path}/q.jsonl';
      final sink = FileQueryLogSink(path: path, maxBytes: 10);
      for (var i = 0; i < 5; i++) {
        sink.append(QueryLogEntry(query: 'query$i', hitCount: i));
      }
      expect(File(path).existsSync() || File('$path.1').existsSync(), isTrue);
      sink.clear();
      expect(File(path).existsSync(), isFalse);
      expect(File('$path.1').existsSync(), isFalse);
    });

    test('corrupted lines are skipped without affecting later parsing', () {
      final path = '${tmp.path}/q.jsonl';
      File(path).writeAsStringSync('not json\n{"q":"ok","n":1}\n');
      final all = FileQueryLogSink(path: path).readAll();
      expect(all.length, 1);
      expect(all.single.query, 'ok');
    });

    test('IO failure is silent (nothing thrown into the search main path)', () {
      // 用一个非法路径（父级是文件）触发 IO 异常。
      final blocker = File('${tmp.path}/blocked');
      blocker.writeAsStringSync('x');
      final sink = FileQueryLogSink(path: '${blocker.path}/sub/q.jsonl');
      expect(
        () => sink.append(const QueryLogEntry(query: 'wo', hitCount: 1)),
        returnsNormally,
      );
    });
  });

  group('QueryLogger.clear (clears existing records even after flushing is disabled)', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('query_log_gate'));
    tearDown(() {
      QueryLogger.setEnabled(false, dataDir: tmp.path);
      QueryLogger.debugSetSink(null);
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('clear still deletes files when sink is null (logging disabled)', () {
      final path = '${tmp.path}/logs/search_queries.jsonl';
      FileQueryLogSink(path: path)
          .append(const QueryLogEntry(query: 'woaini', hitCount: 3));
      expect(File(path).existsSync(), isTrue);

      // 关闭落盘：只停止写入，不应顺手删掉既有记录（否则用户无从取证 / 也无法预期）。
      QueryLogger.setEnabled(false, dataDir: tmp.path);
      expect(QueryLogger.enabled, isFalse);
      expect(File(path).existsSync(), isTrue, reason: 'turning the switch off does not silently delete records');

      // 「可随时清除」必须在关闭态成立——这正是 privacy.md 的承诺。
      QueryLogger.clear();
      expect(File(path).existsSync(), isFalse);
      expect(File('$path.1').existsSync(), isFalse);
    });

    test('clear does not throw when no path is configured', () {
      QueryLogger.debugSetSink(null);
      expect(() => QueryLogger.clear(), returnsNormally);
    });
  });
}
