// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

internal static partial class SearchQuery
{
    /* ------------------------------------------------------------------ */
    /* 表达式形状（T2.5 kind 分类；单一来源）                              */
    /* ------------------------------------------------------------------ */

    /// <summary>
    /// 主字面步骤（<c>lexical@1</c>）的形状：**由词元与编译规则推出，不再解析表达式字符串**。
    ///
    /// <para>判定顺序（强语义优先）：</para>
    /// <list type="number">
    ///   <item><b>纯拼音输入</b>：查询不含汉字、每个词元都是 ASCII 小写、整串能完整切成音节
    ///         （<c>woaini</c> / <c>qing tian</c>）→ 1 音节 <c>PinyinExact</c>，
    ///         ≥2 音节 <c>PinyinPhrase</c>。字面支只是同一串的拉丁整词查找，几乎不命中，
    ///         真正的召回路径是拼音列。</item>
    ///   <item><b>首字母串</b>：单个 ASCII 小写词元、不是拼音、且辅音密度符合首字母
    ///         （元音 ≤1 个，如 <c>qt</c> / <c>wanzg</c>）→ <c>Initials</c>。
    ///         <c>hello</c> / <c>love</c> 这类词元元音多，保留字面档（<c>Prefix</c>）。</item>
    ///   <item><b>字面形状</b>：单个短语块 → <c>Phrase</c>；单个词块 → <c>Prefix</c>
    ///         （末词前缀 / 单字前缀改写）或 <c>Exact</c>；多个真实词块（含「歌手 + 歌名」）
    ///         是跨词元散落 AND → <c>Partial</c>。analyzer 追加的段首 / 段尾 unigram
    ///         兜底词元不算独立词（见 <see cref="IsBoundaryUnigram"/>）。</item>
    /// </list>
    ///
    /// <para><b>scope 不影响形状</b>：<c>metadata</c> / <c>lyrics</c> 只改列过滤
    /// （见 <see cref="CompileMatch"/> 的外层列集合），召回的「形状」仍是同一套词元规则，
    /// 因此本函数只吃 <see cref="QueryTokens"/>，保持纯函数。</para>
    /// </summary>
    public static QueryShape ShapeOf(QueryTokens tokens, bool includePrefix = true)
    {
        var clean = Clean(tokens.Lexical);

        // 1) 纯拼音输入（无汉字 + 全部可切分）。
        if (!tokens.HasCjk && clean.Count > 0 && TryPinyinInput(clean, out var syllables))
        {
            return new QueryShape(
                syllables <= 1 ? QueryShapeKind.PinyinExact : QueryShapeKind.PinyinPhrase,
                Terms: clean.Count);
        }

        // 2) 首字母串（单个、非拼音、辅音密度像首字母）。
        if (!tokens.HasCjk && clean.Count == 1 && IsInitialsShaped(clean[0]))
            return new QueryShape(QueryShapeKind.Initials, Terms: 1);

        // 3) 字面形状。
        var chunks = LexicalChunks(clean, includePrefix);
        if (chunks.Count == 0)
        {
            // 无字面词元（标点 / 纯空白）：退回拼音 / 首字母支的形状。
            var pinyin = Clean(tokens.Pinyin).Count;
            if (pinyin > 0)
            {
                return new QueryShape(pinyin <= 1
                    ? QueryShapeKind.PinyinExact
                    : QueryShapeKind.PinyinPhrase);
            }
            return new QueryShape(tokens.PinyinInitials is { Length: > 0 }
                ? QueryShapeKind.Initials
                : QueryShapeKind.Exact);
        }

        if (chunks.Count == 1)
        {
            var chunk = chunks[0];
            if (chunk.IsPhrase)
                return new QueryShape(QueryShapeKind.Phrase, chunk.Terms.Count, chunks.Count);
            return new QueryShape(
                chunk.IsPrefix ? QueryShapeKind.Prefix : QueryShapeKind.Exact,
                Terms: chunks.Count);
        }

        // analyzer 在每个 CJK 段后追加「首尾 unigram」兜底词元（v13）；它们不是独立词。
        // 形状只看**真实词块**：单字 unigram 若能由紧邻前面的 bigram 块解释，就从形状里剔除，
        // 否则「晴天」（[晴天, 晴, 天]）会被误判成散落多词。
        var words = 0;
        var single = default(LexicalChunk);
        for (var i = 0; i < chunks.Count; i++)
        {
            if (IsBoundaryUnigram(chunks, i)) continue;
            words++;
            single = chunks[i];
        }

        // 多个真实词块 = 跨词元散落 AND（含「歌手 + 歌名」这类多词查询）→ Partial；
        // 单个词块才可能是 Exact / Prefix / Phrase（后者要求 ≥2 个 bigram 位置连续）。
        if (words != 1)
            return new QueryShape(QueryShapeKind.Partial, Terms: words);

        if (single.IsPhrase)
            return new QueryShape(QueryShapeKind.Phrase, single.Terms.Count, words);
        return new QueryShape(
            single.IsPrefix ? QueryShapeKind.Prefix : QueryShapeKind.Exact,
            Terms: words);
    }

    /// <summary>
    /// 该块是否是 analyzer 追加的「段首 / 段尾 unigram 兜底」：单字 CJK，且紧邻前面 1–2 个块里
    /// 有 bigram 块的首字 / 末字与之相同（analyzer 每段先写 bigram 再写 2 个 unigram）。
    /// </summary>
    private static bool IsBoundaryUnigram(List<LexicalChunk> chunks, int index)
    {
        var chunk = chunks[index];
        if (chunk.Terms.Count != 1 || !IsSingleCjkChar(chunk.Terms[0])) return false;
        var character = chunk.Terms[0][0];
        var start = Math.Max(0, index - 2);
        for (var back = index - 1; back >= start; back--)
        {
            var previous = chunks[back];
            if (previous.Terms.Count == 0 || !IsCjkBigram(previous.Terms[0])) continue;
            var first = previous.Terms[0];
            var last = previous.Terms[^1];
            if ((first.Length > 0 && first[0] == character)
                || (last.Length > 0 && last[^1] == character))
            {
                return true;
            }
        }
        return false;
    }

    /// <summary>
    /// 邻近度用的**真实词**序列：剔除 analyzer 追加的段首 / 段尾 unigram 兜底词元
    /// （见 <see cref="IsBoundaryUnigram"/>）。短语块的词元全部保留（位置连续才有意义）。
    ///
    /// <para>例：<c>晴天</c> → <c>[晴天]</c>（单真实词），<c>我爱你</c> → <c>[我爱, 爱你]</c>，
    /// <c>hello world</c> → <c>[hello, world]</c>。单真实词的邻近度按 spec 记 0，
    /// 不按「词在字段里的位置」记惩罚。</para>
    /// </summary>
    public static IReadOnlyList<string> ProximityTerms(IReadOnlyList<string> terms)
    {
        var chunks = LexicalChunks(Clean(terms));
        if (chunks.Count == 0) return Array.Empty<string>();
        if (chunks.Count == 1) return chunks[0].Terms;

        var output = new List<string>(chunks.Count);
        for (var i = 0; i < chunks.Count; i++)
        {
            if (IsBoundaryUnigram(chunks, i)) continue;
            output.AddRange(chunks[i].Terms);
        }
        return output;
    }

    /// <summary>
    /// 拼音列步骤（<c>pinyin-loose@1</c>）的 kind：1 音节 <c>PinyinExact</c>，
    /// ≥2 音节 <c>PinyinPhrase</c>；无音节返回 <see cref="QueryShapeKind.Partial"/>（调用方应忽略）。
    /// </summary>
    public static QueryShapeKind PinyinKindOf(QueryTokens tokens)
    {
        var count = Clean(tokens.Pinyin).Count;
        if (count == 0) return QueryShapeKind.Partial;
        return count <= 1 ? QueryShapeKind.PinyinExact : QueryShapeKind.PinyinPhrase;
    }

    /// <summary>全部词元都是 ASCII 小写、且整串可完整切分为有效拼音音节。</summary>
    private static bool TryPinyinInput(List<string> tokens, out int syllables)
    {
        syllables = 0;
        if (tokens.Count == 0) return false;
        var buffer = new List<string>(4);
        foreach (var token in tokens)
        {
            if (!IsAsciiLowerWord(token)) return false;
            if (PinyinSegmenter.IsSyllable(token))
            {
                syllables++;
                continue;
            }
            if (!PinyinSegmenter.TrySegment(token, buffer)) return false;
            syllables += buffer.Count;
        }
        return syllables > 0;
    }

    /// <summary>
    /// 单个词元是否像**首字母串**：ASCII 小写、≥2 字符、有首字母 bigram，
    /// 且元音 ≤1（<c>qt</c> / <c>xzq</c> / <c>wanzg</c>）。拉丁整词（<c>hello</c> / <c>love</c>）
    /// 元音 ≥2，保留字面档——两者共用同一个表达式（首字母支是 OR 里的一项），
    /// 这里只决定 explain / 排序用的 kind 标签。
    /// </summary>
    private static bool IsInitialsShaped(string token)
    {
        if (!IsAsciiLowerWord(token) || token.Length < MinInitialsBranchLength) return false;
        if (EraStore.TermCodec.NeedsCanonicalization(token)) return false;
        if (Analyzer.InitialsToBigrams(token).Length == 0) return false;
        var vowels = 0;
        foreach (var ch in token)
        {
            if (ch is 'a' or 'e' or 'i' or 'o' or 'u' or 'y') vowels++;
            if (vowels > 1) return false;
        }
        return true;
    }
}
