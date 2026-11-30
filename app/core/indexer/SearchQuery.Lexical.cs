// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Text;

namespace Archoera.Indexer;

internal static partial class SearchQuery
{
    /// <summary>仅编译词法支（不含拼音 / 首字母），供字段亲和度探测等诊断用途。</summary>
    public static string? CompileLexical(QueryTokens tokens, bool includePrefix = true)
        => LexicalBranch(tokens.Lexical, includePrefix);

    /// <summary>跨语言候选分支（T1）：候选逐字加引号后 OR；无候选返回 <c>null</c>。</summary>
    public static string? CompileCrossLingual(QueryTokens tokens, bool metadata)
    {
        var branch = CrossLingualBranch(tokens);
        if (branch is null) return null;
        return metadata ? $"{{{MetadataColumns}}} : {branch}" : branch;
    }

    /// <summary>
    /// 跨语言候选分支。查询只含一个汉字时，丢掉「汉字 → 英文释义」方向的候选：
    /// 单字释义极度发散，会把这个查询放大到近乎整库；「拉丁词 → 候选汉字」方向不受影响。
    /// </summary>
    private static string? CrossLingualBranch(QueryTokens tokens)
    {
        var clean = Clean(tokens.CrossLingual);
        if (clean.Count == 0) return null;
        if (tokens.CjkCharCount > 0 && tokens.CjkCharCount < MinCrossLingualCjkLength)
        {
            clean = clean.Where(IsCjkText).ToList();
            if (clean.Count == 0) return null;
        }
        return clean.Count == 1
            ? Quote(clean[0])
            : "(" + string.Join(" OR ", clean.Select(Quote)) + ")";
    }

    /* ------------------------------------------------------------------ */
    /* 分支                                                                */
    /* ------------------------------------------------------------------ */

    /// <summary>
    /// 字面支的一个块（<see cref="LexicalBranch"/> 与 <see cref="ShapeOf"/> 共用）：
    /// 连续 bigram 段是一个**短语块**（≥2 词时按位置连续引用），独立词元是一个词块；
    /// 末词 / 单字可被改写成前缀词块。
    /// </summary>
    private readonly record struct LexicalChunk(
        IReadOnlyList<string> Terms, bool IsPhrase, bool IsPrefix);

    /// <summary>
    /// 字面支的块划分（**唯一规则**）：连续 CJK bigram 合并为短语块；末词 ≥3 字符可加前缀；
    /// 独立单字 CJK 改前缀（索引里已无中间字 unigram，analyzer v13）。
    ///
    /// <para><paramref name="includePrefix"/> 为 <c>false</c> 时（Q5：
    /// <c>minimal@1</c> 只声明 exact）不做**任何**前缀改写：末词保持精确词元，
    /// 独立单字也不再写成 <c>字*</c>。</para>
    /// </summary>
    private static List<LexicalChunk> LexicalChunks(List<string> clean, bool includePrefix = true)
    {
        var chunks = new List<LexicalChunk>();
        if (clean.Count == 0) return chunks;

        var i = 0;
        while (i < clean.Count)
        {
            if (IsCjkBigram(clean[i]))
            {
                var j = i;
                while (j < clean.Count && IsCjkBigram(clean[j])) j++;
                var run = clean.GetRange(i, j - i);
                // 连续 ≥2 个 bigram → 引号短语；单个 bigram → 单个词元。
                chunks.Add(new LexicalChunk(run, run.Count >= 2, false));
                i = j;
            }
            else
            {
                chunks.Add(new LexicalChunk(new[] { clean[i] }, false, false));
                i++;
            }
        }

        var last = clean[^1];
        if (includePrefix && IsPrefixable(last) && last.Length >= MinPrefixTokenLength
            && !chunks[^1].IsPhrase)
        {
            chunks[^1] = chunks[^1] with { IsPrefix = true };
        }

        // 索引里已无「中间字」的 unigram（analyzer v13），单字必须改走前缀 `字*`，
        // 才能命中以该字开头的 bigram。只改独立成块的单字，短语块保持原样。
        // Q5：exact-only 方案（minimal@1）不做该改写——它只允许「索引里真实存在的词元」。
        if (!includePrefix) return chunks;
        for (var k = 0; k < chunks.Count; k++)
        {
            if (chunks[k].IsPhrase || chunks[k].Terms.Count != 1) continue;
            if (!IsSingleCjkChar(chunks[k].Terms[0])) continue;
            chunks[k] = chunks[k] with { IsPrefix = true };
        }
        return chunks;
    }

    private static string? LexicalBranch(IReadOnlyList<string> terms, bool includePrefix = true)
    {
        var chunks = LexicalChunks(Clean(terms), includePrefix);
        if (chunks.Count == 0) return null;

        var parts = new List<string>(chunks.Count);
        foreach (var chunk in chunks)
        {
            if (chunk.IsPhrase) parts.Add(Quote(string.Join(' ', chunk.Terms)));
            else if (chunk.IsPrefix) parts.Add(PrefixTerm(chunk.Terms[0]));
            else parts.Add(Quote(chunk.Terms[0]));
        }
        return string.Join(" AND ", parts);
    }

    /// <summary>词元是否为单个索引脚本字符（这类词元在索引里不一定有独立 unigram，须走前缀）。</summary>
    private static bool IsSingleCjkChar(string token)
    {
        var runes = token.EnumerateRunes().ToArray();
        return runes.Length == 1 && runes[0].Value <= char.MaxValue
            && IsIndexedScript((char)runes[0].Value);
    }

    /// <summary>末词编译为 <c>("tok" OR "tok"*)</c>，或纯前缀 <c>"tok"*</c>。</summary>
    /// <remarks>
    /// 超长词条规范化后是**精确**哈希词条：哈希没有词法前缀语义，不加 <c>*</c>
    /// （对哈希做前缀扫描无害但纯属浪费，见 <see cref="IsPrefixable"/>）。
    /// </remarks>
    private static string PrefixTerm(string token)
    {
        if (EraStore.TermCodec.NeedsCanonicalization(token)) return Quote(token);
        return PairExactWithPrefix
            ? "(" + Quote(token) + " OR " + Quote(token) + "*)"
            : Quote(token) + "*";
    }

    /// <summary>整串是否只由索引脚本（汉字 / 假名 / 谚文）构成（跨语言候选归属判定用）。</summary>
    private static bool IsCjkText(string text)
    {
        if (string.IsNullOrEmpty(text)) return false;
        foreach (var rune in text.EnumerateRunes())
        {
            if (rune.Value > char.MaxValue || !IsIndexedScript((char)rune.Value)) return false;
        }
        return true;
    }

    /// <summary>恰为两个子串脚本字符的词元（索引 / 查询侧 bigram 形态）。</summary>
    private static bool IsCjkBigram(string token)
    {
        var runes = token.EnumerateRunes().ToArray();
        return runes.Length == 2
            && runes.All(r => r.Value <= char.MaxValue && IsIndexedScript((char)r.Value));
    }

    /// <summary>
    /// 拉丁 / 数字词元可加前缀：不含子串脚本字符，且未超长（超长词条规范化后是精确的哈希
    /// 词条，前缀没有意义，见 <see cref="EraStore.TermCodec"/>）。
    /// </summary>
    private static bool IsPrefixable(string token)
        => !EraStore.TermCodec.NeedsCanonicalization(token)
            && !token.EnumerateRunes().Any(r => r.Value <= char.MaxValue && IsIndexedScript((char)r.Value));
}
