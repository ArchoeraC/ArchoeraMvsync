// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

internal static partial class SearchQuery
{
    /* ------------------------------------------------------------------ */
    /* 丢词降级                                                            */
    /* ------------------------------------------------------------------ */

    /// <summary>
    /// 丢掉第 <paramref name="dropIndex"/> 个词后的 MATCH 表达式；不适用时返回 <c>null</c>。
    ///
    /// 只重新编译「词法支 + 读音支」，不含跨语言 / 容错：本趟的语义是
    /// 「字面少匹配一个词」，不是放宽匹配维度。
    /// </summary>
    public static string? CompileDropTokens(
        QueryTokens tokens, string query, bool metadata, int dropIndex,
        bool lyricsInitials = true, bool includePrefix = true)
    {
        if (!AllowDropTokens) return null;
        var words = SplitQueryWords(query);
        if (words.Count < 2 || dropIndex < 0 || dropIndex >= words.Count) return null;

        var keptWords = new List<string>(words.Count - 1);
        for (var i = 0; i < words.Count; i++)
        {
            if (i != dropIndex) keptWords.Add(words[i]);
        }
        if (keptWords.Count == 0) return null;

        var keptTokens = Analyzer.AnalyzeQuery(string.Join(' ', keptWords));
        if (keptTokens.Lexical.Count == 0) return null;

        var expression = CompileMatch(
            keptTokens, metadata, includeCrossLingual: false, lyricsInitials, includePrefix);
        if (expression is null) return null;
        var original = CompileMatch(
            tokens, metadata, includeCrossLingual: false, lyricsInitials, includePrefix);
        return string.Equals(expression, original, StringComparison.Ordinal) ? null : expression;
    }

    /// <summary>
    /// 丢词降级的候选丢法，按优先级排序。
    ///
    /// 中文音乐检索的主流写法是「歌手 + 歌名」，歌名在尾部且最该保留，
    /// 因此含 CJK 的查询先丢首位词；纯拉丁查询仍按尾部优先。
    /// </summary>
    public static List<int> DropTokenCandidates(QueryTokens tokens, string query)
    {
        var words = SplitQueryWords(query);
        if (words.Count < 2) return new List<int>();
        var indices = new List<int>(words.Count);
        if (tokens.HasCjk)
        {
            for (var i = 0; i < words.Count; i++) indices.Add(i);
        }
        else
        {
            for (var i = words.Count - 1; i >= 0; i--) indices.Add(i);
        }
        return indices;
    }

    /// <summary>
    /// 按「词在 title / artist 列的命中分布」重排丢词候选：
    /// 越像歌名的词越晚丢，越像歌手的词越早丢；信息不足时保持原顺序。
    /// </summary>
    public static List<int> OrderDropsByFieldAffinity(
        List<int> candidates, IReadOnlyList<int> titleCounts, IReadOnlyList<int> artistCounts)
    {
        if (candidates.Count <= 1) return candidates;
        var positions = new Dictionary<int, int>(candidates.Count);
        for (var i = 0; i < candidates.Count; i++) positions[candidates[i]] = i;

        var ordered = new List<int>(candidates);
        ordered.Sort((a, b) =>
        {
            var cmp = Affinity(a, titleCounts, artistCounts)
                .CompareTo(Affinity(b, titleCounts, artistCounts));
            return cmp != 0 ? cmp : positions[a].CompareTo(positions[b]);
        });
        return ordered;
    }

    private static int Affinity(int index, IReadOnlyList<int> titleCounts, IReadOnlyList<int> artistCounts)
        => index < 0 || index >= titleCounts.Count || index >= artistCounts.Count
            ? 0
            : titleCounts[index] - artistCounts[index];

    private static List<string> SplitQueryWords(string? query)
    {
        var words = new List<string>();
        if (string.IsNullOrWhiteSpace(query)) return words;
        foreach (var part in query.Trim().Split(
                     (char[]?)null, StringSplitOptions.RemoveEmptyEntries))
        {
            words.Add(part);
        }
        return words;
    }
}
