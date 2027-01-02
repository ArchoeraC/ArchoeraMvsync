// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Text;
using Archoera.Lyrics;

namespace Archoera.Indexer.Tests;

internal static partial class EndToEnd
{
    /* ------------------------------------------------------------------ */
    /* .lrc 目录清单缓存（O(曲目 × 目录条目) → O(曲目 + 目录条目)）          */
    /* ------------------------------------------------------------------ */

    /// <summary>
    /// 侧车目录清单缓存的语义：命中 / 大小写不敏感 / 确定性取文件名序最小者 /
    /// 三类侧车（主 · trans · romaji）/ 目录内容变动后立即可见 / 显式清空缓存。
    /// </summary>
    private static void SidecarDirectoryCache(string root)
    {
        var dir = Path.Combine(root, "sidecar-cache");
        Directory.CreateDirectory(dir);
        var audio = Path.Combine(dir, "song.mp3");

        LrcReader.ResetDirectoryCache();
        Program.Check("lrc cache: an empty directory has no sidecar", LrcReader.FindSidecar(audio) is null,
            LrcReader.FindSidecar(audio) ?? "(null)");

        // 主侧车（小写）+ 显式分层侧车：一次目录枚举后应三类都能解析
        var main = Path.Combine(dir, "song.lrc");
        var trans = Path.Combine(dir, "song.TRANS.LRC"); // 大小写不敏感
        var romaji = Path.Combine(dir, "song.romaji.lrc");
        File.WriteAllText(main, "[00:01.00]原文\n", new UTF8Encoding(false));
        File.WriteAllText(trans, "译文\n", new UTF8Encoding(false));
        File.WriteAllText(romaji, "yi wen\n", new UTF8Encoding(false));
        LrcReader.ResetDirectoryCache();

        var layers = LrcReader.Read(audio);
        Program.Check("lrc cache: the main sidecar hits", layers.Exists && layers.Text == "原文", layers.Text);
        Program.Check("lrc cache: the translation layer hits", layers.Translation == "译文", layers.Translation);
        Program.Check("lrc cache: the transliteration layer hits", layers.Romaji == "yi wen", layers.Romaji);

        // 同名多份（仅大小写 / 名字序不同）→ 取文件名序（Ordinal）最小者，确定性
        var dupUpper = Path.Combine(dir, "SONG.lrc");
        var dupLower = Path.Combine(dir, "Song.lrc");
        File.WriteAllText(dupUpper, "[00:01.00]大写\n", new UTF8Encoding(false));
        File.WriteAllText(dupLower, "[00:01.00]小写\n", new UTF8Encoding(false));
        LrcReader.ResetDirectoryCache();
        // Ordinal 序：'S'(0x53) < 's'(0x73)，且 'O'(0x4F) < 'o'(0x6F) → SONG.lrc 胜出
        Program.Check("lrc cache: same-name files pick the smallest ordinal", LrcReader.FindSidecar(audio) == dupUpper,
            Path.GetFileName(LrcReader.FindSidecar(audio) ?? "(null)"));

        // 新增侧车且**目录 mtime 前进**（显式推进，避免依赖 FS 时间粒度）→ 缓存失效、立即可见
        var added = Path.Combine(dir, "added.mp3");
        Program.Check("lrc cache: a new track starts without a sidecar", LrcReader.FindSidecar(added) is null);
        var addedLrc = Path.Combine(dir, "added.lrc");
        File.WriteAllText(addedLrc, "[00:01.00]新增\n", new UTF8Encoding(false));
        Directory.SetLastWriteTimeUtc(dir, Directory.GetLastWriteTimeUtc(dir).AddSeconds(2));
        Program.Check("lrc cache: visible once the directory mtime changes", LrcReader.FindSidecar(added) == addedLrc,
            Path.GetFileName(LrcReader.FindSidecar(added) ?? "(null)"));

        // 显式清空缓存（每次构建开始前调用）：清后仍能正确解析
        Program.Check("lrc cache: Reset returns the number of cleared entries", LrcReader.ResetDirectoryCache() >= 1);
        Program.Check("lrc cache: the main sidecar still hits after Reset", LrcReader.FindSidecar(audio) == dupUpper,
            Path.GetFileName(LrcReader.FindSidecar(audio) ?? "(null)"));

        // ---- BeginScan（扫描器入口）：本轮**信任**目录 mtime，但侧车**文件**仍逐个 stat ----
        var scanDir = Path.Combine(root, "sidecar-scan-scope");
        Directory.CreateDirectory(scanDir);
        var scanAudio = Path.Combine(scanDir, "s.mp3");
        var scanLrc = Path.Combine(scanDir, "s.lrc");
        File.WriteAllText(scanLrc, "[00:01.00]第一版\n", new UTF8Encoding(false));
        LrcReader.BeginScan();
        var first = LrcReader.Find(scanAudio);
        Program.Check("lrc scan scope: visible in the first run", first.Exists && first.Main == scanLrc,
            Path.GetFileName(first.Main ?? "(null)"));

        // 侧车**内容**改写（同名）：仍必须看到新 mtime/size —— 这是「信任目录 mtime」安全的前提
        var beforeMtime = first.Mtime;
        File.WriteAllText(scanLrc, "[00:01.00]第二版内容更长一点\n", new UTF8Encoding(false));
        File.SetLastWriteTimeUtc(scanLrc, DateTime.UtcNow.AddSeconds(5));
        var rewritten = LrcReader.Find(scanAudio);
        Program.Check("lrc scan scope: same-name rewrites still stat each file (the mtime advances)",
            rewritten.Mtime > beforeMtime && rewritten.Size != first.Size,
            $"{rewritten.Mtime}>{beforeMtime} size={rewritten.Size}/{first.Size}");

        // 本轮**新增**侧车：信任目录 mtime → 本轮不发现（与 scanner 对媒体文件的语义一致：
        // 扫描中途落盘的由下一轮发现）；下一轮 BeginScan 即可见
        var lateAudio = Path.Combine(scanDir, "late.mp3");
        Program.Check("lrc scan scope: a new track has no sidecar this run", !LrcReader.Find(lateAudio).Exists);
        var lateLrc = Path.Combine(scanDir, "late.lrc");
        File.WriteAllText(lateLrc, "[00:01.00]迟到\n", new UTF8Encoding(false));
        Program.Check("lrc scan scope: sidecars added this run do not apply until the next one (trusted directory semantics)",
            !LrcReader.Find(lateAudio).Exists, "(expected in the next run)");
        LrcReader.BeginScan();
        Program.Check("lrc scan scope: the next run sees a new sidecar", LrcReader.Find(lateAudio).Main == lateLrc,
            Path.GetFileName(LrcReader.Find(lateAudio).Main ?? "(null)"));
    }

    /* ------------------------------------------------------------------ */
    /* .lrc 编码 / 标签剥离                                                */
    /* ------------------------------------------------------------------ */

    private static void LrcReading(string root)
    {
        var dir = Path.Combine(root, "lrc");
        Directory.CreateDirectory(dir);
        var audio = Path.Combine(dir, "enc.mp3");
        var sidecar = Path.Combine(dir, "enc.LRC"); // 大小写不敏感
        File.WriteAllText(sidecar, "[00:01.00]第一行\n[ar:某人]\n\n[00:02.00]第二行\n", new UTF8Encoding(true));
        var read = LrcReader.Read(audio);
        Program.Check("lrc: exists", read.Exists);
        Program.Check("lrc: matched case-insensitively", LrcReader.FindSidecar(audio) is not null);
        Program.Check("lrc: tags are stripped", read.Text == "第一行\n第二行", read.Text.Replace("\n", "\\n"));
        Program.Check("lrc: line count==2", read.LineCount == 2, read.LineCount.ToString());
        Program.Check("lrc: size>0", read.Size > 0, read.Size.ToString());

        // UTF-16 LE（BOM）
        var audio16 = Path.Combine(dir, "u16.mp3");
        var sidecar16 = Path.Combine(dir, "u16.lrc");
        File.WriteAllText(sidecar16, "[00:01.00]你好世界\n", new UnicodeEncoding(bigEndian: false, byteOrderMark: true));
        var read16 = LrcReader.Read(audio16);
        Program.Check("lrc: UTF-16LE decoding", read16.Exists && read16.Text == "你好世界", read16.Text);

        // GBK / GB18030 双字节（无 BOM）：严格 UTF-8 失败 → 表解码。
        var audioGb = Path.Combine(dir, "gbk.mp3");
        var sidecarGb = Path.Combine(dir, "gbk.lrc");
        byte[] gbk =
        {
            0x5B, 0x30, 0x30, 0x3A, 0x30, 0x31, 0x2E, 0x30, 0x30, 0x5D, // [00:01.00]
            0xC4, 0xE3, 0xBA, 0xC3, 0xCA, 0xC0, 0xBD, 0xE7,             // 你好世界（GBK）
            0x0A,
        };
        File.WriteAllBytes(sidecarGb, gbk);
        var readGb = LrcReader.Read(audioGb);
        Program.Check("lrc: GBK decoding", readGb.Exists && readGb.Text == "你好世界", readGb.Text);

        // GBK 混排 ASCII 标签与中文，多行；标签剥离后应得中文文本。
        var audioGb2 = Path.Combine(dir, "gbk2.mp3");
        var sidecarGb2 = Path.Combine(dir, "gbk2.lrc");
        var gbk2 = new List<byte>();
        gbk2.AddRange(Encoding.ASCII.GetBytes("[by:test]\n[00:02.00]"));
        gbk2.AddRange(new byte[] { 0xC0, 0xB6, 0xCC, 0xEC, 0xB0, 0xD7, 0xD4, 0xC6 }); // 蓝天白云（GBK）
        gbk2.Add(0x0A);
        File.WriteAllBytes(sidecarGb2, gbk2.ToArray());
        var readGb2 = LrcReader.Read(audioGb2);
        Program.Check("lrc: mixed GBK decoding", readGb2.Exists && readGb2.Text == "蓝天白云", readGb2.Text);

        // 无侧车
        Program.Check("lrc: without a sidecar Exists=false", !LrcReader.Read(Path.Combine(dir, "none.mp3")).Exists);
    }

    /* ------------------------------------------------------------------ */
    /* 多语言层拆分（T0）：内嵌双语 / .trans.lrc / .romaji.lrc / 纯文本    */
    /* ------------------------------------------------------------------ */

    private static void MultilingualLayers(string root)
    {
        var db = Path.Combine(root, "layers.db");
        var index = Path.Combine(root, "layers-idx.db");
        var dir = Path.Combine(root, "layers");
        Directory.CreateDirectory(dir);

        var songB = Path.Combine(dir, "bilingual.mp3");   // 内嵌双语（同时间戳 3 行）
        var songC = Path.Combine(dir, "sidecar.mp3");      // 显式 .trans / .romaji 侧车
        var songD = Path.Combine(dir, "plain.mp3");        // 纯文本内嵌
        var songE = Path.Combine(dir, "notrans.mp3");      // 无译文
        var songH = Path.Combine(dir, "dual.mp3");         // 双语主 .lrc（同时间戳 3 行）
        var songDup = Path.Combine(dir, "dup.mp3");        // 内嵌 == 侧车（去重用例）
        var songOne = Path.Combine(dir, "one.mp3");        // 仅内嵌（对照组）

        CreateLibrary(db, generation: 1);
        using (var conn = Open(db))
        {
            InsertTrack(conn, "tB", songB, "双语", "[]", null,
                "[00:01.00]我爱你\n[00:01.00]I love you\n[00:01.00]wo ai ni\n"
                + "[00:02.00]再见\n[00:02.00]goodbye", 1);
            InsertTrack(conn, "tC", songC, "侧车", "[]", null, null, 2);
            InsertTrack(conn, "tD", songD, "纯文本", "[]", null, "只此一行原文", 3);
            InsertTrack(conn, "tE", songE, "无译文", "[]", null, "没有翻译", 4);
            InsertTrack(conn, "tH", songH, "双语LRC", "[]", null, null, 5);
            // 去重用例：tDUP 的内嵌与侧车**同一文本**；tONE 只有内嵌（同文本）——
            // 除侧车外两行完全一致，故 FTS 各列 token 数应逐列相同（去重生效）。
            InsertTrack(conn, "tDUP", songDup, "去重", "[]", null, "[00:02.00]相同歌词内容", 6);
            InsertTrack(conn, "tONE", songOne, "去重", "[]", null, "[00:02.00]相同歌词内容", 7);
        }

        File.WriteAllText(Path.Combine(dir, "dual.lrc"),
            "[00:01.00]你好世界\n[00:01.00]hello world\n[00:01.00]ni hao shi jie\n", new UTF8Encoding(false));

        // tC / tE / tH 的侧车文本由**扫描器写入 library.db**（索引器只读 DB）：
        // 原始文本保时间轴，索引器经共享 LrcReader.FromRawTexts 拆层。
        using (var conn = Open(db))
        {
            SetSidecar(conn, "tC",
                "[00:01.00]月亮代表我的心\n[00:02.00]轻轻地\n",
                "[00:01.00]The moon represents my heart\n[00:02.00]gently\n",
                "[00:01.00]yue liang dai biao wo de xin\n[00:02.00]qing qing de\n");
            SetSidecar(conn, "tE", "[00:01.00]没有翻译\n");
            SetSidecar(conn, "tH",
                "[00:01.00]你好世界\n[00:01.00]hello world\n[00:01.00]ni hao shi jie\n");
            // 与内嵌同文本（仅时间轴不同）→ 归一后相同 → 应只索引一份
            SetSidecar(conn, "tDUP", "[00:01.00]相同歌词内容\n");
        }

        var result = RunEngine(db, index, full: true, lrc: true);
        Program.Check("layer split: indexed==7", result.Indexed == 7, result.Indexed.ToString());

        // 内嵌与侧车**完全相同** → 只索引一份（真实曲库 126/151 首属这种情形，否则同一段
        // 文本在倒排里存两遍）。判定用 EraStore DocStore 的逐列 token 数：两行除
        // 侧车外完全一致，故去重生效时 12 列长度逐列相同（未去重则歌词 / 拼音列翻倍）。
        var dupSize = DocLengths(index, "tDUP");
        var oneSize = DocLengths(index, "tONE");
        Program.Check("dedup: with an embedded copy equal to the sidecar every column token count matches the embedded-only case",
            dupSize.Length == 12 && dupSize.SequenceEqual(oneSize),
            $"{string.Join(',', dupSize)} vs {string.Join(',', oneSize)}");

        // 内嵌双语（同时间戳 3 行）：原文 / 译文 / 音译分别入列，互不掺混。
        Program.Check("layer split: the embedded source 我爱你 hits the source column of tB",
            MatchContainsTrack(index, "{lyrics_tok} : \"我爱 爱你\"", "tB"));
        Program.Check("layer split: the embedded English translation love hits the translation column of tB",
            MatchContainsTrack(index, "{lyrics_tr_tok} : \"love\"", "tB"));
        Program.Check("layer split: the embedded romaji wo hits the transliteration column of tB",
            MatchContainsTrack(index, "{lyrics_rom_tok} : \"wo\"", "tB"));
        Program.Check("layer split: the source column excludes the translation love (no fallback)",
            !MatchContainsTrack(index, "{lyrics_tok} : \"love\"", "tB"));
        Program.Check("layer split: the translation column excludes the source 我",
            MatchCount(index, "{lyrics_tr_tok} : \"我\"") == 0);

        // 显式侧车：主 .lrc 原文入原文列；.trans.lrc / .romaji.lrc 各入对应层。
        Program.Check("sidecar: the main .lrc source 月亮 hits the source column of tC",
            MatchContainsTrack(index, "{lyrics_tok} : \"月亮\"", "tC"));
        Program.Check("sidecar: .trans.lrc moon hits the translation column of tC",
            MatchContainsTrack(index, "{lyrics_tr_tok} : \"moon\"", "tC"));
        Program.Check("sidecar: .romaji.lrc yue hits the transliteration column of tC",
            MatchContainsTrack(index, "{lyrics_rom_tok} : \"yue\"", "tC"));

        // 双语主 .lrc（同时间戳 3 行）：英文译文可被英文查询命中，罗马音命中音译列。
        Program.Check("bilingual .lrc: the source 你好 hits the source column of tH",
            MatchContainsTrack(index, "{lyrics_tok} : \"你好\"", "tH"));
        Program.Check("bilingual .lrc: the English translation hello hits the translation column of tH",
            MatchContainsTrack(index, "{lyrics_tr_tok} : \"hello\"", "tH"));
        Program.Check("bilingual .lrc: the romaji hao hits the transliteration column of tH",
            MatchContainsTrack(index, "{lyrics_rom_tok} : \"hao\"", "tH"));

        // 纯文本：整体入原文列；译文 / 音译层空。
        Program.Check("plain text: 只此 hits the source column of tD",
            MatchContainsTrack(index, "{lyrics_tok} : \"只此\"", "tD"));
        Program.Check("plain text: the translation column is empty",
            MatchCount(index, "{lyrics_tr_tok} : \"只此\"") == 0);

        // 无译文：原文命中；译文 / 音译层空。
        // 字面歌词层只入 bigram（T3.7），故表达式用 bigram 短语（不再含单字 unigram）。
        Program.Check("no translation: 没有翻译 hits the source column of tE",
            MatchContainsTrack(index, "{lyrics_tok} : \"没有 有翻 翻译\"", "tE"));
        Program.Check("no translation: the translation column is empty and tE does not hit",
            !MatchContainsTrack(index, "{lyrics_tr_tok} : \"没有 有翻 翻译\"", "tE"));

        // T1 素材就位（查询侧跨语言候选由 Dart 编译，这里验证索引内容可供召回）：
        // 英文词 love 的候选汉字含「爱」；英文查询经候选「爱」可命中含「爱」的中文内容（tB 原文）。
        Program.Check("T1 material: AnalyzeQuery('love') candidates include 爱",
            Analyzer.AnalyzeQuery("love").CrossLingual.Contains("爱"));
        Program.Check("T1 material: the candidate 爱 hits the source of tB",
            MatchContainsTrack(index, "{lyrics_tok} : \"爱\"*", "tB"));
        // 反向：汉字「爱」的英文释义词含 love；可命中含 love 的英文层（tB 译文）。
        Program.Check("T1 material: AnalyzeQuery('爱') candidates include love",
            Analyzer.AnalyzeQuery("爱").CrossLingual.Contains("love"));
        Program.Check("T1 material: the candidate love hits the translation of tB",
            MatchContainsTrack(index, "{lyrics_tr_tok} : \"love\"", "tB"));
    }

    private static void LyricsPreprocessIntegration(string root)
    {
        var work = Path.Combine(root, "lyrics-preprocess");
        Directory.CreateDirectory(work);
        var db = Path.Combine(work, "library.db");
        var index = Path.Combine(work, "search.db");
        var dir = Path.Combine(work, "m");
        Directory.CreateDirectory(dir);

        // 重复副歌（非相邻，验证「保序首现」与跨重复段的位置重排）。
        const string chorusLyrics = "副歌一句\n主歌一句\n副歌一句\n重复句\n副歌一句";
        var manyLines = string.Join('\n', Enumerable.Range(0, 4097).Select(i => "M" + i));
        var manyLineTranslations = string.Join('\n', Enumerable.Range(0, 4097).Select(i => "T" + i));
        var manyBytes = string.Join('\n', Enumerable.Range(0, 4096)
            .Select(i => new string('歌', 10) + i.ToString("D4")));

        CreateLibrary(db, generation: 1);
        using (var conn = Open(db))
        {
            InsertTrack(conn, "dup", Path.Combine(dir, "dup.mp3"), "副歌测试", "[]", null,
                chorusLyrics, 1);
            InsertTrack(conn, "normal", Path.Combine(dir, "normal.mp3"), "普通歌词", "[]", null,
                "晴天\n雨天", 2);
            InsertTrack(conn, "guardLines", Path.Combine(dir, "lines.mp3"), "行护栏", "[]", null,
                manyLines, 3);
            InsertTrack(conn, "guardBytes", Path.Combine(dir, "bytes.mp3"), "字节护栏", "[]", null,
                manyBytes, 4);
            // 同一曲的两层都超限：metric 记 2（层维度），warn 只记 1 次（曲目维度）。
            InsertTrack(conn, "multi", Path.Combine(dir, "multi.mp3"), "多层护栏", "[]", null,
                manyLines, 5);
            SetSidecar(conn, "multi", main: null, trans: manyLineTranslations);
        }

        // 捕获 stderr（无 sink 时的 Log 回退）验证「每曲最多 warn 一次」。
        var originalError = Console.Error;
        var log = new StringWriter();
        IndexerResult result;
        Console.SetError(log);
        try
        {
            result = RunEngine(db, index, full: true, options: new IndexerOptions { IndexLrc = true });
        }
        finally
        {
            Console.SetError(originalError);
        }

        Program.Check("preprocessing integration: all 5 tracks are indexed", result.Indexed == 5, result.Indexed.ToString());

        // ---- 去重：副歌 5 行 → 3 行；3 行共 8 个 bigram（3+3+2）----
        var dupLengths = DocLengths(index, "dup");
        Program.Check("preprocessing integration: a repeated chorus is indexed once (lyrics tokens = 8)",
            dupLengths[4] == 8, dupLengths[4].ToString());
        Program.Check("preprocessing integration: in-line phrases stay contiguous after deduplication",
            MatchContainsTrack(index, "{lyrics_tok} : \"副歌 歌一 一句\"", "dup"));
        Program.Check("preprocessing integration: first-seen order is kept (the verse precedes the repeated line)",
            MatchContainsTrack(index, "{lyrics_tok} : \"主歌 歌一 一句\"", "dup"));

        // ---- T3.7：字面歌词列无 unigram；元数据列仍有 ----
        Program.Check("preprocessing integration: lyrics columns no longer hold single-character unigrams",
            MatchCount(index, "{lyrics_tok} : \"句\"") == 0,
            MatchCount(index, "{lyrics_tok} : \"句\"").ToString());
        Program.Check("preprocessing integration: metadata columns still hold unigrams (the title 副)",
            MatchContainsTrack(index, "{title_tok} : \"副\"", "dup"));
        Program.Check("preprocessing integration: ordinary lyrics tokens are unchanged (晴天 plus 雨天 = 2 bigrams)",
            DocLengths(index, "normal")[4] == 2, DocLengths(index, "normal")[4].ToString());

        // ---- V6 护栏：逐层截断 + metric + 每曲一次 warn ----
        Program.Check("preprocessing integration: the metric is recorded 4 times per track and layer",
            result.LyricsTruncatedLayers == 4, result.LyricsTruncatedLayers.ToString());
        Program.Check("preprocessing integration: the metric reports 3 affected tracks",
            result.LyricsTruncatedTracks == 3, result.LyricsTruncatedTracks.ToString());
        Program.Check("preprocessing integration: the line guard truncates to 4096 lines (each line of letters and digits gives 2 tokens)",
            DocLengths(index, "guardLines")[4] == 8192,
            DocLengths(index, "guardLines")[4].ToString());
        Program.Check("preprocessing integration: the source and translation layers of one track truncate independently",
            DocLengths(index, "multi")[4] == 8192 && DocLengths(index, "multi")[5] == 8192,
            $"{DocLengths(index, "multi")[4]}/{DocLengths(index, "multi")[5]}");

        var captured = log.ToString();
        Program.Check("preprocessing integration: at most one warning per track (line guard)",
            Occurrences(captured, "track=guardLines") == 1,
            Occurrences(captured, "track=guardLines").ToString());
        Program.Check("preprocessing integration: at most one warning per track (byte guard)",
            Occurrences(captured, "track=guardBytes") == 1,
            Occurrences(captured, "track=guardBytes").ToString());
        Program.Check("preprocessing integration: several over-limit layers still warn once (multi)",
            Occurrences(captured, "track=multi") == 1,
            Occurrences(captured, "track=multi").ToString());
        Program.Check("preprocessing integration: healthy tracks never warn",
            Occurrences(captured, "track=dup") == 0
            && Occurrences(captured, "track=normal") == 0,
            captured);

        // ---- 结果 JSON：新增字段 additive（不改既有键） ----
        var resultJson = IndexerJson.Result(result);
        Program.Check("preprocessing integration: the result JSON contains lyricsTruncatedLayers and lyricsTruncatedTracks",
            resultJson.Contains("\"lyricsTruncatedLayers\":4", StringComparison.Ordinal)
            && resultJson.Contains("\"lyricsTruncatedTracks\":3", StringComparison.Ordinal)
            && resultJson.Contains("\"eraLiveDocs\":5", StringComparison.Ordinal),
            resultJson);
        var progressJson = IndexerJson.Progress(new IndexerProgress
        {
            LyricsTruncatedLayers = 4,
            LyricsTruncatedTracks = 3,
        });
        Program.Check("preprocessing integration: the progress JSON contains the truncation counts",
            progressJson.Contains("\"lyricsTruncatedLayers\":4", StringComparison.Ordinal)
            && progressJson.Contains("\"lyricsTruncatedTracks\":3", StringComparison.Ordinal),
            progressJson);

        // ---- library.db 源文本不变（片段 / 高亮读库原文） ----
        using (var conn = Open(db))
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = "SELECT lyrics FROM tracks WHERE id='dup'";
            var stored = cmd.ExecuteScalar() as string;
            Program.Check("preprocessing integration: library.db source rows are not rewritten",
                string.Equals(stored, chorusLyrics, StringComparison.Ordinal), stored ?? "(null)");
        }
    }

    private static int Occurrences(string text, string needle)
    {
        var count = 0;
        var index = 0;
        while ((index = text.IndexOf(needle, index, StringComparison.Ordinal)) >= 0)
        {
            count++;
            index += needle.Length;
        }
        return count;
    }

    /* ------------------------------------------------------------------ */
    /* T2-9 歌词罗马音生成（可选增强）                                     */
    /* ------------------------------------------------------------------ */

    /// <summary>
    /// 开关关闭：<c>lyrics_rom_tok</c> 只含 LRC 音译层（此处 tK 的整词 sora）。
    /// 开关开启：无音译层的日语歌词自动生成读音 bigram（tJ 的 空 → so or ra），
    /// 已有用户音译不被覆盖；开关变化触发全量重建；查询侧读音趟能命中生成列。
    /// </summary>
    private static void RomajiLyrics(string root)
    {
        var work = Path.Combine(root, "romaji");
        Directory.CreateDirectory(work);
        var db = Path.Combine(work, "library.db");
        var index = Path.Combine(work, "search.db");
        var dir = Path.Combine(work, "m");
        Directory.CreateDirectory(dir);

        CreateLibrary(db, generation: 1);
        using (var conn = Open(db))
        {
            // tJ：日语歌词（含假名、无音译层）→ 开启后应由「空」的读音 そら 生成 bigram。
            InsertTrack(conn, "tJ", Path.Combine(dir, "j.mp3"), "夜に駆ける", "[]", null, "空は青い", 1);
            // tK：带 LRC 音译层（整词 sora）→ 开启后也不得被生成内容覆盖。
            InsertTrack(conn, "tK", Path.Combine(dir, "k.mp3"), "Sidecar", "[]", null, null, 2);
            SetSidecar(conn, "tK", "[00:01.00]空\n", romaji: "[00:01.00]sora\n");
        }

        const string SoraPhrase = "{lyrics_rom_tok} : (\"so or ra\")";

        // ---- 默认关：不生成歌词读音 ----
        var off = RunEngine(db, index, full: true, options: new IndexerOptions { IndexLrc = true });
        Program.Check("lyrics romaji: disabled by default gives indexed==2", off.Indexed == 2, off.Indexed.ToString());
        Program.Check("lyrics romaji: disabled by default sets meta.romaji_lyrics==0",
            !ManifestHas(ReadManifest(index), EraStore.ManifestOptionsBits.RomajiLyrics));
        Program.Check("lyrics romaji: disabled by default generates no reading bigrams for tJ", MatchCount(index, SoraPhrase) == 0,
            MatchCount(index, SoraPhrase).ToString());
        Program.Check("lyrics romaji: disabled by default keeps the whole LRC transliteration word (tK)",
            MatchContainsTrack(index, "{lyrics_rom_tok} : \"sora\"", "tK"));

        // ---- 开启（增量请求也会因选项变化升级为全量）----
        var on = RunEngine(db, index, full: false,
            options: new IndexerOptions
            {
                IndexLrc = true,
                Pinyin = true,
                LyricsPinyin = true,
                RomajiLyrics = true,
            });
        Program.Check("lyrics romaji: toggling the flag triggers a full build", on.Full);
        Program.Check("lyrics romaji: enabled sets meta.romaji_lyrics==1",
            ManifestHas(ReadManifest(index), EraStore.ManifestOptionsBits.RomajiLyrics));
        Program.Check("lyrics romaji: the generated reading bigrams of tJ match", MatchContainsTrack(index, SoraPhrase, "tJ"));
        Program.Check("lyrics romaji: user transliterations are not overwritten (the whole word of tK remains)",
            MatchContainsTrack(index, "{lyrics_rom_tok} : \"sora\"", "tK"));
        var readingExpr = SearchQuery.CompileReading(Analyzer.AnalyzeQuery("sora"), metadata: false);
        Program.Check("lyrics romaji: the query-side reading pass hits the generated column",
            readingExpr is not null && MatchContainsTrack(index, readingExpr, "tJ"), readingExpr ?? "(null)");

        // ---- 再关闭：只写偏好，保留现有索引 ----
        var back = RunEngine(db, index, full: false, options: new IndexerOptions { IndexLrc = true });
        Program.Check("lyrics romaji: disabling does not force a rebuild", !back.Full, back.Full.ToString());
        Program.Check("lyrics romaji: the old index still hits the generated column (cleared only after a rebuild)",
            MatchContainsTrack(index, SoraPhrase, "tJ"));

        // 用户显式全量重建才清理生成内容。
        var drop = RunEngine(db, index, full: true, options: new IndexerOptions { IndexLrc = true });
        Program.Check("lyrics romaji: a manual full rebuild zeroes the bigrams", drop.Full
            && MatchCount(index, SoraPhrase) == 0, MatchCount(index, SoraPhrase).ToString());
    }
}
