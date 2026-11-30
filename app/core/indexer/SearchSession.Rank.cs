// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

internal sealed partial class SearchSession
{
    /// <summary>
    /// 该步是否值得做字面精确度复核（T3.11）：表达式必须**可能命中** 0x01–0x03 的
    /// title / artist / album 字面列，且步内搜索的文本就是查询原文。
    ///
    /// <list type="bullet">
    ///   <item>scope=lyrics 把整棵表达式收紧到歌词列 → 永不复核；</item>
    ///   <item><see cref="FieldFamily.Meta"/> 与 scope=all 的 <see cref="FieldFamily.Mixed"/>
    ///         （字面主趟 / 中文容错趟）的表达式覆盖字面元数据列 → 复核；</item>
    ///   <item>拼音 / 首字母 / 读音 / 跨语言 / 容错的搜索词是转写或变体，和
    ///         <c>title_norm</c> 等归一列做字节比较只会得到 none（白读 DocStore）→ 不复核。</item>
    /// </list>
    /// </summary>
    private static bool MayMatchMetadataLiteral(Step step, SearchRequest request)
        => !request.Lyrics && step.Family is FieldFamily.Meta or FieldFamily.Mixed;

    /// <summary>
    /// 该步是否值得做**歌词整行相等**复核（Q1）：
    /// <list type="bullet">
    ///   <item><c>scope=metadata</c> 不扫歌词列 → 永不复核；</item>
    ///   <item>只复核字面主趟（<see cref="SearchPassNames.Lexical"/>）：丢词 / 拼音 / 读音 /
    ///         跨语言 / 模糊 / 中文容错步搜索的是变体或转写，与「查询原文整行」不同源；</item>
    ///   <item>字段族必须是 <see cref="FieldFamily.Lyrics"/>（scope=lyrics）或
    ///         <see cref="FieldFamily.Mixed"/>（scope=all 主趟，含字面 + 拼音 / 首字母复合式），
    ///         两者都可能命中 0x05–0x07 歌词列。</item>
    /// </list>
    /// 这是「非歌词步不读新列」的廉价门：只有这里为真才会把查询哈希传进 ExecuteMatch。
    /// </summary>
    private static bool MayMatchLyricLiteral(Step step, SearchRequest request)
        => !request.Metadata
            && step.Pass == SearchPassNames.Lexical
            && step.Family is FieldFamily.Lyrics or FieldFamily.Mixed;

    /// <summary>
    /// 该步的歌词层置信度过滤策略（T4.2 / §5.6.3）：
    /// <list type="bullet">
    ///   <item>跨语言步 → 只收高置信（中 / 低一律不参与，与 scope 无关）；</item>
    ///   <item><c>scope=all</c> 的混合 / 歌词 / 容错步 → 只收中置信及以上；</item>
    ///   <item><c>scope=lyrics</c> / <c>scope=metadata</c>、拼音 / 首字母 / 读音步 → 不过滤
    ///         （低置信层在 <c>scope=lyrics</c> 必须仍可搜到；读音列按 §5.6.3 各行都参与）。</item>
    /// </list>
    /// </summary>
    private static EraStore.LyricsConfidencePolicy ConfidencePolicyFor(
        Step step, SearchRequest request)
    {
        if (step.Family == FieldFamily.CrossLingual)
            return EraStore.LyricsConfidencePolicy.HighOnly;
        if (request.Metadata || request.Lyrics)
            return EraStore.LyricsConfidencePolicy.None;
        return step.Family is FieldFamily.Mixed or FieldFamily.Lyrics or FieldFamily.Fuzzy
            ? EraStore.LyricsConfidencePolicy.MediumOrBetter
            : EraStore.LyricsConfidencePolicy.None;
    }

    /// <summary>
    /// 执行一步表达式并产出带证据的候选；排序统一交给 <see cref="SearchRanker"/>。
    ///
    /// <para><paramref name="take"/> 是每步候选上限（<c>limit + offset</c>；&lt;=0 表示不截断），
    /// 从 0 开始取——offset 只在最终排序后切片，避免旧实现「每步先跳 offset」造成的漏召回。</para>
    ///
    /// <para>读音趟的档位（前缀 / 包含 / 其它）写进 <see cref="Evidence.Exactness"/>，
    /// 在同一 kind 内继续保持旧的档内优先级。</para>
    ///
    /// <para><paramref name="exactQuery"/> 非 null 时做字面精确度复核（T3.11）：
    /// 仅当该步**未截断命中数 ≤ <see cref="SearchExactness.Cap"/>** 才读 DocStore，
    /// 其余情况保持 <see cref="SearchExactness.None"/>——宽命中集不承担逐候选读取成本。
    /// 复核同时给出**产生最优档位的列**（title / artist / album），仅在真正命中某列时
    /// 覆盖字段族的保守映射；三列都不命中（doc 只命中歌词列）保留保守映射并记 none。</para>
    ///
    /// <para><paramref name="lyricExactQuery"/> 非 null 时做**歌词整行**复核（Q1）：
    /// 同样受 cap 约束；元数据三列已命中真实字段时跳过（不重复读），否则二分查找该 doc 的
    /// <c>lyrics_digest</c>；整行相等记 <see cref="SearchExactness.Equal"/>，字段保持原保守值。</para>
    /// </summary>
    private List<Candidate> ExecuteMatch(
        string expression, int take, Step step, Evidence evidence,
        IReadOnlyList<string[]>? readingSequences = null, byte[]? exactQuery = null,
        byte[]? lyricExactQuery = null,
        EraStore.LyricsConfidencePolicy confidencePolicy = EraStore.LyricsConfidencePolicy.None)
    {
        // T3.0: 唯一召回路径是 EraStore；索引缺失时返回空（索引器会强制全量重建）。
        if (_era is null) return new List<Candidate>();

        var hits = EraStore.EraQueryPlan.ExecuteDetailed(
            _era, expression, take, readingSequences, confidencePolicy);
        var eraCandidates = hits.Candidates;
        if (eraCandidates.Count == 0) return new List<Candidate>();

        // 邻近度（§4.2 第 5 键）：散落多 term 的字面步按真实位置算最小跨度。
        // 有字段集映射的族（元数据 / 歌词原文·译文·音译 / 混合 / 读音 / 模糊）读位置块；
        // 拼音 / 首字母 / 跨语言族的 term 不是其列的字面 token，位置语义不同源，跳过。
        // 成本护栏与精确度复核同口径：单步候选 ≤ Cap 才读位置块，且游标在一次调用内复用。
        // 「真实词」剔除 analyzer 追加的段首 / 段尾 unigram：单真实词按 spec 记 0
        // （不按词在标题里的位置记惩罚）。
        var proximityTerms = SearchQuery.ProximityTerms(step.Terms);
        var proximitySupported = EraStore.EraProximity.Supports(step.Family);
        if (proximitySupported && proximityTerms.Count > 1)
        {
            EraStore.EraProximity.Fill(
                _era, proximityTerms, eraCandidates, SearchExactness.Cap, step.Family);
        }

        // 复核判定用「未截断命中数」而不是返回条数：翻页请求 take=-1、首页 take=limit+offset，
        // 用返回条数会让同一查询的不同页对同一步得出不同精确度，keyset 分页随之漂移。
        var exactness = exactQuery is { Length: > 0 } && hits.TotalHits <= SearchExactness.Cap
            ? exactQuery
            : null;
        // Q1：歌词整行相等同样受 cap 约束；查询哈希与 DocStore v5 行哈希同一 FNV-1a 口径。
        var lyricHash = lyricExactQuery is { Length: > 0 } && hits.TotalHits <= SearchExactness.Cap
            ? SearchExactness.HashQuery(lyricExactQuery)
            : null;
        var segments = exactness is null && lyricHash is null ? null : NormSegments();

        // positioned 的唯一事实来源是引擎：短语 atom 因字段缺位置被降级成纯交集时为 false，
        // 本步没有短语 atom（或字段带位置）时为 true。
        var positioned = !hits.AnyPhraseDowngraded;

        var result = new List<Candidate>(eraCandidates.Count);
        foreach (var ec in eraCandidates)
        {
            // bm25 分数（负值，与 FTS5 同号），Score 由 EraBm25 在 EraStore 分支内计算
            var virtualDocId = (long)ec.SegmentId * 1_000_000L + ec.DocId;
            // 读音趟：按读音串的前缀 / 包含档位给出 exactness；其余趟由复核结果决定。
            var stepEvidence = evidence with { Positioned = positioned };
            if (readingSequences is { Count: > 0 })
                stepEvidence = stepEvidence with { Exactness = SearchRanker.ReadingExactness(ec.Tier) };
            // 引擎算出真实跨度时才覆盖形状层的兜底值；有字段集的族「单真实词」记 0，
            // 其余（不支持的族、算不出的散落窗口）保持 ProximityOf 的结论。
            if (ec.Proximity != SearchRanker.ProximityUnknown)
                stepEvidence = stepEvidence with { Proximity = ec.Proximity };
            else if (proximitySupported && proximityTerms.Count == 1)
                stepEvidence = stepEvidence with { Proximity = 0 };
            if (segments is not null
                && segments.TryGetValue(ec.SegmentId, out var segment)
                && (uint)ec.DocId < (uint)segment.Docs.Count)
            {
                var metadataMatched = false;
                if (exactness is not null)
                {
                    SearchExactness.CountDocRead();
                    var exact = SearchExactness.RankBest(
                        exactness, segment.Docs.NormSpans(ec.DocId));
                    stepEvidence = stepEvidence with
                    {
                        Exactness = exact.Rank,
                        // 真实字段只在「查询确实命中某列」时生效；否则保留字段族的保守映射
                        // （Mixed → Lyrics），把只命中歌词列的 doc 排在标题 / 歌手 / 专辑后面。
                        Field = exact.Matched ? exact.Field : stepEvidence.Field,
                        ExactChecked = true,
                    };
                    metadataMatched = exact.Matched;
                }

                // Q1：元数据列都没命中时，再看歌词整行摘要。命中只改第 4 键（Equal），
                // 字段仍是保守映射（Lyrics）——「宁可把歌词命中排低」的字段桶语义不变。
                // 元数据命中已给出真实档位时不重复读摘要（metadataMatched = true）。
                // 纯歌词步（未跑元数据复核）不置 ExactChecked：explain 仍可按命中列探测
                // lyrics / lyricsTr / lyricsRom 的层归因；Mixed 步在上面的元数据块里已置位。
                if (!metadataMatched && lyricHash is { } lineHash)
                {
                    SearchExactness.CountLyricDigestRead();
                    if (segment.Docs.ContainsLyricLine(ec.DocId, lineHash))
                    {
                        stepEvidence = stepEvidence with { Exactness = SearchExactness.Equal };
                    }
                }
            }
            result.Add(new Candidate(virtualDocId, ec.TrackIdHex, stepEvidence, ec.Score, step.Pass));
        }
        return result;
    }

    /// <summary>精确度复核用的段视图（SegmentId → 段，首次需要时建立，随会话失效）。</summary>
    private Dictionary<ushort, EraStore.SegmentReaders> NormSegments()
    {
        if (_normSegments is { } cached) return cached;
        var map = new Dictionary<ushort, EraStore.SegmentReaders>();
        if (_era is not null)
        {
            foreach (var segment in _era.OpenPerSegment()) map[segment.SegmentId] = segment;
        }
        _normSegments = map;
        return map;
    }
}
