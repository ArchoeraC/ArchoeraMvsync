// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using Archoera.Indexer.EraStore.Iterators;

namespace Archoera.Indexer.EraStore;

internal static partial class EraQueryPlan
{
    /* ------------------------------------------------------------------ */
    /* 表达式 → 迭代器                                                     */
    /* ------------------------------------------------------------------ */

    /// <summary>AST 展开后的评分单元：一个短语 + 生效列集合（嵌套作用域已取交集）。</summary>
    private sealed record Atom(IReadOnlyList<string> Tokens, bool PrefixLast, FieldId[] Fields);

    /// <summary>
    /// 评分用布尔树（叶子 = <see cref="Atom"/> 下标）。
    ///
    /// <para>FTS5 的 bm25 只累加**参与本次命中**的短语：若某个 AND 分支未被满足，
    /// 即使其中个别短语在该行有出现，也不计入分数（实测 <c>(a AND b) OR c</c> 的行只含
    /// <c>a</c>、<c>c</c> 时只算 <c>c</c>；多个 OR 分支同时命中则全部累加）。</para>
    /// </summary>
    private abstract record ScoreNode;

    private sealed record ScoreLeaf(int AtomIndex) : ScoreNode;

    private sealed record ScoreAnd(IReadOnlyList<ScoreNode> Children) : ScoreNode;

    private sealed record ScoreOr(IReadOnlyList<ScoreNode> Children) : ScoreNode;

    private static ScoreNode BuildScoreTree(FtsNode node, FieldId[] scope, List<Atom> atoms)
    {
        switch (node)
        {
            case FtsScope scopeNode:
                return BuildScoreTree(scopeNode.Child, Intersect(scope, scopeNode.Columns), atoms);
            case FtsAnd and:
                return new ScoreAnd(
                    and.Children.Select(child => BuildScoreTree(child, scope, atoms)).ToList());
            case FtsOr or:
                return new ScoreOr(
                    or.Children.Select(child => BuildScoreTree(child, scope, atoms)).ToList());
            case FtsTerm term:
                atoms.Add(new Atom(new[] { term.Token }, term.Prefix, scope));
                return new ScoreLeaf(atoms.Count - 1);
            case FtsPhrase phrase:
                atoms.Add(new Atom(phrase.Tokens, phrase.PrefixLast, scope));
                return new ScoreLeaf(atoms.Count - 1);
            default:
                throw new InvalidOperationException($"unknown AST node {node?.GetType().Name}");
        }
    }

    private static IDocIter BuildNode(FtsNode node, FieldId[] scope, SegmentReaders seg) => node switch
    {
        FtsScope scopeNode => BuildNode(
            scopeNode.Child, Intersect(scope, scopeNode.Columns), seg),
        FtsAnd and => new AndIter(
            and.Children.Select(child => BuildNode(child, scope, seg)).ToList()),
        FtsOr or => new OrIter(
            or.Children.Select(child => BuildNode(child, scope, seg)).ToList()),
        FtsTerm term => BuildAtomIter(seg, new Atom(new[] { term.Token }, term.Prefix, scope)),
        FtsPhrase phrase => BuildAtomIter(seg, new Atom(phrase.Tokens, phrase.PrefixLast, scope)),
        _ => throw new InvalidOperationException($"unknown AST node {node?.GetType().Name}"),
    };

    private static IDocIter BuildAtomIter(SegmentReaders seg, Atom atom)
    {
        if (atom.Fields.Length == 0) return new OrIter(Array.Empty<IDocIter>());
        var iters = new List<IDocIter>(atom.Fields.Length);
        foreach (var field in atom.Fields) iters.Add(BuildFieldIter(seg, field, atom));
        return iters.Count == 1 ? iters[0] : new OrIter(iters);
    }

    /// <summary>单字段迭代器：单词 = Term / Prefix；多词 = 位置短语（末词可前缀）。</summary>
    private static IDocIter BuildFieldIter(SegmentReaders seg, FieldId field, Atom atom)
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
        {
            if (ColumnFields.TryGetValue(column, out var field)) allowed.Add(field);
        }

        var result = new List<FieldId>(scope.Length);
        foreach (var field in scope)
        {
            if (allowed.Contains(field)) result.Add(field);
        }
        return result.ToArray();
    }
}
