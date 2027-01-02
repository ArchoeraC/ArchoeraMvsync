// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Globalization;
using System.Text;
using System.Text.Json;

namespace Archoera.Indexer;

internal static partial class Replay
{
    /* ------------------------------------------------------------------ */
    /* replay compare                                                      */
    /* ------------------------------------------------------------------ */

    /// <summary>
    /// overlap@10 的固定分母（§6.7.5：<c>|A₁₀ ∩ B₁₀| / 10</c>；列表不足 10 条时**仍除以 10**）。
    /// </summary>
    private const int OverlapDepth = 10;

    /// <summary>
    /// <c>replay compare</c>：比较两份 §6.7.4 基线 JSON，输出 diff（§6.7.5）并给出 S1 门禁退出码。
    ///
    /// 只读两份 JSON（不碰查询日志 / 曲库）；比较的是**完整 ids 数组**（不只是前 10），
    /// 前 10 只用于 <c>overlap@10</c> 与报告里的 <c>oldTop</c> / <c>newTop</c>。
    ///
    /// 退出码：完全一致 0；任何 ids / 顺序 / 空态差异 1（S1 要求 <c>changed</c> 为空）；
    /// 参数或数据错误也 1（stderr 说明原因，stdout 不输出假的 diff）。
    /// </summary>
    private static int CompareRuns(string[] args)
    {
        string? baselinePath = null;
        string? runPath = null;
        string? outPath = null;
        var allowSubset = false;

        for (var i = 0; i < args.Length; i++)
        {
            switch (args[i])
            {
                case "--baseline" when i + 1 < args.Length: baselinePath = args[++i]; break;
                case "--run" when i + 1 < args.Length: runPath = args[++i]; break;
                case "--out" when i + 1 < args.Length: outPath = args[++i]; break;
                case "--allow-subset": allowSubset = true; break;
                case "-h" or "--help": return PrintHelp();
                default: return Fail($"unknown argument: {args[i]}");
            }
        }

        if (baselinePath is null) return Fail("missing --baseline <baseline.json>");
        if (runPath is null) return Fail("missing --run <run.json>");
        if (!File.Exists(baselinePath)) return Fail($"baseline not found: {baselinePath}");
        if (!File.Exists(runPath)) return Fail($"result to compare not found: {runPath}");

        BaselineFile baseline;
        BaselineFile run;
        try
        {
            baseline = LoadBaseline(baselinePath);
            run = LoadBaseline(runPath);
        }
        catch (Exception ex) when (ex is JsonException or IOException or UnauthorizedAccessException or InvalidDataException)
        {
            return Fail($"read baseline failed: {ex.Message}");
        }

        var baselineById = new Dictionary<string, BaselineResult>(baseline.Results.Count, StringComparer.Ordinal);
        foreach (var result in baseline.Results) baselineById[result.Id] = result;
        var runById = new Dictionary<string, BaselineResult>(run.Results.Count, StringComparer.Ordinal);
        foreach (var result in run.Results) runById[result.Id] = result;

        var onlyBaseline = baseline.Results.Select(result => result.Id).Where(id => !runById.ContainsKey(id)).ToList();
        var onlyRun = run.Results.Select(result => result.Id).Where(id => !baselineById.ContainsKey(id)).ToList();
        var sameSet = onlyBaseline.Count == 0 && onlyRun.Count == 0;

        List<string> compareIds;
        if (sameSet)
        {
            // 同集时 hash 必须相等：hash 由 (id, query, scope) 决定，相等才能保证「同查询集」。
            if (!string.Equals(baseline.QueriesHash, run.QueriesHash, StringComparison.Ordinal))
                return Fail($"queries.hash differs: {baseline.QueriesHash} vs {run.QueriesHash} (different query sets are not comparable)");
            compareIds = baseline.Results.Select(result => result.Id).ToList();
        }
        else if (!allowSubset)
        {
            return Fail(
                $"query sets differ: baseline only {onlyBaseline.Count.ToString(CultureInfo.InvariantCulture)} entries, "
                + $"result only {onlyRun.Count.ToString(CultureInfo.InvariantCulture)} entries"
                + $"{DescribeIds(onlyBaseline, onlyRun)} (different query sets are not comparable; add --allow-subset for a manual subset)");
        }
        else
        {
            // --allow-subset 只给手工裁剪用：**只比较交集**，交集为空即报错。
            // 裁剪后 queries.hash 必然不同（hash 覆盖全部 id/query/scope），所以这里不要求
            // hash 相等，而是把两边 hash 写进日志，并把跳过条数写在汇总里，避免「悄悄少了查询」。
            compareIds = baseline.Results.Select(result => result.Id).Where(runById.ContainsKey).ToList();
            if (compareIds.Count == 0)
                return Fail("--allow-subset: the two results share no query, nothing to compare");
            Log.LogWarn("replay",
                $"--allow-subset: comparing only the {compareIds.Count.ToString(CultureInfo.InvariantCulture)} shared entries"
                + $" (skipping {onlyBaseline.Count.ToString(CultureInfo.InvariantCulture)} baseline-only entries / "
                + $"{onlyRun.Count.ToString(CultureInfo.InvariantCulture)} result-only entries); "
                + $"hash {baseline.QueriesHash} vs {run.QueriesHash}");
        }

        var diffs = new List<QueryDiff>(compareIds.Count);
        foreach (var id in compareIds)
        {
            var oldResult = baselineById[id];
            var newResult = runById[id];
            // 同集时 hash 已经保证 (query, scope) 一致；子集模式下退化为逐条文本校验（有则校验）。
            if (oldResult.Query.Length > 0 && newResult.Query.Length > 0
                && !string.Equals(oldResult.Query, newResult.Query, StringComparison.Ordinal))
            {
                return Fail($"query text differs: {id} \"{oldResult.Query}\" vs \"{newResult.Query}\" (query sets not comparable)");
            }

            var query = oldResult.Query.Length > 0 ? oldResult.Query : newResult.Query;
            diffs.Add(BuildDiff(id, query, oldResult, newResult));
        }

        var fullOut = outPath is null ? null : Path.GetFullPath(outPath);
        var report = RenderDiff(diffs, baseline.QueriesHash, includeResults: true, outPath: fullOut);
        if (fullOut is null)
        {
            Console.WriteLine(report);
        }
        else
        {
            try
            {
                var outDir = Path.GetDirectoryName(fullOut);
                if (!string.IsNullOrEmpty(outDir)) Directory.CreateDirectory(outDir);
                File.WriteAllBytes(fullOut, Encoding.UTF8.GetBytes(report));
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException)
            {
                return Fail($"write diff failed: {ex.Message}");
            }
            // stdout 始终有一条汇总 JSON（含 aggregate），便于 CI 直接抓取；完整报告落在 --out。
            Console.WriteLine(RenderDiff(diffs, baseline.QueriesHash, includeResults: false, outPath: fullOut));
        }

        return IsIdentical(diffs) ? 0 : 1;
    }

    /// <summary>读一份 §6.7.4 基线：校验 <c>schema == 1</c> / <c>results</c> / <c>queries.hash</c> 与每条 <c>ids</c>。</summary>
    private static BaselineFile LoadBaseline(string path)
    {
        using var document = JsonDocument.Parse(File.ReadAllBytes(path));
        var root = document.RootElement;

        if (root.ValueKind != JsonValueKind.Object)
            throw new InvalidDataException($"{path}: top level must be a JSON object (§6.7.4 baseline)");
        if (!root.TryGetProperty("schema", out var schema)
            || schema.ValueKind != JsonValueKind.Number
            || !schema.TryGetInt32(out var version)
            || version != 1)
        {
            throw new InvalidDataException($"{path}: schema must be 1 (§6.7.4 baseline)");
        }
        if (!root.TryGetProperty("queries", out var queries) || queries.ValueKind != JsonValueKind.Object)
            throw new InvalidDataException($"{path}: missing queries object");
        var hash = ReadString(queries, "hash");
        if (string.IsNullOrEmpty(hash))
            throw new InvalidDataException($"{path}: queries.hash missing (cannot tell whether the query sets are comparable)");
        if (!root.TryGetProperty("results", out var results) || results.ValueKind != JsonValueKind.Object)
            throw new InvalidDataException($"{path}: missing results object");

        var list = new List<BaselineResult>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var property in results.EnumerateObject())
        {
            if (!seen.Add(property.Name))
                throw new InvalidDataException($"{path}: duplicate results.{property.Name} (a baseline id cannot be reused)");

            var entry = property.Value;
            if (entry.ValueKind != JsonValueKind.Object)
                throw new InvalidDataException($"{path}: results.{property.Name} must be an object");
            if (!entry.TryGetProperty("ids", out var ids) || ids.ValueKind != JsonValueKind.Array)
                throw new InvalidDataException($"{path}: results.{property.Name} is missing the ids array");

            var values = new List<string>();
            foreach (var id in ids.EnumerateArray())
            {
                if (id.ValueKind != JsonValueKind.String)
                    throw new InvalidDataException($"{path}: results.{property.Name}.ids contains non-string elements");
                values.Add(id.GetString() ?? "");
            }
            list.Add(new BaselineResult(property.Name, ReadString(entry, "query") ?? "", values));
        }

        if (list.Count == 0)
            throw new InvalidDataException($"{path}: results is empty (no query to compare)");
        return new BaselineFile(hash, list);
    }

    /// <summary>逐条比较：完整 ids 数组的名次变化 + 前 10 的 overlap + 空态。</summary>
    private static QueryDiff BuildDiff(string id, string query, BaselineResult oldResult, BaselineResult newResult)
    {
        var oldRanks = RankMap(oldResult.Ids);
        var newRanks = RankMap(newResult.Ids);

        // 并集按「旧序优先、新序补尾」展开，保证 changed 输出顺序稳定。
        var union = new List<string>(oldRanks.Count + newRanks.Count);
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var trackId in oldResult.Ids) if (seen.Add(trackId)) union.Add(trackId);
        foreach (var trackId in newResult.Ids) if (seen.Add(trackId)) union.Add(trackId);

        var changed = new List<RankChange>();
        foreach (var trackId in union)
        {
            var oldRank = oldRanks.TryGetValue(trackId, out var parsedOld) ? parsedOld : 0;
            var newRank = newRanks.TryGetValue(trackId, out var parsedNew) ? parsedNew : 0;
            if (oldRank != newRank) changed.Add(new RankChange(trackId, oldRank, newRank));
        }
        changed.Sort(CompareRankChange);

        return new QueryDiff(
            id,
            query,
            oldResult.Ids.Take(OverlapDepth).ToList(),
            newResult.Ids.Take(OverlapDepth).ToList(),
            OverlapAt10(oldResult.Ids, newResult.Ids),
            changed,
            oldResult.Ids.Count == 0,
            newResult.Ids.Count == 0);
    }

    /// <summary>名次表：1-based，同一 id 重复出现时只认第一次（最靠前的名次）。</summary>
    private static Dictionary<string, int> RankMap(IReadOnlyList<string> ids)
    {
        var ranks = new Dictionary<string, int>(ids.Count, StringComparer.Ordinal);
        for (var i = 0; i < ids.Count; i++) ranks.TryAdd(ids[i], i + 1);
        return ranks;
    }

    /// <summary>按 (oldRank, newRank, id) 排序；0（不在列表）排在最后。</summary>
    private static int CompareRankChange(RankChange left, RankChange right)
    {
        var byOld = RankKey(left.OldRank).CompareTo(RankKey(right.OldRank));
        if (byOld != 0) return byOld;
        var byNew = RankKey(left.NewRank).CompareTo(RankKey(right.NewRank));
        return byNew != 0 ? byNew : string.CompareOrdinal(left.Id, right.Id);
    }

    private static int RankKey(int rank) => rank == 0 ? int.MaxValue : rank;

    /// <summary>
    /// <c>|A₁₀ ∩ B₁₀| / 10</c>（§6.7.5；分母固定 10，列表不足 10 条也不缩放）。
    /// 两边都为空视作完全一致（返回 1.0）：空结果集合相等不应被判成「排序回退」。
    /// </summary>
    private static double OverlapAt10(IReadOnlyList<string> oldIds, IReadOnlyList<string> newIds)
    {
        if (oldIds.Count == 0 && newIds.Count == 0) return 1.0;

        var oldTop = new HashSet<string>(oldIds.Take(OverlapDepth), StringComparer.Ordinal);
        var shared = 0;
        foreach (var id in newIds.Take(OverlapDepth).Distinct(StringComparer.Ordinal))
        {
            if (oldTop.Contains(id)) shared++;
        }
        return shared / (double)OverlapDepth;
    }

    /// <summary>S1 等价门禁：没有任何名次变化，且空态一一对应。</summary>
    private static bool IsIdentical(IReadOnlyList<QueryDiff> diffs)
        => diffs.Sum(diff => diff.Changed.Count) == 0 && diffs.All(diff => diff.EmptyOld == diff.EmptyNew);

    /// <summary>
    /// 渲染 diff JSON。`includeResults=false` 时只出汇总（<c>schema</c> / <c>queries</c> / <c>aggregate</c>），
    /// 便于把完整报告写进 <c>--out</c> 时 stdout 只留一行汇总。
    /// </summary>
    private static string RenderDiff(
        IReadOnlyList<QueryDiff> diffs, string queriesHash, bool includeResults, string? outPath)
    {
        var changed = diffs.Sum(diff => diff.Changed.Count);
        var emptyOld = diffs.Count(diff => diff.EmptyOld);
        var emptyNew = diffs.Count(diff => diff.EmptyNew);
        var meanOverlap = diffs.Count == 0 ? 1.0 : diffs.Average(diff => diff.Overlap);
        var identical = IsIdentical(diffs);

        return WriteJson(w =>
        {
            w.WriteStartObject();
            w.WriteNumber("schema", 1);

            w.WritePropertyName("queries");
            w.WriteStartObject();
            w.WriteNumber("count", diffs.Count);
            w.WriteString("hash", queriesHash);
            w.WriteEndObject();

            w.WritePropertyName("aggregate");
            w.WriteStartObject();
            w.WriteNumber("changed", changed);
            w.WriteNumber("emptyOld", emptyOld);
            w.WriteNumber("emptyNew", emptyNew);
            WriteRatio(w, "overlap@10", meanOverlap);
            w.WriteBoolean("identical", identical);
            w.WriteEndObject();

            if (includeResults)
            {
                w.WritePropertyName("results");
                w.WriteStartObject();
                foreach (var diff in diffs)
                {
                    w.WritePropertyName(diff.Id);
                    w.WriteStartObject();
                    w.WriteString("query", diff.Query);
                    WriteStringArray(w, "oldTop", diff.OldTop);
                    WriteStringArray(w, "newTop", diff.NewTop);
                    WriteRatio(w, "overlap@10", diff.Overlap);

                    w.WritePropertyName("changed");
                    w.WriteStartArray();
                    foreach (var change in diff.Changed)
                    {
                        w.WriteStartObject();
                        w.WriteString("id", change.Id);
                        w.WriteNumber("oldRank", change.OldRank);
                        w.WriteNumber("newRank", change.NewRank);
                        w.WriteEndObject();
                    }
                    w.WriteEndArray();

                    w.WriteBoolean("emptyOld", diff.EmptyOld);
                    w.WriteBoolean("emptyNew", diff.EmptyNew);
                    w.WriteEndObject();
                }
                w.WriteEndObject();
            }

            if (outPath is not null) w.WriteString("out", outPath);
            w.WriteEndObject();
        });
    }

    /// <summary>写 0..1 的比例：4 位小数、去掉尾随 0（<c>1</c> / <c>0.9</c> / <c>0.6667</c>）。</summary>
    private static void WriteRatio(Utf8JsonWriter writer, string name, double value)
    {
        writer.WritePropertyName(name);
        writer.WriteRawValue(Math.Round(value, 4, MidpointRounding.AwayFromZero)
            .ToString("0.####", CultureInfo.InvariantCulture));
    }

    private static void WriteStringArray(Utf8JsonWriter writer, string name, IReadOnlyList<string> values)
    {
        writer.WritePropertyName(name);
        writer.WriteStartArray();
        foreach (var value in values) writer.WriteStringValue(value);
        writer.WriteEndArray();
    }

    /// <summary>错误信息里点名前几条不同集 id，避免刷屏。</summary>
    private static string DescribeIds(IReadOnlyList<string> baselineOnly, IReadOnlyList<string> runOnly)
    {
        const int SampleLimit = 5;
        var parts = new List<string>(2);
        if (baselineOnly.Count > 0)
            parts.Add("baseline only: " + string.Join(',', baselineOnly.Take(SampleLimit)));
        if (runOnly.Count > 0)
            parts.Add("result only: " + string.Join(',', runOnly.Take(SampleLimit)));
        return parts.Count == 0 ? "" : "(" + string.Join("; ", parts) + ")";
    }
}
