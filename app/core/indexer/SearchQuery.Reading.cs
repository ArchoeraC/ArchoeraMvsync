// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

internal static partial class SearchQuery
{
    /// <summary>日文读音兜底支：拉丁 / 数字词元的字母 bigram 短语 AND 到读音列；无词元返回 <c>null</c>。</summary>
    public static string? CompileReading(QueryTokens tokens, bool metadata)
    {
        var parts = new List<string>();
        foreach (var token in tokens.Lexical)
        {
            // 罗马字规范形（T1-1）：Hepburn / Kunrei 折叠后与索引侧同构；
            // 「ん + 元音」额外给放宽变体，两候选 OR（原始形态始终保留）。
            var sequences = ReadingSequences(token);
            if (sequences.Count == 0) continue;

            // 单个引号短语 = 相邻 bigram 序列（FTS5 短语语义），等价于对该词元做子串检索。
            var phrases = sequences.Select(s => Quote(string.Join(' ', s))).ToList();
            parts.Add(phrases.Count == 1 ? phrases[0] : $"({string.Join(" OR ", phrases)})");
        }
        if (parts.Count == 0) return null;
        var body = string.Join(" AND ", parts);
        return metadata
            ? $"{{{MetadataColumns}}} : ({body})"
            : $"{{{ReadingColumns}}} : ({body})";
    }

    /// <summary>
    /// 查询中可走读音趟的词元的 <b>规范形 bigram 序列</b>（每个拼写变体一条）；
    /// 供 <see cref="ReadingRanker"/> 判定「前缀 / 包含」档位（T1-4）。
    /// </summary>
    public static List<string[]> ReadingSequences(QueryTokens tokens)
    {
        var output = new List<string[]>();
        foreach (var token in tokens.Lexical) AddReadingSequences(token, output);
        return output;
    }

    private static List<string[]> ReadingSequences(string token)
    {
        var output = new List<string[]>();
        AddReadingSequences(token, output);
        return output;
    }

    private static void AddReadingSequences(string token, List<string[]> output)
    {
        var lower = token.ToLowerInvariant();
        if (lower.Length < 2 || HasIndexedScript(lower)) return;

        foreach (var variant in RomajiCanonical.Variants(lower))
        {
            if (variant.Length < 2) continue;
            var bigrams = new List<string>(variant.Length - 1);
            for (var i = 0; i + 1 < variant.Length; i++) bigrams.Add(variant.Substring(i, 2));
            if (bigrams.Count > 0) output.Add(bigrams.ToArray());
        }
    }
}
