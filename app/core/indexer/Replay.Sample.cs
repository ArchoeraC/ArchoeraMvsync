// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Buffers.Binary;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Archoera.Lyrics;
using Archoera.Text;
using Microsoft.Data.Sqlite;

namespace Archoera.Indexer;

internal static partial class Replay
{
    /* ------------------------------------------------------------------ */
    /* replay sample                                                       */
    /* ------------------------------------------------------------------ */

    private static int RunSample(string[] args)
    {
        string? logPath = null;
        string? outPath = null;
        var replayCount = 200;
        var limit = 20;
        long seed = 20261013;
        string? libraryPath = null;
        var withLyrics = false;

        for (var i = 0; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--log":
                    if (i + 1 >= args.Length) return Fail("--log is missing a path");
                    logPath = args[++i];
                    break;
                case "--library":
                    if (i + 1 >= args.Length) return Fail("--library is missing a path");
                    libraryPath = args[++i];
                    break;
                case "--with-lyrics": withLyrics = true; break;
                case "--out":
                    if (i + 1 >= args.Length) return Fail("--out is missing a path");
                    outPath = args[++i];
                    break;
                case "--replay":
                    if (i + 1 >= args.Length
                        || !int.TryParse(args[++i], NumberStyles.Integer, CultureInfo.InvariantCulture, out var replayValue)
                        || replayValue <= 0)
                        return Fail("--replay needs a positive integer");
                    replayCount = replayValue;
                    break;
                case "--limit":
                    if (i + 1 >= args.Length
                        || !int.TryParse(args[++i], NumberStyles.Integer, CultureInfo.InvariantCulture, out var limitValue)
                        || limitValue <= 0)
                        return Fail("--limit needs a positive integer");
                    limit = limitValue;
                    break;
                case "--seed":
                    if (i + 1 >= args.Length
                        || !long.TryParse(args[++i], NumberStyles.Integer, CultureInfo.InvariantCulture, out var seedValue))
                        return Fail("--seed needs an integer");
                    seed = seedValue;
                    break;
                case "-h" or "--help":
                    return PrintHelp();
                default:
                    return Fail($"unknown argument: {args[i]}");
            }
        }

        if (logPath is null) return Fail("missing --log <queries-log.jsonl>");
        if (!File.Exists(logPath)) return Fail($"query log not found: {logPath}");
        if (outPath is null) return Fail("missing --out <queries.jsonl>");
        if (libraryPath is not null && !File.Exists(libraryPath))
            return Fail($"library not found: {libraryPath}");

        SampleInput input;
        try
        {
            input = LoadQueryLog(logPath);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return Fail($"read query log failed: {ex.Message}");
        }

        // 固定条目永远在前，按固定 id（Q0001–Q0014）。
        var fixedEntries = new List<OutputQuery>(FixedQueries.Length);
        for (var i = 0; i < FixedQueries.Length; i++)
        {
            var query = FixedQueries[i].Trim();
            fixedEntries.Add(new OutputQuery(
                "Q" + (i + 1).ToString("0000", CultureInfo.InvariantCulture),
                query, "all", limit, "fixed", 1, TagsOf(query)));
        }

        // 候选里排除与固定 14 条（trim 后）完全相同的查询，避免同一文本出现两次。
        var fixedSet = new HashSet<string>(fixedEntries.Select(entry => entry.Query), StringComparer.Ordinal);
        var pool = input.Candidates
            .Where(candidate => !fixedSet.Contains(candidate.Query))
            .ToList();

        // §6.7.1「日志不足时用 bench 语料派生查询补齐」：日志候选不够时，从 library.db
        // 按 sha256(track_id) 顺序派生标题 / 文件名 / 歌手 / 专辑（可选歌词行）查询。
        var derivedCount = 0;
        if (pool.Count < replayCount && libraryPath is not null)
        {
            var seen = new HashSet<string>(
                pool.Select(candidate => candidate.Scope + "\u001f" + candidate.Query),
                StringComparer.Ordinal);
            try
            {
                foreach (var derived in DeriveQueries(libraryPath, includeLyrics: withLyrics))
                {
                    if (pool.Count >= replayCount) break;
                    if (fixedSet.Contains(derived)) continue;
                    var key = "all\u001f" + derived;
                    if (!seen.Add(key)) continue;
                    pool.Add(new SampleQuery(derived, "all", 1, Derived: true));
                    derivedCount++;
                }
            }
            catch (Exception ex) when (ex is SqliteException or IOException or InvalidOperationException)
            {
                return Fail($"deriving queries from the library failed: {ex.Message}");
            }
        }

        if (pool.Count == 0)
        {
            return Fail(libraryPath is null
                ? $"query log has no valid query: {logPath}"
                : $"neither the query log nor the library yields derivable queries: {logPath} / {libraryPath}");
        }

        // Efraimidis–Spirakis 加权无放回抽样：key = -ln(u)/weight，取最小的 n 条。
        // u 只由 (seed, scope, query) 的 SHA-256 派生，不用 System.Random（跨版本可能漂移）。
        var selected = pool
            .Select(candidate => (Candidate: candidate, Key: SampleKey(seed, candidate.Scope, candidate.Query, candidate.Weight)))
            .OrderBy(entry => entry.Key)
            .ThenBy(entry => entry.Candidate.Scope, StringComparer.Ordinal)
            .ThenBy(entry => entry.Candidate.Query, StringComparer.Ordinal)
            .Take(Math.Min(replayCount, pool.Count))
            .Select(entry => entry.Candidate)
            .ToList();

        // 输出顺序与抽取顺序解耦：回放按 (scope, query) 序数排序后再编号，保证 diff 稳定。
        selected.Sort((left, right) =>
        {
            var scope = string.CompareOrdinal(left.Scope, right.Scope);
            return scope != 0 ? scope : string.CompareOrdinal(left.Query, right.Query);
        });

        var replayEntries = new List<OutputQuery>(selected.Count);
        for (var i = 0; i < selected.Count; i++)
        {
            var candidate = selected[i];
            replayEntries.Add(new OutputQuery(
                "Q" + (i + 101).ToString("0000", CultureInfo.InvariantCulture),
                candidate.Query, candidate.Scope, limit, "replay", candidate.Weight,
                TagsOf(candidate.Query, candidate.Derived)));
        }

        var entries = fixedEntries.Concat(replayEntries).ToList();
        var queryHash = QueriesHash(entries.Select(entry => (entry.Id, entry.Query, entry.Scope)));

        var fullOut = Path.GetFullPath(outPath);
        var outDir = Path.GetDirectoryName(fullOut);
        try
        {
            if (!string.IsNullOrEmpty(outDir)) Directory.CreateDirectory(outDir);
            // 每行一条、行尾 LF、无 BOM：同输入 + 同 seed 必须字节级一致。
            var text = string.Join('\n', entries.Select(WriteQueryLine)) + "\n";
            File.WriteAllBytes(fullOut, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false).GetBytes(text));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return Fail($"write query set failed: {ex.Message}");
        }

        Console.WriteLine(WriteJson(w =>
        {
            w.WriteStartObject();
            w.WriteNumber("fixed", fixedEntries.Count);
            w.WriteNumber("replay", replayEntries.Count);
            w.WriteNumber("derived", derivedCount);
            w.WriteNumber("dropped", input.Dropped);
            w.WriteString("hash", queryHash);
            w.WriteString("out", fullOut);
            w.WriteEndObject();
        }));
        return 0;
    }

    /// <summary>
    /// 从曲库**确定性派生**回放查询（§6.7.1「日志不足时用 bench 语料派生查询补齐」）：
    /// 按 <c>sha256(track_id)</c> 升序挑曲目，依次产标题 / 文件名 / 歌手 / 专辑 / 标题前缀 /
    /// 首行歌词（可选）。只读 <c>library.db</c>；派生结果只写调用方的 <c>--out</c>（本地），
    /// 不进仓库，也不上传。
    /// </summary>
    private static IEnumerable<string> DeriveQueries(string libraryPath, bool includeLyrics)
    {
        var rows = new List<DerivedRow>();
        using var conn = new SqliteConnection(LibraryDb.ConnectionString(libraryPath, readOnly: true));
        conn.Open();
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = "SELECT id, title, artists, album, path FROM tracks";
            using var reader = cmd.ExecuteReader();
            while (reader.Read())
            {
                rows.Add(new DerivedRow(
                    reader.IsDBNull(0) ? "" : reader.GetString(0),
                    reader.IsDBNull(1) ? "" : reader.GetString(1),
                    reader.IsDBNull(2) ? "" : reader.GetString(2),
                    reader.IsDBNull(3) ? "" : reader.GetString(3),
                    reader.IsDBNull(4) ? "" : reader.GetString(4)));
            }
        }

        foreach (var row in rows.OrderBy(item => Sha256Hex(item.Id), StringComparer.Ordinal))
        {
            var title = NormalizeQuery(row.Title);
            if (title is not null) yield return title;

            var filename = NormalizeQuery(Path.GetFileNameWithoutExtension(row.Path));
            if (filename is not null && !string.Equals(filename, title, StringComparison.Ordinal))
                yield return filename;

            var artist = NormalizeQuery(ParseNameList(row.Artists));
            if (artist is not null) yield return artist;

            var album = NormalizeQuery(ParseNameList(row.Album));
            if (album is not null) yield return album;

            // 标题 ≥4 个 Unicode 标量时取前 3 个：模拟「边打边搜」的短前缀查询。
            if (title is not null && ScalarCount(title) >= 4)
            {
                var prefix = FirstScalars(title, 3);
                if (!string.Equals(prefix, title, StringComparison.Ordinal)) yield return prefix;
            }

            if (includeLyrics)
            {
                var line = FirstLyricLine(conn, row.Id);
                if (line is not null) yield return line;
            }
        }
    }

    /// <summary>取该曲歌词三层里的原文首行（剥 LRC 标签、trim 后非空且 ≤200）。</summary>
    private static string? FirstLyricLine(SqliteConnection conn, string trackId)
    {
        using var cmd = conn.CreateCommand();
        cmd.CommandText = "SELECT lyrics FROM tracks WHERE id = @id";
        cmd.Parameters.AddWithValue("@id", trackId);
        var value = cmd.ExecuteScalar();
        if (value is null || value is DBNull) return null;

        var layered = LrcReader.SplitText(Convert.ToString(value, CultureInfo.InvariantCulture) ?? "");
        foreach (var line in layered.Original.Split('\n'))
        {
            var candidate = NormalizeQuery(line);
            if (candidate is not null) return candidate;
        }
        return null;
    }

    /// <summary>trim 后 1..200 字符才可进查询集；空 / 超长返回 null。</summary>
    private static string? NormalizeQuery(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        var trimmed = text.Trim();
        return trimmed.Length == 0 || trimmed.Length > MaxQueryLength ? null : trimmed;
    }

    /// <summary>曲目 artists 列是 JSON 数组（<c>[{"name":"…"}]</c>），album 是对象或字符串。</summary>
    private static string ParseNameList(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return "";
        try
        {
            using var document = JsonDocument.Parse(json);
            return ReadName(document.RootElement);
        }
        catch (JsonException)
        {
            return json.Trim();
        }
    }

    private static string ReadName(JsonElement element) => element.ValueKind switch
    {
        JsonValueKind.String => element.GetString() ?? "",
        JsonValueKind.Object => element.TryGetProperty("name", out var name)
            && name.ValueKind == JsonValueKind.String
                ? name.GetString() ?? ""
                : "",
        JsonValueKind.Array => string.Join(' ', element.EnumerateArray()
            .Select(ReadName)
            .Where(value => value.Length > 0)),
        _ => "",
    };

    private static int ScalarCount(string text)
    {
        var count = 0;
        foreach (var _ in text.EnumerateRunes()) count++;
        return count;
    }

    /// <summary>取前 <paramref name="count"/> 个 Unicode 标量（按码点切，不切碎代理对）。</summary>
    private static string FirstScalars(string text, int count)
    {
        var builder = new StringBuilder(text.Length);
        var taken = 0;
        foreach (var rune in text.EnumerateRunes())
        {
            if (taken++ >= count) break;
            builder.Append(rune.ToString());
        }
        return builder.ToString();
    }

    /// <summary>
    /// 读桌面端查询日志（<c>app/lib/services/search/query_log.dart</c>）：
    /// <c>q</c> / <c>query</c> 为查询串，<c>sc=m</c> 或 <c>scope=metadata</c> 为 metadata 范围；
    /// <c>ms</c> / <c>n</c> / <c>p</c> 只为兼容而容忍，不参与抽样。
    ///
    /// 逐行容错：坏行（JSON 解析失败 / 非对象 / 缺查询串）跳过并计入 dropped；
    /// 空串、纯空白、长度 &gt; 200 的查询丢弃；其余按 trim 后的 (query, scope) 去重并累计频次。
    /// </summary>
    private static SampleInput LoadQueryLog(string path)
    {
        var counts = new Dictionary<(string Query, string Scope), int>();
        var dropped = 0;

        foreach (var line in File.ReadLines(path))
        {
            if (string.IsNullOrWhiteSpace(line)) continue;

            JsonDocument document;
            try
            {
                document = JsonDocument.Parse(line);
            }
            catch (JsonException)
            {
                dropped++;
                continue;
            }

            using (document)
            {
                var root = document.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    dropped++;
                    continue;
                }

                var query = ReadString(root, "query") ?? ReadString(root, "q");
                if (query is null || query.Length > MaxQueryLength)
                {
                    dropped++;
                    continue;
                }

                var trimmed = query.Trim();
                if (trimmed.Length == 0)
                {
                    dropped++;
                    continue;
                }

                var metadata = string.Equals(ReadString(root, "scope"), "metadata", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(ReadString(root, "sc"), "m", StringComparison.OrdinalIgnoreCase);
                var scope = metadata ? "metadata" : "all";

                counts.TryGetValue((trimmed, scope), out var weight);
                counts[(trimmed, scope)] = weight + 1;
            }
        }

        var candidates = counts
            .Select(pair => new SampleQuery(pair.Key.Query, pair.Key.Scope, pair.Value))
            .OrderBy(candidate => candidate.Scope, StringComparer.Ordinal)
            .ThenBy(candidate => candidate.Query, StringComparer.Ordinal)
            .ToList();
        return new SampleInput(candidates, dropped);
    }

    /// <summary>
    /// Efraimidis–Spirakis 加权抽样 key：<c>-ln(u)/weight</c>，越小越先被抽中。
    /// u 由 <c>sha256(seed \x1f scope \x1f query)</c> 的前 8 字节（大端 uint64 + 1）除以 2^64 得到，
    /// 恒在 (0, 1]，既避免 <c>ln(0)</c>，又保证同 seed 同输入跨进程 / 跨版本完全可复现。
    /// </summary>
    private static double SampleKey(long seed, string scope, string query, int weight)
    {
        var keyText = seed.ToString(CultureInfo.InvariantCulture) + "\u001f" + scope + "\u001f" + query;
        var digest = SHA256.HashData(Encoding.UTF8.GetBytes(keyText));
        var raw = BinaryPrimitives.ReadUInt64BigEndian(digest.AsSpan(0, 8));
        var u = ((double)raw + 1.0) / 18446744073709551616.0; // 2^64
        return -Math.Log(u) / weight;
    }

    /// <summary>
    /// 只从文本推导 tags：<c>cjk</c>（汉字 / 假名 / 谚文）、<c>latin</c>（拉丁字母）、
    /// <c>mixed</c>（两者都有）、<c>single-char</c>（trim 后 1 个 Unicode 标量）。
    /// <c>lyrics</c> / <c>typo</c> / <c>title</c> 无法从查询串可靠推导，不臆造；
    /// 从曲库派生的条目额外标 <c>derived</c>（§6.7.1「日志不足 → bench 语料补齐」）。
    /// </summary>
    private static List<string> TagsOf(string query, bool derived = false)
    {
        var hasCjk = false;
        var hasLatin = false;
        foreach (var ch in query)
        {
            if (ScriptRanges.IsCjk(ch) || ScriptRanges.IsSubstringScript(ch)) hasCjk = true;
            else if (ScriptRanges.IsLatinLetter(ch)) hasLatin = true;
        }

        var scalars = 0;
        foreach (var _ in query.EnumerateRunes()) scalars++;

        var tags = new List<string>(4);
        if (hasCjk) tags.Add("cjk");
        if (hasLatin) tags.Add("latin");
        if (hasCjk && hasLatin) tags.Add("mixed");
        if (scalars == 1) tags.Add("single-char");
        if (derived) tags.Add("derived");
        return tags;
    }
}
