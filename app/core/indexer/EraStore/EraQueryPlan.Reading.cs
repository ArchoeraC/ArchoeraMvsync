// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer.EraStore;

internal static partial class EraQueryPlan
{
    /// <summary>
    /// 读音串分档（与 <see cref="ReadingRanker.Score"/> 同口径）：查询序列在读音串开头 = 前缀档，
    /// 中间出现 = 包含档，未出现（或该文档无读音）= 兜底档。
    /// </summary>
    private static int ReadingTier(
        SegmentReaders seg, IReadOnlyList<string[]> sequences, int docId)
    {
        var tier = ReadingRanker.OtherTier;
        foreach (var sequence in sequences)
        {
            if (sequence.Length == 0) continue;
            var starts = PhraseStarts(seg, FieldId.ReadingMeta, sequence, docId);
            if (starts.Length == 0) continue;
            if (Array.BinarySearch(starts, 0) >= 0) return ReadingRanker.PrefixTier;
            tier = ReadingRanker.ContainsTier;
        }
        return tier;
    }

    /// <summary>短语在该字段该文档内的全部起始位置（位置升序）。</summary>
    private static int[] PhraseStarts(
        SegmentReaders seg, FieldId field, IReadOnlyList<string> tokens, int docId)
    {
        if (tokens.Count == 1) return TermPositions(seg, field, tokens[0], docId);

        var positions = new int[tokens.Count][];
        for (var i = 0; i < tokens.Count; i++)
        {
            positions[i] = TermPositions(seg, field, tokens[i], docId);
            if (positions[i].Length == 0) return Array.Empty<int>();
        }

        var starts = new List<int>();
        foreach (var start in positions[0])
        {
            var matched = true;
            for (var i = 1; i < positions.Length; i++)
            {
                if (Array.BinarySearch(positions[i], start + i) < 0)
                {
                    matched = false;
                    break;
                }
            }
            if (matched) starts.Add(start);
        }
        return starts.ToArray();
    }

    private static int[] TermPositions(SegmentReaders seg, FieldId field, string term, int docId)
    {
        if (!seg.Dict.TryFind(field, term, out var info)) return Array.Empty<int>();
        var cursor = seg.Postings.Open(info.PostOffset, info.Df);
        return cursor.Advance(docId) && cursor.CurrentDoc == docId
            ? cursor.CurrentPositions.ToArray()
            : Array.Empty<int>();
    }
}
