// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using Archoera.Indexer.EraStore;
using Archoera.Indexer.EraStore.Iterators;

namespace Archoera.Indexer.Tests;

/// <summary>
/// EraStore bitset 召回路径（<c>BuildAtomBits</c> / <c>OrPostings</c> / <c>EvalBits</c> /
/// <c>PopCountBits</c> / top-k 堆）与旧迭代器树的语义等价回归。
///
/// <para>参考实现是本文件里逐行保留的旧 <c>EraQueryPlan</c>（迭代器召回 + 每候选二分词典 /
/// 位置校验 + <see cref="EraBm25.Score"/>），唯一有意的差异是：df 与结果都跳过墓碑死行——
/// 这正是新路径要落实的契约（旧实现在有墓碑后会多算 df）。对拍覆盖：单词 / 前缀（含
/// <c>MaxPrefixExpansions</c> 截断）/ 短语 / 多字段 / 列作用域与嵌套 / AND-OR 嵌套 /
/// 死行 / 单段与多段 / top-k 截断与 <c>MaxTopK</c> 溢出保护。</para>
///
/// <para><b>df 缓存失效</b>：缓存挂在 <see cref="StoreReader"/> 实例上（键 = 完整表达式），
/// 而 <c>SearchSession</c> 在 CURRENT / 提交世代变化时重开 reader；因此增量写入后新 reader
/// 不会读到期 df。本文件 <c>CheckDeadDocs</c> 先在旧 reader 上查询（写入缓存），再跨世代
/// 重开并断言结果等于「只含活行的重建索引」。</para>
/// </summary>
internal static partial class EraStoreBitsetEquivalenceTests
{
    /// <summary>与 <c>EraQueryPlan.MaxPrefixExpansions</c> 同步的契约值。</summary>
    private const int MaxPrefixExpansions = 10_000;

    /// <summary>与 <c>EraQueryPlan.MaxTopK</c> 同步的契约值（超过即退化为不截断）。</summary>
    private const int MaxTopK = 16_384;

    private const int SegmentDocs = 6;

    private static readonly (string Name, string Expr)[] Expressions =
    {
        ("word", "\"alpha\""),
        ("word - multi field", "\"beta\""),
        ("word - repeated tf", "\"echo\""),
        ("prefix", "\"moon\"*"),
        ("exact term", "\"moonstone\""),
        ("exact and prefix union", "\"moon\"* OR \"alpha\""),
        ("phrase", "\"night sky\""),
        ("three-term phrase", "\"rain falls down\""),
        ("repeated-term phrase", "\"echo echo\""),
        ("last-term prefix phrase", "\"night s\"*"),
        ("column scope", "{title_tok} : \"alpha\""),
        ("column scope - multi column", "{title_tok artist_tok} : \"alpha\""),
        ("nested scope intersection", "{title_tok artist_tok} : {title_tok} : \"alpha\""),
        ("scope precedence", "{title_tok} : \"alpha\" AND \"beta\""),
        ("parenthesised scope", "{title_tok} : (\"alpha\" AND \"beta\")"),
        ("AND-OR nesting", "(\"alpha\" AND \"beta\") OR \"gamma\""),
        ("OR-AND nesting", "\"alpha\" AND (\"beta\" OR \"gamma\")"),
        ("unsatisfied AND", "\"alpha\" AND \"nosuchterm\""),
        ("empty hit", "\"nosuchterm\""),
        ("unknown column", "{nope_tok} : \"alpha\""),
        ("multi-column phrase", "{title_tok artist_tok} : \"night sky\""),
        ("scoped prefix", "{title_tok} : \"moon\"*"),
        ("multi-branch OR", "\"alpha\" OR \"beta\" OR \"gamma\" OR \"moon\"*"),
    };

    public static void Run()
    {
        var dir = NewDir();
        try
        {
            RunCore(dir);
        }
        finally
        {
            Cleanup(dir);
        }
    }

    private static void RunCore(string dir)
    {
        var docs = Corpus();
        var singleDir = Path.Combine(dir, "single");
        var multiDir = Path.Combine(dir, "multi");
        Directory.CreateDirectory(singleDir);
        Directory.CreateDirectory(multiDir);
        var singlePath = Path.Combine(singleDir, "search-1.eraindex");
        var multiPath = Path.Combine(multiDir, "search-1.eraindex");
        var singleBuild = IndexBuilder.Build(singlePath, docs, Options(docs.Count + 1));
        var multiBuild = IndexBuilder.Build(multiPath, docs, Options(SegmentDocs));

        Program.Check("Bitset corpus: the single build has 1 segment and the multi build has 4",
            singleBuild.SegmentCount == 1 && multiBuild.SegmentCount == 4,
            $"{singleBuild.SegmentCount}/{multiBuild.SegmentCount}");

        using var single = new StoreReader(singlePath);
        using var multi = new StoreReader(multiPath);
        Program.Check("Bitset corpus: both builds report the same TotalDocs",
            single.TotalDocs == (uint)docs.Count && multi.TotalDocs == single.TotalDocs,
            $"{single.TotalDocs}/{multi.TotalDocs}");

        CompareMatrix("单段", single);
        CompareMatrix("多段", multi);
        CheckExplicitSemantics(single, docs);
        CheckManualScores(single, docs);
        CheckTieBreak(dir);
        CheckMaxTopKGuard(dir);
        CheckDeadDocs(dir);
        CheckPhraseDowngrade(dir);
        CheckPrefixTruncation(dir);
    }
}
