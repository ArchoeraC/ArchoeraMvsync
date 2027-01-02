// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using Archoera.Indexer.EraStore.Iterators;

namespace Archoera.Indexer.Tests;

internal static partial class EndToEnd
{
    /* ------------------------------------------------------------------ */
    /* 歌词层预处理（T3.5 去重 / T3.8 V6 护栏）与字面歌词去 unigram（T3.7） */
    /* ------------------------------------------------------------------ */

    /// <summary>
    /// 索引路径上的预处理语义：
    /// <list type="bullet">
    ///   <item>重复副歌只索引一次（token 数 = 去重后行数 × 每行 bigram 数）；</item>
    ///   <item>短语仍按行内 bigram 连续匹配（去重不改行内位置）；</item>
    ///   <item>V6 护栏逐层截断，metric = (曲目, 层) 数、warn 每曲一次；</item>
    ///   <item>字面歌词列无 unigram（元数据列仍有）；</item>
    ///   <item><c>library.db</c> 原文不被改写（片段 / 高亮读库）。</item>
    /// </list>
    /// </summary>
    /// <summary>
    /// 超长词条（&gt; <see cref="EraStore.EraFormat.MaxTermBytes"/>）不再丢弃，而是经
    /// <see cref="EraStore.TermCodec"/> 换成 <c>0x01 + MD5 hex</c> 的不透明词条后入库（S3）：
    /// 构建成功、计数为 0、同曲其余字段仍可检索，且**原长词本身仍能被查询命中**。
    ///
    /// v15（T3.9）：单行 300 字不再产出 300B 的首字母串——首字母列改为 2 字节 bigram，
    /// 超长只来自拉丁长词；用例同时锁住「bigram 化顺带消除了首字母超长风险」。
    /// </summary>
    private static void OversizeTermGuard(string root)
    {
        var work = Path.Combine(root, "oversize-term");
        var db = Path.Combine(work, "library.db");
        var index = Path.Combine(work, "search.db");
        var dir = Path.Combine(work, "m");
        Directory.CreateDirectory(dir);

        var longWord = new string('z', 300);   // 300B 拉丁词（> 255B）
        var longInitials = new string('爱', 300); // 单行 300 字 → v15 起是 2B bigram，不再超长

        CreateLibrary(db, generation: 1);
        using (var conn = Open(db))
        {
            InsertTrack(conn, "longWord", Path.Combine(dir, "lw.mp3"), "长词", "[]", null,
                longWord + "\n晴天", 1);
            InsertTrack(conn, "longInitials", Path.Combine(dir, "li.mp3"), "长首字母", "[]", null,
                longInitials, 2);
        }

        var result = RunEngine(db, index, full: true, lrc: false);
        var canonical = EraStore.TermCodec.Canonicalize(longWord);
        Program.Check("oversized terms: the build succeeds and both tracks are indexed", result.Indexed == 2, result.Indexed.ToString());
        Program.Check("oversized terms: oversizeTokens == 0 (hashed instead of dropped)",
            result.OversizeTokens == 0, result.OversizeTokens.ToString());
        Program.Check("oversized terms: the normalized term is in the lyrics dictionary",
            MatchContainsTrack(index, "{lyrics_tok} : " + SearchQuery.Quote(canonical), "longWord"),
            canonical);
        // 直接拼原始词条（绕过 Quote 的规范化）验证词典里**没有** 300B 原文键。
        Program.Check("oversized terms: the raw 300B term is not in the dictionary",
            !MatchContainsTrack(index, "{lyrics_tok} : \"" + longWord + "\"", "longWord"),
            "raw 300B term found");
        Program.Check("oversized terms: querying the raw 300B term hits the track (production query path)",
            SessionHit(index, db, longWord, "longWord"));
        Program.Check("oversized terms: initials bigrams of the long-initials track are indexed normally",
            MatchContainsTrack(index, "{initials_lyrics_tok} : \"aa\"", "longInitials"),
            "aa not found");
        Program.Check("oversized terms: the other terms of the track are still searchable",
            MatchContainsTrack(index, "{lyrics_tok} : \"晴天\"", "longWord"),
            "晴天 not found");
        Program.Check("oversized terms: a plain query still hits the track (production query path)",
            SessionHit(index, db, "晴天", "longWord"));
        Program.Check("oversized terms: the result JSON keeps its additive fields",
            IndexerJson.Result(result).Contains("\"oversizeTokens\":", StringComparison.Ordinal),
            IndexerJson.Result(result));
        var stats = EraStore.IndexStats.Collect(EraDir(index));
        Program.Check("oversized terms: stats still work (2 tracks, 0 dead rows)",
            stats.Docs == 2 && stats.DeadDocs == 0, $"{stats.Docs}/{stats.DeadDocs}");
    }

    /* ------------------------------------------------------------------ */
    /* 生产路径派生转写层免位置（S2）                                      */
    /* ------------------------------------------------------------------ */

    /// <summary>
    /// 生产路径只在**显式音译层**免位置（S2 修正，2026-11-26）：
    /// <see cref="IndexerEngine"/> 全量 / 增量使用 <see cref="EraStore.BuildDefaults"/>，
    /// 其中只有 <c>LyricsRomanization</c>；<c>PinyinLyrics</c> / <c>PinyinMeta</c> 必须
    /// 保留位置（5k qbench eval 证明拼音短语降级为 AND 会显著掉 P@1 / NDCG）。
    /// </summary>
    private static void ProductionRomanizationNoPositions(string root)
    {
        var work = Path.Combine(root, "production-no-pos");
        Directory.CreateDirectory(work);
        var db = Path.Combine(work, "library.db");
        var index = Path.Combine(work, "search.db");
        var dir = Path.Combine(work, "m");
        Directory.CreateDirectory(dir);

        // t0 的音译 / 拼音里 qing 与 tian 相邻；t1 故意插两个音节，用来证明
        // 无位置音译的短语降级为 AND，而拼音短语仍按位置精确匹配。
        CreateLibrary(db, generation: 1);
        using (var conn = Open(db))
        {
            InsertTrack(conn, "np0", Path.Combine(dir, "np0.mp3"), "晴天", "[]", null, "晴天", 1000);
            InsertTrack(conn, "np1", Path.Combine(dir, "np1.mp3"), "雨天", "[]", null, "晴爱你天", 2000);
        }
        using (var conn = Open(db))
        {
            SetSidecar(conn, "np0", "[00:01.00]晴天\n", romaji: "[00:01.00]qing tian\n");
            SetSidecar(conn, "np1", "[00:01.00]晴爱你天\n", romaji: "[00:01.00]qing ai ni tian\n");
        }

        var result = RunEngine(db, index, full: true,
            options: new IndexerOptions
            {
                IndexLrc = true,
                Pinyin = true,
                LyricsPinyin = true,
                RomajiLyrics = true,
            });
        Program.Check("prod positionless: indexed==2", result.Indexed == 2, result.Indexed.ToString());
        Program.Check("prod positionless: the romaji option is on",
            ManifestHas(ReadManifest(index), EraStore.ManifestOptionsBits.RomajiLyrics));

        Program.Check("prod positionless: BuildDefaults only includes the lyrics romanization layer",
            EraStore.BuildDefaults.NoPositionFields.SequenceEqual(new[]
            {
                EraStore.FieldId.LyricsRomanization,
            }),
            string.Join(',', EraStore.BuildDefaults.NoPositionFields));

        var sawRoman = false;
        var sawPinyinLyrics = false;
        var sawPinyinMeta = false;
        var sawRomanPhrase = false;
        var sawPinyinPhrase = false;

        using var reader = new EraStore.StoreReader(EraFile(index));
        foreach (var seg in reader.OpenPerSegment())
        {
            if (seg.Dict.TryFind(EraStore.FieldId.LyricsRomanization, "qing", out var roman))
            {
                sawRoman = true;
                Program.Check("prod positionless: LyricsRomanization terms have flags bit0=0",
                    !roman.HasPositions, $"flags=0x{roman.Flags:X2}");
                var cursor = seg.Postings.Open(roman.PostOffset, roman.Df);
                Program.Check("prod positionless: the LyricsRomanization cursor has HasPositions=false",
                    cursor.Next() && !cursor.HasPositions,
                    $"hasPos={cursor.HasPositions} tf={cursor.CurrentTf}");
                if (PhraseDocs(seg, EraStore.FieldId.LyricsRomanization, "qing", "tian",
                        out var positioned) is { } docs)
                {
                    sawRomanPhrase = true;
                    Program.Check("prod positionless: the lyrics romanization phrase qing tian degrades to AND (doc0 and doc1, Positioned=false)",
                        docs == "0,1" && !positioned, $"{docs}/{positioned}");
                }
            }

            if (seg.Dict.TryFind(EraStore.FieldId.PinyinLyrics, "qing", out var pinyinLyrics))
            {
                sawPinyinLyrics = true;
                Program.Check("prod positionless: PinyinLyrics still carries positions",
                    pinyinLyrics.HasPositions, $"flags=0x{pinyinLyrics.Flags:X2}");
                var cursor = seg.Postings.Open(pinyinLyrics.PostOffset, pinyinLyrics.Df);
                Program.Check("prod positionless: the PinyinLyrics cursor has HasPositions=true",
                    cursor.Next() && cursor.HasPositions,
                    $"hasPos={cursor.HasPositions} tf={cursor.CurrentTf}");
                if (PhraseDocs(seg, EraStore.FieldId.PinyinLyrics, "qing", "tian",
                        out var positioned) is { } docs)
                {
                    sawPinyinPhrase = true;
                    Program.Check("prod positionless: lyrics pinyin phrases still check adjacency (only doc0, Positioned=true)",
                        docs == "0" && positioned, $"{docs}/{positioned}");
                }
            }

            if (seg.Dict.TryFind(EraStore.FieldId.PinyinMeta, "qing", out var pinyinMeta))
            {
                sawPinyinMeta = true;
                var cursor = seg.Postings.Open(pinyinMeta.PostOffset, pinyinMeta.Df);
                Program.Check("prod positionless: PinyinMeta still carries positions (phrase accuracy does not regress)",
                    pinyinMeta.HasPositions && cursor.Next() && cursor.HasPositions,
                    $"flags=0x{pinyinMeta.Flags:X2} hasPos={cursor.HasPositions}");
            }
        }

        Program.Check("prod positionless: both fields appear in the dictionary", sawRoman && sawPinyinLyrics,
            $"roman={sawRoman} pinyinLyrics={sawPinyinLyrics}");
        Program.Check("prod positionless: metadata pinyin still carries positions", sawPinyinMeta, sawPinyinMeta.ToString());
        Program.Check("prod positionless: romanization degradation and pinyin positions are both covered",
            sawRomanPhrase && sawPinyinPhrase, $"roman={sawRomanPhrase} pinyin={sawPinyinPhrase}");

        var verify = EraStore.IndexVerifier.Verify(EraFile(index));
        Program.Check("prod positionless: IndexVerifier.Verify passes", verify.Ok,
            string.Join("; ", verify.Errors));
    }

    /// <summary>
    /// 在单段内跑 <c>qing tian</c> 短语：返回命中 doc 序列（找不到词条时 null）。
    /// <c>positioned</c> 是 <see cref="PhraseIter.Positioned"/> 的最终事实。
    /// </summary>
    private static string? PhraseDocs(
        EraStore.SegmentReaders seg, EraStore.FieldId field, string first, string second,
        out bool positioned)
    {
        positioned = true;
        if (!seg.Dict.TryFind(field, first, out _) || !seg.Dict.TryFind(field, second, out _))
            return null;

        var terms = new IDocIter[]
        {
            new TermIter(seg.Dict, seg.Postings, field, first),
            new TermIter(seg.Dict, seg.Postings, field, second),
        };
        using var phrase = new PhraseIter(terms, positioned: true);
        var docs = new List<int>();
        while (phrase.Next()) docs.Add(phrase.Current);
        positioned = phrase.Positioned;
        return string.Join(',', docs);
    }

    /// <summary>
    /// T3.4 V4：歌词首字母默认关。
    ///
    /// 默认：<c>initials_lyrics_tok</c> 无词条、Manifest 不写选项位 / 不宣称能力、
    /// 健康元数据报 false，但歌词**拼音**与元数据首字母照旧可召回；
    /// 开启：开关位翻转触发全量重建，列有词条、能力 / 健康元数据同步，查询命中；
    /// 再关闭：反向触发全量并清空歌词首字母。
    /// </summary>
    private static void InitialsLyricsOption(string root)
    {
        var work = Path.Combine(root, "initials-lyrics");
        Directory.CreateDirectory(work);
        var db = Path.Combine(work, "library.db");
        var index = Path.Combine(work, "search.db");
        var dir = Path.Combine(work, "m");
        Directory.CreateDirectory(dir);

        CreateLibrary(db, generation: 1);
        using (var conn = Open(db))
            InsertTrack(conn, "il1", Path.Combine(dir, "il1.mp3"), "测试", "[]", null, "我爱你中国", 1000);

        // v15：首字母列是相邻 bigram，整段查询写成短语。
        const string LyricsInitials = "{initials_lyrics_tok} : \"wa an nz zg\"";
        const string LyricsPinyin = "{pinyin_lyrics_tok} : \"wo ai ni\"";

        // ---- 默认关 ----
        var off = RunEngine(db, index, full: true,
            options: new IndexerOptions { Pinyin = true, LyricsPinyin = true });
        Program.Check("lyrics initials: disabled by default gives indexed==1", off.Indexed == 1, off.Indexed.ToString());
        var offManifest = ReadManifest(index);
        Program.Check("lyrics initials: disabled by default sets meta.initials_lyrics==0",
            !ManifestHas(offManifest, EraStore.ManifestOptionsBits.InitialsLyrics));
        Program.Check("lyrics initials: disabled by default does not advertise initials_lyrics",
            !offManifest.Capabilities.Contains(IndexCapabilities.InitialsLyrics),
            string.Join(',', offManifest.Capabilities));
        Program.Check("lyrics initials: disabled by default leaves initials_lyrics_tok empty",
            MatchCount(index, LyricsInitials) == 0, MatchCount(index, LyricsInitials).ToString());
        Program.Check("lyrics initials: disabled by default lyrics pinyin still recalls",
            MatchContainsTrack(index, LyricsPinyin, "il1"));
        Program.Check("lyrics initials: disabled by default leaves metadata initials unaffected",
            MatchContainsTrack(index, "{initials_meta_tok} : \"cs\"", "il1"));
        Program.Check("lyrics initials: disabled by default the query path misses the lyrics initials string",
            !SessionHit(index, db, "wanzg", "il1"));
        var offHealth = SearchApiJson.HealthReady(SearchSession.MetaFromManifest(offManifest));
        Program.Check("lyrics initials: disabled by default reports false in health metadata",
            offHealth.Contains("\"initialsLyrics\":false", StringComparison.Ordinal), offHealth);

        // ---- 开启（增量请求也会因选项变化升级为全量）----
        var on = RunEngine(db, index, full: false,
            options: new IndexerOptions
            {
                Pinyin = true,
                LyricsPinyin = true,
                InitialsLyrics = true,
            });
        Program.Check("lyrics initials: toggling the flag triggers a full rebuild", on.Full, $"full={on.Full}");
        var onManifest = ReadManifest(index);
        Program.Check("lyrics initials: enabled sets meta.initials_lyrics==1",
            ManifestHas(onManifest, EraStore.ManifestOptionsBits.InitialsLyrics));
        Program.Check("lyrics initials: enabled advertises the initials_lyrics capability",
            onManifest.Capabilities.Contains(IndexCapabilities.InitialsLyrics),
            string.Join(',', onManifest.Capabilities));
        Program.Check("lyrics initials: enabled fills the column",
            MatchContainsTrack(index, LyricsInitials, "il1"));
        Program.Check("lyrics initials: enabled queries hit the lyrics initials string",
            SessionHit(index, db, "wanzg", "il1"));
        var onHealth = SearchApiJson.HealthReady(SearchSession.MetaFromManifest(onManifest));
        Program.Check("lyrics initials: enabled reports true in health metadata",
            onHealth.Contains("\"initialsLyrics\":true", StringComparison.Ordinal), onHealth);

        // ---- 再关闭：只写偏好，保留现有索引 ----
        var back = RunEngine(db, index, full: false,
            options: new IndexerOptions { Pinyin = true, LyricsPinyin = true });
        Program.Check("lyrics initials: disabling does not force a rebuild", !back.Full, $"full={back.Full}");
        Program.Check("lyrics initials: the old index keeps its terms (cleared only after a rebuild)",
            MatchCount(index, LyricsInitials) > 0, MatchCount(index, LyricsInitials).ToString());

        // 用户显式全量重建才清空。
        var drop = RunEngine(db, index, full: true,
            options: new IndexerOptions { Pinyin = true, LyricsPinyin = true });
        Program.Check("lyrics initials: a manual full rebuild zeroes the column", drop.Full
            && MatchCount(index, LyricsInitials) == 0, MatchCount(index, LyricsInitials).ToString());
    }
}
