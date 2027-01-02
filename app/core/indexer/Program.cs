// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Buffers;
using System.Text;
using System.Text.Json;
using Archoera.Indexer.EraStore;

namespace Archoera.Indexer;

/// <summary>
/// Archoera 本地曲库搜索索引器 CLI。
///
/// 用法：
///   archoera-indexer build [--full] [--index-lrc] [--pinyin] [--lyrics-pinyin]
///                          [--romaji-lyrics] [--initials-lyrics]
///                          [--db &lt;library.db&gt;] [--index &lt;search.db&gt;] [--batch &lt;n&gt;]
///   archoera-indexer query &lt;text&gt; [--index &lt;search.db&gt;] [--library &lt;library.db&gt;]
///                          [--limit &lt;n&gt;] [--raw] [--session] [--scheme &lt;id&gt;] [--explain]
///   archoera-indexer analyze &lt;field&gt; &lt;text&gt;
///   archoera-indexer dump   --index &lt;目录或.eraindex&gt; [--field &lt;1..12|0x01&gt;]
///                           [--prefix &lt;文本&gt;] [--limit &lt;n&gt;]
///   archoera-indexer verify --index &lt;目录或.eraindex&gt;
///   archoera-indexer stats  --index &lt;目录或.eraindex&gt;
///   archoera-indexer header --index &lt;目录或.eraindex&gt; [--check-license]
///       # 展示 Header；--check-license 才检查来源/许可标识并警告（不拒绝读取）
///   archoera-indexer compact --index &lt;search.db|目录&gt; [--max-docs 4000] [--budget-seconds 2]
///       # 手动压缩；全量 build 结束后也会自动做一次有界压缩（见 BuildCompactor）
///       # 压缩后若留下可见垃圾（&gt;64 KiB 未引用字节）会再整理一次（见 Defragmenter）
///   archoera-indexer defrag --index &lt;search.db|目录&gt;
///       # 把 CURRENT 世代重写为只含活段体的新文件（崩溃安全，原子切换 CURRENT）
///   archoera-indexer replay run    --index &lt;search.db&gt; --queries &lt;queries.jsonl&gt; --out &lt;run.json&gt;
///   archoera-indexer replay corpus --library &lt;library.db&gt; --tracks &lt;n&gt; --out &lt;subset.db&gt;
///   archoera-indexer replay sample --log &lt;查询日志.jsonl&gt; --out &lt;queries.jsonl&gt;
///                                   [--library &lt;library.db&gt; [--with-lyrics]]
///                                   [--replay &lt;n&gt;] [--seed &lt;int&gt;] [--limit &lt;n&gt;]
///   archoera-indexer replay compare --baseline &lt;baseline.json&gt; --run &lt;run.json&gt; [--out &lt;diff.json&gt;]
///   archoera-indexer lyrics stats   --library &lt;library.db&gt; [--out &lt;json&gt;] [--no-lrc]
///   archoera-indexer version
///
/// stdout：JSON 进度 / 结果（TS / Dart 风格，与 scanner 一致）；stderr：人类日志。
/// exit code：0=成功，1=参数 / 运行错误，2=取消。
/// </summary>
public static class Program
{
    public static int Main(string[] args)
    {
        if (args.Length == 0)
        {
            PrintUsage();
            return 1;
        }

        return args[0].ToLowerInvariant() switch
        {
            "build" => RunBuild(args[1..]),
            "query" => RunQuery(args[1..]),
            "analyze" => RunAnalyze(args[1..]),
            "dump" => RunDump(args[1..]),
            "verify" => RunVerify(args[1..]),
            "stats" => RunStats(args[1..]),
            "header" => RunHeader(args[1..]),
            "compact" => RunCompact(args[1..]),
            "defrag" => RunDefrag(args[1..]),
            "replay" => Replay.Run(args[1..]),
            "lyrics" => LyricsStats.Run(args[1..]),
            "version" => RunVersion(),
            "-h" or "--help" or "help" => PrintUsage(),
            _ => UnknownCommand(args[0]),
        };
    }

    /* ------------------------------------------------------------------ */
    /* build                                                               */
    /* ------------------------------------------------------------------ */

    private static int RunBuild(string[] args)
    {
        var full = false;
        var options = new IndexerOptions();
        string? dbPath = null;
        string? indexPath = null;

        for (int i = 0; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--full": case "-f": full = true; break;
                case "--index-lrc": options.IndexLrc = true; break;
                case "--pinyin": options.Pinyin = true; break;
                case "--no-pinyin": options.Pinyin = false; break;
                case "--lyrics-pinyin": options.LyricsPinyin = true; break;
                case "--romaji-lyrics": options.RomajiLyrics = true; break;
                case "--initials-lyrics": options.InitialsLyrics = true; break;
                case "--db": if (i + 1 < args.Length) dbPath = args[++i]; break;
                case "--index": if (i + 1 < args.Length) indexPath = args[++i]; break;
                case "--batch": if (i + 1 < args.Length && int.TryParse(args[++i], out var b)) options.Batch = b; break;
                case "--help": case "-h": PrintUsage(); return 0;
            }
        }

        dbPath ??= Environment.GetEnvironmentVariable("ARCHOERA_DB_PATH");
        if (string.IsNullOrEmpty(dbPath))
        {
            Log.LogError("indexer", "missing source library path: set ARCHOERA_DB_PATH or use --db <library.db>");
            return 1;
        }
        if (!File.Exists(dbPath))
        {
            Log.LogError("indexer", $"source library not found: {dbPath}");
            return 1;
        }
        indexPath ??= Path.Combine(Path.GetDirectoryName(Path.GetFullPath(dbPath)) ?? ".", "search.db");

        Log.LogInfo("indexer", $"library={dbPath}");
        Log.LogInfo("indexer", $"index={indexPath} full={full} index_lrc={options.IndexLrc} pinyin={options.Pinyin} lyrics_pinyin={options.LyricsPinyin} romaji_lyrics={options.RomajiLyrics} initials_lyrics={options.InitialsLyrics}");

        using var cts = new CancellationTokenSource();
        Console.CancelKeyPress += (_, e) => { e.Cancel = true; cts.Cancel(); };

        var engine = new IndexerEngine(p => Console.WriteLine(IndexerJson.Progress(p)));
        try
        {
            var result = engine.Run(dbPath, indexPath, full, options, cts.Token);
            Console.WriteLine(IndexerJson.Result(result));
            return 0;
        }
        catch (OperationCanceledException)
        {
            Log.LogWarn("indexer", "canceled");
            return 2;
        }
        catch (Exception ex)
        {
            Log.LogFatal("indexer", $"FATAL: {ex}");
            return 1;
        }
    }

    /* ------------------------------------------------------------------ */
    /* query（调试：跑 bm25 排序）                                          */
    /* ------------------------------------------------------------------ */

    private static int RunQuery(string[] args)
    {
        if (args.Length == 0 || args[0].StartsWith('-'))
        {
            Console.Error.WriteLine(
                "usage: indexer query <text> [--index <search.db>] [--library <library.db>] [--limit <n>] [--raw] [--session] [--scheme <id>] [--explain] [--snippet] [--highlight|--no-highlight] [--cursor <next>] [--total none|capped|exact]");
            return 1;
        }

        var text = args[0];
        var raw = false;
        var limit = 20;
        string? indexPath = null;
        // --session：走**生产查询路径**（SearchSession：六趟渐进 + 趟次归因 pass）。
        // 默认（无该开关）只做单条 MATCH 的裸排名，是更早的人工判读工具。
        var session = false;
        var explain = false;
        var snippet = false;
        var highlight = false;
        string? scheme = null;
        string? libraryDb = null;
        string? cursorRaw = null;
        var totalMode = SearchTotalMode.None;

        for (int i = 1; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--raw": raw = true; break;
                case "--session": session = true; break;
                case "--explain": explain = true; session = true; break;
                case "--snippet": snippet = true; session = true; break;
                case "--highlight": highlight = true; session = true; break;
                case "--no-highlight": highlight = false; session = true; break;
                case "--cursor":
                    if (i + 1 < args.Length) { cursorRaw = args[++i]; session = true; }
                    break;
                case "--total":
                    if (i + 1 < args.Length)
                    {
                        if (!SearchPaging.TryParseTotalMode(args[++i], out totalMode))
                        {
                            Console.Error.WriteLine("--total must be none / capped / exact");
                            return 1;
                        }
                        session = true;
                    }
                    break;
                case "--scheme": if (i + 1 < args.Length) scheme = args[++i]; break;
                case "--library": if (i + 1 < args.Length) libraryDb = args[++i]; break;
                case "--index": if (i + 1 < args.Length) indexPath = args[++i]; break;
                case "--limit": if (i + 1 < args.Length && int.TryParse(args[++i], out var n)) limit = n; break;
            }
        }

        indexPath ??= Path.Combine(Directory.GetCurrentDirectory(), "search.db");
        var eraDir = Path.Combine(Path.GetDirectoryName(Path.GetFullPath(indexPath)) ?? ".", IndexerEngine.EraStoreDirName);
        if (!File.Exists(indexPath) && EraStore.CurrentPointer.Read(eraDir) is null)
        {
            Log.LogError("indexer", $"index not found: {indexPath}");
            return 1;
        }

        // §5.5.6：基础归一化表缺失时拒绝查询（不允许用不完整的表给出「看起来正常」的结果）。
        var pack = DataPack.Current;
        if (!pack.Present || !pack.FoundationOk)
        {
            Log.LogError("indexer", pack.FoundationError);
            return 1;
        }

        // 生产查询路径：逐趟渐进 + 每条命中带 pass 归因（精度审计 §6.3 / §7.3）。
        // 排障「这首歌为什么被搜出来」应当用这个，而不是默认的裸 MATCH。
        if (session)
        {
            if (raw)
            {
                Console.Error.WriteLine("--session and --raw are mutually exclusive (--session compiles the expression itself)");
                return 1;
            }
            SearchCursor? cursor = null;
            if (cursorRaw is not null)
            {
                if (!SearchPaging.TryDecode(cursorRaw, out var decodedCursor))
                {
                    Console.Error.WriteLine("invalid --cursor (not a v1 32-byte cursor)");
                    return 1;
                }
                cursor = decodedCursor;
            }

            var result = SearchSession.Run(indexPath, new SearchRequest
            {
                Query = text,
                Limit = limit,
                Fuzzy = true,
                Scheme = scheme,
                Explain = explain,
                Snippet = snippet,
                Highlight = highlight,
                Cursor = cursor,
                CursorRaw = cursorRaw,
                TotalMode = totalMode,
            }, libraryDb);
            Console.WriteLine(IndexerJson.QueryResult(result));
            return 0;
        }

        // 默认把输入当“人话”，经同一分析器归一为词元（AND 短语）；--raw 则原样作
        // EraStore 支持的 MATCH 子集（列作用域 / 引号 / 前缀 / AND / OR / 括号）。
        // T3.13：CLI 也走 EraStore，不再读 v7 的 search.db。
        var matchExpr = raw ? text : BuildMatchExpression(text);
        Log.LogInfo("indexer", $"MATCH: {matchExpr}");

        var eraName = EraStore.CurrentPointer.Read(eraDir);
        if (eraName is null)
        {
            Log.LogError("indexer", "EraStore CURRENT missing (index not ready)");
            return 1;
        }

        using var reader = new EraStore.StoreReader(Path.Combine(eraDir, eraName));
        // CLI 是人工判读工具：默认**不限候选**（-1），看真实全量排序（生产走 candidateCap）。
        var hits = EraStore.EraQueryPlan.Execute(reader, matchExpr, limit <= 0 ? -1 : limit);
        var rows = new List<(long DocId, double Score)>(hits.Count);
        var trackIds = new Dictionary<long, string>();
        foreach (var hit in hits)
        {
            var docId = (long)hit.SegmentId * 1_000_000L + hit.DocId;
            rows.Add((docId, hit.Score));
            trackIds[docId] = hit.TrackIdHex;
        }
        Console.WriteLine(IndexerJson.SearchResults(rows, trackIds));
        return 0;
    }

    /// <summary>把查询文本经分析器归一为 EraStore 支持的 MATCH 表达式（词元以空格连接）。</summary>
    private static string BuildMatchExpression(string text)
    {
        var query = Analyzer.AnalyzeQuery(text);
        var tokens = query.Lexical.Where(t => t.Length > 0).ToList();
        if (tokens.Count == 0) return "\"\"";
        return string.Join(' ', tokens);
    }

    /* ------------------------------------------------------------------ */
    /* compact（EraStore 分层压缩，T3.10 / 运维用）                         */
    /* ------------------------------------------------------------------ */

    /// <summary>
    /// 手动压缩：按 Tier 策略归并小段，直到段数低于触发线或时间预算耗尽。
    /// 可重复执行；每次只做有界工作，不阻塞查询。
    ///
    /// <para>合并是「向同一世代文件追加新段」，因此压缩后文件里仍留着旧段垃圾；
    /// 本命令在合并后若发现 <b>可见垃圾</b>（未引用字节 &gt; 64 KiB）会再做一次
    /// <see cref="EraStore.Defragmenter"/>，把文件缩回活数据大小。JSON 只在原有两个
    /// 键后追加字段（<c>merged</c> / <c>segments</c> 语义不变）。</para>
    /// </summary>
    private static int RunCompact(string[] args)
    {
        string? indexPath = null;
        var maxDocs = 4000;
        var budget = 2.0;
        for (var i = 0; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--index": if (i + 1 < args.Length) indexPath = args[++i]; break;
                case "--max-docs": if (i + 1 < args.Length && int.TryParse(args[++i], out var n) && n > 0)
                        maxDocs = n; break;
                case "--budget-seconds": if (i + 1 < args.Length
                        && double.TryParse(args[++i], System.Globalization.CultureInfo.InvariantCulture, out var b) && b > 0)
                        budget = b; break;
                case "--help": case "-h":
                    Console.Error.WriteLine("usage: indexer compact --index <search.db|dir> [--max-docs 4000] [--budget-seconds 2]");
                    Console.Error.WriteLine("  (if more than 64 KiB unreferenced bytes remain, the file is compacted once more)");
                    return 0;
            }
        }

        indexPath ??= Path.Combine(Directory.GetCurrentDirectory(), "search.db");
        var eraDir = Path.Combine(Path.GetDirectoryName(Path.GetFullPath(indexPath)) ?? ".", IndexerEngine.EraStoreDirName);
        var name = EraStore.CurrentPointer.Read(eraDir);
        if (name is null)
        {
            Log.LogError("indexer", "EraStore CURRENT missing");
            return 1;
        }
        var eraPath = Path.Combine(eraDir, name);
        try
        {
            var fileBytesBefore = new FileInfo(eraPath).Length;
            var (merged, segments) = EraStore.IncrementalUpdater.Maintain(
                eraPath,
                new EraStore.IncrementalOptions
                {
                    MergeMaxDocs = maxDocs,
                    MergeBudgetSeconds = budget,
                });

            // 压缩后 BEST-EFFORT 去碎片：只处理「可见垃圾」，纯净索引不动。
            // 整理失败只 warn（压缩本身已成功，旧世代仍可查询）。
            var defrag = new EraStore.DefragResult
            {
                FileBytesBefore = fileBytesBefore,
                FileBytesAfter = new FileInfo(eraPath).Length,
            };
            try
            {
                defrag = EraStore.Defragmenter.DefragIfGarbage(
                    eraPath, minOverheadRatio: 0.0, minGarbageBytes: EraStore.Defragmenter.MinAutoGarbageBytes);
            }
            catch (Exception ex)
            {
                Log.LogWarn("indexer", $"defrag after compaction failed (index still usable): {ex.Message}");
            }

            Console.WriteLine(
                $"{{\"merged\":{(merged ? "true" : "false")},\"segments\":{segments}"
                + $",\"defragged\":{(defrag.Ran ? "true" : "false")}"
                + $",\"fileBytesBefore\":{defrag.FileBytesBefore}"
                + $",\"fileBytesAfter\":{defrag.FileBytesAfter}"
                + $",\"liveBytes\":{defrag.LiveBytes}"
                + $",\"overheadBytesAfter\":{defrag.OverheadBytesAfter}"
                + $",\"defragMs\":{defrag.ElapsedMs}}}");
            return 0;
        }
        catch (Exception ex)
        {
            Log.LogError("indexer", $"compaction failed: {ex.Message}");
            return 1;
        }
    }

    /* ------------------------------------------------------------------ */
    /* defrag（EraStore 世代重写 / 空间回收，A2）                            */
    /* ------------------------------------------------------------------ */

    /// <summary>
    /// 把 <c>CURRENT</c> 指向的世代重写成只含活段体的新文件并原子切换。
    /// 适合在多次增量 / 压缩后回收「追加式合并」留下的旧段垃圾。
    /// </summary>
    private static int RunDefrag(string[] args)
    {
        string? indexPath = null;
        for (var i = 0; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--index": if (i + 1 < args.Length) indexPath = args[++i]; break;
                case "--help": case "-h":
                    Console.Error.WriteLine("usage: indexer defrag --index <search.db|dir>");
                    return 0;
            }
        }

        indexPath ??= Path.Combine(Directory.GetCurrentDirectory(), "search.db");
        var eraDir = Path.Combine(Path.GetDirectoryName(Path.GetFullPath(indexPath)) ?? ".", IndexerEngine.EraStoreDirName);
        var name = EraStore.CurrentPointer.Read(eraDir);
        if (name is null)
        {
            Log.LogError("indexer", "EraStore CURRENT missing");
            return 1;
        }
        var eraPath = Path.Combine(eraDir, name);

        try
        {
            var result = EraStore.Defragmenter.Defrag(eraPath);
            Console.WriteLine(
                $"{{\"defragged\":{(result.Ran ? "true" : "false")},\"gen\":{result.Gen}"
                + $",\"fileBytesBefore\":{result.FileBytesBefore}"
                + $",\"fileBytesAfter\":{result.FileBytesAfter}"
                + $",\"liveBytes\":{result.LiveBytes}"
                + $",\"overheadBytesBefore\":{result.OverheadBytesBefore}"
                + $",\"overheadBytesAfter\":{result.OverheadBytesAfter}"
                + $",\"defragMs\":{result.ElapsedMs}}}");
            return 0;
        }
        catch (Exception ex)
        {
            Log.LogError("indexer", $"defrag failed: {ex.Message}");
            return 1;
        }
    }

    /* ------------------------------------------------------------------ */
    /* analyze / version（P1 保留）                                         */
    /* ------------------------------------------------------------------ */

    private static int RunAnalyze(string[] args)
    {
        if (args.Length < 2)
        {
            Console.Error.WriteLine("usage: indexer analyze <field> <text>");
            return 1;
        }
        if (!TryParseField(args[0], out _))
        {
            Console.Error.WriteLine($"unknown field: {args[0]} (valid: title/artist/album/lyrics/lyrics_tr/lyrics_rom/filename or 0..6)");
            return 1;
        }

        Console.WriteLine(IndexerJson.Analysis(Analyzer.Analyze(args[1])));
        return 0;
    }

    private static int RunVersion()
    {
        Console.WriteLine(IndexerJson.Version(Analyzer.AnalyzerVersion));
        return 0;
    }

    /* ------------------------------------------------------------------ */
    /* EraStore 诊断：dump / verify / stats（只读，stdout 输出 JSON）        */
    /* ------------------------------------------------------------------ */

    private static int RunVerify(string[] args)
    {
        if (HasHelp(args)) return PrintUsage();

        var indexPath = ReadIndexArg(args);
        var verifyData = Array.IndexOf(args, "--data") >= 0;
        string? dataDir = null;
        for (var i = 0; i + 1 < args.Length; i++)
            if (args[i] == "--data-dir") dataDir = args[i + 1];

        if (indexPath is null && !verifyData)
            return WriteError("missing --index <dir or .eraindex> (or use --data to verify the data pack)");

        try
        {
            if (indexPath is null)
            {
                var dir = dataDir ?? DataPack.FindDirectory();
                if (dir is null)
                    throw new InvalidDataException(
                        "data pack directory not found (data/manifest.json): pass --data-dir <dir>");
                var packOnly = IndexVerifier.VerifyDataPack(DataPack.FromDirectory(dir));
                WriteJson(packOnly.ToJson());
                return packOnly.Ok ? 0 : 1;
            }

            DataPackVerification? packReport = null;
            if (verifyData)
            {
                var dir = dataDir ?? DataPack.FindDirectory();
                if (dir is null)
                    throw new InvalidDataException(
                        "data pack directory not found (data/manifest.json): pass --data-dir <dir>");
                packReport = DataPack.FromDirectory(dir).VerifyAll(validateTables: true);
            }

            var report = IndexVerifier.Verify(indexPath, packReport);
            WriteJson(report.ToJson());
            return report.Ok ? 0 : 1;
        }
        catch (Exception ex) when (IsDiagnosticError(ex))
        {
            return WriteError(ex.Message);
        }
    }

    private static int RunStats(string[] args)
    {
        if (HasHelp(args)) return PrintUsage();
        var indexPath = ReadIndexArg(args);
        if (indexPath is null) return WriteError("missing --index <dir or .eraindex>");

        try
        {
            WriteJson(IndexStats.Collect(indexPath).ToJson());
            return 0;
        }
        catch (Exception ex) when (IsDiagnosticError(ex))
        {
            return WriteError(ex.Message);
        }
    }

    /// <summary>
    /// 展示 EraStore 文件头（只读）。默认仅展示；<c>--check-license</c> 才检查
    /// origin / license / marker 标识并警告，但不拒绝读取、不改变退出码。
    /// </summary>
    private static int RunHeader(string[] args)
    {
        if (HasHelp(args)) return PrintUsage();
        var indexPath = ReadIndexArg(args);
        if (indexPath is null) return WriteError("missing --index <dir or .eraindex>");
        var checkLicense = Array.IndexOf(args, "--check-license") >= 0;

        try
        {
            var snapshot = HeaderInspector.Read(indexPath);
            WriteJson(snapshot.ToJson(checkLicense));
            if (checkLicense && !snapshot.IdentityOk)
                Log.LogWarn("indexer", HeaderSnapshot.IdentityWarning);
            return 0;
        }
        catch (Exception ex) when (IsDiagnosticError(ex))
        {
            return WriteError(ex.Message);
        }
    }

    private static int RunDump(string[] args)
    {
        if (HasHelp(args)) return PrintUsage();

        string? indexPath = null;
        string? prefix = null;
        FieldId? field = null;
        var limit = IndexDumper.DefaultLimit;

        for (var i = 0; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--index":
                    if (i + 1 < args.Length) indexPath = args[++i];
                    break;
                case "--prefix":
                    if (i + 1 < args.Length) prefix = args[++i];
                    break;
                case "--limit":
                    if (i + 1 >= args.Length || !int.TryParse(args[++i], out limit) || limit <= 0)
                        return WriteError("--limit needs a positive integer");
                    break;
                case "--field":
                    if (i + 1 >= args.Length) return WriteError("--field needs a field id");
                    if (!TryParseFieldId(args[++i], out var parsed))
                        return WriteError($"invalid --field: {args[i]} (1..12 or 0x01..0x0c)");
                    field = parsed;
                    break;
            }
        }

        if (indexPath is null) return WriteError("missing --index <dir or .eraindex>");

        try
        {
            WriteJson(IndexDumper.Dump(indexPath, field, prefix, limit).ToJson());
            return 0;
        }
        catch (Exception ex) when (IsDiagnosticError(ex))
        {
            return WriteError(ex.Message);
        }
    }

    private static bool HasHelp(string[] args) =>
        Array.IndexOf(args, "-h") >= 0 || Array.IndexOf(args, "--help") >= 0;

    private static string? ReadIndexArg(string[] args)
    {
        for (var i = 0; i + 1 < args.Length; i++)
            if (args[i] == "--index") return args[i + 1];
        return null;
    }

    /// <summary>解析 <c>--field</c>：十进制或 <c>0x</c> 十六进制，范围 1..12。</summary>
    private static bool TryParseFieldId(string value, out FieldId field)
    {
        field = default;
        int parsed;
        if (value.StartsWith("0x", StringComparison.OrdinalIgnoreCase))
        {
            if (!int.TryParse(value.AsSpan(2), System.Globalization.NumberStyles.HexNumber,
                    System.Globalization.CultureInfo.InvariantCulture, out parsed))
                return false;
        }
        else if (!int.TryParse(value, out parsed))
        {
            return false;
        }

        if (parsed < (int)FieldId.Title || parsed > (int)FieldId.ReadingMeta) return false;
        field = (FieldId)parsed;
        return true;
    }

    /// <summary>诊断命令可预期的失败（结构 / 文件 / 参数），转成 JSON 错误并返回 1。</summary>
    private static bool IsDiagnosticError(Exception ex) =>
        ex is InvalidDataException or IOException or UnauthorizedAccessException or ArgumentException;

    private static void WriteJson(byte[] json) =>
        Console.Out.WriteLine(Encoding.UTF8.GetString(json));

    private static int WriteError(string message)
    {
        var buffer = new ArrayBufferWriter<byte>(128);
        using (var w = new Utf8JsonWriter(buffer, new JsonWriterOptions { Indented = false }))
        {
            w.WriteStartObject();
            w.WriteBoolean("ok", false);
            w.WriteString("error", message);
            w.WriteEndObject();
        }
        WriteJson(buffer.WrittenSpan.ToArray());
        return 1;
    }

    private static int PrintUsage()
    {
        Console.Error.WriteLine("""
            Archoera local library search indexer

            usage:
              archoera-indexer build [--full] [--index-lrc] [--no-pinyin] [--romaji-lyrics]
                                     [--initials-lyrics]
                                     [--db <library.db>] [--index <search.db>] [--batch <n>]
                  build / incrementally update the search index (incremental by default). stdout gets JSON progress and result.
                  --initials-lyrics additionally generates an initials column for lyrics (off by default; larger index).
              archoera-indexer query <text> [--index <search.db>] [--library <library.db>]
                                     [--limit <n>] [--raw] [--session] [--scheme <id>] [--explain]
                  debug query (bm25 ranking). normalized by the analyzer by default; --raw passes a MATCH subset supported by EraStore.
                  --session uses the production query path (six progressive passes), every hit carries pass attribution;
                  --library sets the source library to filter deleted tracks (T2.9);
                  --scheme picks a scheme (fast@1 / default@1 / recall@1 / minimal@1);
                  --explain prints explain for the first 50 hits (kind / field / coverage / source) plus trace.
                  use this to troubleshoot "why was this song returned".
              archoera-indexer analyze <field> <text>
                  analyze text, stdout gets {"tokens":"...","pinyin":"...","initials":"..."}
              archoera-indexer dump --index <dir or .eraindex> [--field <1..12|0x01>]
                                    [--prefix <text>] [--limit <n>]
                  dump EraStore dictionary terms (single-line JSON on stdout). 1000 entries by default (max 100000).
              archoera-indexer verify --index <dir or .eraindex> [--data [--data-dir <dir>]]
                  fully verify header / commit slots / manifest / segment body CRC and segment structure;
                  --data additionally verifies the search data pack file by file (sha256 + TSV structure + id consistency);
                  exit code 0 when ok, 1 when problems are found (stdout JSON lists errors / dataPack).
                  --data can be used alone (without --index) to verify the data pack only.
              archoera-indexer stats --index <dir or .eraindex>
                  read-only metadata statistics (segment count / doc count / live data / file size / bytes per segment).
              archoera-indexer header --index <dir or .eraindex> [--check-license]
                  read-only EraStore header display (format / flags / uuid / origin license marker / CRC).
                  identity markers are skipped by default; only --check-license checks and warns, never rejecting the read, exit code stays 0.
              archoera-indexer compact --index <search.db|dir> [--max-docs 4000] [--budget-seconds 2]
                  bounded tiered compaction; if more than 64 KiB unreferenced bytes remain, the file is compacted once more.
              archoera-indexer defrag --index <search.db|dir>
                  rewrite the CURRENT generation into a new file holding only live segment bodies (crash safe, atomic CURRENT switch).
              archoera-indexer replay run --index <search.db> --queries <queries.jsonl> --out <run.json>
                                          [--limit <n>] [--repeats <n>] [--commit <sha>] [--corpus-hash <hex>]
                  replay a query set and emit §6.7.4 baseline JSON (first 100 trackIds per query, median latency).
              archoera-indexer replay corpus --library <library.db> --tracks <n> --out <subset.db>
                  take the first n tracks by sha256(track_id) ascending, produce a reproducible subset library and <out>.corpus.json.
              archoera-indexer replay sample --log <query log.jsonl> --out <queries.jsonl>
                                          [--library <library.db> [--with-lyrics]]
                                          [--replay <n>] [--seed <int>] [--limit <n>]
                  sample the desktop query log into a §6.7.1 query set (fixed 14 + weighted replay, 200 by default);
                  when the log is short, derive queries from library.db by sha256(track_id).
              archoera-indexer replay compare --baseline <baseline.json> --run <run.json>
                                             [--out <diff.json>] [--allow-subset]
                  compare two §6.7.4 baselines one by one; exit 0 when ids order / empty state match fully, else 1.
              archoera-indexer lyrics stats --library <library.db> [--out <json>] [--no-lrc]
                  count lyric three-layer row percentiles / dedup rate / guardrail triggers (V6 threshold calibration, read-only on library.db).
              archoera-indexer version
                  print the version anchor {"analyzerVersion":1}
              archoera-indexer -h | --help
                  print this usage

            environment:
              ARCHOERA_DB_PATH  source library path (default --db for build)

            fields (<field>, case insensitive, or 0..6):
              title | artist | album | lyrics | lyrics_tr | lyrics_rom | filename
            """);
        return 0;
    }

    private static int UnknownCommand(string command)
    {
        Console.Error.WriteLine($"unknown command: {command}");
        PrintUsage();
        return 1;
    }

    private static bool TryParseField(string value, out Field field)
    {
        switch (value.ToLowerInvariant())
        {
            case "title": field = Field.Title; return true;
            case "artist" or "artists": field = Field.Artist; return true;
            case "album": field = Field.Album; return true;
            case "lyrics" or "lyrics_original": field = Field.LyricsOriginal; return true;
            case "lyrics_tr" or "lyricstr" or "translation": field = Field.LyricsTranslation; return true;
            case "lyrics_rom" or "lyricsrom" or "romaji": field = Field.LyricsRomaji; return true;
            case "filename": field = Field.Filename; return true;
        }

        if (int.TryParse(value, out var index) && index >= 0 && index <= (int)Field.Filename)
        {
            field = (Field)index;
            return true;
        }

        field = default;
        return false;
    }
}
