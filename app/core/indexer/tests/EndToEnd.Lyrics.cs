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
        Program.Check("lrc 缓存: 空目录无侧车", LrcReader.FindSidecar(audio) is null,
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
        Program.Check("lrc 缓存: 主侧车命中", layers.Exists && layers.Text == "原文", layers.Text);
        Program.Check("lrc 缓存: 译文层命中", layers.Translation == "译文", layers.Translation);
        Program.Check("lrc 缓存: 音译层命中", layers.Romaji == "yi wen", layers.Romaji);

        // 同名多份（仅大小写 / 名字序不同）→ 取文件名序（Ordinal）最小者，确定性
        var dupUpper = Path.Combine(dir, "SONG.lrc");
        var dupLower = Path.Combine(dir, "Song.lrc");
        File.WriteAllText(dupUpper, "[00:01.00]大写\n", new UTF8Encoding(false));
        File.WriteAllText(dupLower, "[00:01.00]小写\n", new UTF8Encoding(false));
        LrcReader.ResetDirectoryCache();
        // Ordinal 序：'S'(0x53) < 's'(0x73)，且 'O'(0x4F) < 'o'(0x6F) → SONG.lrc 胜出
        Program.Check("lrc 缓存: 同名取 Ordinal 最小者", LrcReader.FindSidecar(audio) == dupUpper,
            Path.GetFileName(LrcReader.FindSidecar(audio) ?? "(null)"));

        // 新增侧车且**目录 mtime 前进**（显式推进，避免依赖 FS 时间粒度）→ 缓存失效、立即可见
        var added = Path.Combine(dir, "added.mp3");
        Program.Check("lrc 缓存: 新曲目初始无侧车", LrcReader.FindSidecar(added) is null);
        var addedLrc = Path.Combine(dir, "added.lrc");
        File.WriteAllText(addedLrc, "[00:01.00]新增\n", new UTF8Encoding(false));
        Directory.SetLastWriteTimeUtc(dir, Directory.GetLastWriteTimeUtc(dir).AddSeconds(2));
        Program.Check("lrc 缓存: 目录 mtime 变化后可见", LrcReader.FindSidecar(added) == addedLrc,
            Path.GetFileName(LrcReader.FindSidecar(added) ?? "(null)"));

        // 显式清空缓存（每次构建开始前调用）：清后仍能正确解析
        Program.Check("lrc 缓存: Reset 返回清理条目数", LrcReader.ResetDirectoryCache() >= 1);
        Program.Check("lrc 缓存: Reset 后主侧车仍命中", LrcReader.FindSidecar(audio) == dupUpper,
            Path.GetFileName(LrcReader.FindSidecar(audio) ?? "(null)"));

        // ---- BeginScan（扫描器入口）：本轮**信任**目录 mtime，但侧车**文件**仍逐个 stat ----
        var scanDir = Path.Combine(root, "sidecar-scan-scope");
        Directory.CreateDirectory(scanDir);
        var scanAudio = Path.Combine(scanDir, "s.mp3");
        var scanLrc = Path.Combine(scanDir, "s.lrc");
        File.WriteAllText(scanLrc, "[00:01.00]第一版\n", new UTF8Encoding(false));
        LrcReader.BeginScan();
        var first = LrcReader.Find(scanAudio);
        Program.Check("lrc 扫描域: 首轮可见", first.Exists && first.Main == scanLrc,
            Path.GetFileName(first.Main ?? "(null)"));

        // 侧车**内容**改写（同名）：仍必须看到新 mtime/size —— 这是「信任目录 mtime」安全的前提
        var beforeMtime = first.Mtime;
        File.WriteAllText(scanLrc, "[00:01.00]第二版内容更长一点\n", new UTF8Encoding(false));
        File.SetLastWriteTimeUtc(scanLrc, DateTime.UtcNow.AddSeconds(5));
        var rewritten = LrcReader.Find(scanAudio);
        Program.Check("lrc 扫描域: 同名改写仍逐个 stat（mtime 前进）",
            rewritten.Mtime > beforeMtime && rewritten.Size != first.Size,
            $"{rewritten.Mtime}>{beforeMtime} size={rewritten.Size}/{first.Size}");

        // 本轮**新增**侧车：信任目录 mtime → 本轮不发现（与 scanner 对媒体文件的语义一致：
        // 扫描中途落盘的由下一轮发现）；下一轮 BeginScan 即可见
        var lateAudio = Path.Combine(scanDir, "late.mp3");
        Program.Check("lrc 扫描域: 新曲目本轮无侧车", !LrcReader.Find(lateAudio).Exists);
        var lateLrc = Path.Combine(scanDir, "late.lrc");
        File.WriteAllText(lateLrc, "[00:01.00]迟到\n", new UTF8Encoding(false));
        Program.Check("lrc 扫描域: 本轮新增侧车不在本轮生效（信任目录语义）",
            !LrcReader.Find(lateAudio).Exists, "(应在下一轮可见)");
        LrcReader.BeginScan();
        Program.Check("lrc 扫描域: 下一轮可见新侧车", LrcReader.Find(lateAudio).Main == lateLrc,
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
        Program.Check("lrc: 存在", read.Exists);
        Program.Check("lrc: 大小写不敏感命中", LrcReader.FindSidecar(audio) is not null);
        Program.Check("lrc: 标签已剥离", read.Text == "第一行\n第二行", read.Text.Replace("\n", "\\n"));
        Program.Check("lrc: 行数==2", read.LineCount == 2, read.LineCount.ToString());
        Program.Check("lrc: size>0", read.Size > 0, read.Size.ToString());

        // UTF-16 LE（BOM）
        var audio16 = Path.Combine(dir, "u16.mp3");
        var sidecar16 = Path.Combine(dir, "u16.lrc");
        File.WriteAllText(sidecar16, "[00:01.00]你好世界\n", new UnicodeEncoding(bigEndian: false, byteOrderMark: true));
        var read16 = LrcReader.Read(audio16);
        Program.Check("lrc: UTF-16LE 解码", read16.Exists && read16.Text == "你好世界", read16.Text);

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
        Program.Check("lrc: GBK 解码", readGb.Exists && readGb.Text == "你好世界", readGb.Text);

        // GBK 混排 ASCII 标签与中文，多行；标签剥离后应得中文文本。
        var audioGb2 = Path.Combine(dir, "gbk2.mp3");
        var sidecarGb2 = Path.Combine(dir, "gbk2.lrc");
        var gbk2 = new List<byte>();
        gbk2.AddRange(Encoding.ASCII.GetBytes("[by:test]\n[00:02.00]"));
        gbk2.AddRange(new byte[] { 0xC0, 0xB6, 0xCC, 0xEC, 0xB0, 0xD7, 0xD4, 0xC6 }); // 蓝天白云（GBK）
        gbk2.Add(0x0A);
        File.WriteAllBytes(sidecarGb2, gbk2.ToArray());
        var readGb2 = LrcReader.Read(audioGb2);
        Program.Check("lrc: GBK 混排解码", readGb2.Exists && readGb2.Text == "蓝天白云", readGb2.Text);

        // 无侧车
        Program.Check("lrc: 无侧车 Exists=false", !LrcReader.Read(Path.Combine(dir, "none.mp3")).Exists);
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
        Program.Check("层拆分: indexed==7", result.Indexed == 7, result.Indexed.ToString());

        // 内嵌与侧车**完全相同** → 只索引一份（真实曲库 126/151 首属这种情形，否则同一段
        // 文本在倒排里存两遍）。判定用 EraStore DocStore 的逐列 token 数：两行除
        // 侧车外完全一致，故去重生效时 12 列长度逐列相同（未去重则歌词 / 拼音列翻倍）。
        var dupSize = DocLengths(index, "tDUP");
        var oneSize = DocLengths(index, "tONE");
        Program.Check("去重: 内嵌==侧车时逐列 token 数与仅内嵌完全一致",
            dupSize.Length == 12 && dupSize.SequenceEqual(oneSize),
            $"{string.Join(',', dupSize)} vs {string.Join(',', oneSize)}");

        // 内嵌双语（同时间戳 3 行）：原文 / 译文 / 音译分别入列，互不掺混。
        Program.Check("层拆分: 内嵌原文 '我爱你' 命中原文列 tB",
            MatchContainsTrack(index, "{lyrics_tok} : \"我爱 爱你\"", "tB"));
        Program.Check("层拆分: 内嵌英文译文 'love' 命中译文列 tB",
            MatchContainsTrack(index, "{lyrics_tr_tok} : \"love\"", "tB"));
        Program.Check("层拆分: 内嵌罗马音 'wo' 命中音译列 tB",
            MatchContainsTrack(index, "{lyrics_rom_tok} : \"wo\"", "tB"));
        Program.Check("层拆分: 原文列不含译文 'love'（不回退）",
            !MatchContainsTrack(index, "{lyrics_tok} : \"love\"", "tB"));
        Program.Check("层拆分: 译文列不含原文 '我'",
            MatchCount(index, "{lyrics_tr_tok} : \"我\"") == 0);

        // 显式侧车：主 .lrc 原文入原文列；.trans.lrc / .romaji.lrc 各入对应层。
        Program.Check("侧车: 主 .lrc 原文 '月亮' 命中原文列 tC",
            MatchContainsTrack(index, "{lyrics_tok} : \"月亮\"", "tC"));
        Program.Check("侧车: .trans.lrc 'moon' 命中译文列 tC",
            MatchContainsTrack(index, "{lyrics_tr_tok} : \"moon\"", "tC"));
        Program.Check("侧车: .romaji.lrc 'yue' 命中音译列 tC",
            MatchContainsTrack(index, "{lyrics_rom_tok} : \"yue\"", "tC"));

        // 双语主 .lrc（同时间戳 3 行）：英文译文可被英文查询命中，罗马音命中音译列。
        Program.Check("双语.lrc: 原文 '你好' 命中原文列 tH",
            MatchContainsTrack(index, "{lyrics_tok} : \"你好\"", "tH"));
        Program.Check("双语.lrc: 英文译文 'hello' 命中译文列 tH",
            MatchContainsTrack(index, "{lyrics_tr_tok} : \"hello\"", "tH"));
        Program.Check("双语.lrc: 罗马音 'hao' 命中音译列 tH",
            MatchContainsTrack(index, "{lyrics_rom_tok} : \"hao\"", "tH"));

        // 纯文本：整体入原文列；译文 / 音译层空。
        Program.Check("纯文本: '只此' 命中原文列 tD",
            MatchContainsTrack(index, "{lyrics_tok} : \"只此\"", "tD"));
        Program.Check("纯文本: 译文列为空",
            MatchCount(index, "{lyrics_tr_tok} : \"只此\"") == 0);

        // 无译文：原文命中；译文 / 音译层空。
        // 字面歌词层只入 bigram（T3.7），故表达式用 bigram 短语（不再含单字 unigram）。
        Program.Check("无译文: '没有翻译' 命中原文列 tE",
            MatchContainsTrack(index, "{lyrics_tok} : \"没有 有翻 翻译\"", "tE"));
        Program.Check("无译文: 译文列空（tE 不命中）",
            !MatchContainsTrack(index, "{lyrics_tr_tok} : \"没有 有翻 翻译\"", "tE"));

        // T1 素材就位（查询侧跨语言候选由 Dart 编译，这里验证索引内容可供召回）：
        // 英文词 love 的候选汉字含「爱」；英文查询经候选「爱」可命中含「爱」的中文内容（tB 原文）。
        Program.Check("T1 素材: AnalyzeQuery('love') 候选含 爱",
            Analyzer.AnalyzeQuery("love").CrossLingual.Contains("爱"));
        Program.Check("T1 素材: 候选 '爱' 命中 tB 原文",
            MatchContainsTrack(index, "{lyrics_tok} : \"爱\"*", "tB"));
        // 反向：汉字「爱」的英文释义词含 love；可命中含 love 的英文层（tB 译文）。
        Program.Check("T1 素材: AnalyzeQuery('爱') 候选含 love",
            Analyzer.AnalyzeQuery("爱").CrossLingual.Contains("love"));
        Program.Check("T1 素材: 候选 'love' 命中 tB 译文",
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

        Program.Check("预处理集成: 5 首全部索引", result.Indexed == 5, result.Indexed.ToString());

        // ---- 去重：副歌 5 行 → 3 行；3 行共 8 个 bigram（3+3+2）----
        var dupLengths = DocLengths(index, "dup");
        Program.Check("预处理集成: 重复副歌只索引一次（歌词 token = 8）",
            dupLengths[4] == 8, dupLengths[4].ToString());
        Program.Check("预处理集成: 去重后行内短语仍连续",
            MatchContainsTrack(index, "{lyrics_tok} : \"副歌 歌一 一句\"", "dup"));
        Program.Check("预处理集成: 首现顺序保留（主歌在重复句前）",
            MatchContainsTrack(index, "{lyrics_tok} : \"主歌 歌一 一句\"", "dup"));

        // ---- T3.7：字面歌词列无 unigram；元数据列仍有 ----
        Program.Check("预处理集成: 歌词列不再有单字 unigram",
            MatchCount(index, "{lyrics_tok} : \"句\"") == 0,
            MatchCount(index, "{lyrics_tok} : \"句\"").ToString());
        Program.Check("预处理集成: 元数据列仍有 unigram（标题「副」）",
            MatchContainsTrack(index, "{title_tok} : \"副\"", "dup"));
        Program.Check("预处理集成: 正常歌词 token 不变（晴天 + 雨天 = 2 bigram）",
            DocLengths(index, "normal")[4] == 2, DocLengths(index, "normal")[4].ToString());

        // ---- V6 护栏：逐层截断 + metric + 每曲一次 warn ----
        Program.Check("预处理集成: metric = (曲目, 层) 4 次",
            result.LyricsTruncatedLayers == 4, result.LyricsTruncatedLayers.ToString());
        Program.Check("预处理集成: metric = 受影响曲目 3 首",
            result.LyricsTruncatedTracks == 3, result.LyricsTruncatedTracks.ToString());
        Program.Check("预处理集成: 行护栏截到 4096 行（每行字母+数字=2 token）",
            DocLengths(index, "guardLines")[4] == 8192,
            DocLengths(index, "guardLines")[4].ToString());
        Program.Check("预处理集成: 同曲原文 + 译文两层独立截断",
            DocLengths(index, "multi")[4] == 8192 && DocLengths(index, "multi")[5] == 8192,
            $"{DocLengths(index, "multi")[4]}/{DocLengths(index, "multi")[5]}");

        var captured = log.ToString();
        Program.Check("预处理集成: 每曲最多 warn 一次（行护栏）",
            Occurrences(captured, "track=guardLines") == 1,
            Occurrences(captured, "track=guardLines").ToString());
        Program.Check("预处理集成: 每曲最多 warn 一次（字节护栏）",
            Occurrences(captured, "track=guardBytes") == 1,
            Occurrences(captured, "track=guardBytes").ToString());
        Program.Check("预处理集成: 多层超限只 warn 一次（multi）",
            Occurrences(captured, "track=multi") == 1,
            Occurrences(captured, "track=multi").ToString());
        Program.Check("预处理集成: 正常曲目不 warn",
            Occurrences(captured, "track=dup") == 0
            && Occurrences(captured, "track=normal") == 0,
            captured);

        // ---- 结果 JSON：新增字段 additive（不改既有键） ----
        var resultJson = IndexerJson.Result(result);
        Program.Check("预处理集成: 结果 JSON 含 lyricsTruncatedLayers/Tracks",
            resultJson.Contains("\"lyricsTruncatedLayers\":4", StringComparison.Ordinal)
            && resultJson.Contains("\"lyricsTruncatedTracks\":3", StringComparison.Ordinal)
            && resultJson.Contains("\"eraLiveDocs\":5", StringComparison.Ordinal),
            resultJson);
        var progressJson = IndexerJson.Progress(new IndexerProgress
        {
            LyricsTruncatedLayers = 4,
            LyricsTruncatedTracks = 3,
        });
        Program.Check("预处理集成: 进度 JSON 含截断计数",
            progressJson.Contains("\"lyricsTruncatedLayers\":4", StringComparison.Ordinal)
            && progressJson.Contains("\"lyricsTruncatedTracks\":3", StringComparison.Ordinal),
            progressJson);

        // ---- library.db 源文本不变（片段 / 高亮读库原文） ----
        using (var conn = Open(db))
        using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = "SELECT lyrics FROM tracks WHERE id='dup'";
            var stored = cmd.ExecuteScalar() as string;
            Program.Check("预处理集成: library.db 原文未被改写",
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
        Program.Check("歌词罗马音: 默认关 indexed==2", off.Indexed == 2, off.Indexed.ToString());
        Program.Check("歌词罗马音: 默认关 meta.romaji_lyrics==0",
            !ManifestHas(ReadManifest(index), EraStore.ManifestOptionsBits.RomajiLyrics));
        Program.Check("歌词罗马音: 默认关不生成 tJ 读音 bigram", MatchCount(index, SoraPhrase) == 0,
            MatchCount(index, SoraPhrase).ToString());
        Program.Check("歌词罗马音: 默认关 LRC 音译整词仍在（tK）",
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
        Program.Check("歌词罗马音: 开关变化触发全量", on.Full);
        Program.Check("歌词罗马音: 开启 meta.romaji_lyrics==1",
            ManifestHas(ReadManifest(index), EraStore.ManifestOptionsBits.RomajiLyrics));
        Program.Check("歌词罗马音: tJ 生成读音 bigram 可命中", MatchContainsTrack(index, SoraPhrase, "tJ"));
        Program.Check("歌词罗马音: 用户音译未被覆盖（tK 整词仍在）",
            MatchContainsTrack(index, "{lyrics_rom_tok} : \"sora\"", "tK"));
        var readingExpr = SearchQuery.CompileReading(Analyzer.AnalyzeQuery("sora"), metadata: false);
        Program.Check("歌词罗马音: 查询侧读音趟命中生成列",
            readingExpr is not null && MatchContainsTrack(index, readingExpr, "tJ"), readingExpr ?? "(null)");

        // ---- 再关闭：只写偏好，保留现有索引 ----
        var back = RunEngine(db, index, full: false, options: new IndexerOptions { IndexLrc = true });
        Program.Check("歌词罗马音: 关闭不强制重建", !back.Full, back.Full.ToString());
        Program.Check("歌词罗马音: 旧索引仍可命中生成列（重建后才会清）",
            MatchContainsTrack(index, SoraPhrase, "tJ"));

        // 用户显式全量重建才清理生成内容。
        var drop = RunEngine(db, index, full: true, options: new IndexerOptions { IndexLrc = true });
        Program.Check("歌词罗马音: 手动全量重建后 bigram 归零", drop.Full
            && MatchCount(index, SoraPhrase) == 0, MatchCount(index, SoraPhrase).ToString());
    }
}
