// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer.Tests;

internal static partial class EndToEnd
{
    /* ------------------------------------------------------------------ */
    /* 主流程：全量 → 增量 → 删除 → .lrc 开关                              */
    /* ------------------------------------------------------------------ */

    private static void FullAndIncremental(string root)
    {
        var db = Path.Combine(root, "library.db");
        var index = Path.Combine(root, "search.db");
        var dirA = Path.Combine(root, "a");
        var dirB = Path.Combine(root, "b");
        Directory.CreateDirectory(dirA);
        Directory.CreateDirectory(dirB);

        var song1 = Path.Combine(dirA, "song1.mp3");
        var song2 = Path.Combine(dirA, "song2.mp3");
        var song3 = Path.Combine(dirB, "song3.mp3");
        var song4 = Path.Combine(dirB, "delete-me.mp3");

        CreateLibrary(db, generation: 5);
        using (var conn = Open(db))
        {
            // t1：简体内嵌歌词 + LRC 时间轴标签
            InsertTrack(conn, "t1", song1, "晴天", """[{"name":"周杰伦"}]""", """{"name":"叶惠美"}""",
                "[00:12.34]我爱你中国\n[00:15.00]我爱你", 1000);
            // t2：繁体歌词（索引期归一为简体）
            InsertTrack(conn, "t2", song2, "爱", """[{"name":"邓丽君"}]""", """{"name":"经典"}""", "我愛你", 2000);
            InsertTrack(conn, "t3", song3, "Hello World", """[{"name":"ADELE"}]""", """{"name":"25"}""", null, 3000);
            InsertTrack(conn, "t4", song4, "Delete Me", "[]", null, "将被删除", 4000);
        }

        // 侧车歌词（t3）：由**扫描器写入 library.db**（索引器只读 DB）。
        // 含时间轴 / 元数据标签，索引器经共享 LrcReader.FromRawTexts 只取文本行。
        using (var conn = Open(db))
        {
            SetSidecar(conn, "t3",
                "[by:test]\n[00:01.00]蓝蓝的天\n[00:02.50]白云飘\n");
        }

        // ---- 全量构建 ----
        var full = RunEngine(db, index, full: true, lrc: false);
        Program.Check("full build: total==4", full.Total == 4, full.Total.ToString());
        Program.Check("full build: indexed==4", full.Indexed == 4, full.Indexed.ToString());
        Program.Check("full build: full==true", full.Full);
        Program.Check("full build: generation==5", full.Generation == 5, full.Generation.ToString());
        Program.Check("full build: no v7 search.db is written (EraStore is the only writer)", !File.Exists(index),
            "search.db exists");
        Program.Check("full build: CURRENT points at the EraStore snapshot",
            EraStore.CurrentPointer.Read(EraDir(index)) is not null);

        var manifest = ReadManifest(index);
        Program.Check("meta: analyzer version anchor",
            manifest.Anchors.AnalyzerVersion == Analyzer.AnalyzerVersion,
            manifest.Anchors.AnalyzerVersion.ToString());
        Program.Check("meta: metadata version >= CurrentMetaVersion",
            manifest.MetaVersion >= EraStore.Manifest.CurrentMetaVersion,
            manifest.MetaVersion.ToString());
        Program.Check("meta: index_lrc==0", !ManifestHas(manifest, EraStore.ManifestOptionsBits.IndexLrc));
        Program.Check("meta: pinyin==1", ManifestHas(manifest, EraStore.ManifestOptionsBits.Pinyin));
        // T3.9：v15 首字母列是 bigram，Manifest 必须如实声明该能力（旧索引不得声明）。
        Program.Check("meta: advertises initials_bigram (v15 analyzer)",
            manifest.Capabilities.Contains(IndexCapabilities.InitialsBigram)
            && manifest.Anchors.AnalyzerVersion >= Analyzer.InitialsBigramMinVersion,
            string.Join(',', manifest.Capabilities));

        Program.Check("EraStore live docs==4", DocCount(index) == 4, DocCount(index).ToString());

        Program.Check("Era: the column filter {title_tok} : (\"晴天\") hits t1",
            MatchContainsTrack(index, "{title_tok} : (\"晴天\")", "t1"));
        Program.Check("Era: the phrase \"wo ai ni\" hits t1",
            MatchContainsTrack(index, "\"wo ai ni\"", "t1"));
        var helloHits = MatchHits(index, "hello");
        Program.Check("Era: bm25 scoring runs and is non-zero",
            helloHits.Count == 1 && helloHits[0].Score != 0,
            helloHits.Count == 1 ? helloHits[0].Score.ToString("F4") : $"hits={helloHits.Count}");

        // 表达式：中文子串（原始已归一，无需分析器）
        Program.Check("match: '爱你' hits 2 docs (t1/t2)", MatchCount(index, "爱你") == 2,
            MatchCount(index, "爱你").ToString());
        // 繁体查询：原始 '愛' 命中 0（未归一），经分析器归一后命中 t2（及 t1）
        Program.Check("match: raw '愛' gives 0 (the analyzer is required)", MatchCount(index, "愛") == 0,
            MatchCount(index, "愛").ToString());
        Program.Check("match: analysis('愛') hits t2", MatchCount(index, Analyzed("愛")) >= 1);
        Program.Check("analysis('愛') hits the doc of t2", MatchContainsTrack(index, Analyzed("愛"), "t2"));
        // 拼音（全拼相邻短语）与首字母（v4：元数据/歌词分列；v15：列内是相邻 bigram）
        Program.Check("match: the pinyin phrase 'wo ai ni' hits t1", MatchContainsTrack(index, "\"wo ai ni\"", "t1"));
        Program.Check("v15 initials bigram phrase 'wa an nz zg' hits t1",
            MatchContainsTrack(index, "{initials_lyrics_tok} : \"wa an nz zg\"", "t1"));
        // v4 分列：**元数据**首字母（晴天 → qt）在 initials_meta_tok；
        // **歌词**首字母（我爱你中国 → wanzg）在 initials_lyrics_tok。
        Program.Check("initials column filter {initials_meta_tok} : 'qt' (title initials) hits t1",
            MatchContainsTrack(index, "{initials_meta_tok} : \"qt\"", "t1"));
        Program.Check("initials column filter {initials_lyrics_tok} : 'wa an nz zg' (lyrics initials) hits t1",
            MatchContainsTrack(index, "{initials_lyrics_tok} : \"wa an nz zg\"", "t1"));
        Program.Check("lyrics initials are not in initials_meta_tok (split out in v4)",
            !MatchContainsTrack(index, "{initials_meta_tok} : \"wa an nz zg\"", "t1"));
        // 首字母 bigram 不在拼音两列 → 拼音列过滤下不命中
        Program.Check("both pinyin columns: 'wa an nz zg' does not match (initials are split out)",
            !MatchContainsTrack(index, "{pinyin_meta_tok pinyin_lyrics_tok} : \"wa an nz zg\"", "t1"));
        // v4 分列：歌词拼音不在元数据拼音列 → 元数据范围的列过滤收得住（旧版混列时收不住）
        Program.Check("lyrics pinyin is not in pinyin_meta_tok (split out in v4)",
            MatchContainsTrack(index, "{pinyin_lyrics_tok} : \"wo ai ni\"", "t1")
            && !MatchContainsTrack(index, "{pinyin_meta_tok} : \"wo ai ni\"", "t1"));
        // 连写全拼（查询侧 woaini → wo ai ni，镜像 Dart compileMatch 的相邻短语）
        var woaini = Analyzer.AnalyzeQuery("woaini").Pinyin;
        Program.Check("E2E joined full-pinyin analysis == wo ai ni", string.Join(' ', woaini) == "wo ai ni",
            string.Join(' ', woaini));
        Program.Check("match: the joined full-pinyin phrase \"wo ai ni\" hits t1",
            MatchContainsTrack(index, "\"wo ai ni\"", "t1"));
        // 拉丁前缀 / 整词
        Program.Check("match: 'hello' hits t3", MatchContainsTrack(index, "hello", "t3"));
        Program.Check("match: the prefix '\"hel\"*' hits t3", MatchContainsTrack(index, "\"hel\"*", "t3"));

        // ---- 增量：改 t1 的 file_mtime ----
        Exec(db, "UPDATE tracks SET file_mtime = 9999 WHERE id = 't1'");
        var (inc, incQueries) = RunEngineDetailed(db, index, full: false, lrc: false);
        Program.Check("incremental (mtime change): full==false", !inc.Full);
        Program.Check("incremental (mtime change): indexed==1", inc.Indexed == 1, inc.Indexed.ToString());
        Program.Check("incremental (mtime change): deleted==0", inc.Deleted == 0, inc.Deleted.ToString());
        Program.Check("incremental (mtime change): skipped==3", inc.Skipped == 3, inc.Skipped.ToString());
        Program.Check("incremental (mtime change): only 1 content query (no full-library lyrics read)", incQueries == 1, incQueries.ToString());
        Program.Check("incremental: the t1 mtime is updated", DocState(index, "t1").Mtime == 9999,
            DocState(index, "t1").Mtime.ToString());

        // ---- 增量：删除 t4（无脏曲 → 零内容读取）----
        Exec(db, "DELETE FROM tracks WHERE id = 't4'");
        var (del, delQueries) = RunEngineDetailed(db, index, full: false, lrc: false);
        Program.Check("delete: deleted==1", del.Deleted == 1, del.Deleted.ToString());
        Program.Check("delete: deletion only, no content queries", delQueries == 0, delQueries.ToString());
        Program.Check("delete: live docs==3", DocCount(index) == 3, DocCount(index).ToString());
        Program.Check("delete: t4 is no longer a live document", !TrackExists(index, "t4"));
        Program.Check("delete: the lyrics '删除' no longer match", MatchCount(index, Analyzed("删除")) == 0,
            MatchCount(index, Analyzed("删除")).ToString());

        // ---- .lrc 子开关：开（选项变化触发全量重建，侧车并入）----
        var lrcOn = RunEngine(db, index, full: false, lrc: true);
        Program.Check(".lrc on: a build option change triggers a full rebuild", lrcOn.Full, lrcOn.Full.ToString());
        Program.Check(".lrc on: a full rebuild merges t3 from the sidecar", lrcOn.Indexed == 3, lrcOn.Indexed.ToString());
        Program.Check(".lrc on: meta.index_lrc==1",
            ManifestHas(ReadManifest(index), EraStore.ManifestOptionsBits.IndexLrc));
        Program.Check(".lrc on: indexed_lrc_size>0", DocState(index, "t3").LrcSize > 0,
            DocState(index, "t3").LrcSize.ToString());
        Program.Check(".lrc on: the sidecar text '蓝蓝的天' matches t3",
            MatchContainsTrack(index, "{lyrics_tok} : \"蓝蓝 蓝的 的天\"", "t3"));

        // ---- .lrc 子开关：关（只写偏好，允许保留现有索引，不强制重建）----
        var lrcOff = RunEngine(db, index, full: false, lrc: false);
        Program.Check(".lrc off: disabling does not rebuild (the existing index is kept)", !lrcOff.Full, lrcOff.Full.ToString());
        Program.Check(".lrc off: the old index still advertises the sidecar capability (converges after a rebuild)",
            ManifestHas(ReadManifest(index), EraStore.ManifestOptionsBits.IndexLrc));

        // 用户显式全量重建才按新选项收敛：侧车清理。
        var lrcDrop = RunEngine(db, index, full: true, lrc: false);
        Program.Check(".lrc off: after a manual full rebuild meta.index_lrc==0", lrcDrop.Full
            && !ManifestHas(ReadManifest(index), EraStore.ManifestOptionsBits.IndexLrc));
        Program.Check(".lrc off: after a manual full rebuild indexed_lrc_size==0",
            DocState(index, "t3").LrcSize == 0, DocState(index, "t3").LrcSize.ToString());
        Program.Check(".lrc off: after a manual full rebuild the sidecar text no longer matches",
            MatchCount(index, "{lyrics_tok} : \"蓝蓝 蓝的 的天\"") == 0,
            MatchCount(index, "{lyrics_tok} : \"蓝蓝 蓝的 的天\"").ToString());

        // ---- 无变更：全 skipped，且零内容查询（未读歌词）----
        var (idle, idleQueries) = RunEngineDetailed(db, index, full: false, lrc: false);
        Program.Check("no change: indexed==0 && deleted==0", idle.Indexed == 0 && idle.Deleted == 0,
            $"indexed={idle.Indexed} deleted={idle.Deleted}");
        Program.Check("no change: zero content queries (no full-library lyrics read)", idleQueries == 0, idleQueries.ToString());
    }

    /* ------------------------------------------------------------------ */
    /* 世代化替换：同一进程内多次全量 + 替换后增量                         */
    /* ------------------------------------------------------------------ */

    /// <summary>
    /// 回归：同一进程内**连续两次全量构建**都必须能完成，且全量替换后的增量收敛
    /// 必须真的落进**新**世代。
    ///
    /// EraStore 的全量构建先写新文件、提交后再原子切换 <c>CURRENT</c>；旧查询句柄
    /// 指向旧 inode 仍可读完整快照，但新会话必须看到新文件。本用例按
    /// 「全量 → 增量 → 全量 → 增量」覆盖两条路径。
    /// </summary>
    private static void RepeatedFullBuild(string root)
    {
        var work = Path.Combine(root, "repeated");
        Directory.CreateDirectory(work);
        var db = Path.Combine(work, "library.db");
        var index = Path.Combine(work, "search.db");
        var dir = Path.Combine(work, "m");
        Directory.CreateDirectory(dir);

        CreateLibrary(db, generation: 1);
        using (var conn = Open(db))
            InsertTrack(conn, "r1", Path.Combine(dir, "r1.mp3"), "第一首", "[]", null, "最爱", 1000);

        // ① 全量：建立第 1 个世代
        var first = RunEngine(db, index, full: true, lrc: false);
        Program.Check("consecutive full builds: the first run gives indexed==1", first.Indexed == 1, first.Indexed.ToString());
        Program.Check("consecutive full builds: 1 live doc after the first run", DocCount(index) == 1, DocCount(index).ToString());
        var firstCurrent = EraStore.CurrentPointer.Read(EraDir(index));
        Program.Check("consecutive full builds: CURRENT exists after the first run", firstCurrent is not null, firstCurrent ?? "(null)");

        // ② 增量：新增 r2。
        using (var conn = Open(db))
            InsertTrack(conn, "r2", Path.Combine(dir, "r2.mp3"), "第二首", "[]", null, "海边", 2000);
        var inc1 = RunEngine(db, index, full: false, lrc: false);
        Program.Check("consecutive full builds: incremental before the replacement gives indexed==1", inc1.Indexed == 1, inc1.Indexed.ToString());
        Program.Check("consecutive full builds: the pre-replacement incremental run finds r2",
            MatchContainsTrack(index, Analyzed("第二首"), "r2"));

        // ③ 第二次全量：必须能完成并产出新快照。
        IndexerResult? second = null;
        string? error = null;
        try { second = RunEngine(db, index, full: true, lrc: false); }
        catch (Exception ex) { error = ex.Message; }
        Program.Check("consecutive full builds: the second full build in one process completes", error is null, error);
        if (second is null) return;

        Program.Check("consecutive full builds: the second run gives indexed==2", second.Indexed == 2, second.Indexed.ToString());
        Program.Check("consecutive full builds: 2 live docs after the second run", DocCount(index) == 2, DocCount(index).ToString());
        Program.Check("consecutive full builds: CURRENT is valid after the second run",
            EraStore.CurrentPointer.Read(EraDir(index)) is not null);

        // ④ 替换后的增量：必须写进**新**世代。
        using (var conn = Open(db))
            InsertTrack(conn, "r3", Path.Combine(dir, "r3.mp3"), "第三首", "[]", null, "星空", 3000);
        var inc2 = RunEngine(db, index, full: false, lrc: false);
        Program.Check("consecutive full builds: the post-replacement incremental run gives indexed==1", inc2.Indexed == 1, inc2.Indexed.ToString());
        Program.Check("consecutive full builds: the post-replacement incremental run is stored (r3 is searchable)",
            MatchContainsTrack(index, Analyzed("第三首"), "r3"));
        Program.Check("consecutive full builds: all three tracks are present", DocCount(index) == 3, DocCount(index).ToString());
    }

    /* ------------------------------------------------------------------ */
    /* EraStore 增量（T3.10）：脏曲只追加新段 / 墓碑，不再整库重写        */
    /* ------------------------------------------------------------------ */

    private static void EraIncremental(string root)
    {
        var work = Path.Combine(root, "era-incremental");
        Directory.CreateDirectory(work);
        var db = Path.Combine(work, "library.db");
        var index = Path.Combine(work, "search.db");
        var dir = Path.Combine(work, "m");
        Directory.CreateDirectory(dir);

        CreateLibrary(db, generation: 1);
        using (var conn = Open(db))
        {
            InsertTrack(conn, "e1", Path.Combine(dir, "e1.mp3"), "alpha", "[]", null, "first lyric", 1);
            InsertTrack(conn, "e2", Path.Combine(dir, "e2.mp3"), "bravo", "[]", null, "second lyric", 2);
            InsertTrack(conn, "e3", Path.Combine(dir, "e3.mp3"), "delta", "[]", null, "third lyric", 3);
        }

        var prodOptions = new IndexerOptions { IndexLrc = false };
        var full = RunEngine(db, index, full: true, options: prodOptions);
        Program.Check("Era incremental: the production path does not write search.db (T3.13)", !File.Exists(index),
            "search.db exists");
        Program.Check("Era incremental: the full build is written", full.EraWritten && !full.EraIncremental,
            $"written={full.EraWritten} inc={full.EraIncremental}");
        Program.Check("Era incremental: the full build gives 3 live docs in 1 segment",
            full.EraLiveDocs == 3 && full.EraSegments == 1, $"{full.EraLiveDocs}/{full.EraSegments}");
        // T3.15：小索引（<24 段）不做全量构建后的自动压缩；before/after 字段仍自洽。
        Program.Check("Era incremental: a small index skips automatic compaction",
            !full.EraCompacted && full.EraSegmentsBeforeCompact == full.EraSegments,
            $"compacted={full.EraCompacted} before={full.EraSegmentsBeforeCompact}");

        // T3.15：上一次全量留下的「未被 CURRENT 引用」的旧世代（Windows 占用导致删除失败）
        // 必须在后续任意一次运行里被重试清理，且不影响当前索引可用性。
        var stale = Path.Combine(work, "search.era", "search-999999.eraindex");
        File.WriteAllText(stale, "incomplete-build");
        var idle = RunEngine(db, index, full: false, options: prodOptions);
        Program.Check("Era switch: a run with no changes cleans up leftover generations", !File.Exists(stale),
            File.Exists(stale) ? "stale exists" : "ok");
        Program.Check("Era switch: a run with no changes does not rebuild", idle.Indexed == 0 && !idle.EraIncremental,
            $"indexed={idle.Indexed} inc={idle.EraIncremental}");

        // 改一首标题 + 新增一首 + 删除一首。
        using (var conn = Open(db))
        {
            Exec(conn, "UPDATE tracks SET title='zulu', file_mtime=10 WHERE id='e1'");
            InsertTrack(conn, "e4", Path.Combine(dir, "e4.mp3"), "echo", "[]", null, "fourth lyric", 4);
            Exec(conn, "DELETE FROM tracks WHERE id='e3'");
        }

        var inc = RunEngine(db, index, full: false, options: prodOptions);
        Program.Check("Era incremental: takes the incremental path", inc.EraIncremental,
            $"inc={inc.EraIncremental} written={inc.EraWritten}");
        Program.Check("Era incremental: only 2 tracks processed (one changed, one new)", inc.Indexed == 2, inc.Indexed.ToString());
        Program.Check("Era incremental: delete 1 track", inc.Deleted == 1, inc.Deleted.ToString());
        Program.Check("Era incremental: 3 live docs", inc.EraLiveDocs == 3, inc.EraLiveDocs.ToString());
        // 2/5 = 40% 死行，已过 20% 阈值 → 同一次增量内自动合并。
        Program.Check("Era incremental: dead rows over the threshold trigger a merge",
            inc.EraMerged && inc.EraSegments == 1, $"merged={inc.EraMerged} seg={inc.EraSegments}");
        Program.Check("Era incremental: tombstone count 2 (old version plus delete)", inc.EraDeadDocs == 2, inc.EraDeadDocs.ToString());

        SearchSession.CloseCached();
        Program.Check("Era incremental: the new title is searchable", EraHit(index, db, "zulu", "e1"), "zulu");
        Program.Check("Era incremental: the old title no longer matches", !EraHit(index, db, "alpha", "e1"), "alpha");
        Program.Check("Era incremental: the new track is searchable", EraHit(index, db, "echo", "e4"), "echo");
        Program.Check("Era incremental: the deleted track no longer matches", !EraHit(index, db, "delta", "e3"), "delta");
        Program.Check("Era incremental: an unchanged track still matches", EraHit(index, db, "bravo", "e2"), "bravo");

        // 连续改写同一首：达到段数 / 死行阈值时自动合并，段数不会无限增长。
        var merged = false;
        for (var i = 0; i < 10; i++)
        {
            using (var conn = Open(db))
                Exec(conn, $"UPDATE tracks SET file_mtime={100 + i} WHERE id='e2'");
            var step = RunEngine(db, index, full: false, options: prodOptions);
            merged |= step.EraMerged;
        }
        Program.Check("Era incremental: consecutive rewrites trigger a merge", merged);
        var eraStats = EraStore.IndexStats.Collect(Path.Combine(work, "search.era"));
        Program.Check("Era incremental: fewer than 8 segments after merging", eraStats.Segments < 8, eraStats.Segments.ToString());
        Program.Check("Era incremental: dead_ratio <20% after merging",
            eraStats.DeadRatio < 0.2, eraStats.DeadRatio.ToString("F4"));
        Program.Check("Era incremental: still 3 live docs", eraStats.Docs == 3, eraStats.Docs.ToString());
    }

    /* ------------------------------------------------------------------ */
    /* _scanner_meta 缺失：前向兼容                                        */
    /* ------------------------------------------------------------------ */

    private static void MissingScannerMeta(string root)
    {
        var db = Path.Combine(root, "lib-nometa.db");
        var index = Path.Combine(root, "idx-nometa.db");
        CreateLibrary(db, generation: null);
        using (var conn = Open(db))
        {
            InsertTrack(conn, "m1", Path.Combine(root, "m1.mp3"), "歌", "[]", null, "测试", 10);
        }

        var result = RunEngine(db, index, full: true, lrc: false);
        Program.Check("no _scanner_meta: no error and generation==0", result.Generation == 0, result.Generation.ToString());
        Program.Check("no _scanner_meta: the index is still built", DocCount(index) == 1,
            DocCount(index).ToString());
    }
}
