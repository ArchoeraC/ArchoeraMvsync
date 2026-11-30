// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer.Tests;

internal static partial class EndToEnd
{
    /// <summary>
    /// T3.9：首字母 bigram 召回（元数据列；歌词列由 <see cref="InitialsLyricsOption"/> 覆盖）。
    ///
    /// 用例矩阵：
    /// <list type="bullet">
    ///   <item>段中间两字（<c>nz</c>）可命中 —— 整段 token 时代只有前缀能命中；</item>
    ///   <item>整段（<c>wanzg</c>）/ 段首子串（<c>wan</c>）仍命中；</item>
    ///   <item>同一批 bigram 的乱序 / 非相邻排列不命中（短语而不是 AND）；</item>
    ///   <item>title 末尾 bigram 不能与 artist 开头 bigram 拼成假短语（边界词元）；</item>
    ///   <item>纯拉丁 / 数字标题不产生任何首字母词元。</item>
    /// </list>
    /// </summary>
    private static void InitialsBigramSearch(string root)
    {
        var work = Path.Combine(root, "initials-bigram");
        var db = Path.Combine(work, "library.db");
        var index = Path.Combine(work, "search.db");
        var dir = Path.Combine(work, "m");
        Directory.CreateDirectory(dir);

        CreateLibrary(db, generation: 1);
        using (var conn = Open(db))
        {
            InsertTrack(conn, "ib1", Path.Combine(dir, "ib1.mp3"), "我爱你中国",
                """[{"name":"李雷"}]""", null, null, 10);
            // nz 在段中间（an nz zb）——旧整段 token "anzb" 只能前缀命中。
            InsertTrack(conn, "ib2", Path.Combine(dir, "ib2.mp3"), "啊你中吧",
                """[{"name":"某某"}]""", null, null, 20);
            InsertTrack(conn, "ib3", Path.Combine(dir, "ib3.mp3"), "你中",
                """[{"name":"某"}]""", null, null, 30);
            // 与 ib3 的 bigram 相同、顺序相反：nz 不得命中。
            InsertTrack(conn, "ib4", Path.Combine(dir, "ib4.mp3"), "中你",
                """[{"name":"某"}]""", null, null, 40);
            // 纯拉丁 / 数字：不得产生首字母词元。
            InsertTrack(conn, "ib5", Path.Combine(dir, "ib5.mp3"), "Hello",
                """[{"name":"ADELE"}]""", """{"name":"25"}""", null, 50);
            // 跨边界：title "我爱你"（wa an）+ artist "中国"（zg）。
            InsertTrack(conn, "ib6", Path.Combine(dir, "ib6.mp3"), "我爱你",
                """[{"name":"中国"}]""", null, null, 60);
            // 歌手名的段中间 bigram（阿你中 → an nz）同样可命中。
            InsertTrack(conn, "ib7", Path.Combine(dir, "ib7.mp3"), "无关",
                """[{"name":"阿你中"}]""", null, null, 70);
        }

        var result = RunEngine(db, index, full: true, lrc: false);
        Program.Check("首字母 bigram: 全量 7 曲", result.Indexed == 7, result.Indexed.ToString());

        // 段中间两字：bigram 词元直接命中（旧整段 token 时代不可能）。
        Program.Check("首字母 bigram: 段中间 'nz' 命中 ib2",
            MatchContainsTrack(index, "{initials_meta_tok} : \"nz\"", "ib2"));
        Program.Check("首字母 bigram: 'nz' 命中段首 ib3",
            MatchContainsTrack(index, "{initials_meta_tok} : \"nz\"", "ib3"));
        Program.Check("首字母 bigram: 'nz' 命中歌手段中间 ib7",
            MatchContainsTrack(index, "{initials_meta_tok} : \"nz\"", "ib7"));
        Program.Check("首字母 bigram: 'nz' 不命中反序 ib4（zn）",
            !MatchContainsTrack(index, "{initials_meta_tok} : \"nz\"", "ib4"));
        Program.Check("首字母 bigram: 单字母词元不存在（'z' 命中 0）",
            MatchCount(index, "{initials_meta_tok} : \"z\"") == 0,
            MatchCount(index, "{initials_meta_tok} : \"z\"").ToString());

        // 整段 / 段首子串仍命中。
        Program.Check("首字母 bigram: 整段 'wa an nz zg' 命中 ib1",
            MatchContainsTrack(index, "{initials_meta_tok} : \"wa an nz zg\"", "ib1"));
        Program.Check("首字母 bigram: 段首子串 'wa an' 命中 ib1",
            MatchContainsTrack(index, "{initials_meta_tok} : \"wa an\"", "ib1"));
        Program.Check("首字母 bigram: 段中子串 'an nz' 命中 ib1",
            MatchContainsTrack(index, "{initials_meta_tok} : \"an nz\"", "ib1"));

        // 顺序 / 相邻性：同一批 bigram 反序或非相邻都不得命中。
        Program.Check("首字母 bigram: 反序短语 'nz wa' 命中 0",
            MatchCount(index, "{initials_meta_tok} : \"nz wa\"") == 0,
            MatchCount(index, "{initials_meta_tok} : \"nz wa\"").ToString());
        Program.Check("首字母 bigram: 非相邻短语 'wa nz' 命中 0",
            MatchCount(index, "{initials_meta_tok} : \"wa nz\"") == 0,
            MatchCount(index, "{initials_meta_tok} : \"wa nz\"").ToString());
        Program.Check("首字母 bigram: 'an nz' 命中 ib2（中间段）",
            MatchContainsTrack(index, "{initials_meta_tok} : \"an nz\"", "ib2"));

        // 跨字段边界：title 的 an 与 artist 的 zg 之间有边界词元，不能拼成短语。
        Program.Check("首字母 bigram: title/artist 边界阻断 'an zg'",
            MatchCount(index, "{initials_meta_tok} : \"an zg\"") == 0,
            MatchCount(index, "{initials_meta_tok} : \"an zg\"").ToString());
        Program.Check("首字母 bigram: ib6 自身整段不成立（wa an # zg）",
            !MatchContainsTrack(index, "{initials_meta_tok} : \"wa an zg\"", "ib6"));

        // 拉丁 / 数字不进首字母列：ib5 (Hello / ADELE / 25) 没有任何 bigram 词元。
        foreach (var bg in new[] { "he", "el", "ll", "lo", "ad", "de", "le" })
        {
            Program.Check($"首字母 bigram: 拉丁/数字不产 '{bg}'",
                !MatchContainsTrack(index, $"{{initials_meta_tok}} : \"{bg}\"", "ib5"),
                bg);
        }

        // 生产查询路径：直接键入的拉丁首字母串按 bigram 分解后仍可召回。
        Program.Check("首字母 bigram: 查询 'wanzg' 命中 ib1",
            SessionHit(index, db, "wanzg", "ib1"));
        Program.Check("首字母 bigram: 查询 'wan' 命中 ib1",
            SessionHit(index, db, "wan", "ib1"));
        Program.Check("首字母 bigram: 查询 'nz' 命中段中间 ib2",
            SessionHit(index, db, "nz", "ib2"));
        Program.Check("首字母 bigram: 查询 'nz' 不命中反序 ib4",
            !SessionHit(index, db, "nz", "ib4"));
    }
}
