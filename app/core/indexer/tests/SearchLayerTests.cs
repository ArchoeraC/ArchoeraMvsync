// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer.Tests;

/// <summary>
/// 查询层（<see cref="SearchQuery"/> + <see cref="SearchSession"/>）测试。
///
/// 覆盖两件事：
/// <list type="bullet">
///   <item><b>编译黄金向量</b>：主趟 / metadata 列过滤 / 拼音宽松 / 日文读音 / 跨语言 /
///         模糊 / 中文变体，确保 C# 编译器与旧 Dart 实现逐字符等价；</item>
///   <item><b>端到端渐进查询</b>：真实建库后验证「精确 → 拼音 → 读音 → 跨语言 → 模糊 →
///         中文容错」的命中与 <c>passes</c> 计数。</item>
/// </list>
/// </summary>
internal static class SearchLayerTests
{
    public static void Run()
    {
        CompilerGolden();
        InitialsBigramQueries();
        QueryGates();
        EscapingSafety();
        CjkVariants();
        ReadingTiers();
        ProgressiveQuery();
        LanguageProfile();
        QueryResultCache();
        FuzzyVocabularyRecall();
    }

    /* ------------------------------------------------------------------ */
    /* 编译黄金向量                                                        */
    /* ------------------------------------------------------------------ */

    private static void CompilerGolden()
    {
        var tokens = Analyzer.AnalyzeQuery("我爱你");
        const string expected = "(\"我爱 爱你\" AND (\"我\" OR \"我\"*) AND (\"你\" OR \"你\"*)"
            + " OR {pinyin_meta_tok pinyin_lyrics_tok} : \"wo ai ni\""
            + " OR ({initials_meta_tok initials_lyrics_tok} : \"wa an\"))";
        var match = SearchQuery.CompileMatch(tokens, metadata: false);
        Program.Check("query compiler: the 我爱你 main pass", match == expected, match ?? "<null>");

        var meta = SearchQuery.CompileMatch(tokens, metadata: true);
        const string metaPrefix =
            "{title_tok artist_tok album_tok filename_tok pinyin_meta_tok initials_meta_tok reading_meta_tok} : ";
        Program.Check("query compiler: metadata column filtering",
            meta == metaPrefix + expected, meta ?? "<null>");

        // T3.4 V4：歌词首字母关闭时首字母支只扫元数据列，拼音支不变。
        const string prunedExpected = "(\"我爱 爱你\" AND (\"我\" OR \"我\"*) AND (\"你\" OR \"你\"*)"
            + " OR {pinyin_meta_tok pinyin_lyrics_tok} : \"wo ai ni\""
            + " OR ({initials_meta_tok} : \"wa an\"))";
        var pruned = SearchQuery.CompileMatch(tokens, metadata: false, lyricsInitials: false);
        Program.Check("query compiler: with lyrics initials off the initials branch only scans metadata columns",
            pruned == prunedExpected, pruned ?? "<null>");

        var loose = SearchQuery.CompilePinyinLoose(Analyzer.AnalyzeQuery("周伦"), metadata: false);
        Program.Check("query compiler: the relaxed pinyin for 周伦 includes the n and l fuzzy pairs",
            loose == "{pinyin_meta_tok pinyin_lyrics_tok} : ((\"zhou\" OR \"zou\") AND (\"lun\"* OR \"nun\"*))",
            loose ?? "<null>");

        // T1-6 模糊音：平翘舌 / 前后鼻音双向扩展（仅兜底趟）。
        var zongguo = SearchQuery.CompilePinyinLoose(Analyzer.AnalyzeQuery("zongguo"), metadata: false);
        Program.Check("query compiler: zongguo expands to zh",
            zongguo == "{pinyin_meta_tok pinyin_lyrics_tok} : ((\"zong\" OR \"zhong\") AND \"guo\"*)",
            zongguo ?? "<null>");
        var shanghai = SearchQuery.CompilePinyinLoose(Analyzer.AnalyzeQuery("shanghai"), metadata: false);
        Program.Check("query compiler: shanghai combines initials and finals (at most 4 variants)",
            shanghai == "{pinyin_meta_tok pinyin_lyrics_tok}"
                + " : ((\"shang\" OR \"sang\" OR \"shan\" OR \"san\") AND (\"hai\"* OR \"fai\"*))",
            shanghai ?? "<null>");
        // 英文词不是有效拼音音节 → 不套用 n/l、f/h 规则。
        var english = SearchQuery.CompilePinyinLoose(Analyzer.AnalyzeQuery("hello world"), metadata: false);
        Program.Check("query compiler: English words do not expand fuzzy sounds",
            english is not null && !english.Contains("fello", StringComparison.Ordinal)
                && !english.Contains("world\"* OR", StringComparison.Ordinal)
                && english.Contains("\"world\"*", StringComparison.Ordinal),
            english ?? "<null>");

        var reading = SearchQuery.CompileReading(Analyzer.AnalyzeQuery("kurarin"), metadata: false);
        Program.Check("query compiler: kurarin becomes a reading bigram phrase",
            reading == "{reading_meta_tok lyrics_rom_tok} : (\"ku ur ra ar ri in\")", reading ?? "<null>");

        // T1-1 规范形：Hepburn / Kunrei 折叠成同一表达式。
        var shitsuke = SearchQuery.CompileReading(Analyzer.AnalyzeQuery("shitsuke"), metadata: false);
        Program.Check("query compiler: shitsuke folds to the canonical form",
            shitsuke == "{reading_meta_tok lyrics_rom_tok} : (\"si it tu uk ke\")", shitsuke ?? "<null>");
        var situke = SearchQuery.CompileReading(Analyzer.AnalyzeQuery("situke"), metadata: false);
        Program.Check("query compiler: shitsuke and situke agree", situke == shitsuke, situke ?? "<null>");
        var kinen = SearchQuery.CompileReading(Analyzer.AnalyzeQuery("kinen"), metadata: false);
        Program.Check("query compiler: ん plus a vowel relaxes into an OR of variants",
            kinen == "{reading_meta_tok lyrics_rom_tok} : ((\"ki in ne en\" OR \"ki in nn ne en\"))",
            kinen ?? "<null>");

        var cross = SearchQuery.CompileCrossLingual(Analyzer.AnalyzeQuery("love"), metadata: false);
        Program.Check("query compiler: the cross-lingual candidates for love include 爱",
            cross is not null && cross.Contains("\"爱\"", StringComparison.Ordinal),
            cross ?? "<null>");

        var fuzzy = SearchQuery.CompileFuzzy(Analyzer.AnalyzeQuery("hello"), metadata: false);
        Program.Check("query compiler: the fuzzy variants of hello",
            fuzzy is not null
                && fuzzy.StartsWith('(')
                && fuzzy.Contains("\"hello\"*", StringComparison.Ordinal)
                && fuzzy.Contains("\"helo\"*", StringComparison.Ordinal)
                && fuzzy.Contains("\"ehllo\"*", StringComparison.Ordinal)
                && fuzzy.Contains("\"hallo\"*", StringComparison.Ordinal),
            fuzzy ?? "<null>");

        // T1-8 模糊层词典化：Myers 距离判定 + 词表过滤。
        var vocabulary = new[] { "hello", "hello world", "help", "hlelo", "yellow" };
        Program.Check("Myers: helo/hello ≤1", FuzzyVocabulary.WithinOne("helo", "hello"));
        Program.Check("Myers: hlelo against hello counts as 1", FuzzyVocabulary.WithinOne("hlelo", "hello"));
        Program.Check("Myers: hello/help >1", !FuzzyVocabulary.WithinOne("hello", "help"));
        Program.Check("Myers: the same word has distance 0", FuzzyVocabulary.WithinOne("abc", "abc"));
        var range = FuzzyVocabulary.PrefixRange(vocabulary, "hello");
        Program.Check("fuzzy vocabulary: prefix range", range.Start == 0 && range.End == 2,
            $"{range.Start}-{range.End}");

        var vocabFuzzy = SearchQuery.CompileFuzzy(Analyzer.AnalyzeQuery("hlelo"), false, vocabulary);
        Program.Check("query compiler: the fuzzy vocabulary keeps real entries",
            vocabFuzzy is not null && vocabFuzzy.Contains("\"hello\"", StringComparison.Ordinal),
            vocabFuzzy ?? "<null>");
        Program.Check("query compiler: the fuzzy vocabulary no longer enumerates variants that do not exist",
            vocabFuzzy is not null && !vocabFuzzy.Contains("\"ehllo\"", StringComparison.Ordinal),
            vocabFuzzy ?? "<null>");

        Program.Check("query compiler: pure CJK has nothing to expand fuzzily",
            !SearchQuery.HasFuzzyEligible(Analyzer.AnalyzeQuery("晴天")));
        Program.Check("query compiler: latin words can be fuzzed",
            SearchQuery.HasFuzzyEligible(Analyzer.AnalyzeQuery("hello")));
    }

    /// <summary>
    /// T3.9 首字母 bigram 查询编译：段中间两字可命中、≥3 字为相邻短语、
    /// 单字母仍被 <see cref="SearchQuery.MinInitialsBranchLength"/> 拦下、
    /// 多段 AND（不能拼成跨段短语）、列收窄保持 T3.4 行为。
    /// </summary>
    private static void InitialsBigramQueries()
    {
        var middle = SearchQuery.CompileMatch(Tokens(initials: "nz"), metadata: false);
        Program.Check("initials bigram: two characters mid-segment -> a single token",
            middle == "({initials_meta_tok initials_lyrics_tok} : \"nz\")",
            middle ?? "<null>");

        var whole = SearchQuery.CompileMatch(Tokens(initials: "wanzg"), metadata: false);
        Program.Check("initials bigram: a whole segment -> an adjacency phrase",
            whole == "({initials_meta_tok initials_lyrics_tok} : \"wa an nz zg\")",
            whole ?? "<null>");

        var prefix = SearchQuery.CompileMatch(Tokens(initials: "wan"), metadata: false);
        Program.Check("initials bigram: a leading substring -> an adjacency phrase (no longer a prefix *)",
            prefix == "({initials_meta_tok initials_lyrics_tok} : \"wa an\")",
            prefix ?? "<null>");

        var twoRuns = SearchQuery.CompileMatch(Tokens(initials: "wan zgl"), metadata: false);
        Program.Check("initials bigram: each segment becomes its own phrase joined by AND",
            twoRuns == "({initials_meta_tok initials_lyrics_tok} : \"wa an\" AND \"zg gl\")",
            twoRuns ?? "<null>");

        var pruned = SearchQuery.CompileMatch(Tokens(initials: "nz"), metadata: false, lyricsInitials: false);
        Program.Check("initials bigram: with lyrics initials off only metadata columns are scanned",
            pruned == "({initials_meta_tok} : \"nz\")", pruned ?? "<null>");

        Program.Check("initials bigram: a single-letter segment produces no branch",
            SearchQuery.CompileMatch(Tokens(initials: "w"), metadata: false) is null);
        Program.Check("initials bigram: two single-letter segments still produce no branch",
            SearchQuery.CompileMatch(Tokens(initials: "w z"), metadata: false) is null);
    }

    /// <summary>
    /// v13 查询门控：单字列限制、读音支脚本分流、缺读音跳过、跨语言单字裁剪、
    /// 丢词降级与模糊短词 / 首字符约束。
    /// </summary>
    private static void QueryGates()
    {
        // 单字 CJK：只在可见文本列；单字改前缀（索引里已无中间字 unigram）。
        var singleCjk = SearchQuery.CompileMatch(Analyzer.AnalyzeQuery("爱"), metadata: false);
        Program.Check("gating: a single CJK character is limited to visible text columns with a prefix",
            singleCjk == "{title_tok artist_tok album_tok filename_tok} : ((\"爱\" OR \"爱\"*))",
            singleCjk ?? "<null>");
        // 回归（analyzer v14 / T3.7）：字面歌词列不再存 unigram，单字查询也不得进入
        // lyrics_tok / lyrics_tr_tok / lyrics_rom_tok——两边语义必须一致。
        Program.Check("gating: single characters never enter lyrics columns (the v14 no-lyrics-unigram premise)",
            singleCjk is not null
            && !singleCjk.Contains("lyrics_tok", StringComparison.Ordinal)
            && !singleCjk.Contains("lyrics_tr_tok", StringComparison.Ordinal)
            && !singleCjk.Contains("lyrics_rom_tok", StringComparison.Ordinal),
            singleCjk ?? "<null>");

        // 单字拉丁：是真实的首字母检索，保留首字母列但跳过拼音支。
        var singleLatin = SearchQuery.CompileMatch(Analyzer.AnalyzeQuery("a"), metadata: false);
        Program.Check("gating: a single latin letter is limited to visible text and initials",
            singleLatin == "{title_tok artist_tok album_tok filename_tok initials_meta_tok} : (\"a\")",
            singleLatin ?? "<null>");

        // 两字 CJK：拼音 / 首字母支仍保留。
        var twoCjk = SearchQuery.CompileMatch(Analyzer.AnalyzeQuery("重庆"), metadata: false);
        Program.Check("gating: two CJK characters keep the pinyin branch",
            twoCjk is not null && twoCjk.Contains("{pinyin_meta_tok pinyin_lyrics_tok}", StringComparison.Ordinal),
            twoCjk ?? "<null>");

        // 生僻字缺读音：拼音 / 首字母支不可信，整支跳过。
        var incomplete = Tokens(lexical: new[] { "周杰" });
        incomplete.Pinyin.Add("zhou");
        incomplete.HasCjk = true;
        incomplete.PinyinComplete = false;
        incomplete.VisibleCharCount = 2;
        incomplete.CjkCharCount = 2;
        var incompleteMatch = SearchQuery.CompileMatch(incomplete, metadata: false);
        Program.Check("gating: without readings the pinyin and initials branches are skipped",
            incompleteMatch == "\"周杰\"", incompleteMatch ?? "<null>");

        // 单字母首字母串不生成首字母支。
        Program.Check("gating: a single letter produces no initials branch",
            SearchQuery.CompileMatch(Tokens(initials: "a"), metadata: false) is null);

        // 跨语言：单字查询丢掉「汉字 → 英文释义」方向，两字保留。
        var crossSingle = SearchQuery.CompileCrossLingual(Analyzer.AnalyzeQuery("爱"), metadata: false);
        Program.Check("gating: a single character does no Han to English expansion", crossSingle is null, crossSingle ?? "<null>");
        var crossTwo = SearchQuery.CompileCrossLingual(Analyzer.AnalyzeQuery("爱心"), metadata: false);
        Program.Check("gating: two characters keep the Han to English expansion",
            crossTwo is not null && crossTwo.Contains("\"love\"", StringComparison.Ordinal),
            crossTwo ?? "<null>");

        // 丢词降级：丢掉首词后表达式等价于只搜剩余词。
        var query = Analyzer.AnalyzeQuery("周杰伦 晴天");
        var dropFirst = SearchQuery.CompileDropTokens(query, "周杰伦 晴天", metadata: false, dropIndex: 0);
        var onlyTitle = SearchQuery.CompileMatch(Analyzer.AnalyzeQuery("晴天"), metadata: false);
        Program.Check("dropped terms: dropping the first term leaves only the title", dropFirst == onlyTitle, dropFirst ?? "<null>");
        Program.Check("dropped terms: CJK drops the leading term first",
            JoinInts(SearchQuery.DropTokenCandidates(query, "周杰伦 晴天")) == "0,1",
            JoinInts(SearchQuery.DropTokenCandidates(query, "周杰伦 晴天")));
        Program.Check("dropped terms: latin drops from the tail first",
            JoinInts(SearchQuery.DropTokenCandidates(
                Analyzer.AnalyzeQuery("hello world"), "hello world")) == "1,0");
        Program.Check("dropped terms: field affinity ranks artist words first",
            JoinInts(SearchQuery.OrderDropsByFieldAffinity(
                new List<int> { 0, 1 }, new List<int> { 10, 1 }, new List<int> { 1, 10 })) == "1,0");

        // 模糊：短词不扩展；首字符不生成替换变体（首错等价于 2 错）。
        Program.Check("gating: two letters do no fuzzy expansion",
            !SearchQuery.HasFuzzyEligible(Analyzer.AnalyzeQuery("ab")));
        Program.Check("gating: three letters can be fuzzed",
            SearchQuery.HasFuzzyEligible(Analyzer.AnalyzeQuery("abc")));
        var fuzzy = SearchQuery.CompileFuzzy(Analyzer.AnalyzeQuery("dello"), metadata: false);
        Program.Check("gating: the first character produces no substitution variants",
            fuzzy is not null && !fuzzy.Contains("\"tello\"", StringComparison.Ordinal),
            fuzzy ?? "<null>");
    }

    private static string JoinInts(IEnumerable<int> values) => string.Join(',', values);

    /// <summary>
    /// 转义安全：查询串里的 FTS5 语法字符（<c>"</c> / <c>*</c> / <c>(</c> / <c>:</c> /
    /// <c>OR</c>）必须被当作**字面量**，不得闭合引号、不得改变表达式结构。
    ///
    /// 这是 <c>SearchQuery.Quote</c> 的安全契约（原 Dart 侧同名用例在查询层下沉后
    /// 未同步，此组补齐）：注入尝试要么整体被引号包裹，要么内部 <c>"</c> 翻倍。
    /// </summary>
    private static void EscapingSafety()
    {
        Program.Check("escaping: double quotes are doubled",
            SearchQuery.Quote("a\"b") == "\"a\"\"b\"", SearchQuery.Quote("a\"b"));
        Program.Check("escaping: quotes alone -> four quotes",
            SearchQuery.Quote("\"") == "\"\"\"\"", SearchQuery.Quote("\""));

        // 语法字符按字面量加引号（不构成 FTS5 语法）。
        Program.Check("escaping: *, ( and : are quoted as literals",
            SearchQuery.CompileMatch(Tokens(lexical: new[] { "a*b", "(", ":" }), metadata: false)
                == "\"a*b\" AND \"(\" AND \":\"",
            SearchQuery.CompileMatch(Tokens(lexical: new[] { "a*b", "(", ":" }), metadata: false) ?? "<null>");

        // 注入尝试：闭合引号后插 OR —— 整体加引号后 `""` 翻倍，结构不破。
        // 末词元 ≥3 字符照常加前缀 `*`（合法行为），关键是**没有**产生真实 OR 运算符。
        var injected = SearchQuery.CompileMatch(Tokens(lexical: new[] { "x\" OR \"y" }), metadata: false);
        Program.Check("escaping: an injected OR is treated as a literal",
            injected == "(\"x\"\" OR \"\"y\" OR \"x\"\" OR \"\"y\"*)", injected ?? "<null>");
        Program.Check("escaping: injection adds no extra OR branch",
            injected is not null
                && injected.Count(c => c == '"') == 12
                && injected.StartsWith('('),
            injected ?? "<null>");

        // 含引号的「类 bigram」不入短语（仅 1 个 CJK 字符），仍逐字转义。
        var quoted = SearchQuery.CompileMatch(Tokens(lexical: new[] { "我\"", "\"爱" }), metadata: false);
        Program.Check("escaping: bigrams containing quotes are not merged into phrases",
            quoted == "\"我\"\"\" AND \"\"\"爱\"", quoted ?? "<null>");

        // 首字母支（v15）：整段首字母分解为 bigram 短语；列过滤仍闭合。
        var initials = SearchQuery.CompileMatch(Tokens(initials: "wanzg"), metadata: false);
        Program.Check("escaping: initials bigram phrases with column filters stay balanced",
            initials == "({initials_meta_tok initials_lyrics_tok} : \"wa an nz zg\")",
            initials ?? "<null>");

        // 跨语言候选含引号：同样按字面量转义。
        var cross = SearchQuery.CompileCrossLingual(
            Tokens(crossLingual: new[] { "l\"ove" }), metadata: false);
        Program.Check("escaping: cross-lingual candidates that contain quotes",
            cross == "\"l\"\"ove\"", cross ?? "<null>");
    }

    /// <summary>构造指定列最小查询词元（其余列留空），供转义用例精确控制输入。</summary>
    private static QueryTokens Tokens(
        IEnumerable<string>? lexical = null,
        IEnumerable<string>? crossLingual = null,
        string? initials = null)
    {
        var tokens = new QueryTokens();
        if (lexical is not null) tokens.Lexical.AddRange(lexical);
        if (crossLingual is not null) tokens.CrossLingual.AddRange(crossLingual);
        tokens.PinyinInitials = initials;
        return tokens;
    }

    private static void CjkVariants()
    {
        Program.Check("CJK variants: 周杰美 -> 杰美, 周美, 周杰 and transpositions",
            Join(SearchQuery.CjkVariants("周杰美")) == "杰美,周美,周杰,杰周美,周美杰",
            Join(SearchQuery.CjkVariants("周杰美")));
        Program.Check("CJK variants: three identical characters deduplicate (a transposition is pointless)",
            Join(SearchQuery.CjkVariants("一一一")) == "一一",
            Join(SearchQuery.CjkVariants("一一一")));
        Program.Check("CJK variants: two characters generate none (dropping one degrades to a broad single character)",
            SearchQuery.CjkVariants("周伦").Count == 0);
        Program.Check("CJK variants: a single character generates none",
            SearchQuery.CjkVariants("我").Count == 0);
        Program.Check("CJK variants: latin only generates none",
            SearchQuery.CjkVariants("hello").Count == 0);
        Program.Check("CJK variants: mixed latin or digits generate none",
            SearchQuery.CjkVariants("周杰伦jay").Count == 0
                && SearchQuery.CjkVariants("周杰伦2010").Count == 0);
        Program.Check("CJK variants: over-long input is dropped",
            SearchQuery.CjkVariants(new string('我', SearchQuery.MaxCjkQueryLength + 1)).Count == 0);
        Program.Check("CJK variants: truncated by the budget",
            SearchQuery.CjkVariants("春夏秋冬东南西北金木水火土风雨雷电山川", maxVariants: 5).Count == 5);
    }

    private static void ReadingTiers()
    {
        var sequences = SearchQuery.ReadingSequences(Analyzer.AnalyzeQuery("shitsuke"));
        Program.Check("reading tiers: the shitsuke canonical bigram sequence",
            sequences.Count == 1 && string.Join(' ', sequences[0]) == "si it tu uk ke",
            sequences.Count == 1 ? string.Join(' ', sequences[0]) : "<none>");

        Program.Check("reading tiers: the prefix tier",
            ReadingRanker.Score("si it tu uk ke te es su to", sequences) == ReadingRanker.PrefixTier,
            ReadingRanker.Score("si it tu uk ke te es su to", sequences).ToString());
        Program.Check("reading tiers: the contains tier",
            ReadingRanker.Score("ki im mi in no si it tu uk ke", sequences) == ReadingRanker.ContainsTier,
            ReadingRanker.Score("ki im mi in no si it tu uk ke", sequences).ToString());
        Program.Check("reading tiers: non-contiguous matches do not count",
            ReadingRanker.Score("si it tu to uk ke", sequences) == ReadingRanker.OtherTier,
            ReadingRanker.Score("si it tu to uk ke", sequences).ToString());
        Program.Check("reading tiers: text without readings lands on the fallback tier",
            ReadingRanker.Score("", sequences) == ReadingRanker.OtherTier);
    }

    /* ------------------------------------------------------------------ */
    /* 端到端渐进查询                                                      */
    /* ------------------------------------------------------------------ */

    private static void ProgressiveQuery()
    {
        var root = Path.Combine(
            Path.GetTempPath(), "archoera-search-layer-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            var db = Path.Combine(root, "library.db");
            var index = Path.Combine(root, "search.db");
            var media = Path.Combine(root, "media");
            Directory.CreateDirectory(media);

            EndToEnd.CreateLibrary(db, generation: 1);
            using (var conn = EndToEnd.Open(db))
            {
                EndToEnd.InsertTrack(conn, "t1", Path.Combine(media, "a.mp3"), "晴天",
                    """[{"name":"周杰伦"}]""", """{"name":"范特西"}""",
                    "[00:01.00]我爱你中国\n[00:02.00]我爱你", 1000);
                EndToEnd.InsertTrack(conn, "t2", Path.Combine(media, "b.mp3"), "爱",
                    """[{"name":"邓丽君"}]""", """{"name":"经典"}""", "我愛你", 2000);
                EndToEnd.InsertTrack(conn, "t3", Path.Combine(media, "c.mp3"), "Hello World",
                    """[{"name":"ADELE"}]""", """{"name":"25"}""", null, 3000);
                EndToEnd.InsertTrack(conn, "t4", Path.Combine(media, "d.mp3"), "きゅうくらりん",
                    """[{"name":"花譜"}]""", null, null, 4000);
                EndToEnd.InsertTrack(conn, "t5", Path.Combine(media, "e.mp3"), "月亮代表我的心",
                    """[{"name":"邓丽君"}]""", null, "月亮代表我的心", 5000);
                EndToEnd.InsertTrack(conn, "t6", Path.Combine(media, "f.mp3"), "Love Story",
                    """[{"name":"Taylor Swift"}]""", null, null, 6000);
                EndToEnd.InsertTrack(conn, "t7", Path.Combine(media, "g.mp3"), "しつけ",
                    """[{"name":"テスト"}]""", null, null, 7000);
                EndToEnd.InsertTrack(conn, "t8", Path.Combine(media, "h.mp3"), "きみは",
                    """[{"name":"テスト"}]""", null, null, 8000);
                EndToEnd.InsertTrack(conn, "t9", Path.Combine(media, "i.mp3"), "사랑해",
                    """[{"name":"테스트"}]""", null, null, 9000);
                EndToEnd.InsertTrack(conn, "t10", Path.Combine(media, "j.mp3"), "銀河鉄道の夜",
                    """[{"name":"銀河"}]""", null, null, 10000);
                EndToEnd.InsertTrack(conn, "t11", Path.Combine(media, "k.mp3"), "きみのしつけ",
                    """[{"name":"テスト"}]""", null, null, 11000);
                // 单字查询只搜可见文本列（analyzer v13 / 单字门控）；两首标题含「爱」
                // 才能验证 limit / offset 翻页。
                EndToEnd.InsertTrack(conn, "t12", Path.Combine(media, "l.mp3"), "爱情",
                    """[{"name":"テスト"}]""", null, null, 12000);
            }

            var built = EndToEnd.RunEngine(db, index, full: true, lrc: false);
            Program.Check("query layer: the library is built with 12 tracks", built.Indexed == 12, built.Indexed.ToString());

            // T1-8：模糊词典直接读 EraStore 词典（不落盘、不改 schema）。
            var manifest = EndToEnd.ReadManifest(index);
            var meta = SearchSession.MetaFromManifest(manifest);
            Program.Check("language profile: a mixed library reports all four flags",
                meta.HasJapanese && meta.HasKorean && meta.HasHan && meta.HasLatin,
                $"{meta.HasJapanese}/{meta.HasKorean}/{meta.HasHan}/{meta.HasLatin}");

            var vocabulary = EraVocabulary(index);
            Program.Check("fuzzy vocabulary: loaded from the EraStore dictionary", vocabulary.Count > 10,
                vocabulary.Count.ToString());
            Program.Check("fuzzy vocabulary: only ASCII tokens",
                vocabulary.All(t => t.All(c => (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))));

            // 1) 主趟精确：中文标题命中且不付兜底成本。
            var sunny = Run(index, "晴天");
            Program.Check("query layer: 晴天 hits t1", Has(sunny, "t1"), Dump(sunny));
            Program.Check("query layer: 晴天 triggers no fallback",
                sunny.Passes.PinyinLoose == 0 && sunny.Passes.Reading == 0
                && sunny.Passes.CrossLingual == 0 && sunny.Passes.Fuzzy == 0
                && sunny.Passes.CjkFuzzy == 0,
                Dump(sunny));

            // 2) 拼音宽松兜底：漏字（周伦 ⊂ 周杰伦）。
            var zhouLun = Run(index, "周伦", fuzzy: true);
            Program.Check("query layer: the pinyin fallback hits t1 for 周伦", Has(zhouLun, "t1"), Dump(zhouLun));
            Program.Check("query layer: 周伦 only uses the pinyin fallback",
                zhouLun.Passes.PinyinLoose == 1 && zhouLun.Passes.CjkFuzzy == 0,
                Dump(zhouLun));

            // 3) 中文容错兜底：错字（周杰美 → 周杰）。
            var zhouJieMei = Run(index, "周杰美", fuzzy: true);
            Program.Check("query layer: CJK tolerance hits t1 for 周杰美", Has(zhouJieMei, "t1"), Dump(zhouJieMei));
            Program.Check("query layer: 周杰美 gives cjkFuzzy == 1",
                zhouJieMei.Passes.CjkFuzzy == 1, Dump(zhouJieMei));

            // 4) 日文读音兜底：拉丁罗马字 → 假名标题。
            var kurarin = Run(index, "kurarin", fuzzy: true);
            Program.Check("query layer: the reading fallback hits t4 for kurarin", Has(kurarin, "t4"), Dump(kurarin));
            Program.Check("query layer: kurarin gives reading == 1",
                kurarin.Passes.Reading == 1, Dump(kurarin));

            // 4b) 罗马音规范形（T1-1）：Hepburn / Kunrei 互搜「しつけ」。
            var hepburn = Run(index, "shitsuke", fuzzy: true);
            Program.Check("query layer: the canonical form hits t7 for shitsuke", Has(hepburn, "t7"), Dump(hepburn));
            var kunrei = Run(index, "situke", fuzzy: true);
            Program.Check("query layer: the canonical form hits t7 for situke", Has(kunrei, "t7"), Dump(kunrei));

            // 4b-2) 读音分档（T1-4）：整词前缀（しつけ）排在整词包含（きみのしつけ）之前。
            Program.Check("query layer: the shitsuke prefix tier ranks above the contains tier",
                Rank(hepburn, "t7") >= 0 && Rank(hepburn, "t11") >= 0
                && Rank(hepburn, "t7") < Rank(hepburn, "t11"),
                Dump(hepburn));

            // 4c) 助词双写（T1-2）：は 同时索引 ha / wa。
            var kimiWa = Run(index, "kimi wa", fuzzy: true);
            Program.Check("query layer: kimi wa hits t8", Has(kimiWa, "t8"), Dump(kimiWa));
            var kimiHa = Run(index, "kimi ha", fuzzy: true);
            Program.Check("query layer: kimi ha hits t8", Has(kimiHa, "t8"), Dump(kimiHa));

            // 4d) 韩文读音（T1-3）：谚文 → 国语罗马字。
            var sarang = Run(index, "sarang", fuzzy: true);
            Program.Check("query layer: the reading fallback hits t9 for sarang", Has(sarang, "t9"), Dump(sarang));
            var saranghae = Run(index, "saranghae", fuzzy: true);
            Program.Check("query layer: the reading fallback hits t9 for saranghae", Has(saranghae, "t9"), Dump(saranghae));

            // 4e) 拼音模糊音（T1-6）：zou → zhou（z/zh 双向），lun 原样。
            var zouLun = Run(index, "zoulun", fuzzy: true);
            Program.Check("query layer: the fuzzy sound hits t1 for zoulun", Has(zouLun, "t1"), Dump(zouLun));
            Program.Check("query layer: zoulun only uses the pinyin fallback",
                zouLun.Passes.PinyinLoose == 1 && zouLun.Passes.Fuzzy == 0
                && zouLun.Passes.CjkFuzzy == 0, Dump(zouLun));

            // 4f) 日文新字体归一（T1-7）：简体查询命中新字体标题，主趟即中。
            var galaxy = Run(index, "银河铁道");
            Program.Check("query layer: 银河铁道 hits t10 (new-glyph normalization)", Has(galaxy, "t10"), Dump(galaxy));
            Program.Check("query layer: new-glyph normalization costs no fallback",
                galaxy.Passes.PinyinLoose == 0 && galaxy.Passes.Reading == 0
                && galaxy.Passes.CrossLingual == 0, Dump(galaxy));

            // 5) 跨语言兜底：英文释义 → 中文标题。
            var moon = Run(index, "moon", fuzzy: true);
            Program.Check("query layer: moon hits t5 cross-lingually", Has(moon, "t5"), Dump(moon));
            Program.Check("query layer: moon gives crossLingual == 1",
                moon.Passes.CrossLingual == 1, Dump(moon));

            // 6) 拉丁精确：不触发模糊。
            var hello = Run(index, "hello");
            Program.Check("query layer: hello hits t3", Has(hello, "t3"), Dump(hello));
            Program.Check("query layer: hello triggers no fuzzy pass", hello.Passes.Fuzzy == 0, Dump(hello));

            // 7) 拉丁模糊趟：无可召回时仍按约定计一次趟次。
            var greetings = Run(index, "greetings", fuzzy: true);
            Program.Check("query layer: greetings gives fuzzy == 1",
                greetings.Passes.Fuzzy == 1, Dump(greetings));
            Program.Check("query layer: greetings gives no hits",
                greetings.Items.Count == 0, Dump(greetings));

            // 7b) 模糊层词典化（T1-8）：换位拼错仍命中，且只走模糊趟。
            var typo = Run(index, "hlelo", fuzzy: true);
            Program.Check("query layer: the fuzzy pass hits t3 for hlelo", Has(typo, "t3"), Dump(typo));
            Program.Check("query layer: the hlelo hit comes from the fuzzy pass",
                typo.Passes.Fuzzy == 1 && typo.Passes.PinyinLoose == 0
                && typo.Passes.CrossLingual == 0 && typo.Passes.CjkFuzzy == 0, Dump(typo));

            // 8) metadata 范围只搜元数据，不触歌词。
            var artist = Run(index, "周杰伦", metadata: true);
            Program.Check("query layer: a metadata search hits t1 through the artist", Has(artist, "t1"), Dump(artist));
            var lyricsOnly = Run(index, "我爱你", metadata: true);
            Program.Check("query layer: metadata does not search lyrics", !Has(lyricsOnly, "t1"), Dump(lyricsOnly));

            // 9) limit / offset 翻页。
            var page1 = Run(index, "爱", limit: 1);
            var page2 = Run(index, "爱", limit: 1, offset: 1);
            Program.Check("query layer: limit == 1", page1.Items.Count == 1, Dump(page1));
            Program.Check("query layer: paging with offset never repeats",
                page1.Items.Count == 1 && page2.Items.Count == 1
                && page1.Items[0].TrackId != page2.Items[0].TrackId,
                Dump(page1) + " | " + Dump(page2));

            // 9b) 单字门控（v13）：只搜可见文本列，不再扫歌词 / 派生转写列。
            var single = Run(index, "爱");
            Program.Check("query layer: a single character hits the titles of t2 and t12",
                Has(single, "t2") && Has(single, "t12"), Dump(single));
            Program.Check("query layer: a single character no longer hits the lyrics of t1",
                !Has(single, "t1"), Dump(single));

            // 9c) 丢词降级（多词主趟不足时先试「少匹配一个词」）。
            var dropped = Run(index, "周杰伦 晴夭", fuzzy: true);
            Program.Check("query layer: the dropped-term fallback hits t1", Has(dropped, "t1"), Dump(dropped));
            Program.Check("query layer: the dropped-term fallback counts as one pass",
                dropped.Passes.DropTokens == 1, Dump(dropped));
        }
        finally
        {
            SearchSession.CloseCached();
            EndToEnd.TryDelete(root);
        }
    }

    /* ------------------------------------------------------------------ */
    /* 曲库语言画像（v7）                                                  */
    /* ------------------------------------------------------------------ */

    private static void LanguageProfile()
    {
        var root = Path.Combine(
            Path.GetTempPath(), "archoera-lang-profile-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            var db = Path.Combine(root, "library.db");
            var index = Path.Combine(root, "search.db");
            var media = Path.Combine(root, "media");
            Directory.CreateDirectory(media);

            EndToEnd.CreateLibrary(db, generation: 1);
            using (var conn = EndToEnd.Open(db))
            {
                // 文件名给多字母名：单字母 `a.mp3` 会进首字母列，令 `爱`（首字母 a）
                // 在主趟就命中，掩盖「反向跨语言兜底」这条断言的真实路径。
                EndToEnd.InsertTrack(conn, "p1", Path.Combine(media, "love-me.mp3"), "Love Me",
                    """[{"name":"ADELE"}]""", null, "love me love me", 1000);
                EndToEnd.InsertTrack(conn, "p2", Path.Combine(media, "hello-world.mp3"), "Hello World",
                    """[{"name":"ADELE"}]""", null, null, 2000);
            }
            EndToEnd.RunEngine(db, index, full: true, lrc: false);

            var meta = SearchSession.MetaFromManifest(EndToEnd.ReadManifest(index));
            Program.Check("language profile: a latin-only library sets only the latin flag",
                !meta.HasJapanese && !meta.HasKorean && !meta.HasHan && meta.HasLatin,
                $"{meta.HasJapanese}/{meta.HasKorean}/{meta.HasHan}/{meta.HasLatin}");

            // 读音趟：库内无日 / 韩内容 → 直接跳过，不编译也不执行。
            var kurarin = Run(index, "kurarin", fuzzy: true);
            Program.Check("language profile: a latin-only library skips the reading pass", kurarin.Passes.Reading == 0, Dump(kurarin));

            // 跨语言趟：汉字候选不可能命中 → 被裁掉，整趟不执行。
            var moon = Run(index, "moon", fuzzy: true);
            Program.Check("language profile: a latin-only library trims Han candidates",
                moon.Passes.CrossLingual == 0, Dump(moon));

            // 单字查询不再做「汉字 → 英文释义」扩展（v13 门控：单字释义极度发散）。
            var single = Run(index, "爱", fuzzy: true);
            Program.Check("language profile: a single character does no Han to English expansion",
                single.Passes.CrossLingual == 0, Dump(single));

            // 反方向保留（两字）：汉字查询仍经英文释义候选命中英文标题。
            var ai = Run(index, "爱心", fuzzy: true);
            Program.Check("language profile: a two-character query still hits English titles cross-lingually", Has(ai, "p1"), Dump(ai));
            Program.Check("language profile: the Han direction runs one cross-lingual pass",
                ai.Passes.CrossLingual == 1, Dump(ai));
        }
        finally
        {
            SearchSession.CloseCached();
            EndToEnd.TryDelete(root);
        }
    }

    /* ------------------------------------------------------------------ */
    /* 查询结果 LRU（优化计划 §4-2）                                        */
    /* ------------------------------------------------------------------ */

    private static void QueryResultCache()
    {
        var root = Path.Combine(
            Path.GetTempPath(), "archoera-query-cache-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            var db = Path.Combine(root, "library.db");
            var index = Path.Combine(root, "search.db");
            var media = Path.Combine(root, "media");
            Directory.CreateDirectory(media);

            EndToEnd.CreateLibrary(db, generation: 1);
            using (var conn = EndToEnd.Open(db))
            {
                EndToEnd.InsertTrack(conn, "c1", Path.Combine(media, "a.mp3"), "晴天",
                    """[{"name":"周杰伦"}]""", null, "晴天 晴天", 1000);
                EndToEnd.InsertTrack(conn, "c2", Path.Combine(media, "b.mp3"), "Hello",
                    """[{"name":"ADELE"}]""", null, null, 2000);
            }
            EndToEnd.RunEngine(db, index, full: true, lrc: false);

            SearchSession.CloseCached();
            SearchSession.DebugResetCacheStats();

            // 1) 同一请求第二次直接命中（返回同一结果实例），不再走 FTS。
            var first = Run(index, "晴天");
            var second = Run(index, "晴天");
            Program.Check("cache: a repeated query hits", ReferenceEquals(first, second),
                "the two returns are not the same instance");
            Program.Check("cache: hit and miss counts",
                SearchSession.DebugCacheHits == 1 && SearchSession.DebugCacheMisses == 1,
                $"{SearchSession.DebugCacheHits}/{SearchSession.DebugCacheMisses}");
            Program.Check("cache: hits still return the right result", Has(second, "c1"), Dump(second));

            // 2) scope / limit / offset 不同的请求不串键。
            var metadata = Run(index, "晴天", metadata: true);
            var limit = Run(index, "晴天", limit: 5);
            var offset = Run(index, "晴天", limit: 1, offset: 1);
            Program.Check("cache: scopes never mix", !ReferenceEquals(first, metadata),
                "a metadata query shares the same result as a library-wide one");
            Program.Check("cache: limit and offset never mix",
                !ReferenceEquals(first, limit) && !ReferenceEquals(limit, offset),
                "different paging parameters share the same result");
            Program.Check("cache: every parameter combination returns the right result",
                Has(metadata, "c1") && first.Items.Count >= limit.Items.Count,
                Dump(metadata) + " | " + Dump(limit) + " | " + Dump(offset));

            // 3) 首尾空白差异视为同一查询（编译侧本就忽略空白）。
            var hitsBefore = SearchSession.DebugCacheHits;
            Run(index, " 晴天 ");
            Program.Check("cache: whitespace differences share one key",
                SearchSession.DebugCacheHits == hitsBefore + 1,
                $"{SearchSession.DebugCacheHits}/{hitsBefore}");

            // 4) CloseCached（重建 / 删除索引 / 关闭开关）丢弃整个缓存。
            Program.Check("cache: entries accumulate within a session",
                SearchSession.DebugCacheCount > 0, SearchSession.DebugCacheCount.ToString());
            SearchSession.CloseCached();
            Program.Check("cache: CloseCached clears everything",
                SearchSession.DebugCacheCount == 0, SearchSession.DebugCacheCount.ToString());
            var missesBefore = SearchSession.DebugCacheMisses;
            Run(index, "晴天");
            Program.Check("cache: the query runs again after a rebuild",
                SearchSession.DebugCacheMisses == missesBefore + 1,
                $"{SearchSession.DebugCacheMisses}/{missesBefore}");

            // 5) 容量上限：写入 > 128 条不同查询后仍只保留 128 条，最旧的被淘汰。
            SearchSession.CloseCached();
            SearchSession.DebugResetCacheStats();
            for (var i = 0; i <= SearchSession.CacheCapacity; i++) Run(index, "miss" + i);
            Program.Check("cache: the capacity is capped",
                SearchSession.DebugCacheCount == SearchSession.CacheCapacity,
                SearchSession.DebugCacheCount.ToString());
            var evictedBefore = SearchSession.DebugCacheMisses;
            Run(index, "miss0");
            Program.Check("cache: the oldest entry is evicted and re-queried",
                SearchSession.DebugCacheMisses == evictedBefore + 1,
                $"{SearchSession.DebugCacheMisses}/{evictedBefore}");
        }
        finally
        {
            SearchSession.CloseCached();
            EndToEnd.TryDelete(root);
        }
    }

    /* ------------------------------------------------------------------ */
    /* 模糊词表回退（T1-8 召回保护）                                       */
    /* ------------------------------------------------------------------ */

    private static void FuzzyVocabularyRecall()
    {
        var root = Path.Combine(
            Path.GetTempPath(), "archoera-fuzzy-vocab-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            var db = Path.Combine(root, "library.db");
            var index = Path.Combine(root, "search.db");
            var media = Path.Combine(root, "media");
            Directory.CreateDirectory(media);

            EndToEnd.CreateLibrary(db, generation: 1);
            using (var conn = EndToEnd.Open(db))
            {
                EndToEnd.InsertTrack(conn, "p1", Path.Combine(media, "a.mp3"), "我",
                    "[]", null, null, 1000);
                EndToEnd.InsertTrack(conn, "p2", Path.Combine(media, "b.mp3"), "Hello",
                    """[{"name":"ADELE"}]""", null, null, 2000);
            }
            EndToEnd.RunEngine(db, index, full: true, lrc: false);
            SearchSession.CloseCached();

            // "woo" 的删除变体 "wo" 只存在于拼音列（曲名「我」），而词表只扫文本列。
            // 词表非空（hello / adele）时，旧实现会因「无候选」整支放弃 → 丢召回。
            var pinyinHit = Run(index, "woo", fuzzy: true);
            Program.Check("fuzzy vocabulary: without candidates it falls back to enumeration and hits the pinyin column",
                Has(pinyinHit, "p1") && pinyinHit.Passes.Fuzzy == 1, Dump(pinyinHit));

            // 词表有候选时仍走词典化路径：hlelo → hello。
            var vocabHit = Run(index, "hlelo", fuzzy: true);
            Program.Check("fuzzy vocabulary: with candidates it still uses the vocabulary", Has(vocabHit, "p2"), Dump(vocabHit));
        }
        finally
        {
            SearchSession.CloseCached();
            EndToEnd.TryDelete(root);
        }
    }

    /* ------------------------------------------------------------------ */
    /* 辅助                                                                */
    /* ------------------------------------------------------------------ */

    private static SearchResult Run(
        string index, string query, bool fuzzy = false, bool metadata = false,
        int limit = 200, int offset = 0)
        => SearchSession.Run(index, new SearchRequest
        {
            Query = query,
            Fuzzy = fuzzy,
            Metadata = metadata,
            Limit = limit,
            Offset = offset,
        });

    private static bool Has(SearchResult result, string trackId)
        => result.Items.Any(hit => string.Equals(hit.TrackId, trackId, StringComparison.Ordinal));

    private static int Rank(SearchResult result, string trackId)
    {
        for (var i = 0; i < result.Items.Count; i++)
        {
            if (string.Equals(result.Items[i].TrackId, trackId, StringComparison.Ordinal)) return i;
        }
        return -1;
    }

    private static string Join(IReadOnlyList<string> values) => string.Join(',', values);

    /// <summary>
    /// 从 EraStore 词典加载可检索的 ASCII 拉丁 / 数字词条（与生产模糊词典同口径：
    /// 只扫文本列，拼音 / 首字母 / 读音列由各自的查询支处理）。
    /// </summary>
    private static List<string> EraVocabulary(string index)
    {
        var dir = EndToEnd.EraDir(index);
        var name = EraStore.CurrentPointer.Read(dir)
            ?? throw new InvalidOperationException("the EraStore CURRENT is missing");
        using var reader = new EraStore.StoreReader(Path.Combine(dir, name));

        ReadOnlySpan<EraStore.FieldId> wanted = stackalloc[]
        {
            EraStore.FieldId.Title,
            EraStore.FieldId.Artist,
            EraStore.FieldId.Album,
            EraStore.FieldId.Filename,
            EraStore.FieldId.Lyrics,
            EraStore.FieldId.LyricsTranslation,
        };
        var terms = new HashSet<string>(StringComparer.Ordinal);
        foreach (var segment in reader.OpenPerSegment())
        {
            foreach (var info in segment.Dict.ReadAll())
            {
                if (info.Key.Length == 0) continue;
                if (!wanted.Contains((EraStore.FieldId)info.Key[0])) continue;
                var term = System.Text.Encoding.UTF8.GetString(
                    info.Key, 1, info.Key.Length - 1);
                if (LibraryDb.IsAsciiWord(term)) terms.Add(term);
            }
        }
        var list = terms.ToList();
        list.Sort(StringComparer.Ordinal);
        return list;
    }

    private static string Dump(SearchResult result)
        => "[" + string.Join(',', result.Items.Select(hit => hit.TrackId))
            + $"] drop={result.Passes.DropTokens} pinyin={result.Passes.PinyinLoose}"
            + $" reading={result.Passes.Reading}"
            + $" cross={result.Passes.CrossLingual} fuzzy={result.Passes.Fuzzy}"
            + $" cjk={result.Passes.CjkFuzzy}";
}
