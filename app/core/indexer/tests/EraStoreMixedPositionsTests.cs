// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using Archoera.Indexer.EraStore;

namespace Archoera.Indexer.Tests;

/// <summary>
/// S2 升级后的混合位置合并（2026-11-26）：
/// 旧段给 <c>LyricsRomanization</c> 写了位置，新增量段按
/// <see cref="BuildDefaults"/> 不再写。同一词条跨源合并时必须是「全有或全无」，
/// 否则 <see cref="PostingsWriter"/> 会拒绝；本测试同时锁定全有 / 全无两种正常路径。
/// </summary>
internal static class EraStoreMixedPositionsTests
{
    private const ulong CreatedMs = 1_700_000_000_000;
    private static readonly byte[] FileUuid =
        Enumerable.Range(0, 16).Select(i => (byte)(0xC0 + i)).ToArray();

    public static void Run()
    {
        MixedOldNewViaIncrementalMerge();
        AllPositionedMerge();
        AllPositionFreeMerge();
    }

    /// <summary>
    /// 真实升级路径：23 个带位置旧段 + 1 个免位置增量段 → 24 段触发合并。
    /// 合并后同一词条必须整体免位置，短语降级为 AND 且不抛异常。
    /// </summary>
    private static void MixedOldNewViaIncrementalMerge()
    {
        var dir = NewDir();
        try
        {
            var path = Path.Combine(dir, "search-1.eraindex");
            var oldDocs = new List<AnalyzedDoc>();
            for (var i = 1; i <= 23; i++)
                oldDocs.Add(RomanDoc(i));
            IndexBuilder.Build(path, oldDocs, Options(docsPerSegment: 1, gen: 1, noPositions: false));
            Program.Check("mixed positions: the old index has positions in all 23 segments",
                IndexStats.Collect(path).Segments == 23,
                IndexStats.Collect(path).Segments.ToString());

            var result = IncrementalUpdater.Apply(
                path,
                new[] { RomanDoc(24) },
                Array.Empty<byte[]>(),
                new IncrementalOptions
                {
                    Merge = true,
                    MergeMaxDocs = 1000,
                    DocsPerSegment = 1,
                    NoPositionFields = BuildDefaults.CreateNoPositionFields(),
                });

            Program.Check("mixed positions: an incremental run triggers a merge and converges to 1 segment",
                result.Merged && result.SegmentCount == 1,
                $"merged={result.Merged} segs={result.SegmentCount}");
            Program.Check("mixed positions: verify passes after merging",
                IndexVerifier.Verify(path).Ok,
                string.Join(" | ", IndexVerifier.Verify(path).Errors));

            using var reader = new StoreReader(path);
            var found = false;
            var titleStillPositioned = false;
            foreach (var seg in reader.OpenPerSegment())
            {
                if (seg.Dict.TryFind(FieldId.Title, "w1", out var title))
                {
                    var titleCursor = seg.Postings.Open(title.PostOffset, title.Df);
                    titleStillPositioned = title.HasPositions
                        && titleCursor.Next() && titleCursor.HasPositions;
                }

                if (!seg.Dict.TryFind(FieldId.LyricsRomanization, "qing", out var info)) continue;
                found = true;
                Program.Check("mixed positions: after merging the term dict flag bit0=0",
                    !info.HasPositions, $"flags=0x{info.Flags:X2}");
                var cursor = seg.Postings.Open(info.PostOffset, info.Df);
                Program.Check("mixed positions: after merging the cursor has HasPositions=false",
                    cursor.Next() && !cursor.HasPositions,
                    $"hasPos={cursor.HasPositions} tf={cursor.CurrentTf}");
            }
            Program.Check("mixed positions: LyricsRomanization terms are found after merging", found);
            Program.Check("mixed positions: Title terms in the same segment keep positions (only that term degrades)",
                titleStillPositioned, titleStillPositioned.ToString());

            var phrase = EraQueryPlan.ExecuteDetailed(
                reader, "{lyrics_rom_tok} : \"qing tian\"", -1);
            Program.Check("mixed positions: phrases degrade to AND (all 24 tracks recalled, Positioned=false)",
                phrase.Candidates.Count == 24 && phrase.AnyPhraseDowngraded,
                $"{phrase.Candidates.Count}/{phrase.AnyPhraseDowngraded}");
        }
        finally
        {
            Cleanup(dir);
        }
    }

    /// <summary>全有位置的合并（旧+旧）：位置块与短语相邻校验保持不变。</summary>
    private static void AllPositionedMerge()
    {
        var dir = NewDir();
        try
        {
            var path = Path.Combine(dir, "search-1.eraindex");
            IndexBuilder.Build(path, TwoRomanDocs(), Options(docsPerSegment: 1, gen: 1, noPositions: false));

            var result = Merger.Merge(path, new[] { 0, 1 });
            Program.Check("all positioned: merges 2 segments", result.LiveDocs == 2, result.LiveDocs.ToString());
            Program.Check("all positioned: verify passes", IndexVerifier.Verify(path).Ok,
                string.Join(" | ", IndexVerifier.Verify(path).Errors));

            using var reader = new StoreReader(path);
            var seg = reader.OpenPerSegment()[0];
            Program.Check("all positioned: the term dict flag bit0=1",
                seg.Dict.TryFind(FieldId.LyricsRomanization, "qing", out var info) && info.HasPositions,
                "missing");
            var cursor = seg.Postings.Open(info.PostOffset, info.Df);
            Program.Check("all positioned: the cursor has HasPositions=true",
                cursor.Next() && cursor.HasPositions, $"hasPos={cursor.HasPositions}");

            var phrase = EraQueryPlan.ExecuteDetailed(
                reader, "{lyrics_rom_tok} : \"qing tian\"", -1);
            Program.Check("all positioned: phrases still check adjacency (only doc0 matches, no degradation)",
                phrase.Candidates.Count == 1 && !phrase.AnyPhraseDowngraded,
                $"{phrase.Candidates.Count}/{phrase.AnyPhraseDowngraded}");
        }
        finally
        {
            Cleanup(dir);
        }
    }

    /// <summary>
    /// 全无位置的合并（新+新）：整段没有 Positions section，合并段也没有。
    /// 读取侧必须把空 Positions 当作「该段所有词条无位置」，短语按 AND。
    /// </summary>
    private static void AllPositionFreeMerge()
    {
        var dir = NewDir();
        try
        {
            var path = Path.Combine(dir, "search-1.eraindex");
            // 只有 LyricsRomanization（没有 Title 等带位置字段）→ 源段 / 合并段都不写 Positions section。
            IndexBuilder.Build(path, RomanOnlyDocs(),
                Options(docsPerSegment: 1, gen: 1, noPositions: true));

            var result = Merger.Merge(path, new[] { 0, 1 });
            Program.Check("no positions at all: merges 2 segments", result.LiveDocs == 2, result.LiveDocs.ToString());
            Program.Check("no positions at all: verify passes", IndexVerifier.Verify(path).Ok,
                string.Join(" | ", IndexVerifier.Verify(path).Errors));

            using var reader = new StoreReader(path);
            var seg = reader.OpenPerSegment()[0];
            Program.Check("no positions at all: the segment has no Positions section",
                !reader.TryGetSectionBody(SectionKind.Positions, seg.SegmentId, out var positions)
                    && positions.IsEmpty,
                "unexpected positions section");
            Program.Check("no positions at all: the term dict flag bit0=0",
                seg.Dict.TryFind(FieldId.LyricsRomanization, "qing", out var info) && !info.HasPositions,
                "missing");
            var cursor = seg.Postings.Open(info.PostOffset, info.Df);
            Program.Check("no positions at all: the cursor has HasPositions=false",
                cursor.Next() && !cursor.HasPositions, $"hasPos={cursor.HasPositions}");

            var phrase = EraQueryPlan.ExecuteDetailed(
                reader, "{lyrics_rom_tok} : \"qing tian\"", -1);
            Program.Check("no positions at all: phrases use AND (2 tracks, Positioned=false)",
                phrase.Candidates.Count == 2 && phrase.AnyPhraseDowngraded,
                $"{phrase.Candidates.Count}/{phrase.AnyPhraseDowngraded}");
        }
        finally
        {
            Cleanup(dir);
        }
    }

    /* ------------------------------------------------------------------ */

    /// <summary>
    /// doc0：qing + tian 相邻；doc1：qing + yu + tian（短语文本存在但不该相邻命中）。
    /// </summary>
    private static List<AnalyzedDoc> TwoRomanDocs() => new()
    {
        RomanDoc(1),
        MakeDoc(2, (FieldId.LyricsRomanization, new[] { "qing", "yu", "tian" })),
    };

    /// <summary>只有 LyricsRomanization 的文档：整段都不会有位置块。</summary>
    private static List<AnalyzedDoc> RomanOnlyDocs() => new()
    {
        BuildDoc(1, (FieldId.LyricsRomanization, new[] { "qing", "tian" })),
        BuildDoc(2, (FieldId.LyricsRomanization, new[] { "qing", "yu", "tian" })),
    };

    private static AnalyzedDoc RomanDoc(int seed) =>
        MakeDoc(seed, (FieldId.LyricsRomanization, new[] { "qing", "tian" }));

    private static AnalyzedDoc MakeDoc(int seed, params (FieldId Field, string[] Tokens)[] fields)
    {
        var tokens = new Dictionary<FieldId, string[]>();
        foreach (var (field, terms) in fields) tokens[field] = terms;
        // 保留一个带位置的字段：混合用例要验证「同段里 Title 仍带位置，只有混合的
        // LyricsRomanization 词条降级」；纯无位置用例则用 BuildDoc 故意不写 Title。
        if (!tokens.ContainsKey(FieldId.Title))
            tokens[FieldId.Title] = new[] { "w" + seed };
        return BuildDoc(seed, tokens);
    }

    private static AnalyzedDoc BuildDoc(int seed, params (FieldId Field, string[] Tokens)[] fields)
    {
        var tokens = new Dictionary<FieldId, string[]>();
        foreach (var (field, terms) in fields) tokens[field] = terms;
        return BuildDoc(seed, tokens);
    }

    private static AnalyzedDoc BuildDoc(int seed, IReadOnlyDictionary<FieldId, string[]> tokens)
    {
        var track = new byte[16];
        var rev = new byte[16];
        for (var i = 0; i < 16; i++)
        {
            track[i] = (byte)(seed + i);
            rev[i] = (byte)(seed * 7 + i);
        }

        return new AnalyzedDoc(track, rev, (ushort)(seed & 0x7), (byte)(seed & 0x03),
            new Dictionary<FieldId, string[]>(tokens), "w" + seed, "s", "a" + seed);
    }

    private static BuildOptions Options(int docsPerSegment, ulong gen, bool noPositions)
    {
        var options = new BuildOptions
        {
            DocsPerSegment = docsPerSegment,
            Gen = gen,
            FileUuid = FileUuid,
            CreatedMs = CreatedMs,
            NormalizerVersion = 1,
            TokenizerVersion = 2,
        };
        if (noPositions) options.NoPositionFields = BuildDefaults.CreateNoPositionFields();
        return options;
    }

    private static string NewDir()
    {
        var dir = Path.Combine(Path.GetTempPath(), "archoera-mixed-pos-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        return dir;
    }

    private static void Cleanup(string dir)
    {
        try
        {
            Directory.Delete(dir, recursive: true);
        }
        catch (IOException)
        {
            // 临时目录清理失败不影响测试结论。
        }
    }
}
