// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Text;

namespace Archoera.Indexer;

internal static partial class SearchQuery
{
    /// <summary>
    /// 替换容错的受限字母表（编辑距离 ≤1 的替换集合，刻意不用完整 26 字母）。
    /// 依据「元音误拼 + 键盘邻键 + 视觉 / 语音混淆」，每个字母只给少量候选。
    /// </summary>
    private static readonly Dictionary<char, string> SubstitutionAlternatives = new()
    {
        ['a'] = "eiou",
        ['e'] = "aiou",
        ['i'] = "aeou",
        ['o'] = "aeiu",
        ['u'] = "aeio",
        ['b'] = "pv",
        ['p'] = "b",
        ['v'] = "bf",
        ['f'] = "v",
        ['d'] = "t",
        ['t'] = "d",
        ['c'] = "ksz",
        ['k'] = "csq",
        ['s'] = "cz",
        ['z'] = "s",
        ['g'] = "j",
        ['j'] = "g",
        ['m'] = "n",
        ['n'] = "m",
        ['l'] = "r",
        ['r'] = "l",
        ['q'] = "k",
        ['w'] = "v",
    };

    /// <summary>查询是否含可做编辑距离扩展的拉丁 / 数字词法词元。</summary>
    public static bool HasFuzzyEligible(QueryTokens tokens) => tokens.Lexical.Any(IsFuzzyEligible);

    /// <summary>查询是否含 typo2 可扩展词元（≥7 字符拉丁 / 数字，仅 recall@1 使用）。</summary>
    public static bool HasTypo2Eligible(QueryTokens tokens) => tokens.Lexical.Any(IsTypo2Eligible);

    /// <summary>编译模糊（容错）表达式：拉丁 / 数字词元换成编辑距离 ≤1 变体 OR 组。</summary>
    public static string? CompileFuzzy(
        QueryTokens tokens, bool metadata, int maxVariants = DefaultMaxFuzzyVariants,
        bool lyricsInitials = true, bool includePrefix = true)
        => CompileFuzzy(tokens, metadata, vocabulary: null, maxVariants, lyricsInitials, includePrefix);

    /// <summary>
    /// 同上，但用索引词表（T1-8）过滤候选：只保留索引里确实存在、且与查询词
    /// Damerau 距离 ≤1 的 term；词表为空（加载失败 / 空库）时退回无词典行为。
    /// </summary>
    public static string? CompileFuzzy(
        QueryTokens tokens, bool metadata, IReadOnlyList<string>? vocabulary,
        int maxVariants = DefaultMaxFuzzyVariants, bool lyricsInitials = true,
        bool includePrefix = true, int minPinyinPrefixLength = MinPinyinPrefixTokenLength)
    {
        var branches = new List<string>();
        Add(branches, FuzzyLexicalBranch(tokens.Lexical, maxVariants, vocabulary, includePrefix));
        Add(branches, PinyinBranch(tokens, includePrefix, minPinyinPrefixLength));
        Add(branches, InitialsBranch(tokens, lyricsInitials));
        Add(branches, LatinInitialsBranch(tokens, lyricsInitials));
        return JoinBranches(branches, metadata);
    }

    /// <summary>
    /// 编译 typo2 表达式（S2 / T2.6，仅 <c>recall@1</c>）：对长度 ≥7 的拉丁 / 数字词元，
    /// 取词表中 Damerau 距离**恰为 2**、首字符相同的真实词条；词表为空时返回 <c>null</c>
    /// （没有词表就无法枚举距离 2 的候选，不退回变体枚举以免组合爆炸）。
    /// </summary>
    public static string? CompileTypo2(
        QueryTokens tokens, bool metadata, IReadOnlyList<string>? vocabulary,
        int maxVariants = DefaultMaxTypo2Variants)
    {
        if (vocabulary is not { Count: > 0 } || maxVariants <= 0) return null;
        var branch = Typo2LexicalBranch(tokens.Lexical, maxVariants, vocabulary);
        if (branch is null) return null;
        var branches = new List<string>();
        Add(branches, branch);
        return JoinBranches(branches, metadata);
    }

    /// <summary>
    /// typo2 的纯词法支：只扩展 ≥7 字符词元，其余词元保持精确；没有任何扩展时返回 <c>null</c>
    /// （这一趟的语义是「多错一个字符」，不负责普通字面召回）。
    /// </summary>
    private static string? Typo2LexicalBranch(
        IReadOnlyList<string> terms, int maxVariants, IReadOnlyList<string> vocabulary)
    {
        var clean = Clean(terms);
        if (clean.Count == 0) return null;

        var chunks = new List<string>(clean.Count);
        var expanded = false;
        foreach (var word in clean)
        {
            if (IsTypo2Eligible(word))
            {
                var candidates = FuzzyVocabulary.DistanceTwoCandidates(vocabulary, word, maxVariants);
                if (candidates.Count > 0)
                {
                    expanded = true;
                    var quoted = new List<string>(candidates.Count);
                    foreach (var candidate in candidates) quoted.Add(Quote(candidate));
                    chunks.Add(quoted.Count == 1 ? quoted[0] : "(" + string.Join(" OR ", quoted) + ")");
                    continue;
                }
            }
            chunks.Add(Quote(word));
        }
        return expanded ? string.Join(" AND ", chunks) : null;
    }

    /// <summary>
    /// 生成 CJK 编辑距离 ≤1 变体（删除任一字符 / 相邻换位）；不含原串，去重保序。
    /// 子序列长度 &lt;<see cref="MinCjkFuzzyLength"/> 或 &gt;<see cref="MaxCjkQueryLength"/>
    /// 返回空；查询混入拉丁 / 数字时也返回空（容错只能覆盖索引脚本，丢掉它们会改变原查询）。
    /// </summary>
    public static List<string> CjkVariants(string query, int maxVariants = DefaultMaxCjkVariants)
    {
        if (HasNonIndexedLetterOrDigit(query)) return new List<string>();
        var sequence = CjkSubsequence(query);
        if (sequence.Length < MinCjkFuzzyLength || sequence.Length > MaxCjkQueryLength)
            return new List<string>();

        var output = new List<string>();
        var seen = new HashSet<string>(StringComparer.Ordinal) { sequence };

        void Add(string candidate)
        {
            if (candidate.Length == 0) return;
            if (seen.Add(candidate)) output.Add(candidate);
        }

        // 删除：去掉任一字符（用户多打一字）。
        for (var i = 0; i < sequence.Length; i++) Add(sequence.Remove(i, 1));
        // 相邻换位（跳过相同字符对：换位无意义且与原串相同）。
        for (var i = 0; i + 1 < sequence.Length; i++)
        {
            if (sequence[i] == sequence[i + 1]) continue;
            var chars = sequence.ToCharArray();
            (chars[i], chars[i + 1]) = (chars[i + 1], chars[i]);
            Add(new string(chars));
        }

        if (output.Count > maxVariants) return output.GetRange(0, maxVariants);
        return output;
    }

    /// <summary>单个变体前缀下最多枚举多少个真实词条；超过则退回前缀匹配（避免枚举爆炸）。</summary>
    private const int MaxExactTermsPerVariant = 32;

    private static string? FuzzyLexicalBranch(
        IReadOnlyList<string> terms, int maxVariants, IReadOnlyList<string>? vocabulary,
        bool includePrefix = true)
    {
        var clean = Clean(terms);
        if (clean.Count == 0) return null;

        var useVocabulary = vocabulary is { Count: > 0 };
        var expandable = new List<int>();
        for (var i = 0; i < clean.Count; i++)
        {
            if (IsFuzzyEligible(clean[i])) expandable.Add(i);
        }

        // 每个可扩展词元 → 一批**已加引号**的 FTS 表达式（精确 term 或前缀形态）。
        var groups = new Dictionary<int, List<string>>();
        foreach (var i in expandable)
        {
            var prefix = includePrefix && i == clean.Count - 1
                && IsPrefixable(clean[i])
                && clean[i].Length >= MinPrefixTokenLength;
            if (!useVocabulary)
            {
                groups[i] = EditDistanceOneVariants(clean[i])
                    .Select(v => prefix ? Quote(v) + "*" : Quote(v))
                    .ToList();
                continue;
            }

            var limited = vocabulary!.Count > 0 && maxVariants > 0
                ? VocabularyExpressions(clean[i], vocabulary, maxVariants, includePrefix)
                : new List<string>();
            groups[i] = limited;
        }

        var total = groups.Values.Sum(list => list.Count);
        if (!useVocabulary && total > maxVariants && expandable.Count > 0)
        {
            // 预算超限：只扩展最后一个可扩展词元（并截断），其余退回精确。
            var last = expandable[^1];
            var lastPrefix = includePrefix && last == clean.Count - 1
                && IsPrefixable(clean[last])
                && clean[last].Length >= MinPrefixTokenLength;
            var full = EditDistanceOneVariants(clean[last])
                .Select(v => lastPrefix ? Quote(v) + "*" : Quote(v))
                .ToList();
            groups.Clear();
            groups[last] = full.Count > maxVariants ? full.GetRange(0, maxVariants) : full;
        }

        var chunks = new List<string>();
        var index = 0;
        while (index < clean.Count)
        {
            if (IsCjkBigram(clean[index]))
            {
                var j = index;
                while (j < clean.Count && IsCjkBigram(clean[j])) j++;
                var run = clean.GetRange(index, j - index);
                chunks.Add(Quote(run.Count >= 2 ? string.Join(' ', run) : run[0]));
                index = j;
                continue;
            }

            var prefix = includePrefix && index == clean.Count - 1
                && IsPrefixable(clean[index])
                && clean[index].Length >= MinPrefixTokenLength;
            if (groups.TryGetValue(index, out var list) && list.Count > 0)
            {
                chunks.Add(list.Count == 1 ? list[0] : "(" + string.Join(" OR ", list) + ")");
            }
            else if (useVocabulary && IsFuzzyEligible(clean[index]))
            {
                // 词表只覆盖文本列（见 SearchSession.LoadEraVocabulary）；拼音 / 首字母 /
                // 读音列里的词条不在其中，所以「词表无候选」≠「索引里不存在」。
                // 退回无词表的变体枚举，保住旧召回（如 "woo" 的删除变体 "wo" 只存在于拼音列）。
                var bare = EditDistanceOneVariants(clean[index])
                    .Select(v => prefix ? Quote(v) + "*" : Quote(v))
                    .ToList();
                if (bare.Count > maxVariants) bare = bare.GetRange(0, maxVariants);
                chunks.Add(bare.Count == 1 ? bare[0] : "(" + string.Join(" OR ", bare) + ")");
            }
            else
            {
                var quoted = Quote(clean[index]);
                chunks.Add(prefix ? quoted + "*" : quoted);
            }
            index++;
        }
        return string.Join(" AND ", chunks);
    }

    /// <summary>
    /// 词典化的模糊候选（T1-8）：对每个编辑距离 ≤1 变体，取词表中同前缀的真实词条，
    /// 再用 Myers 位并行复核 Damerau 距离 ≤1；前缀下词条过多时退回前缀匹配（保留旧召回）。
    /// </summary>
    private static List<string> VocabularyExpressions(
        string word, IReadOnlyList<string> vocabulary, int maxVariants, bool includePrefix = true)
    {
        var output = new List<string>();
        var seen = new HashSet<string>(StringComparer.Ordinal);

        foreach (var variant in EditDistanceOneVariants(word))
        {
            var (start, end) = FuzzyVocabulary.PrefixRange(vocabulary, variant);
            if (end <= start) continue;

            if (end - start <= MaxExactTermsPerVariant)
            {
                for (var i = start; i < end && output.Count < maxVariants; i++)
                {
                    var term = vocabulary[i];
                    if (!FuzzyVocabulary.WithinOne(word, term)) continue;
                    if (seen.Add(term)) output.Add(Quote(term));
                }
                continue;
            }

            // 变体过短 / 过于常见：前缀匹配保留旧召回（否则要枚举上千词条）。
            // Q5：exact-only 方案不生成前缀形态——宁可不扩这一条变体，也不引入 `*`。
            if (!includePrefix) continue;
            var expression = Quote(variant) + "*";
            if (seen.Add(expression) && output.Count < maxVariants) output.Add(expression);
        }

        return output;
    }

    /// <summary>生成 <paramref name="word"/> 的编辑距离 ≤1 变体（含原词首位；去重保序）。</summary>
    private static List<string> EditDistanceOneVariants(string word)
    {
        var output = new List<string> { word };
        var seen = new HashSet<string>(StringComparer.Ordinal) { word };

        void Add(string candidate)
        {
            if (candidate.Length > 0 && seen.Add(candidate)) output.Add(candidate);
        }

        // 删除：去掉任一字符。
        for (var i = 0; i < word.Length; i++) Add(word.Remove(i, 1));
        // 相邻换位（跳过相同字符对）。
        for (var i = 0; i + 1 < word.Length; i++)
        {
            if (word[i] == word[i + 1]) continue;
            var chars = word.ToCharArray();
            (chars[i], chars[i + 1]) = (chars[i + 1], chars[i]);
            Add(new string(chars));
        }
        // 替换：逐位用受限候选替换。首字符不生成：编辑距离只有 ≤1 一档，
        // 首字符不同往往意味着另一个词（首错等价于 2 错）。
        for (var i = FirstCharTypoCostsTwo ? 1 : 0; i < word.Length; i++)
        {
            if (!SubstitutionAlternatives.TryGetValue(word[i], out var alternatives)) continue;
            foreach (var ch in alternatives)
                Add(word.Substring(0, i) + ch + word.Substring(i + 1));
        }
        return output;
    }

    /// <summary>纯小写拉丁 / 数字词元（可做编辑距离扩展）；过短词不扩展，避免高频噪声。</summary>
    /// <remarks>超长词条是精确的哈希词条：不做编辑距离扩展（否则要为 300+ 字节枚举数百个变体）。</remarks>
    private static bool IsFuzzyEligible(string token)
    {
        if (token.Length < MinFuzzyWordLength) return false;
        if (EraStore.TermCodec.NeedsCanonicalization(token)) return false;
        foreach (var rune in token.EnumerateRunes())
        {
            var isLower = rune.Value >= 0x61 && rune.Value <= 0x7A;
            var isDigit = rune.Value >= 0x30 && rune.Value <= 0x39;
            if (!isLower && !isDigit) return false;
        }
        return true;
    }

    /// <summary>
    /// typo2 可扩展词元：纯小写拉丁 / 数字且长度 ≥ <see cref="MinTypo2WordLength"/>。
    /// 与 typo1 的差别只有词长门槛（N22：3 字符词不启用）。
    /// </summary>
    private static bool IsTypo2Eligible(string token) => IsFuzzyEligible(token)
        && token.Length >= MinTypo2WordLength;
}
