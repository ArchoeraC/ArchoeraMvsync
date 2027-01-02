// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using Archoera.Indexer.EraStore;
using Archoera.Indexer.EraStore.Iterators;

namespace Archoera.Indexer.Tests;

internal static partial class EraStoreBitsetEquivalenceTests
{
    /* ------------------------------------------------------------------ */
    /* top-k：平局键 / 边界 / 溢出保护                                       */
    /* ------------------------------------------------------------------ */

    private static void CheckTieBreak(string dir)
    {
        var tieDir = Path.Combine(dir, "tie");
        Directory.CreateDirectory(tieDir);
        var path = Path.Combine(tieDir, "search-1.eraindex");
        var docs = new List<AnalyzedDoc>();
        for (var i = 0; i < 6; i++) docs.Add(SimpleDoc(i, (FieldId.Title, new[] { "t" })));
        IndexBuilder.Build(path, docs, Options(3));

        using var reader = new StoreReader(path);
        var full = EraQueryPlan.Execute(reader, "\"t\"", 0);
        var scanOrder = docs.Select(Track).ToList();
        Program.Check("Bitset top-k: the untruncated output follows the old scan order (segment then doc)",
            SameSequence(full.Select(c => c.TrackIdHex), scanOrder),
            string.Join(',', full.Select(c => c.TrackIdHex)));

        // 分数完全相同时，截断键必须按 (SegmentId, DocId) 稳定下落。
        for (var take = 1; take <= 5; take++)
        {
            var actual = EraQueryPlan.Execute(reader, "\"t\"", take);
            var expected = FullSortTake(full, take);
            CheckSameSequence($"Bitset top-k ties: k={take} keeps the earliest segment and doc", actual, expected);
        }

        // hits == k 与 hits < k 两条路径都保持扫描顺序。
        foreach (var take in new[] { 6, 7, 100 })
        {
            var actual = EraQueryPlan.Execute(reader, "\"t\"", take);
            CheckSameSequence($"Bitset top-k: hits<=k({take}) keep the scan order", actual, full);
        }

        // 溢出 / 不截断路径：> MaxTopK、int.MaxValue、0、负数都不应崩溃或漏召回。
        foreach (var take in new[] { MaxTopK + 1, int.MaxValue, 0, -1 })
        {
            var actual = EraQueryPlan.Execute(reader, "\"t\"", take);
            CheckSameSequence($"Bitset top-k: take={take} uses the untruncated path", actual, full);
        }
    }

    /// <summary>
    /// <c>MaxTopK</c> 边界：正好 16384 仍走堆并取前 k；16385 起按设计退化为不截断
    /// （防御超大 limit+offset），不能溢出或漏召回。
    /// </summary>
    private static void CheckMaxTopKGuard(string dir)
    {
        var guardDir = Path.Combine(dir, "max-topk");
        Directory.CreateDirectory(guardDir);
        var path = Path.Combine(guardDir, "search-1.eraindex");
        var docs = new List<AnalyzedDoc>(MaxTopK + 16);
        for (var i = 0; i < MaxTopK + 16; i++)
            docs.Add(SimpleDoc(i, (FieldId.Title, new[] { "t" })));
        IndexBuilder.Build(path, docs, Options(docs.Count));

        using var reader = new StoreReader(path);
        var full = EraQueryPlan.Execute(reader, "\"t\"", 0);
        Program.Check("Bitset MaxTopK: the full scan hits 16400", full.Count == MaxTopK + 16,
            full.Count.ToString());

        var capped = EraQueryPlan.Execute(reader, "\"t\"", MaxTopK);
        var expected = FullSortTake(full, MaxTopK);
        CheckSameSequence("Bitset MaxTopK: take=16384 uses the heap and keeps the top k", capped, expected);
        Program.Check("Bitset MaxTopK: take=16384 truncates exactly 16 entries",
            capped.Count == MaxTopK && full.Count == MaxTopK + 16,
            $"{capped.Count}/{full.Count}");

        var guard = EraQueryPlan.Execute(reader, "\"t\"", MaxTopK + 1);
        CheckSameSequence("Bitset MaxTopK: take=16385 exceeds the limit and degrades to no truncation", guard, full);
        var huge = EraQueryPlan.Execute(reader, "\"t\"", int.MaxValue);
        CheckSameSequence("Bitset MaxTopK: a huge offset does not overflow", huge, full);
    }

    /* ------------------------------------------------------------------ */
    /* 墓碑：df / tf / 结果都不含死行；跨世代重开 reader 不读旧 df 缓存       */
    /* ------------------------------------------------------------------ */

    private static void CheckDeadDocs(string dir)
    {
        var deadDir = Path.Combine(dir, "dead");
        var freshDir = Path.Combine(dir, "dead-fresh");
        Directory.CreateDirectory(deadDir);
        Directory.CreateDirectory(freshDir);
        var path = Path.Combine(deadDir, "search-1.eraindex");
        var freshPath = Path.Combine(freshDir, "search-1.eraindex");

        IndexBuilder.Build(path, DeadInitialDocs(), Options(4));

        ulong beforeGen;
        using (var before = new StoreReader(path))
        {
            beforeGen = before.Gen;
            var beforeHits = EraQueryPlan.Execute(before, "\"ghost\"", 0);
            Program.Check("Bitset tombstones: before the update the ghost holds the tracks to delete and rewrite",
                ContainsTrack(beforeHits, TrackHex(0))
                    && ContainsTrack(beforeHits, TrackHex(9)),
                beforeHits.Count.ToString());
        }

        // 删除 track0 / track9；改写 track1（ghost→phantom）与 track4（保留 ghost，tf 变化）。
        // 旧版本只加墓碑，不重写旧段 —— 查询必须过滤它们。
        IncrementalUpdater.Apply(
            path,
            new[]
            {
                SimpleDoc(1, (FieldId.Title, new[] { "phantom" })),
                SimpleDoc(4, (FieldId.Title, new[] { "ghost", "ghost" })),
            },
            new[] { TrackBytes(0), TrackBytes(9) },
            new IncrementalOptions { Merge = false, DocsPerSegment = 4 });

        IndexBuilder.Build(freshPath, DeadLiveDocs(), Options(3));
        using var reader = new StoreReader(path);
        using var fresh = new StoreReader(freshPath);

        Program.Check("Bitset tombstones: the generation increments", reader.Gen > beforeGen,
            $"{beforeGen}->{reader.Gen}");
        Program.Check("Bitset tombstones: TotalDocs only counts live rows (8)",
            reader.TotalDocs == 8 && fresh.TotalDocs == 8,
            $"{reader.TotalDocs}/{fresh.TotalDocs}");

        var ghost = EraQueryPlan.Execute(reader, "\"ghost\"", 0);
        var ghostSet = new HashSet<string>(ghost.Select(c => c.TrackIdHex), StringComparer.Ordinal);
        Program.Check("Bitset tombstones: the ghost returns only 3 live documents",
            ghost.Count == 3
                && ghostSet.SetEquals(new[] { TrackHex(2), TrackHex(3), TrackHex(4) }),
            string.Join(',', ghostSet));
        Program.Check("Bitset tombstones: deleted or rewritten old ghost entries are not recalled",
            !ghostSet.Contains(TrackHex(0))
                && !ghostSet.Contains(TrackHex(1))
                && !ghostSet.Contains(TrackHex(9)),
            string.Join(',', ghostSet));

        // 同一 reader 第二次查询走 df 缓存，结果必须与第一次逐条一致。
        var ghostAgain = EraQueryPlan.Execute(reader, "\"ghost\"", 0);
        CheckSameSequence("Bitset tombstones: reusing the cached df returns the same result", ghostAgain, ghost);

        var freshGhost = EraQueryPlan.Execute(fresh, "\"ghost\"", 0);
        CheckSameScoreSet("Bitset tombstones: df, tf, N and avgL match an index rebuilt from live rows only", ghost, freshGhost);

        var phantom = EraQueryPlan.Execute(reader, "\"phantom\"", 0);
        Program.Check("Bitset tombstones: the rewritten new term matches and the track id is kept",
            phantom.Count == 2
                && ContainsTrack(phantom, TrackHex(1))
                && ContainsTrack(phantom, TrackHex(6)),
            phantom.Count.ToString());

        var phrase = EraQueryPlan.Execute(reader, "\"ghost ghost\"", 0);
        Program.Check("Bitset tombstones: phrases match only at the new version positions",
            ContainsTrack(phrase, TrackHex(2))
                && ContainsTrack(phrase, TrackHex(4))
                && !ContainsTrack(phrase, TrackHex(3)),
            string.Join(',', phrase.Select(c => c.TrackIdHex)));

        var deadExpressions = new[]
        {
            "\"ghost\"", "\"gh\"*", "{title_tok} : \"ghost\"",
            "\"ghost\" AND \"alpha\"", "\"ghost\" OR \"phantom\"",
            "{title_tok} : \"gh*\" OR \"phantom\"",
        };
        foreach (var expr in deadExpressions)
        {
            var actual = EraQueryPlan.Execute(reader, expr, 0);
            CheckSameSequence($"Bitset tombstones vs reference: {expr}",
                actual, ReferenceExecute(reader, expr, 0));
            CheckSameScoreSet($"Bitset tombstones vs a live-row rebuild: {expr}",
                actual, EraQueryPlan.Execute(fresh, expr, 0));
        }
    }

    private static List<AnalyzedDoc> DeadInitialDocs() => new()
    {
        SimpleDoc(0, (FieldId.Title, new[] { "ghost", "ghost", "ghost" }),
            (FieldId.Artist, new[] { "ghost" })),
        SimpleDoc(1, (FieldId.Title, new[] { "ghost" })),
        SimpleDoc(2, (FieldId.Title, new[] { "ghost", "alpha" }),
            (FieldId.Lyrics, new[] { "ghost", "ghost" })),
        SimpleDoc(3, (FieldId.Title, new[] { "ghost" }), (FieldId.Album, new[] { "ghost" })),
        SimpleDoc(4, (FieldId.Title, new[] { "ghost", "ghost" })),
        SimpleDoc(5, (FieldId.Title, new[] { "alpha" }), (FieldId.Artist, new[] { "beta" })),
        SimpleDoc(6, (FieldId.Title, new[] { "phantom" })),
        SimpleDoc(7, (FieldId.Title, new[] { "moonstone" })),
        SimpleDoc(8, (FieldId.Title, new[] { "moonlight" })),
        SimpleDoc(9, (FieldId.Title, new[] { "ghost" })),
    };

    private static List<AnalyzedDoc> DeadLiveDocs() => new()
    {
        SimpleDoc(1, (FieldId.Title, new[] { "phantom" })),
        SimpleDoc(2, (FieldId.Title, new[] { "ghost", "alpha" }),
            (FieldId.Lyrics, new[] { "ghost", "ghost" })),
        SimpleDoc(3, (FieldId.Title, new[] { "ghost" }), (FieldId.Album, new[] { "ghost" })),
        SimpleDoc(4, (FieldId.Title, new[] { "ghost", "ghost" })),
        SimpleDoc(5, (FieldId.Title, new[] { "alpha" }), (FieldId.Artist, new[] { "beta" })),
        SimpleDoc(6, (FieldId.Title, new[] { "phantom" })),
        SimpleDoc(7, (FieldId.Title, new[] { "moonstone" })),
        SimpleDoc(8, (FieldId.Title, new[] { "moonlight" })),
    };

    private static string TrackHex(int index) =>
        Convert.ToHexString(TrackBytes(index)).ToLowerInvariant();
}
