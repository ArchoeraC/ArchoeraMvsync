// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using Archoera.Lyrics;
using Archoera.Text;

namespace Archoera.Indexer;

public sealed partial class IndexerEngine
{
    /// <summary>阶段一脏曲项：轻量探测结果 + 已 stat 的 <c>.lrc</c> 供阶段二复用（免重复探测）。</summary>
    private sealed class DirtyTrack
    {
        public string Id { get; init; } = "";
        public string Path { get; init; } = "";
    }

    /* ------------------------------------------------------------------ */
    /* 分层分析                                                            */
    /* ------------------------------------------------------------------ */

    private static (DocTokens Tokens, int TruncatedLayers, IReadOnlyList<string> LyricLines) BuildTokens(
        TrackRecord track, IndexerOptions options, long generation)
    {
        // 「整首是否日文」由任一源含假名判定：真实日文曲库里歌手 / 专辑常是**纯汉字**
        // （米津玄師 / ヨルシカ），需借书目标题里的假名把整首标记为日文，才给这些纯汉字段查读音表。
        var hasKana = Japanese.ContainsKana(track.Title) || Japanese.ContainsKana(track.ArtistText)
            || Japanese.ContainsKana(track.AlbumText) || Japanese.ContainsKana(track.Lyrics)
            || Japanese.ContainsKana(Path.GetFileNameWithoutExtension(track.Path));
        // 读音（日 / 韩）属于元数据拼音能力的一部分：关闭元数据拼音时也不生成读音列。
        var japanese = options.Pinyin && hasKana;

        var title = Analyzer.Analyze(track.Title, japanese);
        var artist = Analyzer.Analyze(track.ArtistText, japanese);
        var album = Analyzer.Analyze(track.AlbumText, japanese);

        // 内嵌歌词可能本身是 LRC（含时间轴 / 多语言同时间戳行），与 .lrc 侧车**一致**
        // 走同一分层启发式（LrcReader.FromRawTexts）：原文 / 译文 / 音译分别入库。
        // 侧车文本来自 **library.db**（扫描器写入的原始文本，保时间轴），索引器不碰文件系统。
        var hasSidecar = options.IndexLrc &&
            (track.LrcText.Length > 0 || track.LrcTransText.Length > 0 || track.LrcRomajiText.Length > 0);

        // T4.2：先按 §5.6.2 给三层打分，再**每层只保留一份**（内嵌 vs 侧车取置信度高者，
        // 不拼接）。译文 / 音译按 §5.6.5 的配对规则判定（显式侧车 + 时间戳对齐）。
        var scored = LrcReader.ScoreLayers(
            track.Lyrics,
            hasSidecar ? track.LrcText : null,
            hasSidecar && track.LrcTransText.Length > 0 ? track.LrcTransText : null,
            hasSidecar && track.LrcRomajiText.Length > 0 ? track.LrcRomajiText : null);

        // 三个字面歌词层先经**同一**预处理（T3.5 去重 + T3.8 V6 护栏）再分析：
        //   · 去重键 = Analyzer.Normalize（与词元归一同一套语义），只在本层内去重；
        //   · 护栏 4096 行 / 128 KiB 逐层独立，超限截尾并计数（每曲最多 warn 一次）。
        // 段 / 高亮仍读 library.db 原文，本处只改**索引词元**。
        var originalLayer = LyricsPreprocess.Apply(scored.Original.Text);
        var translationLayer = LyricsPreprocess.Apply(scored.Translation.Text);
        var romajiLayer = LyricsPreprocess.Apply(scored.Romaji.Text);

        // 字面歌词层不产 unigram（T3.7）：单字歌词查询被查询侧列门控排除，unigram 只占体积。
        // 音译层同样按「字面歌词」处理：它通常是拉丁整词（本就不产 unigram），若含假名 / 谚文
        // 也只是用户提供的表层文本，没有理由保留单字倒排；生成的歌词读音（lyrics.Readings）
        // 属于派生列，仍由完整原文产出、不受影响。
        // 原文层仍按整首是否日文取读音；拼音 / 首字母 / 读音列都由完整文本派生，不受影响。
        var lyrics = Analyzer.Analyze(originalLayer.Text, japanese, includeUnigrams: false);
        var translation = Analyzer.Analyze(translationLayer.Text, includeUnigrams: false);
        var romaji = Analyzer.Analyze(romajiLayer.Text, includeUnigrams: false);
        // 歌词语音罗马音（T2-9 可选增强）：无 LRC 音译层时，用已算好的歌词读音 bigram 填充；
        // 有用户提供的音译整词时**不覆盖**。
        var lyricsRom = romaji.Tokens;
        var generatedRomaji = false;
        if (lyricsRom.Length == 0 && options.RomajiLyrics && hasKana && lyrics.Readings.Length > 0)
        {
            lyricsRom = lyrics.Readings;
            generatedRomaji = true;
        }
        var filename = Analyzer.Analyze(Path.GetFileNameWithoutExtension(track.Path), japanese);
        // 日文读音只索引元数据段（歌词读音不索引，见 DocTokens.ReadingMetaTok 说明）；
        // 同一串另存一份原文副本供兜底趟分档（T1-4，EraStore 词典不保存整段原文）。
        var reading = options.Pinyin ? CombineReadings(title, artist, album, filename) : "";

        // v5 歌词行摘要（Q1）的原料：**实际参与索引的**三个字面歌词层（原文 / 译文 /
        // 显式音译），取预处理（去重 + V6 护栏）之后的文本。生成的罗马音由读音派生，
        // 不是用户可搜的字面行，不参与摘要；重复行跨层由 LyricDigest.Build 去重。
        var lyricLines = new List<string>();
        CollectLines(originalLayer.Text, lyricLines);
        CollectLines(translationLayer.Text, lyricLines);
        CollectLines(romajiLayer.Text, lyricLines);

        // 每曲最多一条 warn：列出被截断的层与触发维度，便于定位病态歌词来源。
        var truncatedLayers = 0;
        var truncatedDetail = "";
        void NoteTruncated(string layer, LyricLayerText result)
        {
            if (!result.Truncated) return;
            truncatedLayers++;
            if (truncatedDetail.Length > 0) truncatedDetail += "; ";
            truncatedDetail += layer + "("
                + (result.TruncatedByLines ? $"{result.UniqueLines} lines > {LyricsPreprocess.MaxUniqueLines}" : "")
                + (result.TruncatedByLines && result.TruncatedByBytes ? ", " : "")
                + (result.TruncatedByBytes ? $"{result.DedupedBytes}B>{LyricsPreprocess.MaxUtf8Bytes}" : "")
                + ")";
        }
        NoteTruncated("original", originalLayer);
        NoteTruncated("translation", translationLayer);
        NoteTruncated("romaji", romajiLayer);
        if (truncatedLayers > 0)
        {
            Log.LogWarn("indexer",
                $"lyrics layer truncated (V6 guardrail, only indexed tokens affected): track={track.Id} {truncatedDetail}");
        }

        // T4.2：层置信度（每层 2 bit，DocStore v4 的 layer_conf）与来源位（flags bit3–7）。
        // 生成的罗马音（T2-9，来自原文读音）不是「LRC 音译层」，它从原文派生，因此**继承原文层
        // 置信度**（原文低 → 生成列也低）；读音趟本身不按置信度过滤，读音检索仍可用。
        var romajiConfidence = scored.Romaji.Confidence;
        var romajiSource = scored.Romaji.Source;
        if (generatedRomaji)
        {
            romajiConfidence = scored.Original.Confidence;
            romajiSource = LyricSource.Embedded;
        }

        var tokens = new DocTokens
        {
            TrackId = track.Id,
            LayerConf = EraStore.DocStoreReader.PackLayerConf(
                scored.Original.Confidence, scored.Translation.Confidence, romajiConfidence),
            LayerSourceBits = EraStore.DocStoreReader.PackLayerSources(
                scored.Original.Source, scored.Translation.Source, romajiSource),
            TitleTok = title.Tokens,
            ArtistTok = artist.Tokens,
            AlbumTok = album.Tokens,
            LyricsTok = lyrics.Tokens,
            LyricsTrTok = translation.Tokens,
            LyricsRomTok = lyricsRom,
            // 拼音 / 首字母**按元数据段与歌词段分列**（v4）：元数据查询（列过滤）才收得住。
            //
            // **文件名不进这两列**（精度审计 D-4）：文件名已被 <see cref="FilenameTok"/> 独立索引
            // （整词 + bigram），再混进拼音 / 首字母列会带来两重污染——
            // ① 文件名里的数字 / 序号（`t164` / `track01`）会产出 `t` / `164` 这类 token，
            //    单字母恰是「单字查询整库命中」的燃料（见 SearchQuery.InitialsBranch 门控）；
            // ② `01 - 某人 - 恨` 这类文件名会把标题之外的信息塞进首字母串，令首字母检索失真。
            // 去掉后「用文件名搜歌」仍完整可用（走 filename_tok）。
            PinyinMetaTok = options.Pinyin
                ? CombinePinyin(title, artist, album)
                : "",
            // 歌词拼音与元数据拼音独立：只由 LyricsPinyin 控制。
            PinyinLyricsTok = options.LyricsPinyin ? CombinePinyin(lyrics) : "",
            InitialsMetaTok = options.Pinyin
                ? CombineInitials(title, artist, album)
                : "",
            // 歌词首字母独立于拼音列（首字母来自 CJK 段，不需要拼音音节）。
            InitialsLyricsTok = options.InitialsLyrics ? CombineInitials(lyrics) : "",
            ReadingMetaTok = reading,
            ReadingText = reading,
            FilenameTok = filename.Tokens,
            IndexedMtime = track.Mtime,
            // 侧车锚点取 **DB 里的聚合值**（与阶段一脏集判定同源，避免索引侧与扫描侧各算一套）。
            IndexedLrcMtime = hasSidecar ? track.LrcMtime : 0,
            IndexedLrcSize = hasSidecar ? track.LrcSize : 0,
            IndexedGeneration = generation,
        };
        return (tokens, truncatedLayers, lyricLines);
    }

    /// <summary>把一个预处理后的歌词层按行加入摘要原料（空层 / 空行跳过）。</summary>
    private static void CollectLines(string layerText, List<string> lines)
    {
        if (layerText.Length == 0) return;
        foreach (var line in layerText.Split('\n'))
        {
            if (!string.IsNullOrWhiteSpace(line)) lines.Add(line);
        }
    }

    /// <summary>
    /// track id → 16 字节：32-hex 直接解码；非 hex 且 UTF-8 长度 ≤16 的短 id 零填充
    /// （标记为文本 id，查询时还原）；更长的非常规 id 退回 MD5（不可还原，仅防御）。
    /// </summary>
    internal static (byte[] Bytes, bool IsText) EncodeTrackId(string id)
    {
        if (id.Length == 32 && IsHex(id)) return (Convert.FromHexString(id), false);

        var utf8 = System.Text.Encoding.UTF8.GetBytes(id);
        if (utf8.Length <= EraStore.EraFormat.TrackIdBytes)
        {
            var padded = new byte[EraStore.EraFormat.TrackIdBytes];
            utf8.CopyTo(padded, 0);
            return (padded, true);
        }
        return (System.Security.Cryptography.MD5.HashData(utf8), false);

        static bool IsHex(string value)
        {
            foreach (var c in value)
            {
                if (!char.IsAsciiHexDigit(c)) return false;
            }
            return true;
        }
    }

    /// <summary>
    /// 把 <see cref="TrackRecord"/> + <see cref="DocTokens"/> 转成 EraStore 的
    /// <see cref="EraStore.AnalyzedDoc"/>。12 字段 token 串与 EraStore 的字段族一一对应。
    ///
    /// 词条硬上限（<see cref="EraStore.EraFormat.MaxTermBytes"/> = 255B）由
    /// <see cref="EraStore.TermCodec"/> 在写入前统一处理：超长单 token（超长无分隔拉丁词 /
    /// URL / 长串）换成不透明哈希词条（<c>0x01 + MD5 hex</c>，33B），查询侧走同一个 helper，
    /// 因此仍然可检索。词条不再丢弃，其余字段与整库构建也不受影响。
    /// </summary>
    private static EraStore.AnalyzedDoc BuildEraDoc(
        TrackRecord track, DocTokens tokens, IReadOnlyList<string> lyricLines)
    {
        string[] SplitTok(string s)
        {
            if (string.IsNullOrEmpty(s)) return Array.Empty<string>();
            var parts = s.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            for (var i = 0; i < parts.Length; i++)
                parts[i] = EraStore.TermCodec.Canonicalize(parts[i]);
            return parts;
        }

        var fields = new Dictionary<EraStore.FieldId, string[]>
        {
            { EraStore.FieldId.Title, SplitTok(tokens.TitleTok) },
            { EraStore.FieldId.Artist, SplitTok(tokens.ArtistTok) },
            { EraStore.FieldId.Album, SplitTok(tokens.AlbumTok) },
            { EraStore.FieldId.Filename, SplitTok(tokens.FilenameTok) },
            { EraStore.FieldId.Lyrics, SplitTok(tokens.LyricsTok) },
            { EraStore.FieldId.LyricsTranslation, SplitTok(tokens.LyricsTrTok) },
            { EraStore.FieldId.LyricsRomanization, SplitTok(tokens.LyricsRomTok) },
            { EraStore.FieldId.PinyinMeta, SplitTok(tokens.PinyinMetaTok) },
            { EraStore.FieldId.PinyinLyrics, SplitTok(tokens.PinyinLyricsTok) },
            { EraStore.FieldId.InitialsMeta, SplitTok(tokens.InitialsMetaTok) },
            { EraStore.FieldId.InitialsLyrics, SplitTok(tokens.InitialsLyricsTok) },
            { EraStore.FieldId.ReadingMeta, SplitTok(tokens.ReadingMetaTok) },
        };

        // tracks.id 是 32 字符 hex（MD5），转 16 字节；非 hex 的短 id（测试夹具 / 旧数据）
        // 以 UTF-8 零填充保存，并置文本标志位，查询时原样还原（生产恒为 hex，不占标志位）。
        var (trackBytes, textId) = EncodeTrackId(track.Id);
        // Rev：内容指纹（不是完整内容哈希，但 EraStore 只用于去重 / 判「文档内容变了」）。
        // T4.2 起把层置信度与来源位也计入——`layer_confidence` 属于文档内容，变化必须重写该曲
        // （§5.6.6）。
        var revInput = System.Text.Encoding.UTF8.GetBytes(
            track.Mtime + "|" + track.Path + "|" + tokens.TitleTok
            + "|" + tokens.LayerSourceBits + "|" + tokens.LayerConf);
        var rev = System.Security.Cryptography.MD5.HashData(revInput);

        // v6 元数据内容哈希（S6）：必须与阶段一探测用**同一份原始 DB 文本**（title 原文 /
        // artists JSON 原文 / album 原文），绝不能拿解析后的 ArtistText / AlbumText，
        // 否则构建值与探测值会漂移。NULL 已在读取侧折叠为空串。
        var metaHash = EraStore.MetaHash.Compute(track.Title, track.ArtistsRaw, track.AlbumRaw);

        byte flags = 0;
        if (tokens.LyricsTrTok.Length > 0) flags |= 1;
        if (tokens.LyricsRomTok.Length > 0) flags |= 2;
        if (textId) flags |= EraStore.DocStoreReader.FlagTextTrackId;
        flags |= tokens.LayerSourceBits;

        // title / artist / album 保存原文（片段 / explain 依赖）；DocStore v3 的归一列
        // （title_norm / artist_norm / album_norm）由 IndexBuilder.MakeRecord 统一生成（T3.11），
        // v4 的 layer_conf 由 BuildTokens 给出，单曲不再各写一份归一化规则。
        return new EraStore.AnalyzedDoc(
            trackBytes, rev, 0, flags, fields,
            track.Title, track.ArtistText, track.AlbumText,
            tokens.IndexedMtime, tokens.IndexedLrcMtime, tokens.IndexedLrcSize,
            tokens.LayerConf, lyricLines, metaHash);
    }

    /// <summary>
    /// 拼接内嵌层与侧车层文本（非空者以 <c>\n</c> 连接）；两者皆空返回空串。
    ///
    /// **归一后相同则只取一份**：真实曲库里内嵌歌词与同名 <c>.lrc</c> 常是同一份内容
    /// （实测 126/151 首归一后逐字相同），重复并入会让同一段文本在倒排里存两遍
    /// （体积 + bm25 词频翻倍）。只有**完全相同**才去重；部分重叠（例如侧车另带
    /// 「作词/作曲」行）仍按并集处理，不丢信息。
    /// </summary>
    internal static string JoinLayers(string embedded, string sidecar)
    {
        if (embedded.Length == 0) return sidecar;
        if (sidecar.Length == 0) return embedded;
        if (SameTextIgnoringWhitespace(embedded, sidecar)) return embedded;
        return embedded + "\n" + sidecar;
    }

    /// <summary>忽略空白（含换行 / 全角空格）的逐字符相等判定；不分配。</summary>
    private static bool SameTextIgnoringWhitespace(string a, string b)
    {
        int i = 0, j = 0;
        while (true)
        {
            while (i < a.Length && char.IsWhiteSpace(a[i])) i++;
            while (j < b.Length && char.IsWhiteSpace(b[j])) j++;
            if (i >= a.Length || j >= b.Length) return i >= a.Length && j >= b.Length;
            if (a[i] != b[j]) return false;
            i++;
            j++;
        }
    }

    /// <summary>
    /// 拼音列 = 各源的拼音音节（空格连接）。空串段自动跳过，避免多余空格。
    ///
    /// 调用方传入 title / artist / album（元数据）与 lyrics（歌词段），**不含文件名**——
    /// 文件名走独立的 <c>filename_tok</c> 列（见精度审计 D-4）。
    /// </summary>
    private static string CombinePinyin(params AnalysisResult[] sources)
    {
        var parts = new List<string>();
        foreach (var source in sources)
        {
            if (source.Pinyin.Length > 0) parts.Add(source.Pinyin);
        }
        return string.Join(' ', parts);
    }

    /// <summary>
    /// 读音列（**日文**）= 各源的读音罗马字 bigram（空格连接）。
    /// 空源自动跳过（纯中文曲库全部为空 → 列留空，零体积 / 零噪声）。
    /// </summary>
    private static string CombineReadings(params AnalysisResult[] sources)
    {
        var parts = new List<string>();
        foreach (var source in sources)
        {
            if (source.Readings.Length > 0) parts.Add(source.Readings);
        }
        return string.Join(' ', parts);
    }

    /// <summary>
    /// 首字母列 = 各源的首字母 **bigram**（T3.9），源与源之间用
    /// <see cref="Analyzer.InitialsBoundaryToken"/> 隔开。
    ///
    /// v3 起**独立列**：v2 把首字母串与全拼音节混在 <c>pinyin_tok</c>，导致首字母查询
    /// （`"wan"*`）命中拼音音节（完 / 万 / 晚…）——30k 语料实测命中 29985/30000、单条 56ms。
    /// 拆列后首字母只与首字母互比，命中集回归「真正含该首字母序列的短语」。
    ///
    /// v15 起列内是**相邻两两 bigram**（<c>wanzg</c> → <c>wa an nz zg</c>），段中间也能命中；
    /// 每段的 bigram 已在 <see cref="AnalysisResult.InitialsBigrams"/> 内用边界词元分好，
    /// 这里只需在字段之间补同一个边界词元：短语查询的相邻性被边界位置打断，
    /// title 末尾的 bigram 不能与 artist 开头的 bigram 拼成「假短语」。
    ///
    /// 调用方传入 title / artist / album（元数据）与 lyrics（歌词段），**不含文件名**：
    /// 文件名里的序号（`t164` / `track01`）会产出单字母 token，正是单字查询整库命中的燃料
    /// （见精度审计 D-4 与 <see cref="SearchQuery.MinInitialsBranchLength"/>）。
    /// </summary>
    private static string CombineInitials(params AnalysisResult[] sources)
    {
        var parts = new List<string>();
        foreach (var source in sources)
        {
            if (source.InitialsBigrams.Length == 0) continue;
            if (parts.Count > 0) parts.Add(Analyzer.InitialsBoundaryToken);
            parts.Add(source.InitialsBigrams);
        }
        return string.Join(' ', parts);
    }

    /// <summary>
    /// 曲库语言画像累加器。
    ///
    /// 只扫**索引内容列**（标题 / 歌手 / 专辑 / 文件名 / 歌词 / 译文 / 音译），
    /// **不扫**由它们派生的拼音 / 首字母 / 读音列——否则纯中文库会因拼音字母被误判为「含拉丁」，
    /// 中文歌的罗马字读音也会把纯英文库误判为「含日文」。
    ///
    /// 增量构建从旧画像起步（OR 语义）：删掉最后一首日文歌后位仍可能为 true，
    /// 但那只意味着「不裁剪兜底趟」，结果依旧正确，不需要为此做全库重算。
    /// </summary>
    private struct ScriptProfile
    {
        public bool Japanese;
        public bool Korean;
        public bool Han;
        public bool Latin;

        public static ScriptProfile FromManifest(EraStore.Manifest? manifest)
        {
            var bits = manifest?.OptionsBits ?? (EraStore.ManifestOptionsBits.HasJapanese
                | EraStore.ManifestOptionsBits.HasKorean
                | EraStore.ManifestOptionsBits.HasHan
                | EraStore.ManifestOptionsBits.HasLatin);
            bool Has(int bit) => (bits & bit) != 0;
            return new ScriptProfile
            {
                Japanese = Has(EraStore.ManifestOptionsBits.HasJapanese),
                Korean = Has(EraStore.ManifestOptionsBits.HasKorean),
                Han = Has(EraStore.ManifestOptionsBits.HasHan),
                Latin = Has(EraStore.ManifestOptionsBits.HasLatin),
            };
        }

        public void Add(DocTokens doc)
        {
            if (Japanese && Korean && Han && Latin) return;
            Scan(doc.TitleTok);
            Scan(doc.ArtistTok);
            Scan(doc.AlbumTok);
            Scan(doc.FilenameTok);
            Scan(doc.LyricsTok);
            Scan(doc.LyricsTrTok);
            Scan(doc.LyricsRomTok);
        }

        private void Scan(string text)
        {
            foreach (var ch in text)
            {
                if (!Han && ScriptRanges.IsCjk(ch)) Han = true;
                else if (!Japanese && ScriptRanges.IsKana(ch)) Japanese = true;
                else if (!Korean && ScriptRanges.IsHangul(ch)) Korean = true;
                else if (!Latin && ScriptRanges.IsLatinLetter(ch)) Latin = true;
            }
        }
    }
}
