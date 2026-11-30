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
        ("单词", "\"alpha\""),
        ("单词-多字段", "\"beta\""),
        ("单词-重复词频", "\"echo\""),
        ("前缀", "\"moon\"*"),
        ("精确词", "\"moonstone\""),
        ("精确与前缀并集", "\"moon\"* OR \"alpha\""),
        ("短语", "\"night sky\""),
        ("三词短语", "\"rain falls down\""),
        ("重复词短语", "\"echo echo\""),
        ("末词前缀短语", "\"night s\"*"),
        ("列作用域", "{title_tok} : \"alpha\""),
        ("列作用域-多列", "{title_tok artist_tok} : \"alpha\""),
        ("嵌套作用域交集", "{title_tok artist_tok} : {title_tok} : \"alpha\""),
        ("作用域优先级", "{title_tok} : \"alpha\" AND \"beta\""),
        ("括号作用域", "{title_tok} : (\"alpha\" AND \"beta\")"),
        ("AND-OR 嵌套", "(\"alpha\" AND \"beta\") OR \"gamma\""),
        ("OR-AND 嵌套", "\"alpha\" AND (\"beta\" OR \"gamma\")"),
        ("未满足 AND", "\"alpha\" AND \"nosuchterm\""),
        ("空命中", "\"nosuchterm\""),
        ("未知列", "{nope_tok} : \"alpha\""),
        ("多列短语", "{title_tok artist_tok} : \"night sky\""),
        ("作用域内前缀", "{title_tok} : \"moon\"*"),
        ("多分支 OR", "\"alpha\" OR \"beta\" OR \"gamma\" OR \"moon\"*"),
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

        Program.Check("Bitset 语料: 单段 1 段 / 多段 4 段",
            singleBuild.SegmentCount == 1 && multiBuild.SegmentCount == 4,
            $"{singleBuild.SegmentCount}/{multiBuild.SegmentCount}");

        using var single = new StoreReader(singlePath);
        using var multi = new StoreReader(multiPath);
        Program.Check("Bitset 语料: 两个构建 TotalDocs 一致",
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
