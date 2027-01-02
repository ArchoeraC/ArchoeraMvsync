// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using Archoera.Indexer.EraStore;
using Archoera.Indexer.EraStore.Iterators;

namespace Archoera.Indexer.Tests;

internal static partial class EraStoreBitsetEquivalenceTests
{
    /* ------------------------------------------------------------------ */
    /* 无位置字段的短语降级                                                 */
    /* ------------------------------------------------------------------ */

    private static void CheckPhraseDowngrade(string dir)
    {
        var noPosDir = Path.Combine(dir, "nopos");
        var posDir = Path.Combine(dir, "pos");
        Directory.CreateDirectory(noPosDir);
        Directory.CreateDirectory(posDir);
        var noPosPath = Path.Combine(noPosDir, "search-1.eraindex");
        var posPath = Path.Combine(posDir, "search-1.eraindex");

        var docs = new List<AnalyzedDoc>
        {
            SimpleDoc(0, (FieldId.Title, new[] { "doc0" }),
                (FieldId.PinyinLyrics, new[] { "qing", "tian" })),
            SimpleDoc(1, (FieldId.Title, new[] { "doc1" }),
                (FieldId.PinyinLyrics, new[] { "qing", "yu", "tian" })),
            SimpleDoc(2, (FieldId.Title, new[] { "doc2" }),
                (FieldId.PinyinLyrics, new[] { "tian", "qing" })),
            SimpleDoc(3, (FieldId.Title, new[] { "doc3" }),
                (FieldId.PinyinLyrics, new[] { "qing" })),
        };
        var noPositions = new HashSet<FieldId> { FieldId.PinyinLyrics };
        IndexBuilder.Build(noPosPath, docs, Options(4, noPositions));
        IndexBuilder.Build(posPath, docs, Options(4));

        using var noPos = new StoreReader(noPosPath);
        using var pos = new StoreReader(posPath);

        const string phrase = "{pinyin_lyrics_tok} : \"qing tian\"";
        var relaxed = EraQueryPlan.Execute(noPos, phrase, 0);
        var strict = EraQueryPlan.Execute(pos, phrase, 0);
        var expected = new[]
        { Track(docs[0]), Track(docs[1]), Track(docs[2]) };
        Program.Check("Bitset phrase degradation: fields without positions recall through AND (including reversed and non-adjacent cases)",
            relaxed.Count == expected.Length
                && new HashSet<string>(relaxed.Select(c => c.TrackIdHex)).SetEquals(expected),
            string.Join(',', relaxed.Select(c => c.TrackIdHex)));
        Program.Check("Bitset phrase degradation: fields with positions still check adjacency (only doc0)",
            strict.Count == 1 && strict[0].TrackIdHex == expected[0],
            string.Join(',', strict.Select(c => c.TrackIdHex)));
        Program.Check("Bitset phrase degradation: with positions the phrase score is non-zero (positions can be counted)",
            strict.Count == 1 && strict[0].Score < -1e-12,
            strict.Count == 1 ? strict[0].Score.ToString("R") : "missing");

        var relaxedAnd = EraQueryPlan.Execute(
            noPos, "{pinyin_lyrics_tok} : (\"qing\" AND \"tian\")", 0);
        CheckSameTrackSet("Bitset 短语降级: 召回集合等于纯 AND", relaxedAnd, relaxed);
        Program.Check("Bitset phrase degradation: without positions the phrase tf cannot be counted and the score stays 0",
            relaxed.All(c => Math.Abs(c.Score) < 1e-12),
            string.Join(',', relaxed.Select(c => c.Score.ToString("R"))));

        CheckSameSequence(
            "Bitset phrase degradation: matches the reference implementation", relaxed, ReferenceExecute(noPos, phrase, 0));
        CheckSameSequence(
            "Bitset position phrases: match the reference implementation", strict, ReferenceExecute(pos, phrase, 0));
    }

    /* ------------------------------------------------------------------ */
    /* 前缀展开截断：第 10001 个词条不得参与召回                              */
    /* ------------------------------------------------------------------ */

    private static void CheckPrefixTruncation(string dir)
    {
        var truncDir = Path.Combine(dir, "prefix-trunc");
        Directory.CreateDirectory(truncDir);
        var path = Path.Combine(truncDir, "search-1.eraindex");

        var terms = new string[MaxPrefixExpansions];
        for (var i = 0; i < terms.Length; i++) terms[i] = "p" + i.ToString("D5");
        var docs = new List<AnalyzedDoc>
        {
            // 前 10000 个词条（p00000..p09999）。
            SimpleDoc(0, (FieldId.Title, terms)),
            // 第 10001 个词条：排序在边界后，前缀展开必须丢弃。
            SimpleDoc(1, (FieldId.Title, new[] { "p10004" })),
            // 同时含边界内 / 外词条：前缀查询只能看到边界内的 p00001。
            SimpleDoc(2, (FieldId.Title, new[] { "p00001", "p10004" })),
        };
        IndexBuilder.Build(path, docs, Options(3));
        using var reader = new StoreReader(path);

        var prefix = EraQueryPlan.Execute(reader, "\"p\"*", 0);
        CheckSameSequence(
            "Bitset prefix truncation: matches the reference implementation", prefix, ReferenceExecute(reader, "\"p\"*", 0));
        Program.Check("Bitset prefix truncation: terms beyond the boundary are not recalled (exactly 2 docs)",
            prefix.Count == 2
                && ContainsTrack(prefix, Track(docs[0]))
                && ContainsTrack(prefix, Track(docs[2]))
                && !ContainsTrack(prefix, Track(docs[1])),
            string.Join(',', prefix.Select(c => c.TrackIdHex)));

        var boundary = EraQueryPlan.Execute(reader, "\"p09999\"", 0);
        Program.Check("Bitset prefix truncation: the last term inside the boundary still matches exactly",
            boundary.Count == 1 && boundary[0].TrackIdHex == Track(docs[0]),
            boundary.Count.ToString());

        var exactBeyond = EraQueryPlan.Execute(reader, "\"p10004\"", 0);
        CheckSameSequence(
            "Bitset prefix truncation: exact terms still match past the truncation",
            exactBeyond, ReferenceExecute(reader, "\"p10004\"", 0));
        Program.Check("Bitset prefix truncation: exact terms past the truncation return doc1 and doc2",
            exactBeyond.Count == 2
                && ContainsTrack(exactBeyond, Track(docs[1]))
                && ContainsTrack(exactBeyond, Track(docs[2])),
            exactBeyond.Count.ToString());

        var union = EraQueryPlan.Execute(reader, "\"p\"* OR \"p10004\"", 0);
        CheckSameSequence(
            "Bitset prefix truncation: the union of prefix and exact terms", union,
            ReferenceExecute(reader, "\"p\"* OR \"p10004\"", 0));
        Program.Check("Bitset prefix truncation: the union covers 3 docs", union.Count == 3,
            union.Count.ToString());
    }
}
