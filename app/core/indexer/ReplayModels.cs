// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

internal static partial class Replay
{
    /// <summary>查询集中的一条有效查询（id 一旦进入基线不可复用）。</summary>
    private sealed record QueryCase(string Id, string Query, bool Metadata, int Limit);

    /// <summary>回放集里的一条查询（id 是基线结果字典的键）。</summary>
    private sealed record OutputQuery(
        string Id, string Query, string Scope, int Limit, string Source, int Weight, IReadOnlyList<string> Tags);

    /// <summary>日志聚合后的候选（<see cref="Weight"/> 为去重后的出现频次）。</summary>
    private sealed record SampleQuery(string Query, string Scope, int Weight, bool Derived = false);

    /// <summary>日志解析结果：候选集 + 被丢弃的行数（坏行 / 空串 / 纯空白 / 超长）。</summary>
    private sealed record SampleInput(List<SampleQuery> Candidates, int Dropped);

    /// <summary>派生用的一行元数据（不含歌词，避免把 50k 首歌词一次性读进内存）。</summary>
    private readonly record struct DerivedRow(
        string Id, string Title, string Artists, string Album, string Path);

    /// <summary>一份 §6.7.4 基线里的一条查询结果（只有 <c>ids</c> 参与比较）。</summary>
    private sealed record BaselineResult(string Id, string Query, IReadOnlyList<string> Ids);

    /// <summary>一份 §6.7.4 基线的只读视图；<see cref="Results"/> 保持文件里的顺序。</summary>
    private sealed record BaselineFile(string QueriesHash, IReadOnlyList<BaselineResult> Results);

    /// <summary>一条 id 的名次变化（1-based；0 = 不在该侧结果的 ids 里）。</summary>
    private sealed record RankChange(string Id, int OldRank, int NewRank);

    /// <summary>单条查询的 diff（§6.7.5 精简版：ids / 名次变化 / 空态 / overlap@10）。</summary>
    private sealed record QueryDiff(
        string Id,
        string Query,
        IReadOnlyList<string> OldTop,
        IReadOnlyList<string> NewTop,
        double Overlap,
        IReadOnlyList<RankChange> Changed,
        bool EmptyOld,
        bool EmptyNew);
}
