// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Text.Json;

namespace Archoera.Indexer;

/// <summary>单次查询请求（FFI JSON 反序列化后的强类型视图）。</summary>
internal sealed class SearchRequest
{
    public string Query { get; init; } = "";

    /// <summary>只搜元数据（标题 / 歌手 / 专辑 / 文件名），不触歌词 / 译文 / 音译。</summary>
    public bool Metadata { get; init; }

    /// <summary>
    /// 只搜歌词字段族（原文 / 译文 / 音译 / 歌词拼音 / 歌词首字母），不触元数据。
    /// 与 <see cref="Metadata"/> 互斥；同时为真时按元数据语义（调用方保证不出现）。
    /// </summary>
    public bool Lyrics { get; init; }

    /// <summary>请求的方案 id（null / 空 = 默认方案；未知值回退默认并保留在响应里）。</summary>
    public string? Scheme { get; init; }

    public int Limit { get; init; } = 200;

    public int Offset { get; init; }

    /// <summary>启用模糊趟（拉丁编辑距离 + 中文删除 / 换位）；兜底趟不受此开关影响。</summary>
    public bool Fuzzy { get; init; }

    /// <summary>命中数达到该值即停止继续兜底（默认 1：主趟有命中就不再兜底）。</summary>
    public int MinExact { get; init; } = 1;

    /// <summary>
    /// 返回 <c>explain</c>（前 50 条命中的归因）与 <c>trace</c>（执行轨迹）。
    /// 默认关闭：字段归因要对每个命中逐列探测，属诊断开销。
    /// </summary>
    public bool Explain { get; init; }

    /// <summary>
    /// 返回前 300 条命中的歌词片段（T2.8）。查询期只读打开源曲库取原文，不写回索引。
    /// </summary>
    public bool Snippet { get; init; }

    /// <summary>
    /// 返回前 300 条命中的高亮区间（T2.7）。字面 / 读音 / 首字母均由本层计算；
    /// 歌词高亮只在 <see cref="Snippet"/> 为真时读取原文。
    /// </summary>
    public bool Highlight { get; init; }

    /// <summary>
    /// 上一次响应的 <c>next</c>（不透明 base64url 游标，T2.10）。
    /// 已在校验期解码；<c>null</c> 表示第一页。
    /// </summary>
    public SearchCursor? Cursor { get; init; }

    /// <summary>游标原串（仅进缓存键，保证每页独立缓存）。</summary>
    public string? CursorRaw { get; init; }

    /// <summary><c>total</c> 计数模式（默认 <see cref="SearchTotalMode.None"/>）。</summary>
    public SearchTotalMode TotalMode { get; init; }

    /// <summary>
    /// 候选集上限（**历史参数，已不再裁剪候选**）。
    ///
    /// 保留字段仅为请求 JSON 兼容；EraStore 查询路径已忽略它——
    /// 原 FTS 实现会让 bm25 静默返回 0、排序整体失效（见设计文档 §4.5）。
    /// </summary>
    public int CandidateCap { get; init; } = DefaultCandidateCap;

    /// <summary>历史候选集上限（请求兼容字段的默认值；查询路径已不再裁剪候选）。</summary>
    public const int DefaultCandidateCap = 5000;

    /// <summary>
    /// 是否使用结果 LRU 缓存。生产默认开；benchmark / 回放需要测真实执行时间时置 false，
    /// 否则重复同一查询会命中缓存（微秒级），测到的不是查询路径。
    /// </summary>
    public bool Cache { get; init; } = true;

    public static SearchRequest Parse(string json)
    {
        using var doc = JsonDocument.Parse(json);
        var root = doc.RootElement;
        if (root.ValueKind != JsonValueKind.Object)
            throw new InvalidOperationException("request_json must be a JSON object");

        var query = root.TryGetProperty("query", out var q) && q.ValueKind == JsonValueKind.String
            ? q.GetString() ?? ""
            : "";
        var scope = root.TryGetProperty("scope", out var scopeElement)
            && scopeElement.ValueKind == JsonValueKind.String
            ? scopeElement.GetString()
            : null;
        var metadata = string.Equals(scope, "metadata", StringComparison.OrdinalIgnoreCase);
        var lyrics = string.Equals(scope, "lyrics", StringComparison.OrdinalIgnoreCase);
        return new SearchRequest
        {
            Query = query,
            Metadata = metadata,
            Lyrics = lyrics && !metadata,
            Scheme = root.TryGetProperty("scheme", out var schemeElement)
                && schemeElement.ValueKind == JsonValueKind.String
                ? schemeElement.GetString()
                : null,
            Limit = ReadInt(root, "limit", 200),
            Offset = ReadInt(root, "offset", 0),
            Fuzzy = ReadBool(root, "fuzzy", false),
            MinExact = ReadInt(root, "minExact", 1),
            CandidateCap = ReadInt(root, "candidateCap", DefaultCandidateCap),
            Explain = ReadBool(root, "explain", false),
            Snippet = ReadBool(root, "snippet", false),
            Highlight = ReadBool(root, "highlight", false),
        };
    }

    private static int ReadInt(JsonElement root, string name, int fallback)
        => root.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.Number
            && value.TryGetInt32(out var parsed)
            ? parsed
            : fallback;

    private static bool ReadBool(JsonElement root, string name, bool fallback)
        => root.TryGetProperty(name, out var value) && value.ValueKind is JsonValueKind.True or JsonValueKind.False
            ? value.GetBoolean()
            : fallback;
}

/// <summary>
/// 单条命中（bm25 分数越小越相关）。
///
/// <paramref name="Pass"/> 是**命中原由归因**（精度审计 §6.3 / M-7）：产生当前证据的步骤名。
/// S2 起合并规则改为「同 track 取最高 kind 的证据」（见 <see cref="SearchRanker.Merge"/>），
/// 低优先趟不再覆盖高优先趟，但会在 <c>explain.provenance</c>（T2.7）保留来源。
/// </summary>
internal readonly record struct SearchHit(string TrackId, double Score, string Pass);

/// <summary>命中趟次名（与 <see cref="PassCounts"/> 的字段一一对应，供 UI / 日志归因）。</summary>
internal static class SearchPassNames
{
    public const string Lexical = "lexical";
    public const string PinyinLoose = "pinyinLoose";
    public const string Reading = "reading";
    public const string CrossLingual = "crossLingual";
    public const string Fuzzy = "fuzzy";
    public const string CjkFuzzy = "cjkFuzzy";

    /// <summary>typo2（Damerau ≤2，仅 recall@1）。计数并入 <see cref="PassCounts.Fuzzy"/>。</summary>
    public const string Typo2 = "typo2";

    /// <summary>
    /// **丢词降级趟**：多词查询命中不足时，从末尾开始逐个丢弃 query 词后重新召回。
    ///
    /// 与 <see cref="Lexical"/> 同属「字面匹配」，只是少了约束——**方向最安全**的放宽
    /// （指标见 <c>docs/archive/local-search-indexer-references.md</c> §6.2）。
    /// </summary>
    public const string DropTokens = "dropTokens";
}

/// <summary>本次查询实际执行的兜底趟（0 / 1；用于诊断与回归计数）。</summary>
internal sealed class PassCounts
{
    public int DropTokens { get; set; }
    public int PinyinLoose { get; set; }
    public int Reading { get; set; }
    public int CrossLingual { get; set; }
    public int Fuzzy { get; set; }
    public int CjkFuzzy { get; set; }
}

/// <summary>查询结果（按桶序排序后的 top-k；S2 起合并规则见 <see cref="SearchRanker"/>）。</summary>
internal sealed class SearchResult
{
    public List<SearchHit> Items { get; } = new();
    public PassCounts Passes { get; } = new();

    /// <summary>实际生效的方案 id（能力协商 / 降级后的结果）。</summary>
    public string SchemeId { get; set; } = SearchPolicy.SchemeId;

    /// <summary>缺失能力（非空表示发生了降级；S2 由 v7 保守能力集推导，S3 接 Manifest）。</summary>
    public IReadOnlyList<string> MissingCaps { get; set; } = Array.Empty<string>();

    /// <summary>命中归因（仅 <c>explain=true</c>；键为 trackId，最多前 50 条）。</summary>
    public IReadOnlyDictionary<string, SearchExplanation> Explanations { get; set; }
        = new Dictionary<string, SearchExplanation>(StringComparer.Ordinal);

    /// <summary>歌词片段（仅 <c>snippet=true</c>；键为 trackId，最多前 300 条）。</summary>
    public IReadOnlyDictionary<string, LyricSnippet> Snippets { get; set; }
        = new Dictionary<string, LyricSnippet>(StringComparer.Ordinal);

    /// <summary>高亮区间（仅 <c>highlight=true</c>；键为 trackId，最多前 300 条）。</summary>
    public IReadOnlyDictionary<string, TrackHighlight> Highlights { get; set; }
        = new Dictionary<string, TrackHighlight>(StringComparer.Ordinal);

    /// <summary>
    /// 命中总数（T2.10）：<c>total=none</c> 时恒 -1；<c>capped</c> 最多
    /// <see cref="SearchPaging.CappedTotal"/>；<c>exact</c> 为合并去重后的候选数。
    /// </summary>
    public long Total { get; set; } = -1;

    /// <summary><c>total=exact</c> 且完整计数成功（S2 无超时，故请求 exact 即 true）。</summary>
    public bool TotalExact { get; set; }

    /// <summary>游标失效（世代 / 方案失配或位置已不存在），UI 应清空列表重查第一页。</summary>
    public bool Restart { get; set; }

    /// <summary>下一页游标（不透明）；<c>null</c> 表示没有更多结果。</summary>
    public string? Next { get; set; }

    /// <summary>执行轨迹（仅 <c>explain=true</c>）。</summary>
    public SearchTrace? Trace { get; set; }

    /// <summary>
    /// 只保留源曲库里仍存在的曲目（T2.9）。不改变缓存内容，每次返回时派生新结果。
    /// 过滤后可能少于 <c>limit</c>：陈旧曲目不做回填（与「先过滤再取 top-k」的差异）。
    /// </summary>
    internal SearchResult WithoutTracks(IReadOnlySet<string> alive)
    {
        var items = Items.Where(hit => alive.Contains(hit.TrackId)).ToList();
        var explanations = Explanations
            .Where(pair => alive.Contains(pair.Key))
            .ToDictionary(pair => pair.Key, pair => pair.Value, StringComparer.Ordinal);
        var snippets = Snippets
            .Where(pair => alive.Contains(pair.Key))
            .ToDictionary(pair => pair.Key, pair => pair.Value, StringComparer.Ordinal);
        var highlights = Highlights
            .Where(pair => alive.Contains(pair.Key))
            .ToDictionary(pair => pair.Key, pair => pair.Value, StringComparer.Ordinal);
        var filtered = new SearchResult
        {
            SchemeId = SchemeId,
            MissingCaps = MissingCaps,
            Explanations = explanations,
            Snippets = snippets,
            Highlights = highlights,
            Trace = Trace,
            Total = Total,
            TotalExact = TotalExact,
            Restart = Restart,
            Next = Next,
        };
        filtered.Items.AddRange(items);
        filtered.Passes.DropTokens = Passes.DropTokens;
        filtered.Passes.PinyinLoose = Passes.PinyinLoose;
        filtered.Passes.Reading = Passes.Reading;
        filtered.Passes.CrossLingual = Passes.CrossLingual;
        filtered.Passes.Fuzzy = Passes.Fuzzy;
        filtered.Passes.CjkFuzzy = Passes.CjkFuzzy;
        return filtered;
    }
}
