// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using Archoera.Indexer.EraStore;
using Archoera.Indexer.EraStore.Iterators;

namespace Archoera.Indexer.Tests;

internal static partial class EraStoreBitsetEquivalenceTests
{
    /* ------------------------------------------------------------------ */
    /* 旧迭代器参考实现（从重写前版本逐行保留；唯一差异 = 过滤墓碑）          */
    /* ------------------------------------------------------------------ */

    private sealed record RefAtom(IReadOnlyList<string> Tokens, bool PrefixLast, FieldId[] Fields);

    private abstract record RefNode;

    private sealed record RefLeaf(int AtomIndex) : RefNode;

    private sealed record RefAnd(IReadOnlyList<RefNode> Children) : RefNode;

    private sealed record RefOr(IReadOnlyList<RefNode> Children) : RefNode;

    private static readonly FieldId[] AllFields =
        Enumerable.Range(1, 12).Select(i => (FieldId)i).ToArray();

    /// <summary>
    /// 旧路径：逐 atom <c>CountDocs</c> 得 df → 迭代器树跨段召回 → 每候选重新二分词典 /
    /// 位置校验 → <see cref="EraBm25.Score"/>。
    ///
    /// <para>与历史二进制相比只改了死行处理：<c>CountDocs</c> 与结果循环都跳过
    /// <see cref="SegmentReaders.IsLive"/> 为 false 的 doc（历史实现没有墓碑概念）。</para>
    /// </summary>
    private static List<EraCandidate> ReferenceExecute(
        StoreReader reader, string expression, int perStepTake)
    {
        FtsNode root;
        try
        {
            root = FtsExpression.Parse(expression);
        }
        catch (FormatException)
        {
            return new List<EraCandidate>();
        }

        var atoms = new List<RefAtom>();
        var tree = RefBuildTree(root, AllFields, atoms);
        if (atoms.Count == 0) return new List<EraCandidate>();

        var segments = reader.OpenPerSegment();
        var n = reader.TotalDocs;
        var avgDls = reader.AverageDocLengths().ToArray();
        var avgRowLen = 0.0;
        foreach (var avg in avgDls) avgRowLen += avg;

        var dfs = new int[atoms.Count];
        for (var i = 0; i < atoms.Count; i++)
        {
            foreach (var seg in segments) dfs[i] += RefCountDocs(seg, atoms[i]);
        }

        var results = new List<EraCandidate>();
        foreach (var seg in segments)
        {
            using var iter = RefBuildNode(root, AllFields, seg);
            if (!iter.Advance(0)) continue;
            do
            {
                var doc = iter.Current;
                if (!seg.IsLive(doc)) continue;
                var trackId = seg.Docs.TrackId(doc);
                if (trackId.Length == 0) continue;
                results.Add(new EraCandidate
                {
                    DocId = doc,
                    SegmentId = seg.SegmentId,
                    TrackIdHex = trackId,
                    Score = RefScoreDoc(seg, atoms, dfs, tree, doc, avgRowLen, n),
                });
            }
            while (iter.Next());
        }

        if (perStepTake > 0 && results.Count > perStepTake)
        {
            results.Sort(static (a, b) => a.Score.CompareTo(b.Score));
            results.RemoveRange(perStepTake, results.Count - perStepTake);
        }
        return results;
    }

    private static RefNode RefBuildTree(FtsNode node, FieldId[] scope, List<RefAtom> atoms)
    {
        switch (node)
        {
            case FtsScope scopeNode:
                return RefBuildTree(scopeNode.Child, Intersect(scope, scopeNode.Columns), atoms);
            case FtsAnd and:
                return new RefAnd(
                    and.Children.Select(child => RefBuildTree(child, scope, atoms)).ToList());
            case FtsOr or:
                return new RefOr(
                    or.Children.Select(child => RefBuildTree(child, scope, atoms)).ToList());
            case FtsTerm term:
                atoms.Add(new RefAtom(new[] { term.Token }, term.Prefix, scope));
                return new RefLeaf(atoms.Count - 1);
            case FtsPhrase phrase:
                atoms.Add(new RefAtom(phrase.Tokens, phrase.PrefixLast, scope));
                return new RefLeaf(atoms.Count - 1);
            default:
                throw new InvalidOperationException($"未知 AST 节点 {node?.GetType().Name}");
        }
    }

    private static bool RefIsSatisfied(RefNode node, bool[] present) => node switch
    {
        RefLeaf leaf => present[leaf.AtomIndex],
        RefOr or => or.Children.Any(child => RefIsSatisfied(child, present)),
        RefAnd and => and.Children.All(child => RefIsSatisfied(child, present)),
        _ => false,
    };

    private static void RefMarkContributing(
        RefNode node, bool enabled, bool[] present, bool[] contributing)
    {
        switch (node)
        {
            case RefLeaf leaf:
                if (enabled && present[leaf.AtomIndex]) contributing[leaf.AtomIndex] = true;
                return;
            case RefOr or:
                foreach (var child in or.Children)
                    RefMarkContributing(child, enabled, present, contributing);
                return;
            case RefAnd and:
                var enabled2 = enabled && and.Children.All(child => RefIsSatisfied(child, present));
                foreach (var child in and.Children)
                    RefMarkContributing(child, enabled2, present, contributing);
                return;
        }
    }

    private static IDocIter RefBuildNode(FtsNode node, FieldId[] scope, SegmentReaders seg) =>
        node switch
        {
            FtsScope scopeNode => RefBuildNode(
                scopeNode.Child, Intersect(scope, scopeNode.Columns), seg),
            FtsAnd and => new AndIter(
                and.Children.Select(child => RefBuildNode(child, scope, seg)).ToList()),
            FtsOr or => new OrIter(
                or.Children.Select(child => RefBuildNode(child, scope, seg)).ToList()),
            FtsTerm term => RefBuildAtomIter(
                seg, new RefAtom(new[] { term.Token }, term.Prefix, scope)),
            FtsPhrase phrase => RefBuildAtomIter(
                seg, new RefAtom(phrase.Tokens, phrase.PrefixLast, scope)),
            _ => throw new InvalidOperationException($"未知 AST 节点 {node?.GetType().Name}"),
        };

    private static IDocIter RefBuildAtomIter(SegmentReaders seg, RefAtom atom)
    {
        if (atom.Fields.Length == 0) return new OrIter(Array.Empty<IDocIter>());
        var iters = new List<IDocIter>(atom.Fields.Length);
        foreach (var field in atom.Fields) iters.Add(RefBuildFieldIter(seg, field, atom));
        return iters.Count == 1 ? iters[0] : new OrIter(iters);
    }

    private static IDocIter RefBuildFieldIter(SegmentReaders seg, FieldId field, RefAtom atom)
    {
        if (atom.Tokens.Count == 1)
        {
            return atom.PrefixLast
                ? new PrefixIter(seg.Dict, seg.Postings, field, atom.Tokens[0], MaxPrefixExpansions)
                : new TermIter(seg.Dict, seg.Postings, field, atom.Tokens[0]);
        }

        var children = new List<IDocIter>(atom.Tokens.Count);
        for (var i = 0; i < atom.Tokens.Count; i++)
        {
            children.Add(i == atom.Tokens.Count - 1 && atom.PrefixLast
                ? new PrefixIter(seg.Dict, seg.Postings, field, atom.Tokens[i], MaxPrefixExpansions)
                : new TermIter(seg.Dict, seg.Postings, field, atom.Tokens[i]));
        }
        return new PhraseIter(children, positioned: true);
    }

    private static FieldId[] Intersect(FieldId[] scope, IReadOnlyList<string> columns)
    {
        var allowed = new HashSet<FieldId>();
        foreach (var column in columns)
            if (ColumnFields.TryGetValue(column, out var field)) allowed.Add(field);

        var result = new List<FieldId>(scope.Length);
        foreach (var field in scope)
            if (allowed.Contains(field)) result.Add(field);
        return result.ToArray();
    }

    private static int RefCountDocs(SegmentReaders seg, RefAtom atom)
    {
        using var iter = RefBuildAtomIter(seg, atom);
        if (!iter.Advance(0)) return 0;
        var count = 0;
        do
        {
            if (seg.IsLive(iter.Current)) count++;
        }
        while (iter.Next());
        return count;
    }

    private static double RefScoreDoc(
        SegmentReaders seg, List<RefAtom> atoms, int[] dfs, RefNode tree, int docId,
        double avgRowLen, uint n)
    {
        var rowLen = 0;
        for (var i = 0; i < 12; i++) rowLen += seg.Docs.DocLen(docId, (FieldId)(i + 1));

        var hits = new EraPhraseHit?[atoms.Count];
        var present = new bool[atoms.Count];
        for (var i = 0; i < atoms.Count; i++)
        {
            if (dfs[i] == 0) continue;
            var hit = new EraPhraseHit { Df = dfs[i] };
            foreach (var field in atoms[i].Fields)
            {
                var tf = RefTfInField(seg, field, atoms[i], docId);
                if (tf > 0) hit.Hits.Add(new EraHit { Field = field, Tf = tf });
            }
            if (hit.Hits.Count == 0) continue;
            hits[i] = hit;
            present[i] = true;
        }

        var contributing = new bool[atoms.Count];
        RefMarkContributing(tree, enabled: true, present, contributing);
        var phrases = new List<EraPhraseHit>(atoms.Count);
        for (var i = 0; i < atoms.Count; i++)
            if (contributing[i] && hits[i] is { } hit) phrases.Add(hit);
        return EraBm25.Score(phrases, rowLen, avgRowLen, n);
    }

    private static int RefTfInField(
        SegmentReaders seg, FieldId field, RefAtom atom, int docId)
    {
        if (atom.Tokens.Count == 1)
        {
            if (!atom.PrefixLast)
            {
                if (!seg.Dict.TryFind(field, atom.Tokens[0], out var info)) return 0;
                var cursor = seg.Postings.Open(info.PostOffset, info.Df);
                return cursor.Advance(docId) && cursor.CurrentDoc == docId ? cursor.CurrentTf : 0;
            }

            var sum = 0;
            foreach (var info in seg.Dict.ScanPrefix(field, atom.Tokens[0], MaxPrefixExpansions))
            {
                var cursor = seg.Postings.Open(info.PostOffset, info.Df);
                if (cursor.Advance(docId) && cursor.CurrentDoc == docId) sum += cursor.CurrentTf;
            }
            return sum;
        }

        var positions = new int[atom.Tokens.Count][];
        for (var i = 0; i < atom.Tokens.Count; i++)
        {
            positions[i] = i == atom.Tokens.Count - 1 && atom.PrefixLast
                ? RefPrefixPositions(seg, field, atom.Tokens[i], docId)
                : RefTermPositions(seg, field, atom.Tokens[i], docId);
            if (positions[i].Length == 0) return 0;
        }

        var count = 0;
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
            if (matched) count++;
        }
        return count;
    }

    private static int[] RefTermPositions(
        SegmentReaders seg, FieldId field, string term, int docId)
    {
        if (!seg.Dict.TryFind(field, term, out var info)) return Array.Empty<int>();
        var cursor = seg.Postings.Open(info.PostOffset, info.Df);
        return cursor.Advance(docId) && cursor.CurrentDoc == docId
            ? cursor.CurrentPositions.ToArray()
            : Array.Empty<int>();
    }

    private static int[] RefPrefixPositions(
        SegmentReaders seg, FieldId field, string prefix, int docId)
    {
        var positions = new List<int>();
        foreach (var info in seg.Dict.ScanPrefix(field, prefix, MaxPrefixExpansions))
        {
            var cursor = seg.Postings.Open(info.PostOffset, info.Df);
            if (cursor.Advance(docId) && cursor.CurrentDoc == docId)
                positions.AddRange(cursor.CurrentPositions.ToArray());
        }
        positions.Sort();
        return positions.ToArray();
    }

    private static readonly Dictionary<string, FieldId> ColumnFields = new(StringComparer.Ordinal)
    {
        ["title_tok"] = FieldId.Title,
        ["artist_tok"] = FieldId.Artist,
        ["album_tok"] = FieldId.Album,
        ["lyrics_tok"] = FieldId.Lyrics,
        ["lyrics_tr_tok"] = FieldId.LyricsTranslation,
        ["lyrics_rom_tok"] = FieldId.LyricsRomanization,
        ["pinyin_meta_tok"] = FieldId.PinyinMeta,
        ["pinyin_lyrics_tok"] = FieldId.PinyinLyrics,
        ["reading_meta_tok"] = FieldId.ReadingMeta,
        ["filename_tok"] = FieldId.Filename,
        ["initials_meta_tok"] = FieldId.InitialsMeta,
        ["initials_lyrics_tok"] = FieldId.InitialsLyrics,
    };
}
