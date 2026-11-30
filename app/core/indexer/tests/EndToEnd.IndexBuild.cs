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
        Program.Check("全量: total==4", full.Total == 4, full.Total.ToString());
        Program.Check("全量: indexed==4", full.Indexed == 4, full.Indexed.ToString());
        Program.Check("全量: full==true", full.Full);
        Program.Check("全量: generation==5", full.Generation == 5, full.Generation.ToString());
        Program.Check("全量: 不写 v7 search.db（EraStore 唯一写入）", !File.Exists(index),
            "search.db exists");
        Program.Check("全量: CURRENT 指向 EraStore 快照",
            EraStore.CurrentPointer.Read(EraDir(index)) is not null);

        var manifest = ReadManifest(index);
        Program.Check("meta: analyzer 版本锚",
            manifest.Anchors.AnalyzerVersion == Analyzer.AnalyzerVersion,
            manifest.Anchors.AnalyzerVersion.ToString());
        Program.Check("meta: 元数据版本 >= CurrentMetaVersion",
            manifest.MetaVersion >= EraStore.Manifest.CurrentMetaVersion,
            manifest.MetaVersion.ToString());
        Program.Check("meta: index_lrc==0", !ManifestHas(manifest, EraStore.ManifestOptionsBits.IndexLrc));
        Program.Check("meta: pinyin==1", ManifestHas(manifest, EraStore.ManifestOptionsBits.Pinyin));
        // T3.9：v15 首字母列是 bigram，Manifest 必须如实声明该能力（旧索引不得声明）。
        Program.Check("meta: 宣称 initials_bigram（v15 分析器）",
            manifest.Capabilities.Contains(IndexCapabilities.InitialsBigram)
            && manifest.Anchors.AnalyzerVersion >= Analyzer.InitialsBigramMinVersion,
            string.Join(',', manifest.Capabilities));

        Program.Check("EraStore 活 doc==4", DocCount(index) == 4, DocCount(index).ToString());

        Program.Check("Era: 列过滤 {title_tok} : (\"晴天\") 命中 t1",
            MatchContainsTrack(index, "{title_tok} : (\"晴天\")", "t1"));
        Program.Check("Era: 短语 \"wo ai ni\" 命中 t1",
            MatchContainsTrack(index, "\"wo ai ni\"", "t1"));
        var helloHits = MatchHits(index, "hello");
        Program.Check("Era: bm25 打分可执行且非零",
            helloHits.Count == 1 && helloHits[0].Score != 0,
            helloHits.Count == 1 ? helloHits[0].Score.ToString("F4") : $"hits={helloHits.Count}");

        // 表达式：中文子串（原始已归一，无需分析器）
        Program.Check("匹配 '爱你' 命中 2（t1/t2）", MatchCount(index, "爱你") == 2,
            MatchCount(index, "爱你").ToString());
        // 繁体查询：原始 '愛' 命中 0（未归一），经分析器归一后命中 t2（及 t1）
        Program.Check("匹配 原始 '愛' ==0（需分析器）", MatchCount(index, "愛") == 0,
            MatchCount(index, "愛").ToString());
        Program.Check("匹配 分析('愛') 命中 t2", MatchCount(index, Analyzed("愛")) >= 1);
        Program.Check("分析('愛') 命中 t2 的 doc", MatchContainsTrack(index, Analyzed("愛"), "t2"));
        // 拼音（全拼相邻短语）与首字母（v4：元数据/歌词分列；v15：列内是相邻 bigram）
        Program.Check("匹配 pinyin 短语 'wo ai ni' 命中 t1", MatchContainsTrack(index, "\"wo ai ni\"", "t1"));
        Program.Check("v15 首字母 bigram 短语 'wa an nz zg' 命中 t1",
            MatchContainsTrack(index, "{initials_lyrics_tok} : \"wa an nz zg\"", "t1"));
        // v4 分列：**元数据**首字母（晴天 → qt）在 initials_meta_tok；
        // **歌词**首字母（我爱你中国 → wanzg）在 initials_lyrics_tok。
        Program.Check("首字母列过滤 {initials_meta_tok} : 'qt'（标题首字母）命中 t1",
            MatchContainsTrack(index, "{initials_meta_tok} : \"qt\"", "t1"));
        Program.Check("首字母列过滤 {initials_lyrics_tok} : 'wa an nz zg'（歌词首字母）命中 t1",
            MatchContainsTrack(index, "{initials_lyrics_tok} : \"wa an nz zg\"", "t1"));
        Program.Check("歌词首字母不在 initials_meta_tok（v4 分列）",
            !MatchContainsTrack(index, "{initials_meta_tok} : \"wa an nz zg\"", "t1"));
        // 首字母 bigram 不在拼音两列 → 拼音列过滤下不命中
        Program.Check("拼音两列 : 'wa an nz zg' 不命中（首字母已拆出）",
            !MatchContainsTrack(index, "{pinyin_meta_tok pinyin_lyrics_tok} : \"wa an nz zg\"", "t1"));
        // v4 分列：歌词拼音不在元数据拼音列 → 元数据范围的列过滤收得住（旧版混列时收不住）
        Program.Check("歌词拼音不在 pinyin_meta_tok（v4 分列）",
            MatchContainsTrack(index, "{pinyin_lyrics_tok} : \"wo ai ni\"", "t1")
            && !MatchContainsTrack(index, "{pinyin_meta_tok} : \"wo ai ni\"", "t1"));
        // 连写全拼（查询侧 woaini → wo ai ni，镜像 Dart compileMatch 的相邻短语）
        var woaini = Analyzer.AnalyzeQuery("woaini").Pinyin;
        Program.Check("E2E 连写全拼分析 == wo ai ni", string.Join(' ', woaini) == "wo ai ni",
            string.Join(' ', woaini));
        Program.Check("匹配 连写全拼短语 \"wo ai ni\" 命中 t1",
            MatchContainsTrack(index, "\"wo ai ni\"", "t1"));
        // 拉丁前缀 / 整词
        Program.Check("匹配 'hello' 命中 t3", MatchContainsTrack(index, "hello", "t3"));
        Program.Check("匹配 前缀 '\"hel\"*' 命中 t3", MatchContainsTrack(index, "\"hel\"*", "t3"));

        // ---- 增量：改 t1 的 file_mtime ----
        Exec(db, "UPDATE tracks SET file_mtime = 9999 WHERE id = 't1'");
        var (inc, incQueries) = RunEngineDetailed(db, index, full: false, lrc: false);
        Program.Check("增量(改 mtime): full==false", !inc.Full);
        Program.Check("增量(改 mtime): indexed==1", inc.Indexed == 1, inc.Indexed.ToString());
        Program.Check("增量(改 mtime): deleted==0", inc.Deleted == 0, inc.Deleted.ToString());
        Program.Check("增量(改 mtime): skipped==3", inc.Skipped == 3, inc.Skipped.ToString());
        Program.Check("增量(改 mtime): 仅 1 次内容查询（未全库读歌词）", incQueries == 1, incQueries.ToString());
        Program.Check("增量: t1 mtime 已更新", DocState(index, "t1").Mtime == 9999,
            DocState(index, "t1").Mtime.ToString());

        // ---- 增量：删除 t4（无脏曲 → 零内容读取）----
        Exec(db, "DELETE FROM tracks WHERE id = 't4'");
        var (del, delQueries) = RunEngineDetailed(db, index, full: false, lrc: false);
        Program.Check("删除: deleted==1", del.Deleted == 1, del.Deleted.ToString());
        Program.Check("删除: 仅删除、无内容查询", delQueries == 0, delQueries.ToString());
        Program.Check("删除: 活 doc==3", DocCount(index) == 3, DocCount(index).ToString());
        Program.Check("删除: t4 不再是活文档", !TrackExists(index, "t4"));
        Program.Check("删除: 歌词 '删除' 不再命中", MatchCount(index, Analyzed("删除")) == 0,
            MatchCount(index, Analyzed("删除")).ToString());

        // ---- .lrc 子开关：开（选项变化触发全量重建，侧车并入）----
        var lrcOn = RunEngine(db, index, full: false, lrc: true);
        Program.Check(".lrc 开: 构建选项变化触发全量重建", lrcOn.Full, lrcOn.Full.ToString());
        Program.Check(".lrc 开: 全量重算 t3 并入侧车", lrcOn.Indexed == 3, lrcOn.Indexed.ToString());
        Program.Check(".lrc 开: meta.index_lrc==1",
            ManifestHas(ReadManifest(index), EraStore.ManifestOptionsBits.IndexLrc));
        Program.Check(".lrc 开: indexed_lrc_size>0", DocState(index, "t3").LrcSize > 0,
            DocState(index, "t3").LrcSize.ToString());
        Program.Check(".lrc 开: 匹配 侧车文本 '蓝蓝的天' 命中 t3",
            MatchContainsTrack(index, "{lyrics_tok} : \"蓝蓝 蓝的 的天\"", "t3"));

        // ---- .lrc 子开关：关（只写偏好，允许保留现有索引，不强制重建）----
        var lrcOff = RunEngine(db, index, full: false, lrc: false);
        Program.Check(".lrc 关: 不因关闭而重建（保留现有索引）", !lrcOff.Full, lrcOff.Full.ToString());
        Program.Check(".lrc 关: 旧索引仍声明侧车能力（重建后收敛）",
            ManifestHas(ReadManifest(index), EraStore.ManifestOptionsBits.IndexLrc));

        // 用户显式全量重建才按新选项收敛：侧车清理。
        var lrcDrop = RunEngine(db, index, full: true, lrc: false);
        Program.Check(".lrc 关: 手动全量重建后 meta.index_lrc==0", lrcDrop.Full
            && !ManifestHas(ReadManifest(index), EraStore.ManifestOptionsBits.IndexLrc));
        Program.Check(".lrc 关: 手动全量重建后 indexed_lrc_size==0",
            DocState(index, "t3").LrcSize == 0, DocState(index, "t3").LrcSize.ToString());
        Program.Check(".lrc 关: 手动全量重建后侧车文本不再命中",
            MatchCount(index, "{lyrics_tok} : \"蓝蓝 蓝的 的天\"") == 0,
            MatchCount(index, "{lyrics_tok} : \"蓝蓝 蓝的 的天\"").ToString());

        // ---- 无变更：全 skipped，且零内容查询（未读歌词）----
        var (idle, idleQueries) = RunEngineDetailed(db, index, full: false, lrc: false);
        Program.Check("无变更: indexed==0 && deleted==0", idle.Indexed == 0 && idle.Deleted == 0,
            $"indexed={idle.Indexed} deleted={idle.Deleted}");
        Program.Check("无变更: 零内容查询（未全库读歌词）", idleQueries == 0, idleQueries.ToString());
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
        Program.Check("连续全量: 第 1 次 indexed==1", first.Indexed == 1, first.Indexed.ToString());
        Program.Check("连续全量: 第 1 次后活 doc==1", DocCount(index) == 1, DocCount(index).ToString());
        var firstCurrent = EraStore.CurrentPointer.Read(EraDir(index));
        Program.Check("连续全量: 第 1 次后 CURRENT 存在", firstCurrent is not null, firstCurrent ?? "(null)");

        // ② 增量：新增 r2。
        using (var conn = Open(db))
            InsertTrack(conn, "r2", Path.Combine(dir, "r2.mp3"), "第二首", "[]", null, "海边", 2000);
        var inc1 = RunEngine(db, index, full: false, lrc: false);
        Program.Check("连续全量: 替换前增量 indexed==1", inc1.Indexed == 1, inc1.Indexed.ToString());
        Program.Check("连续全量: 替换前增量可搜到 r2",
            MatchContainsTrack(index, Analyzed("第二首"), "r2"));

        // ③ 第二次全量：必须能完成并产出新快照。
        IndexerResult? second = null;
        string? error = null;
        try { second = RunEngine(db, index, full: true, lrc: false); }
        catch (Exception ex) { error = ex.Message; }
        Program.Check("连续全量: 同一进程内第 2 次全量可完成", error is null, error);
        if (second is null) return;

        Program.Check("连续全量: 第 2 次 indexed==2", second.Indexed == 2, second.Indexed.ToString());
        Program.Check("连续全量: 第 2 次后活 doc==2", DocCount(index) == 2, DocCount(index).ToString());
        Program.Check("连续全量: 第 2 次后 CURRENT 有效",
            EraStore.CurrentPointer.Read(EraDir(index)) is not null);

        // ④ 替换后的增量：必须写进**新**世代。
        using (var conn = Open(db))
            InsertTrack(conn, "r3", Path.Combine(dir, "r3.mp3"), "第三首", "[]", null, "星空", 3000);
        var inc2 = RunEngine(db, index, full: false, lrc: false);
        Program.Check("连续全量: 替换后增量 indexed==1", inc2.Indexed == 1, inc2.Indexed.ToString());
        Program.Check("连续全量: 替换后增量落库（r3 可搜到）",
            MatchContainsTrack(index, Analyzed("第三首"), "r3"));
        Program.Check("连续全量: 三首齐备", DocCount(index) == 3, DocCount(index).ToString());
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
        Program.Check("Era 增量: 生产路径不写 search.db（T3.13）", !File.Exists(index),
            "search.db exists");
        Program.Check("Era 增量: 全量 written", full.EraWritten && !full.EraIncremental,
            $"written={full.EraWritten} inc={full.EraIncremental}");
        Program.Check("Era 增量: 全量 3 活 doc / 1 段",
            full.EraLiveDocs == 3 && full.EraSegments == 1, $"{full.EraLiveDocs}/{full.EraSegments}");
        // T3.15：小索引（<24 段）不做全量构建后的自动压缩；before/after 字段仍自洽。
        Program.Check("Era 增量: 小索引跳过自动压缩",
            !full.EraCompacted && full.EraSegmentsBeforeCompact == full.EraSegments,
            $"compacted={full.EraCompacted} before={full.EraSegmentsBeforeCompact}");

        // T3.15：上一次全量留下的「未被 CURRENT 引用」的旧世代（Windows 占用导致删除失败）
        // 必须在后续任意一次运行里被重试清理，且不影响当前索引可用性。
        var stale = Path.Combine(work, "search.era", "search-999999.eraindex");
        File.WriteAllText(stale, "incomplete-build");
        var idle = RunEngine(db, index, full: false, options: prodOptions);
        Program.Check("Era 切换: 无变更运行清理残留世代", !File.Exists(stale),
            File.Exists(stale) ? "stale exists" : "ok");
        Program.Check("Era 切换: 无变更运行不重建", idle.Indexed == 0 && !idle.EraIncremental,
            $"indexed={idle.Indexed} inc={idle.EraIncremental}");

        // 改一首标题 + 新增一首 + 删除一首。
        using (var conn = Open(db))
        {
            Exec(conn, "UPDATE tracks SET title='zulu', file_mtime=10 WHERE id='e1'");
            InsertTrack(conn, "e4", Path.Combine(dir, "e4.mp3"), "echo", "[]", null, "fourth lyric", 4);
            Exec(conn, "DELETE FROM tracks WHERE id='e3'");
        }

        var inc = RunEngine(db, index, full: false, options: prodOptions);
        Program.Check("Era 增量: 走增量路径", inc.EraIncremental,
            $"inc={inc.EraIncremental} written={inc.EraWritten}");
        Program.Check("Era 增量: 只处理 2 首（改 + 新）", inc.Indexed == 2, inc.Indexed.ToString());
        Program.Check("Era 增量: 删除 1 首", inc.Deleted == 1, inc.Deleted.ToString());
        Program.Check("Era 增量: 活 doc 3", inc.EraLiveDocs == 3, inc.EraLiveDocs.ToString());
        // 2/5 = 40% 死行，已过 20% 阈值 → 同一次增量内自动合并。
        Program.Check("Era 增量: 死行过阈值触发合并",
            inc.EraMerged && inc.EraSegments == 1, $"merged={inc.EraMerged} seg={inc.EraSegments}");
        Program.Check("Era 增量: 墓碑计数 2（旧版 + 删除）", inc.EraDeadDocs == 2, inc.EraDeadDocs.ToString());

        SearchSession.CloseCached();
        Program.Check("Era 增量: 新标题可搜到", EraHit(index, db, "zulu", "e1"), "zulu");
        Program.Check("Era 增量: 旧标题不再命中", !EraHit(index, db, "alpha", "e1"), "alpha");
        Program.Check("Era 增量: 新增曲可搜到", EraHit(index, db, "echo", "e4"), "echo");
        Program.Check("Era 增量: 删除曲不再命中", !EraHit(index, db, "delta", "e3"), "delta");
        Program.Check("Era 增量: 未变曲仍命中", EraHit(index, db, "bravo", "e2"), "bravo");

        // 连续改写同一首：达到段数 / 死行阈值时自动合并，段数不会无限增长。
        var merged = false;
        for (var i = 0; i < 10; i++)
        {
            using (var conn = Open(db))
                Exec(conn, $"UPDATE tracks SET file_mtime={100 + i} WHERE id='e2'");
            var step = RunEngine(db, index, full: false, options: prodOptions);
            merged |= step.EraMerged;
        }
        Program.Check("Era 增量: 连续改写触发合并", merged);
        var eraStats = EraStore.IndexStats.Collect(Path.Combine(work, "search.era"));
        Program.Check("Era 增量: 合并后段数 <8", eraStats.Segments < 8, eraStats.Segments.ToString());
        Program.Check("Era 增量: 合并后 dead_ratio <20%",
            eraStats.DeadRatio < 0.2, eraStats.DeadRatio.ToString("F4"));
        Program.Check("Era 增量: 活 doc 仍为 3", eraStats.Docs == 3, eraStats.Docs.ToString());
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
        Program.Check("无 _scanner_meta: 不报错且 generation==0", result.Generation == 0, result.Generation.ToString());
        Program.Check("无 _scanner_meta: 仍建索引", DocCount(index) == 1,
            DocCount(index).ToString());
    }
}
