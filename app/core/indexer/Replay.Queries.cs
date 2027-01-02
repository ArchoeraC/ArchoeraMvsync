// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Diagnostics;
using System.Globalization;
using System.Text;
using System.Text.Json;

namespace Archoera.Indexer;

internal static partial class Replay
{
    /* ------------------------------------------------------------------ */
    /* replay run                                                          */
    /* ------------------------------------------------------------------ */

    /// <summary>基线里每条查询最多保留的 trackId 数（§6.7.4：够算 overlap@10 / NDCG@10）。</summary>
    private const int MaxIdsPerQuery = 100;

    /// <summary>查询文本长度上限（§6.7.1：超过即丢弃）。</summary>
    private const int MaxQueryLength = 200;

    private static int RunQueries(string[] args)
    {
        string? indexPath = null;
        string? queriesPath = null;
        string? outPath = null;
        string? commit = null;
        string? corpusHash = null;
        var limit = 20;
        var repeats = 3;

        for (var i = 0; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--index" when i + 1 < args.Length: indexPath = args[++i]; break;
                case "--queries" when i + 1 < args.Length: queriesPath = args[++i]; break;
                case "--out" when i + 1 < args.Length: outPath = args[++i]; break;
                case "--commit" when i + 1 < args.Length: commit = args[++i]; break;
                case "--corpus-hash" when i + 1 < args.Length: corpusHash = args[++i]; break;
                case "--limit" when i + 1 < args.Length && int.TryParse(args[++i], out var l) && l > 0:
                    limit = l;
                    break;
                case "--repeats" when i + 1 < args.Length && int.TryParse(args[++i], out var r) && r > 0:
                    repeats = r;
                    break;
                case "-h" or "--help":
                    return PrintHelp();
            }
        }

        if (indexPath is null)
            return Fail($"index not found: {indexPath ?? "(未指定 --index)"}");
        var eraDir = Path.Combine(
            Path.GetDirectoryName(Path.GetFullPath(indexPath)) ?? ".", IndexerEngine.EraStoreDirName);
        var eraName = EraStore.CurrentPointer.Read(eraDir);
        if (eraName is null)
            return Fail($"index not found (EraStore CURRENT missing): {indexPath}");
        var eraPath = Path.Combine(eraDir, eraName);
        if (!File.Exists(eraPath))
            return Fail($"index not found: {indexPath}");
        if (queriesPath is null)
            return Fail("missing --queries <queries.jsonl>");
        if (!File.Exists(queriesPath))
            return Fail($"query set not found: {queriesPath}");
        if (outPath is null)
            return Fail("missing --out <run.json>");

        List<QueryCase> cases;
        try
        {
            cases = LoadQueries(queriesPath, limit);
        }
        catch (JsonException)
        {
            return Fail($"query set is not valid JSONL: {queriesPath}");
        }
        catch (IOException ex)
        {
            return Fail($"read query set failed: {ex.Message}");
        }
        catch (InvalidDataException ex)
        {
            return Fail(ex.Message);
        }
        if (cases.Count == 0)
            return Fail($"query set is empty or has no valid query: {queriesPath}");

        var results = new List<(QueryCase Case, List<string> Ids, double P50Ms)>(cases.Count);
        try
        {
            foreach (var queryCase in cases)
            {
                var samples = new double[repeats];
                List<string> ids = new();

                for (var rep = 0; rep < repeats; rep++)
                {
                    var started = Stopwatch.GetTimestamp();
                    var result = SearchSession.Run(indexPath, new SearchRequest
                    {
                        Query = queryCase.Query,
                        Limit = queryCase.Limit,
                        Metadata = queryCase.Metadata,
                        Fuzzy = true,
                        MinExact = 1,
                    });
                    var elapsed = Stopwatch.GetTimestamp();

                    samples[rep] = (elapsed - started) * 1000.0 / Stopwatch.Frequency;
                    // 结果只取首轮（确定性：同请求同 top-k），时间取 repeats 的中位数。
                    if (rep == 0) ids = result.Items.Take(MaxIdsPerQuery).Select(hit => hit.TrackId).ToList();
                }

                results.Add((queryCase, ids, Math.Round(Median(samples), 3, MidpointRounding.AwayFromZero)));
            }
        }
        catch (Exception ex) when (ex is InvalidOperationException or IOException or ArgumentException)
        {
            return Fail($"replay failed: {ex.Message}");
        }

        var fullOut = Path.GetFullPath(outPath);
        var outDir = Path.GetDirectoryName(fullOut);
        if (!string.IsNullOrEmpty(outDir)) Directory.CreateDirectory(outDir);

        var queryHash = QueriesHash(cases);
        var json = WriteJson(w =>
        {
            w.WriteStartObject();
            w.WriteNumber("schema", 1);
            w.WriteString("commit", commit ?? "");
            w.WriteString("builtAt", DateTime.UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ", CultureInfo.InvariantCulture));

            w.WritePropertyName("corpus");
            w.WriteStartObject();
            w.WriteString("kind", "replay");
            w.WriteNumber("tracks", 0);
            w.WriteString("hash", corpusHash ?? "");
            w.WriteEndObject();

            w.WritePropertyName("queries");
            w.WriteStartObject();
            w.WriteNumber("count", cases.Count);
            w.WriteString("hash", queryHash);
            w.WriteEndObject();

            w.WritePropertyName("options");
            w.WriteStartObject();
            w.WriteString("scheme", "erastore");
            w.WriteBoolean("lyricsPinyin", true);
            w.WriteBoolean("lyricsInitials", false);
            w.WriteEndObject();

            w.WritePropertyName("index");
            w.WriteStartObject();
            w.WriteNumber("fileBytes", new FileInfo(eraPath).Length);
            w.WriteNumber("liveBytes", 0);
            w.WriteNumber("buildMs", 0);
            w.WriteNumber("openMs", 0);
            w.WriteEndObject();

            w.WritePropertyName("results");
            w.WriteStartObject();
            foreach (var (queryCase, ids, p50) in results)
            {
                w.WritePropertyName(queryCase.Id);
                w.WriteStartObject();
                w.WritePropertyName("ids");
                w.WriteStartArray();
                foreach (var id in ids) w.WriteStringValue(id);
                w.WriteEndArray();
                w.WriteNumber("total", -1);
                // F3 保证固定 3 位小数（WriteNumber(double) 会省略末尾 0）。
                w.WritePropertyName("p50Ms");
                w.WriteRawValue(p50.ToString("F3", CultureInfo.InvariantCulture));
                w.WriteEndObject();
            }
            w.WriteEndObject();

            w.WriteEndObject();
        });

        File.WriteAllBytes(fullOut, Encoding.UTF8.GetBytes(json));

        Console.WriteLine(WriteJson(w =>
        {
            w.WriteStartObject();
            w.WriteString("corpus", "replay");
            w.WriteNumber("queries", cases.Count);
            w.WriteString("hash", queryHash);
            w.WriteString("out", fullOut);
            w.WriteEndObject();
        }));
        return 0;
    }

    /// <summary>
    /// 读 JSONL 查询集：取 <c>query</c>（兼容旧日志键 <c>q</c>）与可选 <c>id</c> / <c>scope</c> / <c>limit</c>。
    /// 丢弃空串、纯空白、长度 &gt; 200 的查询；按 (query, scope) 去重；无 id 时按出现顺序编号 Q0001…
    /// </summary>
    private static List<QueryCase> LoadQueries(string path, int defaultLimit)
    {
        var cases = new List<QueryCase>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var ids = new HashSet<string>(StringComparer.Ordinal);
        var nextGeneratedId = 0;

        foreach (var line in File.ReadLines(path))
        {
            if (string.IsNullOrWhiteSpace(line)) continue;

            using var doc = JsonDocument.Parse(line);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) continue;

            var query = ReadString(root, "query") ?? ReadString(root, "q");
            if (query is null) continue;
            if (query.Length > MaxQueryLength) continue;
            if (query.Trim().Length == 0) continue;

            var metadata = string.Equals(ReadString(root, "scope"), "metadata", StringComparison.OrdinalIgnoreCase);
            var scopeKey = metadata ? "metadata" : "all";
            if (!seen.Add(scopeKey + "\u0001" + query)) continue;

            var queryLimit = root.TryGetProperty("limit", out var limitValue)
                && limitValue.ValueKind == JsonValueKind.Number
                && limitValue.TryGetInt32(out var parsedLimit)
                && parsedLimit > 0
                    ? parsedLimit
                    : defaultLimit;

            var givenId = ReadString(root, "id");
            string id;
            if (string.IsNullOrEmpty(givenId))
            {
                // 跳过已被显式 id 占用的编号，避免混合查询集里撞键。
                do { id = "Q" + (++nextGeneratedId).ToString("0000", CultureInfo.InvariantCulture); }
                while (ids.Contains(id));
            }
            else
            {
                id = givenId;
            }
            // id 是基线结果字典的键：重复会让 JSON 出现同名字段，必须显式失败。
            if (!ids.Add(id))
                throw new InvalidDataException($"duplicate query set id: {id} (an id cannot be reused once it enters a baseline)");
            cases.Add(new QueryCase(id, query, metadata, queryLimit));
        }

        return cases;
    }

    /// <summary>按 id 升序的 <c>id\tquery\tscope</c> 行以 <c>\n</c> 连接后的 SHA-256（小写 hex）。</summary>
    private static string QueriesHash(IReadOnlyList<QueryCase> cases)
        => QueriesHash(cases.Select(c => (c.Id, c.Query, c.Metadata ? "metadata" : "all")));

    /// <summary>
    /// 查询集 hash 的通用实现（<c>sample</c> 与 <c>run</c> 共用）：
    /// 按 id 序数排序后，把 <c>id\tquery\tscope</c> 行以 <c>\n</c> 连接，取 SHA-256 小写 hex。
    /// </summary>
    internal static string QueriesHash(IEnumerable<(string Id, string Query, string Scope)> rows)
    {
        var text = string.Join('\n', rows
            .OrderBy(row => row.Id, StringComparer.Ordinal)
            .Select(row => row.Id + "\t" + row.Query + "\t" + row.Scope));
        return Sha256Hex(text);
    }

    /// <summary>
    /// 固定 14 条代表查询（§6.7.1）：文本与顺序必须与 qbench 的 <c>QueryBench.Cases</c> 完全一致。
    ///
    /// 冻结后不得为了「结果好看」改动；新增查询必须用新 id，旧基线保留。
    /// </summary>
    private static readonly string[] FixedQueries =
    {
        "\u7231\u4F60",              // 爱你
        "\u6211\u597D\u7231\u4F60",  // 我好爱你
        "\u611B",                    // 愛（繁体，查询侧归一）
        "\u6211\u7231\u4F60",        // 我爱你（拼音支 + 首字母支 wan）
        "woaini",                    // 连写拼音
        "wo",                        // 单音节拼音前缀
        "wan",                       // 首字母
        "love",                      // 拉丁前缀
        "hello",                     // 拉丁整词
        "zongguo",                   // 平翘舌模糊音
        "kurarin",                   // 拉丁 → 日文读音
        "helo",                      // 漏字母
        "hlelo",                     // 相邻换位
        "\u4F26\u5468",              // 伦周（中文换位）
    };

    /// <summary>把一条查询写成 §6.7.1 结构的一行 JSON（键顺序固定）。</summary>
    private static string WriteQueryLine(OutputQuery entry)
        => WriteJson(w =>
        {
            w.WriteStartObject();
            w.WriteNumber("schema", 1);
            w.WriteString("id", entry.Id);
            w.WriteString("query", entry.Query);
            w.WriteString("scope", entry.Scope);
            w.WriteNumber("limit", entry.Limit);
            w.WriteString("total", "none");
            w.WriteString("source", entry.Source);
            w.WriteNumber("weight", entry.Weight);
            w.WritePropertyName("tags");
            w.WriteStartArray();
            foreach (var tag in entry.Tags) w.WriteStringValue(tag);
            w.WriteEndArray();
            w.WriteEndObject();
        });
}
