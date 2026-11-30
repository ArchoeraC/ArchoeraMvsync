// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Numerics;
using Archoera.Indexer.EraStore.Iterators;

namespace Archoera.Indexer.EraStore;

internal static partial class EraQueryPlan
{
    /// <summary>
    /// 单 atom 的段内文档集合（bitset）；df = popcount，无需再扫一遍倒排。
    ///
    /// <para>T4.2：<paramref name="policy"/> 非 <see cref="LyricsConfidencePolicy.None"/> 时，
    /// 三个字面歌词列按段级置信度位图**逐字段**取交集（同一 atom 可能同时扫元数据与歌词列，
    /// 不能先并集再统一过滤）。位图按段缓存在 <see cref="StoreReader"/> 上，每查询只建一次。</para>
    /// </summary>
    private static ulong[] BuildAtomBits(
        SegmentReaders seg, Atom atom, int docCount, double[]? weightedTf, ref bool phraseDowngraded,
        LyricsConfidencePolicy policy, StoreReader reader)
    {
        var bits = new ulong[Math.Max(1, (docCount + 63) >> 6)];
        if (atom.Fields.Length == 0) return bits;

        var mask = policy == LyricsConfidencePolicy.None ? null : reader.GetLyricsMask(seg);

        if (atom.Tokens.Count == 1)
        {
            foreach (var field in atom.Fields)
            {
                var weight = EraBm25.Weights[(int)field - 1];
                var fieldMask = mask?.For(field, policy);
                if (atom.PrefixLast)
                {
                    foreach (var info in seg.Dict.ScanPrefix(field, atom.Tokens[0], MaxPrefixExpansions))
                        OrPostings(seg, info, bits, weightedTf, weight, fieldMask);
                }
                else if (seg.Dict.TryFind(field, atom.Tokens[0], out var hit))
                {
                    OrPostings(seg, hit, bits, weightedTf, weight, fieldMask);
                }
            }
            return bits;
        }

        // 词组：该字段没有位置块时 PhraseIter 会降级为纯交集（EraStore/Iterators/PhraseIter）。
        // 事实来源是词典 flags（同一词条在字段内位置要么全有要么全无），无需逐个 doc 探测。
        foreach (var field in atom.Fields)
        {
            if (seg.Dict.TryFind(field, atom.Tokens[0], out var probe) && !probe.HasPositions)
            {
                phraseDowngraded = true;
                break;
            }
        }

        // 词组：位置校验逻辑复用 PhraseIter（字段并集）。有置信度门控时必须按字段分别迭代，
        // 否则无法区分「这个 doc 的命中来自哪个歌词列」。
        if (mask is null)
        {
            using var iter = BuildAtomIter(seg, atom);
            if (!iter.Advance(0)) return bits;
            do
            {
                var doc = iter.Current;
                if (seg.IsLive(doc)) bits[doc >> 6] |= 1UL << (doc & 63);
            }
            while (iter.Next());
            return bits;
        }

        foreach (var field in atom.Fields)
        {
            var fieldMask = mask.For(field, policy);
            using var iter = BuildFieldIter(seg, field, atom);
            if (!iter.Advance(0)) continue;
            do
            {
                var doc = iter.Current;
                if (!seg.IsLive(doc)) continue;
                if (fieldMask is not null && (fieldMask[doc >> 6] & (1UL << (doc & 63))) == 0)
                    continue;
                bits[doc >> 6] |= 1UL << (doc & 63);
            }
            while (iter.Next());
        }
        return bits;
    }

    private static int PopCountBits(ulong[] bits)
    {
        var count = 0;
        foreach (var word in bits) count += BitOperations.PopCount(word);
        return count;
    }

    private static void OrPostings(
        SegmentReaders seg, TermInfo info, ulong[] bits, double[]? weightedTf, double weight,
        ulong[]? mask = null)
    {
        var cursor = seg.Postings.Open(info.PostOffset, info.Df);
        while (cursor.Next())
        {
            var doc = cursor.CurrentDoc;
            if (!seg.IsLive(doc)) continue;
            if (mask is not null && (mask[doc >> 6] & (1UL << (doc & 63))) == 0) continue;
            bits[doc >> 6] |= 1UL << (doc & 63);
            if (weightedTf is not null) weightedTf[doc] += cursor.CurrentTf * weight;
        }
    }

    /// <summary>布尔树按位求值：OR / AND / 叶子。</summary>
    private static ulong[] EvalBits(ScoreNode node, ulong[][] atomBits, int wordCount)
    {
        switch (node)
        {
            case ScoreLeaf leaf:
                return atomBits[leaf.AtomIndex];
            case ScoreOr or:
            {
                var acc = new ulong[wordCount];
                foreach (var child in or.Children)
                {
                    var childBits = EvalBits(child, atomBits, wordCount);
                    for (var i = 0; i < wordCount; i++) acc[i] |= childBits[i];
                }
                return acc;
            }
            case ScoreAnd and:
            {
                var acc = new ulong[wordCount];
                Array.Fill(acc, ulong.MaxValue);
                foreach (var child in and.Children)
                {
                    var childBits = EvalBits(child, atomBits, wordCount);
                    for (var i = 0; i < wordCount; i++) acc[i] &= childBits[i];
                }
                return acc;
            }
            default:
                return new ulong[wordCount];
        }
    }
}
