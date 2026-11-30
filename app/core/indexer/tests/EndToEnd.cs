// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Text;
using Archoera.Indexer.EraStore.Iterators;
using Archoera.Lyrics;
using Microsoft.Data.Sqlite;

namespace Archoera.Indexer.Tests;

/// <summary>
/// 端到端 round-trip：用 Microsoft.Data.Sqlite 建一个 <c>library.db</c> fixture，
/// 跑 <see cref="IndexerEngine"/> 全量 / 增量，直接对 EraStore（<c>search.era/</c>）断言：
/// <list type="bullet">
///   <item>全量：CURRENT 指向新快照、Manifest 元数据、活 doc 数、表达式命中
///         （中文子串 / 繁体经分析、拼音 / 首字母、拉丁前缀）；</item>
///   <item>增量：改 mtime 只重算该曲；删除曲目不再出现在活文档 / 查询结果；</item>
///   <item><c>.lrc</c> 子开关开 / 关各一次（并入 / 清理）；</item>
///   <item><c>_scanner_meta</c> 缺失时世代按 0、不报错（前向兼容）。</item>
/// </list>
/// </summary>
internal static partial class EndToEnd
{
    public static void Run()
    {
        var root = Path.Combine(Path.GetTempPath(), "archoera-indexer-e2e-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            FullAndIncremental(root);
            MissingScannerMeta(root);
            LrcReading(root);
            SidecarDirectoryCache(root);
            MultilingualLayers(root);
            LyricsPreprocessIntegration(root);
            OversizeTermGuard(root);
            RomajiLyrics(root);
            InitialsLyricsOption(root);
            InitialsBigramSearch(root);
            ProductionRomanizationNoPositions(root);
            RepeatedFullBuild(root);
            EraIncremental(root);
            AutoMaintainWithoutDirty(root);
            FullBuildCompactionWritesFreshGeneration(root);
        }
        finally
        {
            TryDelete(root);
        }
    }

    /* ------------------------------------------------------------------ */
    /* 引擎 / fixture 辅助                                                 */
    /* ------------------------------------------------------------------ */
    internal static IndexerResult RunEngine(string db, string index, bool full, bool lrc)
        => RunEngineDetailed(db, index, full, lrc).Result;

    /// <summary>按显式选项运行引擎（T2-9 等开关需要）。</summary>
    private static IndexerResult RunEngine(string db, string index, bool full, IndexerOptions options)
        => RunEngineDetailed(db, index, full, options).Result;

    private static (IndexerResult Result, int ContentQueries) RunEngineDetailed(
        string db, string index, bool full, IndexerOptions options)
    {
        var engine = new IndexerEngine();
        var result = engine.Run(db, index, full, options);
        return (result, engine.ContentQueries);
    }

    /// <summary>运行引擎并回传阶段二「取内容」SQL 次数（用于断言未全库读歌词）。</summary>
    private static (IndexerResult Result, int ContentQueries) RunEngineDetailed(
        string db, string index, bool full, bool lrc)
    {
        // 主流程夹具沿用 v4 口径：歌词首字母开启，覆盖首字母分列断言；
        // 默认关闭（T3.4 V4）由 InitialsLyricsOption 单独覆盖。
        var options = new IndexerOptions
        {
            IndexLrc = lrc,
            Pinyin = true,
            LyricsPinyin = true,
            InitialsLyrics = true,
        };
        return RunEngineDetailed(db, index, full, options);
    }

    internal static void CreateLibrary(string path, long? generation)
    {
        if (File.Exists(path)) File.Delete(path);
        using var conn = Open(path);
        // 与 scanner 的 tracks 表同形（v3：含 .lrc 侧车列——**扫描器写入、索引器只读**）。
        Exec(conn, """
            CREATE TABLE tracks (
                id TEXT PRIMARY KEY, path TEXT NOT NULL UNIQUE, title TEXT NOT NULL,
                track INTEGER, artists TEXT NOT NULL DEFAULT '[]', album TEXT,
                duration INTEGER NOT NULL, cover TEXT, codec TEXT, sample_rate INTEGER,
                bit_rate INTEGER, channels INTEGER, bits_per_sample INTEGER,
                file_size INTEGER NOT NULL, file_mtime INTEGER, file_ctime INTEGER,
                scanned_at INTEGER NOT NULL, lyrics TEXT, loudness_lufs REAL, loudness_peak REAL,
                lyrics_lrc TEXT, lyrics_lrc_trans TEXT, lyrics_lrc_romaji TEXT,
                lrc_mtime INTEGER, lrc_size INTEGER, lrc_checked INTEGER
            )
            """);
        if (generation.HasValue)
        {
            Exec(conn, "CREATE TABLE _scanner_meta (generation INTEGER)");
            Exec(conn, $"INSERT INTO _scanner_meta (generation) VALUES ({generation.Value})");
        }
    }

    /// <summary>
    /// 写入 scanner 负责的 <c>.lrc</c> 侧车列（**索引器只读 DB**，不再读文件系统）：
    /// 存**原始文本**（保时间轴，播放侧也用同一份），mtime/size 供脏集判定。
    /// </summary>
    private static void SetSidecar(
        SqliteConnection conn, string id, string? main, string? trans = null, string? romaji = null,
        long mtime = 100)
    {
        var exists = main is not null || trans is not null || romaji is not null;
        using var cmd = conn.CreateCommand();
        cmd.CommandText =
            "UPDATE tracks SET lyrics_lrc=@m, lyrics_lrc_trans=@t, lyrics_lrc_romaji=@r, "
            + "lrc_mtime=@mt, lrc_size=@s, lrc_checked=1 WHERE id=@id";
        cmd.Parameters.AddWithValue("@m", (object?)main ?? DBNull.Value);
        cmd.Parameters.AddWithValue("@t", (object?)trans ?? DBNull.Value);
        cmd.Parameters.AddWithValue("@r", (object?)romaji ?? DBNull.Value);
        cmd.Parameters.AddWithValue("@mt", exists ? mtime : 0);
        cmd.Parameters.AddWithValue("@s", (main?.Length ?? 0) + (trans?.Length ?? 0) + (romaji?.Length ?? 0));
        cmd.Parameters.AddWithValue("@id", id);
        cmd.ExecuteNonQuery();
    }

    internal static void InsertTrack(
        SqliteConnection conn, string id, string path, string title,
        string artists, string? album, string? lyrics, long mtime)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            INSERT INTO tracks (id, path, title, artists, album, duration, file_size, file_mtime,
                                file_ctime, scanned_at, lyrics)
            VALUES (@id, @path, @title, @artists, @album, 0, 0, @mtime, 0, 0, @lyrics)
            """;
        cmd.Parameters.AddWithValue("@id", id);
        cmd.Parameters.AddWithValue("@path", path);
        cmd.Parameters.AddWithValue("@title", title);
        cmd.Parameters.AddWithValue("@artists", artists);
        cmd.Parameters.AddWithValue("@album", (object?)album ?? DBNull.Value);
        cmd.Parameters.AddWithValue("@mtime", mtime);
        cmd.Parameters.AddWithValue("@lyrics", (object?)lyrics ?? DBNull.Value);
        cmd.ExecuteNonQuery();
    }

    internal static SqliteConnection Open(string path)
    {
        // 走 LibraryDb.ConnectionString（Pooling=False）：断言必须读**当前**文件。
        // 若沿用连接池，库被替换后池里仍留着指向旧 inode 的句柄，断言会静默读到旧快照。
        var conn = new SqliteConnection(LibraryDb.ConnectionString(path));
        conn.Open();
        return conn;
    }

    private static void Exec(SqliteConnection conn, string sql)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = sql;
        cmd.ExecuteNonQuery();
    }

    private static void Exec(string path, string sql)
    {
        using var conn = Open(path);
        Exec(conn, sql);
    }

    /* ------------------------------------------------------------------ */
    /* EraStore 断言辅助                                                   */
    /* ------------------------------------------------------------------ */

    /// <summary>与索引器同一目录约定：<c>&lt;index 目录&gt;/search.era</c>。</summary>
    internal static string EraDir(string index)
        => Path.Combine(Path.GetDirectoryName(Path.GetFullPath(index)) ?? ".", IndexerEngine.EraStoreDirName);

    private static string EraFile(string index)
    {
        var dir = EraDir(index);
        var name = EraStore.CurrentPointer.Read(dir)
            ?? throw new InvalidOperationException($"EraStore CURRENT 缺失: {dir}");
        return Path.Combine(dir, name);
    }

    /// <summary>索引目录里的世代文件名（升序），用于断言「只剩 CURRENT 一个文件」。</summary>
    private static string[] EraGenerationFiles(string dir) =>
        Directory.GetFiles(dir, "search-*.eraindex")
            .Select(Path.GetFileName)
            .Where(name => name is not null)
            .Select(name => name!)
            .OrderBy(name => name, StringComparer.Ordinal)
            .ToArray();

    /// <summary>读取当前快照的 Manifest（CURRENT + 提交槽恢复）。</summary>
    internal static EraStore.Manifest ReadManifest(string index)
        => EraStore.StoreReader.TryReadManifest(EraFile(index))
            ?? throw new InvalidOperationException($"EraStore Manifest 不可读: {index}");

    private static bool ManifestHas(EraStore.Manifest manifest, int bit) => (manifest.OptionsBits & bit) != 0;

    /// <summary>活 doc 数（Manifest 口径）。</summary>
    private static uint DocCount(string index)
        => EraStore.IndexStats.Collect(EraDir(index)).Docs;

    /// <summary>单曲 DocStore 状态；不存在（已删除 / 死行）时 Found=false。</summary>
    internal static (bool Found, long Mtime, long LrcMtime, long LrcSize, ushort[] Lengths)
        DocState(string index, string trackId)
    {
        using var reader = new EraStore.StoreReader(EraFile(index));
        foreach (var seg in reader.OpenPerSegment())
        {
            for (var doc = 0; doc < seg.Docs.Count; doc++)
            {
                if (!seg.IsLive(doc)) continue;
                if (!string.Equals(seg.Docs.TrackId(doc), trackId, StringComparison.Ordinal)) continue;
                var lengths = new ushort[12];
                for (var i = 0; i < 12; i++)
                    lengths[i] = seg.Docs.DocLen(doc, (EraStore.FieldId)(i + 1));
                return (true, seg.Docs.Mtime(doc), seg.Docs.LrcMtime(doc), seg.Docs.LrcSize(doc), lengths);
            }
        }
        return (false, 0, 0, 0, Array.Empty<ushort>());
    }

    private static bool TrackExists(string index, string trackId) => DocState(index, trackId).Found;

    private static ushort[] DocLengths(string index, string trackId) => DocState(index, trackId).Lengths;

    private static List<EraStore.EraCandidate> MatchHits(string index, string expression)
    {
        using var reader = new EraStore.StoreReader(EraFile(index));
        return EraStore.EraQueryPlan.Execute(reader, expression, -1);
    }

    private static int MatchCount(string index, string expression)
        => MatchHits(index, expression)
            .Select(hit => hit.TrackIdHex)
            .Distinct(StringComparer.Ordinal)
            .Count();

    private static bool MatchContainsTrack(string index, string expression, string trackId)
        => MatchHits(index, expression).Any(hit =>
            string.Equals(hit.TrackIdHex, trackId, StringComparison.Ordinal));

    private static string Analyzed(string text)
    {
        var tokens = Analyzer.AnalyzeQuery(text).Lexical.Where(t => t.Length > 0).ToList();
        return tokens.Count == 0
            ? "\"\""
            : string.Join(" AND ", tokens.Select(SearchQuery.Quote));
    }

    internal static void TryDelete(string dir)
    {
        try { if (Directory.Exists(dir)) Directory.Delete(dir, recursive: true); }
        catch { /* 临时目录清理失败不影响测试结果 */ }
    }

    /// <summary>走生产查询路径（SearchSession → EraStore）判断某曲是否命中。</summary>
    private static bool EraHit(string index, string library, string query, string trackId)
    {
        try
        {
            var result = SearchSession.Run(index, new SearchRequest
            {
                Query = query,
                Limit = 20,
                Fuzzy = true,
            }, library);
            return result.Items.Any(hit => string.Equals(hit.TrackId, trackId, StringComparison.Ordinal));
        }
        finally
        {
            SearchSession.CloseCached();
        }
    }

    /// <summary>走生产查询路径（SearchSession → EraStore）判断某曲是否命中（不做容错）。</summary>
    private static bool SessionHit(string index, string library, string query, string trackId)
    {
        try
        {
            var result = SearchSession.Run(index, new SearchRequest
            {
                Query = query,
                Limit = 20,
            }, library);
            return result.Items.Any(hit => string.Equals(hit.TrackId, trackId, StringComparison.Ordinal));
        }
        finally
        {
            SearchSession.CloseCached();
        }
    }
}
