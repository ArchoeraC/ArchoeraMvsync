// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Numerics;
using Archoera.Indexer.EraStore.Iterators;

namespace Archoera.Indexer.EraStore;

/// <summary>
/// EraStore 查询计划执行器（S3 / T3.0）：解析 <see cref="Step.Expression"/>（FTS5 MATCH 子集）
/// 成 AST，映射到 EraStore 迭代器树跨段召回，并在 C# 侧用 <see cref="EraBm25"/> 复算分数。
///
/// <para>查询语义与 FTS5 <c>bm25()</c> 严格对齐：列作用域只影响短语的 df 与命中列，
/// 行长度 <c>L</c> 取整行 12 列 token 总数（实测标定见 <see cref="EraBm25"/>）。</para>
/// </summary>
internal static partial class EraQueryPlan
{
    private static readonly FieldId[] AllFields =
        Enumerable.Range(1, 12).Select(i => (FieldId)i).ToArray();

    /// <summary>单个前缀最多展开的词条数（与原型一致）。</summary>
    private const int MaxPrefixExpansions = 10_000;

    /// <summary>top-k 堆的最大容量；超过则视为「不截断」，走普通 List（防御超大 offset）。</summary>
    private const int MaxTopK = 16_384;

    /// <summary>FTS 列名 → <see cref="FieldId"/>（FTS 声明顺序与 FieldId 编号不同）。</summary>
    internal static readonly Dictionary<string, FieldId> ColumnFields = new(StringComparer.Ordinal)
    {
        ["title_tok"] = FieldId.Title,
        ["artist_tok"] = FieldId.Artist,
        ["album_tok"] = FieldId.Album,
        ["lyrics_tok"] = FieldId.Lyrics,
        ["lyrics_tr_tok"] = FieldId.LyricsTranslation,
        ["lyrics_rom_tok"] = FieldId.LyricsRomanization,
        ["pinyin_meta_tok"] = FieldId.PinyinMeta,
        ["pinyin_lyrics_tok"] = FieldId.PinyinLyrics,
        ["reading_meta_tok"] = FieldId.ReadingMeta,
        ["filename_tok"] = FieldId.Filename,
        ["initials_meta_tok"] = FieldId.InitialsMeta,
        ["initials_lyrics_tok"] = FieldId.InitialsLyrics,
    };

    /// <summary>
    /// 执行一条 MATCH 表达式，返回每段内的候选（含 bm25 分数）。
    /// 调用方负责按 trackId 跨段去重，再交给 <see cref="SearchRanker"/> 做桶序排序。
    /// </summary>
    public static List<EraCandidate> Execute(
        StoreReader reader, string expression, int perStepTake,
        IReadOnlyList<string[]>? readingSequences = null,
        LyricsConfidencePolicy lyricsPolicy = LyricsConfidencePolicy.None)
        => ExecuteDetailed(reader, expression, perStepTake, readingSequences, lyricsPolicy).Candidates;

    /// <summary>
    /// 同 <see cref="Execute"/>，另回传**未截断**的命中数（T3.11 的精确度成本护栏）：
    /// 精确度复核只在单步命中 ≤ <see cref="SearchExactness.Cap"/> 时执行，该判定不能依赖
    /// 请求的 <c>take</c>（翻页时 take=-1、首页 take=limit+offset），否则同一查询的不同
    /// 页会对同一步给出不同的精确度结论，破坏 keyset 分页的一致性。
    /// </summary>
    public static EraQueryHits ExecuteDetailed(
        StoreReader reader, string expression, int perStepTake,
        IReadOnlyList<string[]>? readingSequences = null,
        LyricsConfidencePolicy lyricsPolicy = LyricsConfidencePolicy.None)
    {
        FtsNode root;
        try
        {
            root = FtsExpression.Parse(expression);
        }
        catch (FormatException ex)
        {
            // 表达式由 SearchQuery 生成，语法错误说明两侧实现失配；返回空而不是让整个查询失败。
            Log.LogWarn("indexer", $"EraStore 表达式解析失败: {ex.Message}");
            return new EraQueryHits
            {
                Candidates = new List<EraCandidate>(),
                TotalHits = 0,
                AnyPhraseDowngraded = false,
            };
        }

        var atoms = new List<Atom>();
        var scoreTree = BuildScoreTree(root, AllFields, atoms);
        if (atoms.Count == 0)
        {
            return new EraQueryHits
            {
                Candidates = new List<EraCandidate>(),
                TotalHits = 0,
                AnyPhraseDowngraded = false,
            };
        }

        var segments = reader.OpenPerSegment();
        var n = reader.TotalDocs;
        var avgDls = reader.AverageDocLengths().ToArray();
        var avgRowLen = 0.0;
        foreach (var avg in avgDls) avgRowLen += avg;

        // 每个 atom 先按 bitset 建好文档集合：df = popcount（一次扫描同时得到 df 与候选），
        // 布尔树用位运算求值；之后只对结果位图里的 doc 打分。
        // df 缓存挂在 StoreReader 上（键 = 完整表达式），而 reader 随提交世代重开
        // （SearchSession 比对 CURRENT + gen），因此增量写入 / 墓碑变化不会命中旧缓存。
        var haveDf = reader.TryGetDf(expression, lyricsPolicy, atoms.Count, out var cachedDfs);
        var dfs = haveDf ? cachedDfs : new int[atoms.Count];
        var resultBits = new ulong[segments.Count][];
        var tfBySegment = new double[]?[segments.Count][];
        var totalHits = 0;
        // 短语降级事实（T2.5 / positioned）：任一多词 atom 落在**无位置**字段上，
        // PhraseIter 就不校验相邻、按纯交集命中。这里在扫倒排时一并记录。
        var phraseDowngraded = false;
        for (var si = 0; si < segments.Count; si++)
        {
            var seg = segments[si];
            var docCount = seg.Docs.Count;
            var wordCount = Math.Max(1, (docCount + 63) >> 6);
            var atomBits = new ulong[atoms.Count][];
            var atomTf = new double[]?[atoms.Count];
            for (var i = 0; i < atoms.Count; i++)
            {
                // 单词 atom 在扫倒排时顺手累计加权 tf；词组仍由评分器按位置计算。
                var tf = atoms[i].Tokens.Count == 1 ? new double[docCount] : null;
                atomBits[i] = BuildAtomBits(
                    seg, atoms[i], docCount, tf, ref phraseDowngraded, lyricsPolicy, reader);
                atomTf[i] = tf;
            }
            if (!haveDf)
            {
                for (var i = 0; i < atoms.Count; i++)
                    dfs[i] += PopCountBits(atomBits[i]);
            }
            resultBits[si] = EvalBits(scoreTree, atomBits, wordCount);
            tfBySegment[si] = atomTf;
            // 未截断命中数：位图只含活行（倒排 / 短语路径都跳过墓碑），popcount 即命中数。
            totalHits += PopCountBits(resultBits[si]);
        }
        if (!haveDf) reader.PutDf(expression, lyricsPolicy, dfs);

        // 先只收集 (段, doc, score)；TrackId 十六进制串在截断后才生成——宽命中集下
        // 能省掉被截掉那部分的 32-hex 字符串分配（T3.14）。
        // 固定大小 top-k（每步上限 = limit + offset）：宽命中不再物化 2.9 万条再全排序，
        // 堆内只保留最终上限，顺带消掉最大的 LOH 分配与排序抖动（T3.14）。
        var useTopK = perStepTake > 0 && perStepTake <= MaxTopK;
        var heap = useTopK ? System.Buffers.ArrayPool<ScoredHit>.Shared.Rent(perStepTake) : null;
        var kept = 0;
        var all = useTopK ? null : new List<ScoredHit>();
        var heapBuilt = false;
        var truncated = false;

        void Offer(ScoredHit hit)
        {
            if (!useTopK)
            {
                all!.Add(hit);
                return;
            }
            if (kept < perStepTake)
            {
                // 先按扫描顺序填满；堆推迟到第一次真正截断时才建，保证 hits ≤ k 时
                // 输出顺序与旧扫描实现完全一致（建堆会原地打乱数组）。
                heap![kept++] = hit;
            }
            else
            {
                if (!heapBuilt)
                {
                    BuildHeap(heap!, kept);
                    heapBuilt = true;
                }
                // 已有 k 条后仍有命中：旧实现会按分数全排序再截断，输出顺序也必须一致。
                truncated = true;
                if (CompareHits(in hit, in heap![0]) < 0)
                {
                    heap[0] = hit;
                    SiftDown(heap, kept);
                }
            }
        }

        for (var si = 0; si < segments.Count; si++)
        {
            var seg = segments[si];
            var bits = resultBits[si];
            if (!bits.Any(b => b != 0)) continue;

            var scorer = new SegmentScorer(seg, atoms, dfs, n, tfBySegment[si]);
            for (var wi = 0; wi < bits.Length; wi++)
            {
                var word = bits[wi];
                while (word != 0)
                {
                    var bit = BitOperations.TrailingZeroCount(word);
                    word &= word - 1;
                    var docId = (wi << 6) + bit;
                    if (docId >= seg.Docs.Count || !seg.IsLive(docId)) continue;
                    Offer(new ScoredHit
                    {
                        DocId = docId,
                        SegmentId = seg.SegmentId,
                        SegmentIndex = si,
                        Score = scorer.Score(docId, atoms, scoreTree, avgRowLen),
                    });
                }
            }
        }

        // 截断后堆内是无序的：按与比较键相同的顺序重排，保证输出是确定性的 top-k
        // （未截断时保持扫描顺序，与旧实现一致）。
        if (useTopK && truncated) Array.Sort(heap!, 0, kept, ScoredHitOrder.Instance);

        try
        {
            var count = useTopK ? kept : all!.Count;
            var matches = new List<EraCandidate>(count);
            for (var index = 0; index < count; index++)
            {
                var hit = useTopK ? heap![index] : all![index];
                var seg = segments[hit.SegmentIndex];
                var trackId = seg.Docs.TrackId(hit.DocId);
                if (trackId.Length == 0) continue;
                matches.Add(new EraCandidate
                {
                    DocId = hit.DocId,
                    SegmentId = hit.SegmentId,
                    TrackIdHex = trackId,
                    Score = hit.Score,
                });
            }

        // 读音趟分档：FTS 路径读 search_docs.reading_tok 原文比较前缀 / 包含；
        // 该串与 ReadingMeta 字段的 token 序列同源，可直接用位置块复算，无需回读 SQLite。
            if (readingSequences is { Count: > 0 } && matches.Count > 0)
            {
                var bySegment = new Dictionary<ushort, SegmentReaders>();
                foreach (var seg in segments) bySegment[seg.SegmentId] = seg;
                for (var i = 0; i < matches.Count; i++)
                {
                    var candidate = matches[i];
                    matches[i] = new EraCandidate
                    {
                        DocId = candidate.DocId,
                        SegmentId = candidate.SegmentId,
                        TrackIdHex = candidate.TrackIdHex,
                        Score = candidate.Score,
                        Tier = ReadingTier(bySegment[candidate.SegmentId], readingSequences, candidate.DocId),
                    };
                }
            }

            return new EraQueryHits
            {
                Candidates = matches,
                TotalHits = totalHits,
                AnyPhraseDowngraded = phraseDowngraded,
            };
        }
        finally
        {
            if (heap is not null) System.Buffers.ArrayPool<ScoredHit>.Shared.Return(heap);
        }
    }

    /// <summary>top-k 比较键：分数 → 段 → doc（越小越好）。</summary>
    private static int CompareHits(in ScoredHit a, in ScoredHit b)
    {
        var byScore = a.Score.CompareTo(b.Score);
        if (byScore != 0) return byScore;
        var bySeg = a.SegmentIndex.CompareTo(b.SegmentIndex);
        return bySeg != 0 ? bySeg : a.DocId.CompareTo(b.DocId);
    }

    /// <summary>把截断后的堆按 <see cref="CompareHits"/> 升序重排（确定性的 top-k 输出）。</summary>
    private sealed class ScoredHitOrder : IComparer<ScoredHit>
    {
        public static readonly ScoredHitOrder Instance = new();

        public int Compare(ScoredHit a, ScoredHit b) => CompareHits(in a, in b);
    }

    /// <summary>最大堆：父节点是当前 top-k 里最差的一条。</summary>
    private static void BuildHeap(ScoredHit[] heap, int count)
    {
        for (var i = (count >> 1) - 1; i >= 0; i--) SiftDownFrom(heap, count, i);
    }

    private static void SiftDown(ScoredHit[] heap, int count) => SiftDownFrom(heap, count, 0);

    private static void SiftDownFrom(ScoredHit[] heap, int count, int at)
    {
        while (true)
        {
            var left = (at << 1) + 1;
            if (left >= count) return;
            var largest = left;
            var right = left + 1;
            if (right < count && CompareHits(in heap[right], in heap[left]) > 0) largest = right;
            if (CompareHits(in heap[at], in heap[largest]) >= 0) return;
            (heap[at], heap[largest]) = (heap[largest], heap[at]);
            at = largest;
        }
    }

}

/// <summary>EraStore 查询返回的候选集条目（跨段合并前的原始条目）。</summary>
/// <summary>截断前的轻量命中：只带段索引 / doc / 分数，不分配 TrackId 字符串。</summary>
internal readonly struct ScoredHit
{
    public int DocId { get; init; }
    public ushort SegmentId { get; init; }
    public int SegmentIndex { get; init; }
    public double Score { get; init; }
}

/// <summary>
/// 一步查询的结果：截断后的候选 + **未截断**的命中数（见
/// <see cref="EraQueryPlan.ExecuteDetailed"/>）。<see cref="TotalHits"/> 只用于
/// 「该步是否值得做精确度复核」的判定，不参与排序。
/// </summary>
internal readonly struct EraQueryHits
{
    public List<EraCandidate> Candidates { get; init; }

    /// <summary>该表达式在全库的活行命中数（与 <c>take</c> 无关）。</summary>
    public int TotalHits { get; init; }

    /// <summary>
    /// 本步是否有**短语 atom 被降级为纯交集**（T2.5 / positioned）。
    ///
    /// <para>只有「字段缺位置块」才会让 <see cref="Iterators.PhraseIter"/> 放弃相邻校验；
    /// 与候选打分无关，只用于 <c>explain.positioned</c>：false 表示该步的「短语」其实只是
    /// AND。无短语 atom 的步骤恒为 false（positioned 默认成立）。</para>
    /// </summary>
    public bool AnyPhraseDowngraded { get; init; }
}

internal struct EraCandidate
{
    /// <summary>显式无参构造：保证默认实例的 <see cref="TrackIdHex"/> 非 null。</summary>
    public EraCandidate() => TrackIdHex = "";

    /// <summary>段内 docId（0-based）。</summary>
    public int DocId { get; set; }

    /// <summary>track_id 十六进制（小写，与 SearchSession.Candidate.TrackId 对齐）。</summary>
    public string TrackIdHex { get; set; } = "";

    /// <summary>来自哪一段。</summary>
    public ushort SegmentId { get; set; }

    /// <summary>该文档的 bm25 分数（负值，与 FTS5 同号）。</summary>
    public double Score { get; set; }

    /// <summary>
    /// 读音趟分档（<see cref="ReadingRanker"/> 的 Prefix / Contains / Other）；
    /// 非读音趟恒为 0，不参与排序。
    /// </summary>
    public int Tier { get; set; }

    /// <summary>
    /// 多 term 元数据步的最小跨度（T3.11 邻近度，由
    /// <see cref="EraProximity.Fill"/> 写入）；未计算 = <c>int.MaxValue</c>。
    /// </summary>
    public int Proximity { get; set; } = SearchRanker.ProximityUnknown;
}
