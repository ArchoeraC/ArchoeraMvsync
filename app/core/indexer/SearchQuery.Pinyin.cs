// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

internal static partial class SearchQuery
{
    /// <summary>拼音兜底趟**每个音节**的变体上限（含原形；T1-6 模糊音扩展）。</summary>
    public const int MaxPinyinVariantsPerSyllable = 4;

    /// <summary>声母模糊音对（双向）：平翘舌、n/l、f/h（方言常见混淆）。</summary>
    private static readonly (string A, string B)[] PinyinInitialFuzz =
    {
        ("zh", "z"),
        ("ch", "c"),
        ("sh", "s"),
        ("n", "l"),
        ("f", "h"),
    };

    /// <summary>韵母模糊音对（双向，仅匹配词尾）：前后鼻音。</summary>
    private static readonly (string A, string B)[] PinyinFinalFuzz =
    {
        ("ang", "an"),
        ("eng", "en"),
        ("ing", "in"),
    };

    /// <summary>
    /// 拼音宽松兜底支：音节位置无关 <c>AND</c>，末音节 ≥3 字符前缀；&lt;2 音节返回 <c>null</c>。
    ///
    /// **模糊音扩展**（T1-6）：每个音节（仅限有效拼音音节，英文词不扩展）按声母
    /// <c>zh/z、ch/c、sh/s、n/l、f/h</c> 与韵母 <c>ang/an、eng/en、ing/in</c> 生成
    /// 至多 <see cref="MaxPinyinVariantsPerSyllable"/> 个变体（原形 + 声母 + 韵母 + 两者组合），
    /// 同一音节内 <c>OR</c>，音节之间仍 <c>AND</c>。只出现在兜底趟，不增加主趟成本。
    /// </summary>
    public static string? CompilePinyinLoose(
        QueryTokens tokens, bool metadata, bool includePrefix = true)
    {
        // 缺读音字的 CJK 查询不可做「音节位置无关 AND」：少一个音节就退化成高频单音节。
        if (tokens.HasCjk && !tokens.PinyinComplete) return null;
        var clean = Clean(tokens.Pinyin);
        if (clean.Count < 2) return null;

        // 总变体预算从尾部音节开始分配（尾部通常是查询里最不确定的部分），
        // 预算耗尽后剩余音节退回纯原形，避免超长输入的组合爆炸。
        var budget = Math.Max(1, DefaultMaxPinyinVariants);
        var variantsPerSyllable = new List<List<string>>(clean.Count);
        for (var i = 0; i < clean.Count; i++) variantsPerSyllable.Add(new List<string>());
        for (var i = clean.Count - 1; i >= 0; i--)
        {
            var take = Math.Min(MaxPinyinVariantsPerSyllable, budget);
            var variants = PinyinFuzzyVariants(clean[i], take);
            variantsPerSyllable[i] = variants;
            budget = Math.Max(0, budget - variants.Count);
        }

        var chunks = new List<string>(clean.Count);
        for (var i = 0; i < clean.Count; i++)
        {
            // 兜底趟的末音节前缀沿用字面门槛（MinPrefixTokenLength）：这是「多音节短语
            // 放宽」，不是 Q3 讨论的「单音节前缀扩到另一个音节」，右界必须更有判别力。
            var prefix = includePrefix && i == clean.Count - 1 && clean[i].Length >= MinPrefixTokenLength;
            var variants = variantsPerSyllable[i];
            if (variants.Count == 1)
            {
                chunks.Add(prefix ? Quote(variants[0]) + "*" : Quote(variants[0]));
                continue;
            }
            var group = string.Join(
                " OR ", variants.Select(v => prefix ? Quote(v) + "*" : Quote(v)));
            chunks.Add("(" + group + ")");
        }

        var body = string.Join(" AND ", chunks);
        return metadata
            ? $"{{{MetadataColumns}}} : ({body})"
            : $"{{{PinyinColumns}}} : ({body})";
    }

    /// <summary>
    /// 单个音节的模糊音变体（含原形，最多 <paramref name="maxVariants"/> 个）：
    /// 原形 → 声母替换 → 韵母替换 → 两者组合。非有效拼音音节（英文词）原样返回。
    /// </summary>
    private static List<string> PinyinFuzzyVariants(string syllable, int maxVariants)
    {
        var output = new List<string> { syllable };
        if (maxVariants <= 1 || !PinyinSegmenter.IsSyllable(syllable)) return output;

        var initial = SwapAffix(syllable, PinyinInitialFuzz, prefix: true);
        var final = SwapAffix(syllable, PinyinFinalFuzz, prefix: false);

        void Add(string? candidate)
        {
            if (candidate is null || candidate.Length == 0) return;
            if (output.Count >= maxVariants) return;
            if (!output.Contains(candidate, StringComparer.Ordinal)) output.Add(candidate);
        }

        Add(initial);
        Add(final);
        if (initial is not null) Add(SwapAffix(initial, PinyinFinalFuzz, prefix: false));
        return output;
    }

    /// <summary>
    /// 在词首（声母）或词尾（韵母）把模糊音对的一侧换成另一侧；无匹配返回 <c>null</c>。
    /// 两侧都试（双向），故「输入正确拼音」与「输入方言混淆拼音」都能召回。
    /// </summary>
    private static string? SwapAffix(
        string text, (string A, string B)[] pairs, bool prefix)
    {
        foreach (var (a, b) in pairs)
        {
            if (prefix)
            {
                if (text.StartsWith(a, StringComparison.Ordinal)) return b + text[a.Length..];
                if (text.StartsWith(b, StringComparison.Ordinal)) return a + text[b.Length..];
            }
            else
            {
                if (text.EndsWith(a, StringComparison.Ordinal)) return text[..^a.Length] + b;
                if (text.EndsWith(b, StringComparison.Ordinal)) return text[..^b.Length] + a;
            }
        }
        return null;
    }

    /// <summary>单音节拼音支（Q3 的可测试入口：视图与 <see cref="CompileMatch"/> 同源）。</summary>
    internal static string? PinyinBranch(
        QueryTokens tokens, bool includePrefix = true,
        int minPinyinPrefixLength = MinPinyinPrefixTokenLength)
    {
        // 缺读音字的 CJK 查询：拼音整段串会少音节，退化成高频单音节宽命中。
        if (tokens.HasCjk && !tokens.PinyinComplete) return null;
        var clean = Clean(tokens.Pinyin);
        if (clean.Count == 0) return null;
        if (clean.Count == 1)
        {
            // Q3：单音节前缀门槛独立于字面门槛，3 字符完整音节（wan）加前缀会扩到
            // 另一个音节（wang）；同一门槛也保「边打边搜」的部分拼音（zho → zhong）。
            var prefix = includePrefix && clean[^1].Length >= minPinyinPrefixLength;
            return $"{{{PinyinColumns}}} : {QuotedAnd(clean, prefix)}";
        }
        return $"{{{PinyinColumns}}} : {Quote(string.Join(' ', clean))}";
    }

    private static string? InitialsBranch(QueryTokens tokens, bool lyricsInitials = true)
    {
        if (tokens.HasCjk && !tokens.PinyinComplete) return null;
        if (string.IsNullOrWhiteSpace(tokens.PinyinInitials)) return null;
        var runs = tokens.PinyinInitials!.Split(
            (char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        return InitialsExpression(runs, lyricsInitials);
    }

    /// <summary>
    /// 纯拉丁查询串的首字母支（T3.9）：用户直接键入 <c>wan</c> / <c>wanzg</c> 时，
    /// 按与索引侧相同的相邻 bigram 规则匹配首字母列。
    ///
    /// 旧实现靠「词法支整词 = 整段首字母 token」偶然命中；首字母列改成 bigram 后必须显式
    /// 分解，否则「用首字母搜歌词」这条产品能力（设置项文案里的 <c>wanzg</c>）会消失。
    /// 只接受纯 ASCII 小写字母词元（含数字 / 标点的词不可能是首字母串）；单字母无可匹配
    /// bigram，仍由 <see cref="MinInitialsBranchLength"/> 拦下。索引侧不再写拉丁首字母，
    /// 因此这条支只会命中 CJK 首字母。
    /// </summary>
    private static string? LatinInitialsBranch(QueryTokens tokens, bool lyricsInitials)
    {
        if (tokens.Lexical.Count == 0) return null;
        var runs = new List<string>(tokens.Lexical.Count);
        foreach (var token in tokens.Lexical)
        {
            if (token.Length < MinInitialsBranchLength || !IsAsciiLowerWord(token)) continue;
            // 超长词条是精确哈希词条：不按首字母 bigram 展开（不会命中，且表达式巨大）。
            if (EraStore.TermCodec.NeedsCanonicalization(token)) continue;
            runs.Add(token);
        }
        return InitialsExpression(runs, lyricsInitials);
    }

    /// <summary>
    /// 首字母 bigram 表达式（索引 / 查询同构）：
    ///   · 2 字符段 → 单个 bigram 词元（段中间也能命中）；
    ///   · ≥3 字符段 → bigram 短语（位置相邻），整段 / 段内子串都能命中，
    ///     且不会把同一批 bigram 的乱序排列当成命中；
    ///   · 1 字符段 / 无 bigram 段 → 跳过。
    /// 多个 CJK 段之间用 AND：索引列在段 / 字段之间插了边界词元，不能拼成一条跨段短语。
    /// </summary>
    private static string? InitialsExpression(IReadOnlyList<string> runs, bool lyricsInitials)
    {
        var phrases = new List<string>(runs.Count);
        foreach (var run in runs)
        {
            if (run.Length < MinInitialsBranchLength) continue;
            var bigrams = Analyzer.InitialsToBigrams(run);
            if (bigrams.Length == 0) continue;
            phrases.Add(Quote(bigrams));
        }
        if (phrases.Count == 0) return null;
        var body = string.Join(" AND ", phrases);
        // 整体加括号：列过滤与 OR 混排时边界更明确（列过滤只作用于本支）。
        // 注意多列过滤必须用**花括号**：FTS5 的 `a b : expr` 是「列 a 后接词元 b」，
        // 不是列集合，会静默返回空集（本分支因此从不命中）。
        // 歌词首字母关闭时只扫元数据列（T3.4 V4）：结果与「空歌词列」一致，
        // 但 explain / 成本估算不再假装歌词首字母参与召回。
        var columns = lyricsInitials ? InitialsColumns : InitialsMetaColumns;
        return $"({{{columns}}} : {body})";
    }

    /// <summary>纯 ASCII 小写字母词元（归一化后文本；首字母串只可能是这种形态）。</summary>
    private static bool IsAsciiLowerWord(string token)
    {
        if (token.Length == 0) return false;
        foreach (var ch in token)
            if (ch < 'a' || ch > 'z') return false;
        return true;
    }

    private static string QuotedAnd(IReadOnlyList<string> terms, bool prefixLast)
    {
        var parts = new List<string>(terms.Count);
        for (var i = 0; i < terms.Count; i++)
        {
            var prefixed = i == terms.Count - 1 && prefixLast;
            parts.Add(prefixed ? PrefixTerm(terms[i]) : Quote(terms[i]));
        }
        return string.Join(" AND ", parts);
    }
}
