// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Text;

namespace Archoera.Indexer.Tests;

/// <summary>
/// 分析器测试运行器（Exe，不用 xUnit）。
///
/// 读取 <c>tests/vectors/*.tsv</c> 逐行断言分析器三列输出
/// （<c>analyzer.tsv</c> → <see cref="Analyzer.Analyze"/>；<c>query*.tsv</c> → <see cref="Analyzer.AnalyzeQuery"/>），
/// 另含若干不依赖 tsv 的纯断言（版本锚点 / IsCjk / 未命中汉字不崩溃 / 查询侧连写全拼切分）。
/// 任一失败返回非 0。
/// </summary>
public static class Program
{
    private static int _pass;
    private static int _fail;
    private static int _knownGap;
    private static int _blocked;

    public static int Main(string[] args)
    {
        var vectorsDir = ResolveVectorsDir(args);
        if (vectorsDir is null)
        {
            Console.Error.WriteLine("the tests/vectors directory was not found (it can be passed as an argument)");
            return 1;
        }

        Console.WriteLine($"vectors: {vectorsDir}");

        RunDirectAssertions();
        DataPackTests.Run();
        EndToEnd.Run();
        SearchLayerTests.Run();
        SearchPlanTests.Run();
        PlanVectorTests.Run();
        SearchRankerTests.Run();
        SearchExactnessTests.Run();
        SchemeRegistryTests.Run();
        QuerySemanticsTests.Run();
        SearchExplainTests.Run();
        SearchKindProximityTests.Run();
        EraStoreLyricProximityTests.Run();
        SearchSnippetTests.Run();
        SearchHighlightTests.Run();
        SearchPagingTests.Run();
        SearchFallbackTests.Run();
        SearchApiTests.Run();
        SearchConcurrencyTests.Run();
        NegativeBaselineTests.Run();
        ReplaySampleTests.Run();
        ReplayCompareTests.Run();
        LyricsStatsTests.Run();
        LyricsPreprocessTests.Run();
        LexiconCrossTests.Run();
        LayerConfidenceTests.Run();
        EraStoreFormatTests.Run();
        EraStoreDictTests.Run();
        TermCodecTests.Run();
        EraStoreDocNormTests.Run();
        EraStoreLyricDigestTests.Run();
        EraStoreMetaHashTests.Run();
        EraStorePostingsTests.Run();
        EraStorePackedPositionsTests.Run();
        EraStoreIteratorsTests.Run();
        EraStorePhraseTests.Run();
        EraStoreManifestTests.Run();
        EraStoreBuilderTests.Run();
        EraStoreCliTests.Run();
        EraStoreMergeTests.Run();
        EraStoreIncrementalTests.Run();
        EraStoreMixedPositionsTests.Run();
        EraStoreBuildCompactionTests.Run();
        EraStoreDefragTests.Run();
        EraStoreDifferentialTests.Run();
        EraStoreQueryCoverageTests.Run();
        EraStoreQueryEngineTests.Run();
        EraStoreBitsetEquivalenceTests.Run();
        EraStoreNoPositionTests.Run();
        ResourceTests.Run();
        EraStoreFuzzTests.Run();

        var vectorFiles = Directory.GetFiles(vectorsDir, "*.tsv");
        Array.Sort(vectorFiles, StringComparer.Ordinal);
        foreach (var file in vectorFiles)
            RunVectorFile(file);

        Console.WriteLine();
        Console.WriteLine($"PASS {_pass}  FAIL {_fail}  KNOWN-GAP {_knownGap}  BLOCKED {_blocked}");
        if (_fail == 0)
        {
            Console.WriteLine("ALL PASS");
            return 0;
        }
        Console.WriteLine("FAILURES");
        return 1;
    }

    private static void RunDirectAssertions()
    {
        Assert("AnalyzerVersion == 15", Analyzer.AnalyzerVersion == 15,
            Analyzer.AnalyzerVersion.ToString());

        // 假名 / 谚文：子串分词（bigram+unigram），**不进拼音 / 首字母列**。
        // 真实曲库实测：旧实现整段一个 token → 子串 `くらりん` ⊂ `きゅうくらりん` 命中 0。
        var kana = Analyzer.Analyze("きゅうくらりん");
        Assert("kana tokens include the bigrams きゅ/くら/りん",
            kana.Tokens.Contains("きゅ") && kana.Tokens.Contains("くら") && kana.Tokens.Contains("りん"),
            kana.Tokens);
        Assert("kana pinyin is empty (no longer mirrored)", kana.Pinyin.Length == 0, kana.Pinyin);
        Assert("kana initials are empty", kana.PinyinInitials.Length == 0, kana.PinyinInitials);
        var hangul = Analyzer.Analyze("한국어노래");
        Assert("hangul tokens include the bigrams 한국/노래",
            hangul.Tokens.Contains("한국") && hangul.Tokens.Contains("노래"), hangul.Tokens);
        Assert("hangul pinyin is empty", hangul.Pinyin.Length == 0, hangul.Pinyin);

        // 日文读音列（v5）：假名 → 罗马字 bigram；纯中文不产出（零体积 / 零噪声）。
        var ja = Analyzer.Analyze("きゅうくらりん");
        foreach (var bg in new[] { "ky", "yu", "uu", "uk", "ku", "ur", "ra", "ar", "ri", "in" })
            Assert($"reading bigrams include '{bg}'", ja.Readings.Contains(bg), ja.Readings);
        Assert("Chinese only produces no reading column", Analyzer.Analyze("晴天").Readings.Length == 0,
            Analyzer.Analyze("晴天").Readings);

        // T1-1 罗马音规范形：Hepburn / Kunrei 折叠为同一串（しつけ = shitsuke = situke）。
        var shitsuke = Analyzer.Analyze("しつけ").Readings;
        foreach (var bg in new[] { "si", "it", "tu", "uk", "ke" })
            Assert($"canonical readings include '{bg}'", shitsuke.Contains(bg), shitsuke);
        Assert("the canonical form excludes Hepburn 'sh'", !shitsuke.Contains("sh"), shitsuke);

        // 促音 / 长音折叠：がっこう → gakkou → gakou → gako。
        var gakkou = Analyzer.Analyze("がっこう").Readings;
        Assert("geminate folding (がっこう has no 'kk')", !gakkou.Contains("kk"), gakkou);
        Assert("long vowel folding (がっこう -> ga/ko)",
            gakkou.Contains("ga") && gakkou.Contains("ko"), gakkou);

        // ん + 元音 → nn：きんえん → kinnen（保留 n 边界，避免与「きねん」混淆）。
        var kinnen = Analyzer.Analyze("きんえん").Readings;
        Assert("ん plus a vowel yields 'nn'", kinnen.Contains("nn"), kinnen);

        // T1-2 助词双写：は → ha/wa、へ → he/e、を → wo/o（索引期同假名段内双写）。
        var kimiHa = Analyzer.Analyze("きみは").Readings;
        Assert("particle doubling: きみは includes 'ha'", kimiHa.Contains("ha"), kimiHa);
        Assert("particle doubling: きみは includes 'wa'", kimiHa.Contains("wa"), kimiHa);
        Assert("particle doubling: へ includes 'e'", Analyzer.Analyze("へ").Readings.Contains("e"),
            Analyzer.Analyze("へ").Readings);
        var wo = Analyzer.Analyze("を").Readings;
        Assert("particle doubling: を includes 'wo' and 'o'", wo.Contains("wo") && wo.Contains("o"), wo);

        // T1-3 韩文读音：谚文按 Unicode 公式分解 → 国语罗马字（RR），同路写入读音列。
        Assert("Korean romanization: 사랑해 == saranghae", Korean.Romanize("사랑해") == "saranghae",
            Korean.Romanize("사랑해"));
        Assert("Korean romanization: 한국 == hanguk", Korean.Romanize("한국") == "hanguk",
            Korean.Romanize("한국"));
        var korean = Analyzer.Analyze("사랑해").Readings;
        foreach (var bg in new[] { "sa", "ar", "ra", "an", "ng", "gh", "ha", "ae" })
            Assert($"Korean readings include '{bg}'", korean.Contains(bg), korean);
        // 整首标记为日文时，纯汉字段也查 Unihan 音训读（米津玄師 这类歌手名）
        var kanjiWithJa = Analyzer.Analyze("愛", includeReadings: true);
        Assert("Han readings (愛 -> ai)", kanjiWithJa.Readings.Contains('a'.ToString() + 'i'),
            kanjiWithJa.Readings);
        Assert("untagged text produces no Han readings", Analyzer.Analyze("愛").Readings.Length == 0);

        // 分层判定：假名行**不是**拉丁（罗马音）行——旧实现会把日文歌词行划进音译层。
        Assert("kana lines are not latin", !Archoera.Text.ScriptRanges.IsLatinLine("きゅうくらりん"));
        Assert("hangul lines are not latin", !Archoera.Text.ScriptRanges.IsLatinLine("한국어"));
        Assert("romaji lines are latin", Archoera.Text.ScriptRanges.IsLatinLine("yue liang dai biao"));
        Assert("mixed Chinese and English lines are not latin", !Archoera.Text.ScriptRanges.IsLatinLine("月亮 love"));

        Assert("IsCjk('我')", Analyzer.IsCjk('我'));
        Assert("!IsCjk('a')", !Analyzer.IsCjk('a'));
        Assert("!IsCjk('1')", !Analyzer.IsCjk('1'));
        Assert("IsCjk ext-A '㐂'", Analyzer.IsCjk('\u3402'));

        // 扩展 A 汉字（㐂 U+3402）：ToolGood.Words 覆盖 ext-A（旧 pinyin 表未收录，已不再「未命中」）。
        // 保留「不崩溃且输出确定」的检查（改动后主读音为 xi / 首字母 x）。
        var rare = "\u3402";
        var rareResult = Analyzer.Analyze(rare);
        Assert("ext-A Han tokens are kept", rareResult.Tokens == rare, rareResult.Tokens);
        Assert("ext-A Han pinyin == xi", rareResult.Pinyin == "xi", rareResult.Pinyin);
        Assert("ext-A Han initials == x", rareResult.PinyinInitials == "x", rareResult.PinyinInitials);

        // 查询侧结构化结果。
        Assert("AnalyzeQuery initials", Analyzer.AnalyzeQuery("我爱你").PinyinInitials == "wan",
            Analyzer.AnalyzeQuery("我爱你").PinyinInitials);
        Assert("AnalyzeQuery lexical count", Analyzer.AnalyzeQuery("我爱你").Lexical.Count == 4,
            Analyzer.AnalyzeQuery("我爱你").Lexical.Count.ToString());
        Assert("AnalyzeQuery pinyin", string.Join(' ', Analyzer.AnalyzeQuery("我爱你").Pinyin) == "wo ai ni");
        Assert("AnalyzeQuery without CJK -> null initials", Analyzer.AnalyzeQuery("hello").PinyinInitials is null);

        // ---- analyzer v13：CJK / 假名 / 谚文段只留首尾 unigram ----
        Assert("v13: middle CJK characters keep no unigram", Analyzer.Analyze("我爱你").Tokens == "我爱 爱你 我 你",
            Analyzer.Analyze("我爱你").Tokens);
        Assert("v13: leading and trailing CJK unigrams are kept", Analyzer.Analyze("我好爱你啊").Tokens == "我好 好爱 爱你 你啊 我 啊",
            Analyzer.Analyze("我好爱你啊").Tokens);
        Assert("v13: single characters are still indexed", Analyzer.Analyze("爱").Tokens == "爱", Analyzer.Analyze("爱").Tokens);
        Assert("v13: kana keeps only the leading and trailing unigram", Analyzer.Analyze("きゅうくらりん").Tokens == "きゅ ゅう うく くら らり りん き ん",
            Analyzer.Analyze("きゅうくらりん").Tokens);
        Assert("v13: single-character counts on the query side", Analyzer.AnalyzeQuery("爱").VisibleCharCount == 1
            && Analyzer.AnalyzeQuery("爱").CjkCharCount == 1,
            $"{Analyzer.AnalyzeQuery("爱").VisibleCharCount}/{Analyzer.AnalyzeQuery("爱").CjkCharCount}");
        Assert("v13: multi-character counts on the query side", Analyzer.AnalyzeQuery("我爱你").VisibleCharCount == 3
            && Analyzer.AnalyzeQuery("我爱你").CjkCharCount == 3,
            $"{Analyzer.AnalyzeQuery("我爱你").VisibleCharCount}/{Analyzer.AnalyzeQuery("我爱你").CjkCharCount}");

        // ---- analyzer v14：字面歌词层不产 unigram（T3.7）；派生列仍由完整文本生成 ----
        var lyricLiteral = Analyzer.Analyze("我爱你", includeUnigrams: false);
        Assert("v14: the literal lyrics layer keeps bigrams only", lyricLiteral.Tokens == "我爱 爱你", lyricLiteral.Tokens);
        Assert("v14: the literal lyrics layer leaves pinyin unaffected", lyricLiteral.Pinyin == "wo ai ni", lyricLiteral.Pinyin);
        Assert("v14: the literal lyrics layer leaves initials unaffected", lyricLiteral.PinyinInitials == "wan",
            lyricLiteral.PinyinInitials);
        Assert("v14: the metadata layer still keeps leading and trailing unigrams by default",
            Analyzer.Analyze("我爱你").Tokens == "我爱 爱你 我 你", Analyzer.Analyze("我爱你").Tokens);
        var literalKana = Analyzer.Analyze("きゅうくらりん", includeUnigrams: false);
        Assert("v14: the literal lyrics kana layer keeps bigrams only",
            literalKana.Tokens == "きゅ ゅう うく くら らり りん", literalKana.Tokens);
        Assert("v14: literal lyrics readings still come from the full text", literalKana.Readings.Contains("ky"),
            literalKana.Readings);
        Assert("v14: the single-character literal lyrics layer has no tokens (single-char queries skip lyrics)",
            Analyzer.Analyze("爱", includeUnigrams: false).Tokens.Length == 0,
            Analyzer.Analyze("爱", includeUnigrams: false).Tokens);

        // ---- analyzer v15：首字母列改 bigram（T3.9）；拉丁 / 数字不进首字母列 ----
        Assert("v15 bigram: wanzg → wa an nz zg",
            Analyzer.InitialsToBigrams("wanzg") == "wa an nz zg",
            Analyzer.InitialsToBigrams("wanzg"));
        Assert("v15 bigram: 2 letters -> a single bigram",
            Analyzer.InitialsToBigrams("wa") == "wa", Analyzer.InitialsToBigrams("wa"));
        Assert("v15 bigram: a single letter has no bigram",
            Analyzer.InitialsToBigrams("w").Length == 0, Analyzer.InitialsToBigrams("w"));
        var initialsMeta = Analyzer.Analyze("我爱你");
        Assert("v15: the indexed initials bigram column", initialsMeta.InitialsBigrams == "wa an",
            initialsMeta.InitialsBigrams);
        Assert("v15: the human-readable initials string is unchanged", initialsMeta.PinyinInitials == "wan",
            initialsMeta.PinyinInitials);
        // 同一字段内的多个 CJK 段：bigram 组之间插边界词元，避免跨段拼短语。
        Assert("v15: segment boundary token", Analyzer.Analyze("你好，世界").InitialsBigrams == "nh # sj",
            Analyzer.Analyze("你好，世界").InitialsBigrams);
        Assert("v15: literal lyrics initials bigrams ignore the unigram switch",
            Analyzer.Analyze("我爱你", includeUnigrams: false).InitialsBigrams == "wa an",
            Analyzer.Analyze("我爱你", includeUnigrams: false).InitialsBigrams);
        // 拉丁 / 数字段不再进首字母列（设计文档 §4.2），但词法 / 拼音列照旧。
        var latinOnly = Analyzer.Analyze("Hello World");
        Assert("v15: latin-only text has an empty initials column", latinOnly.PinyinInitials.Length == 0
            && latinOnly.InitialsBigrams.Length == 0,
            $"[{latinOnly.PinyinInitials}]/[{latinOnly.InitialsBigrams}]");
        var mixed = Analyzer.Analyze("周杰伦Jay2010");
        Assert("v15: mixed sources keep only CJK bigrams in the initials column",
            mixed.PinyinInitials == "zjl" && mixed.InitialsBigrams == "zj jl",
            $"[{mixed.PinyinInitials}]/[{mixed.InitialsBigrams}]");
        Assert("v15: latin and numeric words still reach the lexical and pinyin columns",
            mixed.Tokens.Contains("jay") && mixed.Pinyin.Contains("jay"),
            $"{mixed.Tokens} / {mixed.Pinyin}");
        // 查询侧首字母仍是人类可读串（高亮 / explain 依赖它），bigram 只在编译分支内生成。
        Assert("v15: query-side initials stay a readable string", Analyzer.AnalyzeQuery("你中").PinyinInitials == "nz",
            Analyzer.AnalyzeQuery("你中").PinyinInitials);

        // P4 查询侧连写全拼切分（设计文档 §4.2）：woaini → wo ai ni
        Assert("AnalyzeQuery joined woaini", Pinyin(Analyzer.AnalyzeQuery("woaini")) == "wo ai ni",
            Pinyin(Analyzer.AnalyzeQuery("woaini")));
        Assert("AnalyzeQuery joined woai", Pinyin(Analyzer.AnalyzeQuery("woai")) == "wo ai",
            Pinyin(Analyzer.AnalyzeQuery("woai")));
        Assert("AnalyzeQuery joined zhaoliying", Pinyin(Analyzer.AnalyzeQuery("zhaoliying")) == "zhao li ying",
            Pinyin(Analyzer.AnalyzeQuery("zhaoliying")));
        Assert("AnalyzeQuery joined xiaoai", Pinyin(Analyzer.AnalyzeQuery("xiaoai")) == "xiao ai",
            Pinyin(Analyzer.AnalyzeQuery("xiaoai")));
        Assert("AnalyzeQuery joined wanzg is not split", Pinyin(Analyzer.AnalyzeQuery("wanzg")) == "wanzg",
            Pinyin(Analyzer.AnalyzeQuery("wanzg")));
        Assert("AnalyzeQuery English hello is not split", Pinyin(Analyzer.AnalyzeQuery("hello")) == "hello",
            Pinyin(Analyzer.AnalyzeQuery("hello")));
        // 英文过度切分门控（P4 修复）：最长优先结果含单字母音节 → 整体拒绝。
        Assert("AnalyzeQuery English banana is not split", Pinyin(Analyzer.AnalyzeQuery("banana")) == "banana",
            Pinyin(Analyzer.AnalyzeQuery("banana")));
        Assert("AnalyzeQuery English adele is not split", Pinyin(Analyzer.AnalyzeQuery("adele")) == "adele",
            Pinyin(Analyzer.AnalyzeQuery("adele")));
        Assert("AnalyzeQuery English rodeo is not split", Pinyin(Analyzer.AnalyzeQuery("rodeo")) == "rodeo",
            Pinyin(Analyzer.AnalyzeQuery("rodeo")));
        // 末音节单字母被门控拒绝（旧行为 wo a）。
        Assert("AnalyzeQuery woa is not split at a single-letter syllable", Pinyin(Analyzer.AnalyzeQuery("woa")) == "woa",
            Pinyin(Analyzer.AnalyzeQuery("woa")));
        Assert("AnalyzeQuery wan is a single syllable and is not split", Pinyin(Analyzer.AnalyzeQuery("wan")) == "wan",
            Pinyin(Analyzer.AnalyzeQuery("wan")));
        Assert("AnalyzeQuery keeps 'wo ai ni' with spaces unchanged", Pinyin(Analyzer.AnalyzeQuery("wo ai ni")) == "wo ai ni",
            Pinyin(Analyzer.AnalyzeQuery("wo ai ni")));
        Assert("AnalyzeQuery joined input stays a single lexical token", string.Join(' ', Analyzer.AnalyzeQuery("woaini").Lexical) == "woaini",
            string.Join(' ', Analyzer.AnalyzeQuery("woaini").Lexical));
        // 索引侧 Analyze 词元输出不变（连写不切分）；v4 的版本递增来自拼音/繁简改走 ToolGood。
        Assert("Analyze on the index side does not split woaini", Analyzer.Analyze("woaini").Pinyin == "woaini",
            Analyzer.Analyze("woaini").Pinyin);

                // ---- 词级多音字消歧（v4，ToolGood.Words）----
        Assert("polyphones: 重庆 -> chong qing", Analyzer.Analyze("重庆").Pinyin == "chong qing",
            Analyzer.Analyze("重庆").Pinyin);
        Assert("polyphones: 重庆 gives the initials cq", Analyzer.Analyze("重庆").PinyinInitials == "cq",
            Analyzer.Analyze("重庆").PinyinInitials);
        Assert("polyphones: 银行 -> yin hang", Analyzer.Analyze("银行").Pinyin == "yin hang",
            Analyzer.Analyze("银行").Pinyin);
        Assert("polyphones: 一行 -> yi xing", Analyzer.Analyze("一行").Pinyin == "yi xing",
            Analyzer.Analyze("一行").Pinyin);
        Assert("polyphones: 单田芳 -> dan tian fang", Analyzer.Analyze("单田芳").Pinyin == "dan tian fang",
            Analyzer.Analyze("单田芳").Pinyin);
        Assert("pinyin ü -> v (女 -> nv)", Analyzer.Analyze("女").Pinyin == "nv",
            Analyzer.Analyze("女").Pinyin);
        // 切分确定性：同输入重复调用结果一致。
        Assert("AnalyzeQuery splitting is deterministic", Pinyin(Analyzer.AnalyzeQuery("woaini")) == Pinyin(Analyzer.AnalyzeQuery("woaini")));

        // ---- NFKC 逐字符兼容折叠（v2） ----
        Assert("NFKC: ﬁ → fi", Analyzer.Analyze("\uFB01").Tokens == "fi", Analyzer.Analyze("\uFB01").Tokens);
        Assert("NFKC: ① → 1", Analyzer.Analyze("\u2460").Tokens == "1", Analyzer.Analyze("\u2460").Tokens);
        Assert("NFKC: Ⅻ → xii", Analyzer.Analyze("\u216B").Tokens == "xii", Analyzer.Analyze("\u216B").Tokens);
        Assert("NFKC: ＡＢＣ → abc", Analyzer.Analyze("\uFF21\uFF22\uFF23").Tokens == "abc",
            Analyzer.Analyze("\uFF21\uFF22\uFF23").Tokens);
        Assert("NFKC: the ideographic space U+3000 -> separator", Analyzer.Analyze("a\u3000b").Tokens == "a b",
            Analyzer.Analyze("a\u3000b").Tokens);
        // 兼容表意字：U+FA12（晴）→ U+6674（晴）；U+F900（豈）→ NFKC → U+8C48 → 繁转简 → 岂
        Assert("NFKC: the compatibility ideograph U+FA12 -> 晴", Analyzer.Analyze("\uFA12").Tokens == "晴",
            Analyzer.Analyze("\uFA12").Tokens);
        Assert("NFKC: the compatibility ideograph U+FA12 gives the pinyin qing", Analyzer.Analyze("\uFA12").Pinyin == "qing",
            Analyzer.Analyze("\uFA12").Pinyin);
        Assert("NFKC plus traditional to simplified: U+F900 -> 岂", Analyzer.Analyze("\uF900").Tokens == "岂",
            Analyzer.Analyze("\uF900").Tokens);
        // 查询侧同构：ﬁ 折叠后与 fi 命中同一词元。
        Assert("NFKC query-side isomorphism: ﬁ == fi",
            string.Join(' ', Analyzer.AnalyzeQuery("\uFB01").Lexical)
                == string.Join(' ', Analyzer.AnalyzeQuery("fi").Lexical));

        // ---- NFKC 全范围折叠（v3）：非 BMP / 星平面兼容字符 ----
        Assert("NFKC non-BMP: 𝑨 (U+1D400) -> a", Analyzer.Analyze("\U0001D400").Tokens == "a",
            Analyzer.Analyze("\U0001D400").Tokens);
        Assert("NFKC non-BMP: 𝗔 (U+1D5D4) -> a", Analyzer.Analyze("\U0001D5D4").Tokens == "a",
            Analyzer.Analyze("\U0001D5D4").Tokens);
        Assert("NFKC non-BMP: 𝟎 (U+1D7CE) -> 0", Analyzer.Analyze("\U0001D7CE").Tokens == "0",
            Analyzer.Analyze("\U0001D7CE").Tokens);
        Assert("NFKC non-BMP: 𝟏𝟐 -> 12", Analyzer.Analyze("\U0001D7CF\U0001D7D0").Tokens == "12",
            Analyzer.Analyze("\U0001D7CF\U0001D7D0").Tokens);
        Assert("NFKC non-BMP query-side isomorphism: 𝑨 == a",
            string.Join(' ', Analyzer.AnalyzeQuery("\U0001D400").Lexical)
                == string.Join(' ', Analyzer.AnalyzeQuery("a").Lexical),
            string.Join(' ', Analyzer.AnalyzeQuery("\U0001D400").Lexical));
        // 非法 UTF-16（孤立代理）不崩溃：EnumerateRunes 以 U+FFFD 替代，整串折叠为空词元。
        Assert("NFKC: a lone surrogate does not crash", Analyzer.Analyze("\uD83D").Tokens.Length == 0,
            Analyzer.Analyze("\uD83D").Tokens);

        // ---- 去音符号折叠（T1-5，v10）----
        Assert("accent: Beyoncé → beyonce", Analyzer.Analyze("Beyonc\u00E9").Tokens == "beyonce",
            Analyzer.Analyze("Beyonc\u00E9").Tokens);
        Assert("accent: the decomposed form e+U+0301 -> beyonce",
            Analyzer.Analyze("Beyonce\u0301").Tokens == "beyonce",
            Analyzer.Analyze("Beyonce\u0301").Tokens);
        Assert("accent: query-side isomorphism Beyoncé == Beyonce",
            string.Join(' ', Analyzer.AnalyzeQuery("Beyonc\u00E9").Lexical)
                == string.Join(' ', Analyzer.AnalyzeQuery("Beyonce").Lexical),
            string.Join(' ', Analyzer.AnalyzeQuery("Beyonc\u00E9").Lexical));
        Assert("accent: ñ / ü / ā", Analyzer.Analyze("Se\u00F1or \u00FCber \u0101").Tokens == "senor uber a",
            Analyzer.Analyze("Se\u00F1or \u00FCber \u0101").Tokens);
        // 无规范分解的字母保持原样（已知限制：不额外维护手写映射）。
        Assert("accent: ł and ø stay as they are", Analyzer.Analyze("\u0141\u00F3d\u017A").Tokens == "\u0142odz",
            Analyzer.Analyze("\u0141\u00F3d\u017A").Tokens);
        Assert("the accent table is non-empty", HanziData.AccentEntryCount > 400,
            HanziData.AccentEntryCount.ToString());

        // ---- 异体字补齐（T1-7，v11）：日文新字体 → 简体，索引 / 查询双端同表 ----
        Assert("variant: 鉄道 -> 铁道", Analyzer.Analyze("鉄道").Tokens == "铁道 铁 道",
            Analyzer.Analyze("鉄道").Tokens);
        Assert("variant: 絵 -> 绘", Analyzer.Analyze("絵").Tokens == "绘",
            Analyzer.Analyze("絵").Tokens);
        Assert("variant: 広島 -> 广岛", Analyzer.Analyze("広島").Tokens == "广岛 广 岛",
            Analyzer.Analyze("広島").Tokens);
        Assert("variant: 楽園 -> 乐园", Analyzer.Analyze("楽園").Tokens == "乐园 乐 园",
            Analyzer.Analyze("楽園").Tokens);
        Assert("variant: 銀河鉄道 and 银河铁道 produce the same tokens",
            string.Join(' ', Analyzer.AnalyzeQuery("銀河鉄道").Lexical)
                == string.Join(' ', Analyzer.AnalyzeQuery("银河铁道").Lexical),
            string.Join(' ', Analyzer.AnalyzeQuery("銀河鉄道").Lexical));
        Assert("the variant table is non-empty", HanziData.VariantEntryCount > 1000,
            HanziData.VariantEntryCount.ToString());

        // ---- 英文过度切分门控（v4：已删除 data/en_blocklist.tsv 英文残留阻断表）----
        // 短同形词按取舍不拦截（长度 <6，与 mama(妈妈)/women(我们) 无法区分）。
        Assert("short homograph: panda -> pan da (not blocked)", Pinyin(Analyzer.AnalyzeQuery("panda")) == "pan da",
            Pinyin(Analyzer.AnalyzeQuery("panda")));
        Assert("short homograph: women -> wo men (not blocked)", Pinyin(Analyzer.AnalyzeQuery("women")) == "wo men",
            Pinyin(Analyzer.AnalyzeQuery("women")));
        Assert("short homograph: mama -> ma ma (not blocked)", Pinyin(Analyzer.AnalyzeQuery("mama")) == "ma ma",
            Pinyin(Analyzer.AnalyzeQuery("mama")));
        // 删除阻断表后的已知取舍：长度 ≥6 的英文词不再被拦截，会按音节切分。
        Assert("no blocklist: aiding -> ai ding", Pinyin(Analyzer.AnalyzeQuery("aiding")) == "ai ding",
            Pinyin(Analyzer.AnalyzeQuery("aiding")));
        Assert("no blocklist: shanghai -> shang hai", Pinyin(Analyzer.AnalyzeQuery("shanghai")) == "shang hai",
            Pinyin(Analyzer.AnalyzeQuery("shanghai")));
        // 真·连写全拼不受影响。
        Assert("joined full pinyin zhaoliying is still split", Pinyin(Analyzer.AnalyzeQuery("zhaoliying")) == "zhao li ying",
            Pinyin(Analyzer.AnalyzeQuery("zhaoliying")));

        // 内嵌数据表可加载且非空。
        Assert("the NFKC table is non-empty", HanziData.CompatibilityEntryCount > 2000,
            HanziData.CompatibilityEntryCount.ToString());

        // ---- Unihan 释义查询扩展表（T1，2000 行级）----
        Assert("the hanzi2en gloss table is non-empty", HanziData.GlossHanziToEnEntryCount > 20000,
            HanziData.GlossHanziToEnEntryCount.ToString());
        Assert("gloss en2hanzi: love includes 爱(7231)",
            HanziData.TryGetGlossHanzi("love", out var loveCodes)
                && loveCodes.Contains(0x7231),
            "miss");
        Assert("gloss hanzi2en: 爱(7231) includes love",
            HanziData.TryGetGlossWords(0x7231, out var aiWords)
                && aiWords.Contains("love"),
            "miss");
        Assert("gloss en2hanzi: a miss returns false",
            !HanziData.TryGetGlossHanzi("zzzznotaword", out _));

        // ---- 查询侧跨语言候选（T1）----
        var loveQuery = Analyzer.AnalyzeQuery("love");
        Assert("AnalyzeQuery('love') CrossLingual includes 爱",
            loveQuery.CrossLingual.Contains("爱"), string.Join('|', loveQuery.CrossLingual));
        var aiQuery = Analyzer.AnalyzeQuery("爱");
        Assert("AnalyzeQuery('爱') CrossLingual includes love",
            aiQuery.CrossLingual.Contains("love"), string.Join('|', aiQuery.CrossLingual));
        // 索引侧不改：Analyze 不受释义扩展影响（同词元输出），且无 CrossLingual 概念。
        Assert("index-side Analyze('love') has no cross-lingual side effects",
            Analyzer.Analyze("love").Tokens == "love", Analyzer.Analyze("love").Tokens);
        // 预算：长查询候选不超过 CrossLingualBudget。
        var many = Analyzer.AnalyzeQuery("love like hate big small new old good bad");
        Assert("the CrossLingual budget is at most 32", many.CrossLingual.Count <= Analyzer.CrossLingualBudget,
            many.CrossLingual.Count.ToString());
        // T2-8 固化参数（2026-11-11 实测）：单词候选 ≤ 8（生成表侧 EN2HANZI_MAX），
        // 典型 3 词查询不触及总预算 32；只有 ≥4 个英文词的长查询才截断。
        Assert("CrossLingual single-word candidates are at most 8", loveQuery.CrossLingual.Count <= 8,
            loveQuery.CrossLingual.Count.ToString());
        var threeWords = Analyzer.AnalyzeQuery("love dream moon");
        Assert("a 3-word CrossLingual query does not reach the budget",
            threeWords.CrossLingual.Count < Analyzer.CrossLingualBudget,
            threeWords.CrossLingual.Count.ToString());
        // T2-8 噪音修复：kDefinition 解析不得再产出序数后缀碎片（13th → th）。
        var xin = Analyzer.AnalyzeQuery("心");
        Assert("CJK gloss candidates contain no ordinal fragments",
            !xin.CrossLingual.Contains("th") && !xin.CrossLingual.Contains("nd")
                && !xin.CrossLingual.Contains("st") && !xin.CrossLingual.Contains("rd"),
            string.Join('|', xin.CrossLingual));
    }

    private static void RunVectorFile(string path)
    {
        Console.WriteLine($"-- {Path.GetFileName(path)}");
        var fileName = Path.GetFileName(path);
        // `query*.tsv` 走查询侧（AnalyzeQuery，含连写全拼切分）；其余走索引侧（Analyze）。
        var querySide = fileName.StartsWith("query", StringComparison.Ordinal);
        foreach (var raw in File.ReadAllLines(path, Encoding.UTF8))
        {
            var line = raw.TrimEnd('\r');
            if (line.Length == 0 || line[0] == '#') continue;

            var cols = line.Split('\t');
            var input = cols.Length > 0 ? cols[0] : string.Empty;
            var expectedTokens = cols.Length > 1 ? cols[1] : "*";
            var expectedPinyin = cols.Length > 2 ? cols[2] : "*";
            var expectedInitials = cols.Length > 3 ? cols[3] : "*";

            var label = $"{fileName} [{input}]";
            if (querySide)
            {
                var query = Analyzer.AnalyzeQuery(input);
                Compare($"{label} tokens", string.Join(' ', query.Lexical), expectedTokens);
                Compare($"{label} pinyin", string.Join(' ', query.Pinyin), expectedPinyin);
                Compare($"{label} initials", query.PinyinInitials ?? string.Empty, expectedInitials);
            }
            else
            {
                var result = Analyzer.Analyze(input);
                Compare($"{label} tokens", result.Tokens, expectedTokens);
                Compare($"{label} pinyin", result.Pinyin, expectedPinyin);
                Compare($"{label} initials", result.PinyinInitials, expectedInitials);
            }
        }
    }

    /// <summary>查询侧全拼音节串（空格分隔），供断言复用。</summary>
    private static string Pinyin(QueryTokens query) => string.Join(' ', query.Pinyin);

    private static void Compare(string label, string actual, string expected)
    {
        if (expected == "*" || actual == expected)
        {
            _pass++;
            return;
        }
        _fail++;
        Console.WriteLine($"FAIL {label}");
        Console.WriteLine($"     expected: [{expected}]");
        Console.WriteLine($"     actual  : [{actual}]");
    }

    private static void Assert(string name, bool ok, string? detail = null)
    {
        if (ok)
        {
            _pass++;
            return;
        }
        _fail++;
        Console.WriteLine($"FAIL {name}{(detail is null ? "" : $" ({detail})")}");
    }

    /// <summary>供其它测试文件（EndToEnd）复用的断言入口。</summary>
    public static void Check(string name, bool ok, string? detail = null) => Assert(name, ok, detail);

    /// <summary>
    /// **已知缺口**：要求当前尚未成立（S0 负例对照基线）。不增加 FAIL，只记录；
    /// 若行为已经修好（<paramref name="met"/> 为 true），自动记为 PASS 并提示可以清掉标记。
    /// </summary>
    public static void KnownGap(string name, bool met, string detail)
    {
        if (met)
        {
            _pass++;
            Console.WriteLine($"PASS {name} (the gap is gone, the KNOWN-GAP marker can be removed)");
            return;
        }
        _knownGap++;
        Console.WriteLine($"KNOWN-GAP {name} ({detail})");
    }

    /// <summary>当前无法断言的条目（缺 plan / explain / scope=lyrics 等）；只记录，不伪造期望。</summary>
    public static void Blocked(string name, string reason)
    {
        _blocked++;
        Console.WriteLine($"BLOCKED {name} ({reason})");
    }

    /// <summary>定位向量目录：参数 &gt; 输出目录旁 &gt; 向上查找 tests/vectors。</summary>
    private static string? ResolveVectorsDir(string[] args)
    {
        if (args.Length > 0 && Directory.Exists(args[0])) return args[0];

        var beside = Path.Combine(AppContext.BaseDirectory, "vectors");
        if (Directory.Exists(beside)) return beside;

        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null)
        {
            var candidate = Path.Combine(dir.FullName, "vectors");
            if (Directory.Exists(candidate)) return candidate;
            dir = dir.Parent;
        }
        return null;
    }
}
