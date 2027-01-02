// ArchoeraMvsync UI
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import 'package:archoera_mvsync/services/native_lib_paths.dart';
import 'package:archoera_mvsync/services/search/indexer_ffi.dart';
import 'package:archoera_mvsync/services/search/search_index.dart';
import 'package:archoera_mvsync/services/search/search_models.dart';

/// indexer 原生冒烟测试（受保护：无 `.so` 时整体 skip）。
///
/// 覆盖：加载 indexer-ffi（`era_search_api_version` 握手）→ 建临时 `library.db`
/// fixture → `era_index_run` 全量 → `era_analyze` → 经 [SearchIndex]
/// （`era_search_open` / `era_search_run`，只读 `search.db`）查询命中（中文子串 /
/// 拼音 / 首字母）。
///
/// 定位共享库：dev 兜底 cwd=app/ → `app/core/indexer/build/indexer-ffi.so`。
void main() {
  final soPath = NativeLibPaths.resolve(NativeModule.indexer);
  final skip = soPath == null
      ? '未找到 indexer-ffi 共享库（先构建 app/core/indexer/build）'
      : false;

  test('era_analyze matches the index (CJK bigram / pinyin / initials)', () {
    final lib = IndexerLibrary.load(soPath: soPath);
    final tokens = lib.analyze('我爱你');
    expect(tokens, isNotNull);
    expect(tokens!.lexical, contains('我爱'));
    expect(tokens.lexical, contains('爱你'));
    expect(tokens.pinyin, containsAll(const ['wo', 'ai', 'ni']));
    expect(tokens.initials, 'wan');

    // P4：查询侧连写全拼切分（woaini → wo ai ni）。
    final written = lib.analyze('woaini');
    expect(written, isNotNull);
    expect(written!.lexical, const ['woaini'], reason: 'lexical matching stays whole-word');
    expect(written.pinyin, const ['wo', 'ai', 'ni'], reason: 'pinyin split into syllables');
    // 英文不误切。
    expect(lib.analyze('hello')!.pinyin, const ['hello']);
  }, skip: skip);

  test('era_index_run full build + SearchIndex query hits', () async {
    final tmp = await Directory.systemTemp.createTemp('indexer_smoke');
    addTearDown(() => tmp.deleteSync(recursive: true));

    // 先加载库（预加载同目录 libe_sqlite3，统一进程 SQLite 实例）。
    final lib = IndexerLibrary.load(soPath: soPath);

    // 建最小 library.db fixture（仅 indexer 读取的列）。
    final libraryDb = '${tmp.path}/library.db';
    final searchDb = '${tmp.path}/search.db';
    final db = sqlite3.open(libraryDb);
    db.execute('''
      CREATE TABLE tracks (
        id TEXT PRIMARY KEY, path TEXT, title TEXT, artists TEXT,
        album TEXT, lyrics TEXT, file_mtime INTEGER
      )
    ''');
    db.execute('CREATE TABLE _scanner_meta (generation INTEGER)');
    db.execute('INSERT INTO _scanner_meta (generation) VALUES (7)');
    db.execute(
      'INSERT INTO tracks (id, path, title, artists, album, lyrics, file_mtime) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      [
        't1',
        '${tmp.path}/我爱你中国.mp3',
        '我爱你中国',
        jsonEncode([
          {'name': '群星'},
        ]),
        jsonEncode({'name': '红色经典'}),
        '我爱你中国',
        1700000000000,
      ],
    );
    db.close();

    // 全量构建（进度回调关闭：测试主 isolate 同步阻塞，回调无必要）。
    final (code, resultText) = lib.runBlocking(
      dbPath: libraryDb,
      indexPath: searchDb,
      full: true,
      optionsJson: jsonEncode({'pinyin': true}),
      onProgress: nullptr.cast<Void>(),
    );
    expect(code, 0, reason: 'era_index_run returns 0, got: $resultText');
    final result = IndexerRunResult.fromJson(
      jsonDecode(resultText) as Map<String, dynamic>,
    );
    expect(result.indexed, 1);
    expect(result.generation, 7);
    // T3.13：生产路径只写 EraStore，不再生成 v7 的 search.db。
    expect(File(searchDb).existsSync(), isFalse, reason: 'the production index path must not write search.db');
    final eraCurrent = File(
      '${File(searchDb).parent.path}${Platform.pathSeparator}search.era'
      '${Platform.pathSeparator}CURRENT',
    );
    expect(eraCurrent.existsSync(), isTrue, reason: 'EraStore CURRENT should exist');

    // 只读打开 EraStore（`search.db` 仅作目录锚点），经原生分析器查询。
    final index = SearchIndex.open(searchDb, lib: lib);
    expect(index, isNotNull);
    addTearDown(index!.close);
    expect(
      index.available,
      isTrue,
      reason: 'available must be true once EraStore is ready (search.db must not be consulted)',
    );

    // 中文子串（歌词 / 标题）。
    final cn = index.search('中国');
    expect(cn.map((h) => h.trackId), contains('t1'));

    // 中文短语（P4：连续 bigram → 引号短语）仍命中标题「我爱你中国」。
    final phrase = index.search('我爱你');
    expect(phrase.map((h) => h.trackId), contains('t1'));

    // 拼音（音节以空格分隔 → 同构分析为音节 AND）。
    final py = index.search('wo ai ni');
    expect(py.map((h) => h.trackId), contains('t1'));

    // P4 连写全拼（无空格）：woaini 经原生分析器切为 wo/ai/ni → 命中。
    final pyWritten = index.search('woaini');
    expect(pyWritten.map((h) => h.trackId), contains('t1'));

    // 首字母前缀。
    final initials = index.search('wan');
    expect(initials.map((h) => h.trackId), contains('t1'));

    // 元数据范围：标题含「中国」，仍应命中。
    final meta = index.search('中国', scope: LocalSearchScope.metadata);
    expect(meta.map((h) => h.trackId), contains('t1'));
  }, skip: skip);

  test('tolerance on by default: an exact hit short-circuits (no fuzzy)', () async {
    final lib = IndexerLibrary.load(soPath: soPath);
    final index = await _buildIndex(lib, const [('t1', 'Hello World')]);

    final hits = index.search('hello');
    expect(hits.map((h) => h.trackId), contains('t1'));
    expect(index.fuzzyQueries, 0, reason: 'an exact hit does not trigger the second fuzzy pass');
  }, skip: skip);

  test('tolerance on by default: fuzzy hits when exact is empty (typos)', () async {
    final lib = IndexerLibrary.load(soPath: soPath);
    // 标题拼写错字 helo；查询为正确拼写 hello。
    final index = await _buildIndex(lib, const [('t1', 'Helo Song')]);

    // 服务端默认方案（default@1）已启用兜底：精确为空 → 编辑距离 ≤1 变体（helo）命中。
    final fuzzy = index.search('hello');
    expect(fuzzy.map((h) => h.trackId), contains('t1'));
    expect(index.fuzzyQueries, 1, reason: 'an empty exact result triggers one fuzzy query');
  }, skip: skip);

  test('CJK tolerance: phrase pass -> lenient pinyin fallback (missing chars / transposition); third pass does not cover non-homophone typos', () async {
    final lib = IndexerLibrary.load(soPath: soPath);
    final index = await _buildIndex(lib, const [('t1', '周杰伦'), ('t2', '我爱你')]);

    // 漏字（周伦 ← 周杰伦）/ 换位（爱我 ← 我爱）：音节齐全但**不相邻** → 短语趟 0 命中，
    // 由**拼音宽松兜底趟**（位置无关 AND）召回；不触发 CJK 变体趟。
    expect(index.search('周伦').map((h) => h.trackId), contains('t1'));
    expect(index.pinyinLooseQueries, 1, reason: 'phrase pass insufficient -> one lenient fallback');
    expect(index.search('爱我').map((h) => h.trackId), contains('t2'));
    expect(index.cjkFuzzyQueries, 0, reason: 'the pinyin fallback covers missing chars / transposition without a CJK variant pass');

    // 相邻短语直接命中时不跑兜底趟（渐进：不为每次查询付宽命中集代价）。
    index.search('周杰伦');
    expect(index.pinyinLooseQueries, 2, reason: 'adjacent phrase hit -> no lenient fallback');

    // 非同音错字（周杰美：美「mei」不在文档）：精确 + 拼音兜底皆空 → CJK 变体趟
    // （删除变体「周杰」）命中 t1。
    expect(index.search('周杰美').map((h) => h.trackId), contains('t1'));
    expect(index.cjkFuzzyQueries, 1, reason: 'empty exact / pinyin triggers one CJK tolerance query');

    // 多打一字（我爱美：美不在文档）：CJK 变体趟命中 t2。
    expect(index.search('我爱美').map((h) => h.trackId), contains('t2'));

    // metadata 范围：兜底趟同样对整条表达式施加列过滤，标题命中仍生效。
    final meta = index.search('周杰美', scope: LocalSearchScope.metadata);
    expect(meta.map((h) => h.trackId), contains('t1'));
  }, skip: skip);

  test('CJK tolerance: exact hit short-circuits (third pass not triggered)', () async {
    final lib = IndexerLibrary.load(soPath: soPath);
    final index = await _buildIndex(lib, const [('t1', '周杰伦')]);

    final hits = index.search('周杰伦');
    expect(hits.map((h) => h.trackId), contains('t1'));
    expect(index.cjkFuzzyQueries, 0, reason: 'an exact hit does not trigger CJK tolerance');
  }, skip: skip);

  test('CJK tolerance: pure Latin query does not trigger the third pass (second pass only)', () async {
    final lib = IndexerLibrary.load(soPath: soPath);
    final index = await _buildIndex(lib, const [('t1', 'Helo Song')]);

    final hits = index.search('hello');
    expect(hits.map((h) => h.trackId), contains('t1'));
    expect(index.cjkFuzzyQueries, 0, reason: 'no CJK means no third pass');
    expect(index.fuzzyQueries, 1, reason: 'should take the Latin second pass');
  }, skip: skip);

  test('T1 cross-language: analyze defs are bidirectional (love -> ai, ai -> love)', () {
    final lib = IndexerLibrary.load(soPath: soPath);

    final love = lib.analyze('love');
    expect(love, isNotNull);
    expect(love!.crossLingual, contains('爱'), reason: 'the candidate hanzi for love include ai');
    // 词法 / 拼音 / 首字母三列不受跨语言候选影响。
    expect(love.lexical, const ['love']);

    final ai = lib.analyze('爱');
    expect(ai, isNotNull);
    expect(ai!.crossLingual, contains('love'), reason: 'the English gloss of ai contains love');
    expect(ai.lexical, contains('爱'));

    // 无释义词：defs 为空。
    expect(lib.analyze('zzzznotaword')!.crossLingual, isEmpty);
  }, skip: skip);

  test('T1 cross-language recall: progressive fallback - a lexical hit pays no cross-language cost', () async {
    final lib = IndexerLibrary.load(soPath: soPath);
    final index = await _buildIndex(lib, const [
      ('t1', '爱'), // 中文标题含 爱
      ('t2', 'Love Story'), // 英文标题含 love
    ]);

    // ① 词法支（`"love"*`）已命中 t2 → **不**跑跨语言兜底（渐进：命中断路）。
    expect(index.search('love').map((h) => h.trackId), contains('t2'));
    expect(index.crossLingualQueries, 0, reason: 'a lexical hit short-circuits with no cross-language cost');

    // ② 英文 → 候选汉字：`fond` 在语料里没有词法命中（unihan: fond → 爱）→ 兜底趟命中 t1。
    final en2cjk = index.search('fond');
    expect(en2cjk.map((h) => h.trackId), contains('t1'));
    expect(index.crossLingualQueries, 1, reason: 'exact / pinyin both empty -> one cross-language fallback');

    // ③ 中文 → 英文（两字）：`恋爱`（unihan: 恋 → love）在语料里不存在 → 兜底趟命中 t2。
    //    单字查询已不做「汉字 → 英文释义」扩展（单字释义发散，v13 门控）。
    final cjk2en = index.search('恋爱');
    expect(cjk2en.map((h) => h.trackId), contains('t2'));
    expect(index.crossLingualQueries, 2);
  }, skip: skip);

  test('Japanese reading search (v5): kana titles are hit by romaji; pure CJK is unaffected', () async {
    final lib = IndexerLibrary.load(soPath: soPath);
    final index = await _buildIndex(lib, const [
      ('t1', 'きゅうくらりん'),
      ('t2', '晴天'),
    ]);

    // 子串罗马字：ku-ra-ri-n 的字母 bigram 命中假名读音 きゅうくらりん
    final hits = index.search('kurarin').map((h) => h.trackId).toList();
    expect(hits, contains('t1'));
    expect(index.readingQueries, 1, reason: 'main pass miss -> one reading fallback pass');

    // 全拼罗马字同样命中
    expect(index.search('kyuukurarin').map((h) => h.trackId), contains('t1'));

    // 纯中文曲目没有读音列 → 不会被罗马字查询误命中
    expect(
      index.search('kurarin').map((h) => h.trackId),
      isNot(contains('t2')),
    );
  }, skip: skip);

  test('limit applies: multiple hits are trimmed to limit', () async {
    final lib = IndexerLibrary.load(soPath: soPath);
    final index = await _buildIndex(lib, const [
      ('t1', '共同词元 一'),
      ('t2', '共同词元 二'),
      ('t3', '共同词元 三'),
    ]);
    const query = '共同';
    // S1 契约已移除 candidateCap（候选上限机制在 2026-11-12 撤销，bm25 排序
    // 全量生效）；此处只验证 `limit` 对 items 的裁剪仍正常。
    expect(index.search(query, limit: 2).length, 2);
    expect(index.search(query, limit: 10).length, 3);
    // 顺序仍须按相关度（此处三首同分，只断言集合完整）。
    expect(index.search(query, limit: 10).map((h) => h.trackId).toSet(), {
      't1',
      't2',
      't3',
    });
  }, skip: skip);

  test('T0 bilingual .lrc: the English translation is hit by English queries, romaji hits the transliteration lines', () async {
    final lib = IndexerLibrary.load(soPath: soPath);
    final tmp = await Directory.systemTemp.createTemp('indexer_lrc_layer');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final libraryDb = '${tmp.path}/library.db';
    final searchDb = '${tmp.path}/search.db';
    final db = sqlite3.open(libraryDb);
    // 与 scanner 的 tracks 同形：`.lrc` 侧车列由**扫描器**写入（索引器只读 DB，不碰文件系统）。
    db.execute('''
      CREATE TABLE tracks (
        id TEXT PRIMARY KEY, path TEXT, title TEXT, artists TEXT,
        album TEXT, lyrics TEXT, file_mtime INTEGER,
        lyrics_lrc TEXT, lyrics_lrc_trans TEXT, lyrics_lrc_romaji TEXT,
        lrc_mtime INTEGER, lrc_size INTEGER, lrc_checked INTEGER
      )
    ''');
    db.execute('CREATE TABLE _scanner_meta (generation INTEGER)');
    db.execute('INSERT INTO _scanner_meta (generation) VALUES (1)');
    // 同时间戳 3 行：原文 / 英文译文 / 罗马音（**原始文本**，保时间轴）。
    const raw =
        '[00:01.00]你好世界\n[00:01.00]hello world\n[00:01.00]ni hao shi jie\n';
    db.execute(
      'INSERT INTO tracks (id, path, title, artists, album, lyrics, file_mtime, '
      'lyrics_lrc, lrc_mtime, lrc_size, lrc_checked) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        'tL',
        '${tmp.path}/dual.mp3',
        '中文歌',
        '[]',
        null,
        null,
        1,
        raw,
        100,
        raw.length,
        1,
      ],
    );
    db.close();

    final (code, text) = lib.runBlocking(
      dbPath: libraryDb,
      indexPath: searchDb,
      full: true,
      optionsJson: jsonEncode({'index_lrc': true, 'pinyin': true}),
      onProgress: nullptr.cast<Void>(),
    );
    expect(code, 0, reason: 'era_index_run returns 0, got: $text');

    final index = SearchIndex.open(searchDb, lib: lib);
    expect(index, isNotNull);
    addTearDown(index!.close);

    // 英文查询命中译文行（lyrics_tr_tok）。
    expect(index.search('hello').map((h) => h.trackId), contains('tL'));
    // 罗马音查询命中音译行（lyrics_rom_tok）。
    expect(index.search('ni hao').map((h) => h.trackId), contains('tL'));
    // 中文原文仍命中（原文不回退）。
    expect(index.search('你好').map((h) => h.trackId), contains('tL'));
  }, skip: skip);

  test('era_search_fallback: parameterized LIKE + field weights (T2.12)', () async {
    final lib = IndexerLibrary.load(soPath: soPath);
    final tmp = await Directory.systemTemp.createTemp('indexer_fallback');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final libraryDb = '${tmp.path}/library.db';
    final db = sqlite3.open(libraryDb);
    db.execute('''
      CREATE TABLE tracks (
        id TEXT PRIMARY KEY, path TEXT, title TEXT, artists TEXT,
        album TEXT, lyrics TEXT, file_mtime INTEGER
      )
    ''');
    const rows = [
      ('f1', '晴天', '[{"name":"周杰伦"}]', '{"name":"叶惠美"}'),
      ('f2', '七里香', '[{"name":"晴天乐队"}]', null),
      ('f3', '稻香', '[{"name":"周杰伦"}]', '{"name":"晴天合集"}'),
      ('f4', '无关', '[{"name":"无关"}]', null),
    ];
    for (final (id, title, artists, album) in rows) {
      db.execute(
        'INSERT INTO tracks (id, path, title, artists, album, lyrics, file_mtime) '
        'VALUES (?, ?, ?, ?, ?, ?, ?)',
        [id, '${tmp.path}/$id.mp3', title, artists, album, null, 1],
      );
    }
    db.close();

    final (code, text) = lib.fallbackSearch(
      libraryDb,
      jsonEncode({'api': 2, 'query': '晴天', 'scope': 'metadata', 'limit': 300}),
    );
    expect(code, 0, reason: 'era_search_fallback returns 0, got: $text');
    final root = jsonDecode(text) as Map<String, dynamic>;
    expect(root['api'], 2);
    expect(root['scheme'], 'fallback@1');
    expect(root['total'], 3);
    expect(root['next'], isNull);
    // title(3) > artist(2) > album(1)。
    expect((root['items'] as List).map((e) => (e as Map)['trackId']).toList(), [
      'f1',
      'f2',
      'f3',
    ]);

    // 空结果 vs 失败：无关查询是真实空列表（Dart 不回退 LIKE）。
    final (emptyCode, emptyText) = lib.fallbackSearch(
      libraryDb,
      jsonEncode({'api': 2, 'query': '不存在', 'limit': 300}),
    );
    expect(emptyCode, 0);
    final empty = jsonDecode(emptyText) as Map<String, dynamic>;
    expect((empty['items'] as List), isEmpty);
    expect(empty['total'], 0);

    // 库缺失 → 码 2（调用方据此回退 Dart LIKE）。
    final (missingCode, _) = lib.fallbackSearch(
      '${tmp.path}/missing.db',
      jsonEncode({'api': 2, 'query': '晴天'}),
    );
    expect(missingCode, 2);
  }, skip: skip);

  test('era_search_decorate: fills highlight / snippet by trackId (T2.11)', () async {
    final lib = IndexerLibrary.load(soPath: soPath);
    final tmp = await Directory.systemTemp.createTemp('indexer_decorate');
    addTearDown(() => tmp.deleteSync(recursive: true));

    const id = '0123456789abcdef0123456789abcdef';
    final libraryDb = '${tmp.path}/library.db';
    final db = sqlite3.open(libraryDb);
    db.execute('''
      CREATE TABLE tracks (
        id TEXT PRIMARY KEY, path TEXT, title TEXT, artists TEXT,
        album TEXT, lyrics TEXT, file_mtime INTEGER
      )
    ''');
    db.execute(
      'INSERT INTO tracks (id, path, title, artists, album, lyrics, file_mtime) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      [
        id,
        '${tmp.path}/decorate.mp3',
        '晴天',
        jsonEncode([
          {'name': 'A'},
          {'name': 'B'},
        ]),
        jsonEncode({'name': '专辑'}),
        '今天晴天适合听歌',
        1,
      ],
    );
    db.close();

    final (code, text) = lib.decorateSearch(
      libraryDb,
      jsonEncode({
        'api': 2,
        'query': '晴天',
        'trackIds': [id],
        'snippet': true,
      }),
    );
    expect(code, 0, reason: 'era_search_decorate returns 0, got: $text');
    final root = jsonDecode(text) as Map<String, dynamic>;
    expect(root['api'], 2);
    final highlight = (root['highlights'] as Map)[id] as List;
    expect(
      highlight.any(
        (r) =>
            (r as Map)['field'] == 'title' && r['start'] == 0 && r['end'] == 2,
      ),
      isTrue,
    );
    final snippet = (root['snippets'] as Map)[id] as Map;
    expect(snippet['text'], contains('晴天'));

    // 多歌手展示文本按 " / " 连接：B 在 [4,5)。
    final (artistCode, artistText) = lib.decorateSearch(
      libraryDb,
      jsonEncode({
        'api': 2,
        'query': 'B',
        'trackIds': [id],
      }),
    );
    expect(artistCode, 0);
    final artist = jsonDecode(artistText) as Map<String, dynamic>;
    expect(
      ((artist['highlights'] as Map)[id] as List).any(
        (r) =>
            (r as Map)['field'] == 'artist' && r['start'] == 4 && r['end'] == 5,
      ),
      isTrue,
    );

    // 非法 / 超限 / 库缺失。
    expect(
      lib
          .decorateSearch(
            libraryDb,
            jsonEncode({
              'api': 2,
              'query': '晴天',
              'trackIds': ['f1'],
            }),
          )
          .$1,
      1,
    );
    expect(
      lib
          .decorateSearch(
            libraryDb,
            jsonEncode({
              'api': 2,
              'query': '晴天',
              'trackIds': List.filled(301, id),
            }),
          )
          .$1,
      1,
    );
    expect(
      lib
          .decorateSearch(
            '${tmp.path}/missing.db',
            jsonEncode({
              'api': 2,
              'query': '晴天',
              'trackIds': [id],
            }),
          )
          .$1,
      2,
    );
  }, skip: skip);
}

/// 建最小 `library.db` fixture 并跑全量 indexer，返回只读 [SearchIndex]。
///
/// [tracks] 为 `(id, title)` 列表；曲库 / 索引落在临时目录，随测试结束清理。
Future<SearchIndex> _buildIndex(
  IndexerLibrary lib,
  List<(String, String)> tracks,
) async {
  final tmp = await Directory.systemTemp.createTemp('indexer_fuzzy');
  addTearDown(() => tmp.deleteSync(recursive: true));

  final libraryDb = '${tmp.path}/library.db';
  final searchDb = '${tmp.path}/search.db';
  final db = sqlite3.open(libraryDb);
  db.execute('''
    CREATE TABLE tracks (
      id TEXT PRIMARY KEY, path TEXT, title TEXT, artists TEXT,
      album TEXT, lyrics TEXT, file_mtime INTEGER
    )
  ''');
  db.execute('CREATE TABLE _scanner_meta (generation INTEGER)');
  db.execute('INSERT INTO _scanner_meta (generation) VALUES (1)');
  for (final (id, title) in tracks) {
    db.execute(
      'INSERT INTO tracks (id, path, title, artists, album, lyrics, file_mtime) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      [id, '${tmp.path}/$id.mp3', title, '[]', null, null, 1],
    );
  }
  db.close();

  final (code, text) = lib.runBlocking(
    dbPath: libraryDb,
    indexPath: searchDb,
    full: true,
    optionsJson: jsonEncode({'pinyin': true}),
    onProgress: nullptr.cast<Void>(),
  );
  expect(code, 0, reason: 'era_index_run returns 0, got: $text');

  final index = SearchIndex.open(searchDb, lib: lib);
  expect(index, isNotNull);
  addTearDown(index!.close);
  return index;
}
