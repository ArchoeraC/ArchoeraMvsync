// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

/// <summary>
/// FTS5 <c>MATCH</c> 表达式编译（**纯函数，无 IO，可单测**）。
///
/// 与旧 Dart 实现（<c>search_query.dart</c> / <c>search_cjk_fuzzy.dart</c>）逐字符等价：
/// 查询编译是搜索召回的核心规则，放在索引器内可让 Dart 只做 UI 调度与模型映射。
///
/// 语义：
/// <list type="bullet">
///   <item><b>词法支</b>：连续多个 CJK / 假名 / 谚文 bigram 合并为引号短语，其余逐个
///         <c>AND</c>；末词元为拉丁 / 数字且 ≥3 字符时加前缀 <c>*</c>。</item>
///   <item><b>拼音支</b>：单音节 ≥3 字符前缀；≥2 音节为相邻短语（位置无关的宽松形态与
///         模糊音扩展只在兜底趟 <see cref="CompilePinyinLoose"/> 中使用）。</item>
///   <item><b>首字母支</b>：CJK 段 / 用户键入的拉丁首字母串按相邻两两 bigram 匹配首字母列
///         （2 字符单词元 / ≥3 字符相邻短语）。</item>
///   <item><b>读音支</b>：拉丁 / 数字词元的字母 bigram 短语 <c>AND</c> 到读音列。</item>
///   <item><b>跨语言支</b>：候选逐个加引号后以 <c>OR</c> 组合（候选之间 OR）。</item>
///   <item><b>模糊支</b>：拉丁 / 数字词元展开编辑距离 ≤1 变体 OR 组，其余与主趟一致。</item>
/// </list>
/// 安全：所有词元都经 <see cref="Quote"/> 转义（内部 <c>"</c> 翻倍），杜绝 FTS5 语法错误与注入。
/// </summary>
internal static partial class SearchQuery
{
    /// <summary>元数据列过滤用的 FTS5 列集合（<c>scope=metadata</c>；不含歌词 / 译文 / 音译段）。</summary>
    public const string MetadataColumns =
        "title_tok artist_tok album_tok filename_tok pinyin_meta_tok initials_meta_tok reading_meta_tok";

    /// <summary>
    /// 歌词列过滤用的 FTS5 列集合（<c>scope=lyrics</c>）：原文 / 译文 / 音译 / 拼音 / 首字母。
    ///
    /// <para>FTS5 的 <c>{cols} : (expr)</c> 外过滤与表达式内部已有的列过滤**取交集**，
    /// 因此歌词趟可以复用元数据趟的编译结果，再统一收紧到歌词字段族。</para>
    /// </summary>
    public const string LyricsColumns =
        "lyrics_tok lyrics_tr_tok lyrics_rom_tok pinyin_lyrics_tok initials_lyrics_tok";

    /// <summary>索引里存放拼音的列集合。</summary>
    public const string PinyinColumns = "pinyin_meta_tok pinyin_lyrics_tok";

    /// <summary>索引里存放首字母的列集合。</summary>
    public const string InitialsColumns = "initials_meta_tok initials_lyrics_tok";

    /// <summary>
    /// 歌词首字母关闭（T3.4 V4 默认）时首字母支只扫的列集合。
    ///
    /// <para>此时 <c>initials_lyrics_tok</c> 在索引里是空列，把它留在列过滤里虽然
    /// 不改变结果（FTS5 对空列取并集），但会让 explain / 成本估算误以为歌词首字母
    /// 参与召回。按 Manifest 选项位收紧到元数据列，语义与「该能力不存在」一致。</para>
    /// </summary>
    public const string InitialsMetaColumns = "initials_meta_tok";

    /// <summary>
    /// 索引里存放读音的列集合：元数据读音（始终产出）+ 音译歌词列（LRC 音译整词，
    /// 或开启 T2-9「歌词罗马音生成」后的歌词读音 bigram）。
    ///
    /// 读音趟匹配的是**相邻 bigram 短语**，整词内容不会被 bigram 短语误命中；
    /// 反之用户键入整词时仍可命中整词。
    /// </summary>
    public const string ReadingColumns = "reading_meta_tok lyrics_rom_tok";

    /// <summary>用户可见文本列：歌名 / 歌手 / 专辑 / 文件名，不含派生转写列。</summary>
    public const string VisibleTextColumns = "title_tok artist_tok album_tok filename_tok";

    /// <summary>拉丁单字查询允许的列：可见文本 + 首字母（真实的首字母检索），不含拼音与歌词。</summary>
    public const string SingleCharLatinColumns =
        "title_tok artist_tok album_tok filename_tok initials_meta_tok";

    /// <summary>单次模糊编译的变体总数默认上限（防止长串 / 多词元生成巨型 MATCH）。</summary>
    public const int DefaultMaxFuzzyVariants = 500;

    /// <summary>单次中文容错的变体总数默认上限。</summary>
    public const int DefaultMaxCjkVariants = 200;

    /// <summary>CJK 子序列长度硬上限：超长（粘贴整段文本）放弃容错，避免 O(L²) 膨胀。</summary>
    public const int MaxCjkQueryLength = 64;

    /// <summary>
    /// 计划期收缩门槛（RP §3.5.7 / U4）：查询的**可见码点**数达到该值后只生成字面主趟，
    /// 不再生成丢词 / 拼音 / 读音 / 跨语言 / 容错 step——变体枚举与丢词子集都按长度组合增长，
    /// 粘贴整段歌词会把计划与表达式编译推到爆炸级。
    ///
    /// <para>这是**计划层**门槛，与请求层 200 码点截断（<c>SearchApiRequest.MaxQueryCodePoints</c>）
    /// 是两个独立约束，不得混用：请求层负责「载荷上限」，本门槛只决定「生成哪些趟」，
    /// 不改写查询文本。数值为初版策略上限，仍待回放校准。</para>
    /// </summary>
    public const int MaxPlanQueryCodePoints = 64;

    /// <summary>CJK 容错（删除 / 换位）的最小字数：两字删一字会退化成宽覆盖的单字查询。</summary>
    public const int MinCjkFuzzyLength = 3;

    /// <summary>拉丁模糊趟的最小词长：过短的词做编辑距离扩展只会引入高频噪声。</summary>
    public const int MinFuzzyWordLength = 3;

    /// <summary>typo2（Damerau ≤2，仅 recall@1）的最小词长（N22：3 字符词不启用）。</summary>
    public const int MinTypo2WordLength = 7;

    /// <summary>typo2 单次编译的变体上限（独立于 typo1，避免 recall@1 的表达式过大）。</summary>
    public const int DefaultMaxTypo2Variants = 200;

    /// <summary>首字母支的最小段长：单字母无法构成 bigram，且在真实曲库里过于稠密、不生成该支。</summary>
    public const int MinInitialsBranchLength = 2;

    /// <summary>跨语言释义支的最小 CJK 字数：单字释义极度发散，不生成「汉字 → 英文」候选。</summary>
    public const int MinCrossLingualCjkLength = 2;

    /// <summary>拼音宽松趟每次查询的变体总预算（跨音节累计）。</summary>
    public const int DefaultMaxPinyinVariants = 16;

    /// <summary>主趟读音支（拼音 / 首字母）的 CJK 字数下限。</summary>
    public const int ReadingBranchMinCjkLength = 2;

    /// <summary>末词前缀同时保留精确词，让 bm25 把字面命中排前（精确 ⊂ 前缀，不改变命中集合）。</summary>
    public static readonly bool PairExactWithPrefix = true;

    /// <summary>多词查询命中不足时允许丢词降级（仍是字面匹配，方向最安全）。</summary>
    public static readonly bool AllowDropTokens = true;

    /// <summary>单字查询限定在可见文本列，不扫歌词与派生转写列。</summary>
    public static readonly bool RequireMetadataForSingleChar = true;

    /// <summary>首字符不同的替换变体不生成（编辑距离只有 ≤1 一档，首错等价于 2 错）。</summary>
    public static readonly bool FirstCharTypoCostsTwo = true;

    /// <summary>拼音 / 拉丁词元加前缀 <c>*</c> 的最小长度。</summary>
    public const int MinPrefixTokenLength = 3;

    /// <summary>
    /// **单音节拼音前缀**（<see cref="PinyinBranch"/> 的 <c>*</c>）的最小长度（Q3）。
    ///
    /// <para>与 <see cref="MinPrefixTokenLength"/> 分开：后者是字面末词 / 模糊变体的前缀门槛，
    /// 本轮不动；本门槛只作用于「一个音节就是整个查询」的拼音支。3 字符完整音节
    /// （<c>wan</c> / <c>shi</c>）加前缀会扩到**另一个音节**（<c>wang</c> / <c>shine</c>），
    /// 5k 合成库实测 df 约翻倍（见 <c>docs/archive/local-search-indexer-t314-gate.md</c> Q3）；
    /// 但同一个门槛也是「边打边搜」3 字符部分拼音（<c>zho</c> → <c>zhong</c>）的召回来源，
    /// 默认保持 3，抬高门槛属产品决策。</para>
    /// </summary>
    public const int MinPinyinPrefixTokenLength = MinPrefixTokenLength;

    /// <summary>
    /// 把单个词元转义为 FTS5 双引号字符串（内部 <c>"</c> 翻倍）。
    ///
    /// <para>超长单 token 先经 <see cref="EraStore.TermCodec.Canonicalize"/> 换成与索引侧同源的
    /// 不透明词条（<c>0x01 + MD5 hex</c>），表达式解析器因而只会看到词典里真实存在的词条；
    /// 含空白的短语字符串（多个词条拼接）原样保留。</para>
    /// </summary>
    public static string Quote(string token)
        => "\"" + EraStore.TermCodec.Canonicalize(token).Replace("\"", "\"\"") + "\"";

    /// <summary>编译主趟表达式；无可匹配内容返回 <c>null</c>。</summary>
    /// <param name="lyricsInitials">
    /// 索引是否包含歌词首字母列（<see cref="StoreMeta.InitialsLyrics"/>）。默认
    /// <c>true</c> 保持纯编译 / 黄金向量调用方的旧行为；真实查询由计划编译器按
    /// Manifest 选项位传入。
    /// </param>
    /// <param name="includePrefix">
    /// 是否允许前缀 <c>*</c>（Q5）：由方案是否声明 <see cref="SchemeMatchers.Prefix"/>
    /// 决定。为 <c>false</c> 时主表达式**不含任何** <c>*</c>（末词前缀、单字前缀改写、
    /// 单音节拼音前缀全部关闭），让 <c>minimal@1</c> 真正只做精确匹配。
    /// 默认 <c>true</c> 保持既有调用方（黄金向量）字节不变。
    /// </param>
    /// <param name="minPinyinPrefixLength">
    /// 单音节拼音前缀的最小长度（Q3）；默认取 <see cref="MinPinyinPrefixTokenLength"/>。
    /// </param>
    public static string? CompileMatch(
        QueryTokens tokens, bool metadata, bool includeCrossLingual = false,
        bool lyricsInitials = true, bool includePrefix = true,
        int minPinyinPrefixLength = MinPinyinPrefixTokenLength)
    {
        var branches = new List<string>();
        Add(branches, LexicalBranch(tokens.Lexical, includePrefix));
        var singleChar = RestrictSingleCharToMetadata(tokens);
        if (!singleChar && AllowReadingBranch(tokens))
        {
            // 单字查询已由下面的列门控处理（拉丁单字经 initials_meta_tok 命中），
            // 这里只负责多字查询的拼音 / 首字母支。
            Add(branches, PinyinBranch(tokens, includePrefix, minPinyinPrefixLength));
            Add(branches, InitialsBranch(tokens, lyricsInitials));
            // 用户直接键入的首字母串（`wan` / `wanzg`）按 bigram 匹配首字母列（T3.9）。
            Add(branches, LatinInitialsBranch(tokens, lyricsInitials));
        }
        if (includeCrossLingual) Add(branches, CrossLingualBranch(tokens));
        if (singleChar)
        {
            if (branches.Count == 0) return null;
            var joined = string.Join(" OR ", branches);
            var columns = tokens.HasCjk ? VisibleTextColumns : SingleCharLatinColumns;
            return $"{{{columns}}} : ({joined})";
        }
        return JoinBranches(branches, metadata);
    }

    /// <summary>
    /// 读音支（拼音 / 首字母）是否允许进入主趟：CJK 输入产出的拼音是派生的，
    /// 单字查询没有必要再扩宽；只有拉丁输入或 CJK 字数达标时才允许。
    /// </summary>
    private static bool AllowReadingBranch(QueryTokens tokens)
        => !tokens.HasCjk || tokens.CjkCharCount >= ReadingBranchMinCjkLength;

    /// <summary>单字查询的列门控：只在查询恰好含一个可见字符时生效。</summary>
    private static bool RestrictSingleCharToMetadata(QueryTokens tokens)
        => RequireMetadataForSingleChar && tokens.VisibleCharCount == 1;

    private static string? JoinBranches(List<string> branches, bool metadata)
    {
        if (branches.Count == 0) return null;
        var joined = string.Join(" OR ", branches);
        if (metadata)
        {
            // 列过滤必须作用于「整个」表达式——FTS5 中 `col : a AND b` 只过滤 `a`。
            return $"{{{MetadataColumns}}} : ({joined})";
        }
        return branches.Count == 1 ? joined : $"({joined})";
    }

    private static void Add(List<string> branches, string? branch)
    {
        if (branch is not null) branches.Add(branch);
    }

    private static List<string> Clean(IReadOnlyList<string> terms)
    {
        var clean = new List<string>(terms.Count);
        foreach (var term in terms)
        {
            var trimmed = term.Trim();
            if (trimmed.Length > 0) clean.Add(trimmed);
        }
        return clean;
    }
}
