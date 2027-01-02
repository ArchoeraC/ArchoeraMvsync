// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using Archoera.Indexer.EraStore;
using Archoera.Indexer.EraStore.Iterators;

namespace Archoera.Indexer.Tests;

internal static partial class EraStoreBitsetEquivalenceTests
{
    /* ------------------------------------------------------------------ */
    /* 主对拍：矩阵 + top-k                                               */
    /* ------------------------------------------------------------------ */

    private static void CompareMatrix(string label, StoreReader reader)
    {
        var nonEmpty = 0;
        var topKCases = 0;
        foreach (var (name, expr) in Expressions)
        {
            var full = EraQueryPlan.Execute(reader, expr, 0);
            var reference = ReferenceExecute(reader, expr, 0);
            CheckSameSequence($"Bitset {label} full scan vs reference: {name}", full, reference);
            if (full.Count == 0) continue;
            nonEmpty++;

            foreach (var take in TopKCases(full.Count))
            {
                var actual = EraQueryPlan.Execute(reader, expr, take);
                var expected = take >= full.Count ? full : FullSortTake(full, take);
                CheckSameSequence(
                    $"Bitset {label} top-k({take}) vs a full sort: {name}", actual, expected);
                topKCases++;
            }
        }

        // 防假绿：矩阵里大部分表达式必须有真实命中。
        Program.Check($"Bitset {label}: at least 18 non-empty expressions ({nonEmpty}/{Expressions.Length})",
            nonEmpty >= 18, $"{nonEmpty}/{Expressions.Length}");
        Program.Check($"Bitset {label}: top-k cases cover at least 80", topKCases >= 80,
            topKCases.ToString());
    }

    private static int[] TopKCases(int count)
    {
        var cases = new HashSet<int> { 1, 3, 5, count, count + 1 };
        if (count > 1) cases.Add(count - 1);
        var list = cases.Where(k => k > 0).ToArray();
        Array.Sort(list);
        return list;
    }

    /// <summary>参考口径：按 (Score, SegmentId, DocId) 全排序后取前 k（旧实现 stable sort 的平局序）。</summary>
    private static List<EraCandidate> FullSortTake(List<EraCandidate> full, int take)
    {
        var copy = new List<EraCandidate>(full);
        copy.Sort(static (a, b) =>
        {
            var byScore = a.Score.CompareTo(b.Score);
            if (byScore != 0) return byScore;
            var bySegment = a.SegmentId.CompareTo(b.SegmentId);
            return bySegment != 0 ? bySegment : a.DocId.CompareTo(b.DocId);
        });
        if (take < copy.Count) copy.RemoveRange(take, copy.Count - take);
        return copy;
    }

    /* ------------------------------------------------------------------ */
    /* 列作用域 / 前缀 / 短语的显式断言                                     */
    /* ------------------------------------------------------------------ */

    private static void CheckExplicitSemantics(StoreReader reader, List<AnalyzedDoc> docs)
    {
        // 作用域只影响 atom 的 Fields：artist 限定不会命中只有 title 有该词的 doc。
        var artistOnly = EraQueryPlan.Execute(reader, "{artist_tok} : \"moonstone\"", 0);
        Program.Check("Bitset column scope: only the artist column matches",
            artistOnly.Count == 1 && artistOnly[0].TrackIdHex == Track(docs[8]),
            string.Join(',', artistOnly.Select(c => c.TrackIdHex)));

        // 嵌套作用域取交集：外层 {title artist} 再叠 {title} = 仅 title。
        var titleOnly = EraQueryPlan.Execute(reader, "{title_tok} : \"moonstone\"", 0);
        var nested = EraQueryPlan.Execute(
            reader, "{title_tok artist_tok} : {title_tok} : \"moonstone\"", 0);
        CheckSameSequence("Bitset nested scope: the intersection equals the inner scope", nested, titleOnly);

        // 作用域优先级：只绑定紧随 primary；doc1 的 beta 在 artist。
        var precedence = EraQueryPlan.Execute(
            reader, "{title_tok} : \"alpha\" AND \"beta\"", 0);
        var grouped = EraQueryPlan.Execute(
            reader, "{title_tok} : (\"alpha\" AND \"beta\")", 0);
        Program.Check("Bitset scope precedence: without parentheses beta is not column bound (doc1 matches)",
            ContainsTrack(precedence, Track(docs[1])), precedence.Count.ToString());
        Program.Check("Bitset scope precedence: parentheses cover the whole group (doc1 does not match)",
            !ContainsTrack(grouped, Track(docs[1])), grouped.Count.ToString());

        // 前缀 atom 的 Fields 同样生效：title 前缀不含只在 artist 命中的人。
        var titlePrefix = EraQueryPlan.Execute(reader, "{title_tok} : \"moon\"*", 0);
        var artistPrefix = EraQueryPlan.Execute(reader, "{artist_tok} : \"moon\"*", 0);
        Program.Check("Bitset prefix scope: doc4 only has moonlight in artist",
            !ContainsTrack(titlePrefix, Track(docs[4]))
                && ContainsTrack(artistPrefix, Track(docs[4])),
            $"{titlePrefix.Count}/{artistPrefix.Count}");

        // 精确词 vs 前缀并集：精确 "moon" 只是前缀展开里的一个词条。
        var exact = EraQueryPlan.Execute(reader, "\"moon\"", 0);
        var prefix = EraQueryPlan.Execute(reader, "\"moon\"*", 0);
        Program.Check("Bitset prefix: exact terms are strictly contained in the prefix union",
            exact.Count > 0 && prefix.Count > exact.Count
                && exact.All(e => ContainsTrack(prefix, e.TrackIdHex)),
            $"{exact.Count}/{prefix.Count}");

        // 短语：title-only 不含 doc4（night sky 只在 artist），title+artist 含。
        var phraseTitle = EraQueryPlan.Execute(reader, "{title_tok} : \"night sky\"", 0);
        var phraseTwo = EraQueryPlan.Execute(
            reader, "{title_tok artist_tok} : \"night sky\"", 0);
        Program.Check("Bitset phrase scope: the multi-column union includes doc4 whose terms are adjacent only in artist",
            !ContainsTrack(phraseTitle, Track(docs[4]))
                && ContainsTrack(phraseTwo, Track(docs[4])),
            $"{phraseTitle.Count}/{phraseTwo.Count}");

        // 短语自身仍然校验顺序：sky night 不是 night sky。
        var reversed = EraQueryPlan.Execute(reader, "\"sky night\"", 0);
        Program.Check("Bitset phrase: a reversed phrase does not match", reversed.Count == 0,
            reversed.Count.ToString());

        // 重复词短语按位置枚举；doc8 的 echo 不相邻。
        var repeated = EraQueryPlan.Execute(reader, "\"echo echo\"", 0);
        Program.Check("Bitset phrase: repeated terms enumerate adjacent starts",
            ContainsTrack(repeated, Track(docs[7]))
                && ContainsTrack(repeated, Track(docs[19]))
                && !ContainsTrack(repeated, Track(docs[8])),
            string.Join(',', repeated.Select(c => c.TrackIdHex)));

        // 末词前缀短语：night star / stone / sky 都是 night s*。
        var prefixLast = EraQueryPlan.Execute(reader, "\"night s\"*", 0);
        Program.Check("Bitset phrase: the last term expands as a prefix", ContainsTrack(prefixLast, Track(docs[14])),
            prefixLast.Count.ToString());

        // 空作用域列 / 未满足 AND / 未登录词都不产生候选。
        var unknown = EraQueryPlan.Execute(reader, "{nope_tok} : \"alpha\"", 0);
        var andMiss = EraQueryPlan.Execute(reader, "\"alpha\" AND \"nosuchterm\"", 0);
        var oov = EraQueryPlan.Execute(reader, "\"nosuchterm\"", 0);
        Program.Check("Bitset: an empty scope column returns nothing", unknown.Count == 0, unknown.Count.ToString());
        Program.Check("Bitset: an unsatisfied AND returns nothing", andMiss.Count == 0, andMiss.Count.ToString());
        Program.Check("Bitset: an unknown word returns nothing", oov.Count == 0, oov.Count.ToString());
    }

    /* ------------------------------------------------------------------ */
    /* 加权 tf / df 的手工校验（多字段、多词条展开）                         */
    /* ------------------------------------------------------------------ */

    private static void CheckManualScores(StoreReader reader, List<AnalyzedDoc> docs)
    {
        // doc9 的 moonstone 同时出现在 title 与 artist：tf = 1×4 + 1×3。
        var exact = EraQueryPlan.Execute(reader, "\"moonstone\"", 0);
        var exactExpected = ManualScore(docs, reader, 9, "moonstone", prefix: false);
        var exactActual = ScoreOf(exact, Track(docs[9]));
        Program.Check("Bitset manual scoring: an exact term in several fields = the sum of tf x weight", exactActual is { } e
            && Close(e, exactExpected), $"{exactActual}/{exactExpected}");

        // 前缀展开跨字段累加：doc9 的 moon* 在 title（moonstone）与 artist（moonstone）各 1 次。
        var prefix = EraQueryPlan.Execute(reader, "\"moon\"*", 0);
        var prefixExpected = ManualScore(docs, reader, 9, "moon", prefix: true);
        var prefixActual = ScoreOf(prefix, Track(docs[9]));
        Program.Check("Bitset manual scoring: prefix terms across fields keep tf and df consistent",
            prefixActual is { } p && Close(p, prefixExpected),
            $"{prefixActual}/{prefixExpected}");

        // df 是「命中的活文档数」，不是字段命中数：moonstone 出现在 3 个 doc（其中 doc9 两列）。
        var df = 0;
        foreach (var doc in docs)
            if (HasField(doc, FieldId.Title, "moonstone", prefix: false)
                || HasField(doc, FieldId.Artist, "moonstone", prefix: false)
                || HasField(doc, FieldId.Album, "moonstone", prefix: false))
                df++;
        Program.Check("Bitset df: a doc hit in several fields counts once (df=3)", df == 3, df.ToString());
    }

    /// <summary>按 bm25 文档公式复算 doc 的单 atom 分数（所有列作用域 = AllFields）。</summary>
    private static double ManualScore(
        List<AnalyzedDoc> docs, StoreReader reader, int docIndex, string term, bool prefix)
    {
        var df = 0;
        foreach (var doc in docs)
            if (HasField(doc, FieldId.Title, term, prefix)
                || HasField(doc, FieldId.Artist, term, prefix)
                || HasField(doc, FieldId.Album, term, prefix)
                || HasField(doc, FieldId.Filename, term, prefix)
                || HasField(doc, FieldId.Lyrics, term, prefix)
                || HasField(doc, FieldId.LyricsTranslation, term, prefix)
                || HasField(doc, FieldId.LyricsRomanization, term, prefix)
                || HasField(doc, FieldId.PinyinMeta, term, prefix)
                || HasField(doc, FieldId.PinyinLyrics, term, prefix)
                || HasField(doc, FieldId.InitialsMeta, term, prefix)
                || HasField(doc, FieldId.InitialsLyrics, term, prefix)
                || HasField(doc, FieldId.ReadingMeta, term, prefix))
                df++;

        var hit = new EraPhraseHit { Df = df };
        for (var i = 1; i <= 12; i++)
        {
            var field = (FieldId)i;
            var tf = CountField(docs[docIndex], field, term, prefix);
            if (tf > 0) hit.Hits.Add(new EraHit { Field = field, Tf = tf });
        }

        var rowLen = 0;
        foreach (var tokens in docs[docIndex].Tokens.Values) rowLen += tokens.Length;
        var avgRowLen = 0.0;
        foreach (var avg in reader.AverageDocLengths()) avgRowLen += avg;
        return EraBm25.Score(new[] { hit }, rowLen, avgRowLen, reader.TotalDocs);
    }
}
