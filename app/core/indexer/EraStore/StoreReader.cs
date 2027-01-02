// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Buffers;
using System.Buffers.Binary;
using System.IO.MemoryMappedFiles;

namespace Archoera.Indexer.EraStore;

/// <summary>
/// EraStore 只读查询入口（S3 / T3.0 新增）。
///
/// <para>打开 EraStore 索引文件（单文件多段），恢复最新有效提交（CommitSlot CRC 校验），
/// 暴露每段的 <see cref="DocStoreReader"/> / <see cref="TermDictReader"/> /
/// <see cref="PostingsReader"/> 三元组，供上层（<see cref="SearchSession"/>）拼装迭代器跑查询。</para>
///
/// <para>简单版：整文件一次读入 <see cref="byte"/> 数组，各 section body 以
/// <see cref="ReadOnlyMemory{byte}"/> 切片返回（索引文件通常 ≤50MB，完全在托管堆预算内；
/// 后续 benchmark 若不够，换 <c>MemoryMappedFile</c> + unsafe mmap 方案）。Dispose 时释放文件句柄。</para>
/// </summary>
internal sealed class StoreReader : IDisposable
{
    private readonly FileStream _stream;
    private readonly MemoryMappedFile _mapped;
    private readonly MemoryMappedViewAccessor _view;
    private readonly MappedMemoryManager _manager;
    private readonly ReadOnlyMemory<byte> _file;
    private readonly Manifest _manifest;
    private readonly ushort[] _segmentIds;
    private readonly Dictionary<(SectionKind, ushort), SectionRef> _sections;
    private readonly Dictionary<ushort, HashSet<int>> _deadBySegment;

    /// <summary>各字段平均长度缓存（见 <see cref="AverageDocLengths"/>）。</summary>
    private double[]? _avgDocLens;

    /// <summary>
    /// 表达式 → 逐 atom 全局 df 缓存（T3.14）。宽命中 / 前缀展开的 df 需要扫一遍倒排，
    /// 同一代内重复查询（翻页 / 输入过程 / 基准重复）可直接复用；reader 随世代重开，
    /// 无需额外失效。上限 128 条（每条 ≤ 32 atom）。
    /// </summary>
    private readonly Dictionary<string, int[]> _dfCache = new(StringComparer.Ordinal);
    private readonly object _dfLock = new();
    private const int DfCacheCapacity = 128;

    /// <summary>
    /// 单术语 df（Q8）：<c>字段 + 词条</c> → 全段 df 之和。字典 df 是墓碑无关的近似
    /// （死行仍计入），只用于「跳过必然宽命中的步骤」这类成本判定，不参与 bm25。
    /// </summary>
    private readonly Dictionary<string, int> _termDfCache = new(StringComparer.Ordinal);
    private const int TermDfCacheCapacity = 512;

    /// <summary>表达式 df 估算缓存（Q8）：键 = 完整表达式。</summary>
    private readonly Dictionary<string, int> _exprDfCache = new(StringComparer.Ordinal);
    private const int ExprDfCacheCapacity = 128;

    /// <summary>前缀 df 估算最多展开的词条数；超过即视为「接近整库」（返回 TotalDocs）。</summary>
    private const int DfEstimatePrefixCap = 4_096;

    /// <summary>逐段歌词置信度位图缓存（T4.2）：键 = 段号；与 reader 生命周期一致。</summary>
    private readonly Dictionary<ushort, LyricsMask> _lyricsMasks = new();
    private readonly object _lyricsMaskLock = new();

    /// <summary>取表达式缓存的 df；atom 数不符（表达式相同但解析结果异常）视为未命中。</summary>
    internal bool TryGetDf(
        string expression, LyricsConfidencePolicy policy, int atomCount, out int[] dfs)
    {
        var key = DfKey(expression, policy);
        lock (_dfLock)
        {
            if (_dfCache.TryGetValue(key, out var cached) && cached.Length == atomCount)
            {
                dfs = cached;
                return true;
            }
        }
        dfs = Array.Empty<int>();
        return false;
    }

    /// <summary>写入表达式 df（容量满时整表清空，避免无界增长）。</summary>
    internal void PutDf(string expression, LyricsConfidencePolicy policy, int[] dfs)
    {
        var key = DfKey(expression, policy);
        lock (_dfLock)
        {
            if (_dfCache.Count >= DfCacheCapacity) _dfCache.Clear();
            _dfCache[key] = dfs;
        }
    }

    /// <summary>
    /// df 缓存键带上置信度策略：同一表达式的「全量 df」与「过滤后 df」不同，
    /// 混用会让 bm25 的 idf 错位。
    /// </summary>
    private static string DfKey(string expression, LyricsConfidencePolicy policy)
        => policy == LyricsConfidencePolicy.None
            ? expression
            : ((char)('0' + (int)policy)).ToString() + '\u0001' + expression;

    /* ------------------------------------------------------------------ */
    /* df 预算估算（Q8：计划 / 执行前的成本近似，不参与排序）              */
    /* ------------------------------------------------------------------ */

    private static readonly FieldId[] AllFieldIds =
        Enumerable.Range(1, 12).Select(i => (FieldId)i).ToArray();

    /// <summary>
    /// 单个词条在某字段上的全段 df 之和（前缀形态按词典前缀展开累加）。
    ///
    /// <para>墓碑无关（死行仍计入）——估算只用于跳过「必然宽命中」的步骤，
    /// 不作为 bm25 的 df。前缀展开超过 <see cref="DfEstimatePrefixCap"/> 时返回
    /// <see cref="TotalDocs"/>（视为整库宽命中）。结果按 <c>(前缀, 字段, 词条)</c> 缓存。</para>
    /// </summary>
    internal int TermDf(FieldId field, string term, bool prefix)
    {
        if (term.Length == 0) return 0;
        var key = (prefix ? "\u0001" : "\u0000") + ((char)(byte)field) + term;
        lock (_dfLock)
        {
            if (_termDfCache.TryGetValue(key, out var cached)) return cached;
        }

        long df = 0;
        var count = 0;
        foreach (var segment in OpenPerSegment())
        {
            if (prefix)
            {
                var budget = DfEstimatePrefixCap - count;
                if (budget <= 0)
                {
                    df = TotalDocs;
                    count = DfEstimatePrefixCap;
                    break;
                }
                var terms = segment.Dict.ScanPrefix(field, term, budget);
                foreach (var info in terms) df += info.Df;
                count += terms.Count;
                if (count >= DfEstimatePrefixCap)
                {
                    df = TotalDocs;
                    break;
                }
                continue;
            }
            if (segment.Dict.TryFind(field, term, out var found)) df += found.Df;
        }

        var value = (int)Math.Min(df, TotalDocs);
        lock (_dfLock)
        {
            if (_termDfCache.Count >= TermDfCacheCapacity) _termDfCache.Clear();
            _termDfCache[key] = value;
        }
        return value;
    }

    /// <summary>
    /// 单个 atom 的 df 估算：按字段分别取「各词条 df 的最小值」（短语要求全部词条都出现），
    /// 再把各字段相加（同一 doc 命中多列会轻微重复计数，属可接受的近似）。
    /// </summary>
    internal int AtomDf(IReadOnlyList<string> tokens, bool prefixLast, IReadOnlyList<FieldId>? fields)
    {
        if (tokens.Count == 0) return 0;
        var scope = fields ?? AllFieldIds;
        long total = 0;
        foreach (var field in scope)
        {
            var min = int.MaxValue;
            for (var i = 0; i < tokens.Count; i++)
            {
                var df = TermDf(field, tokens[i], prefixLast && i == tokens.Count - 1);
                if (df < min) min = df;
                if (min == 0) break;
            }
            if (min != int.MaxValue) total += min;
        }
        return (int)Math.Min(total, TotalDocs);
    }

    /// <summary>
    /// 表达式 df 估算（Q8）：列作用域收窄字段族；<c>AND</c> 取子节点最小值、
    /// <c>OR</c> 取子节点之和（并按 <see cref="TotalDocs"/> 截断）。解析失败返回 0
    /// （＝未知，调用方不应据此跳过步骤）。结果按完整表达式缓存。
    /// </summary>
    internal int EstimateDf(string expression)
    {
        if (string.IsNullOrEmpty(expression)) return 0;
        lock (_dfLock)
        {
            if (_exprDfCache.TryGetValue(expression, out var cached)) return cached;
        }

        FtsNode root;
        try
        {
            root = FtsExpression.Parse(expression);
        }
        catch (FormatException)
        {
            return 0;
        }

        var estimate = (int)Math.Min(WalkDf(root, AllFieldIds), TotalDocs);
        lock (_dfLock)
        {
            if (_exprDfCache.Count >= ExprDfCacheCapacity) _exprDfCache.Clear();
            _exprDfCache[expression] = estimate;
        }
        return estimate;
    }

    private long WalkDf(FtsNode node, IReadOnlyList<FieldId>? fields)
    {
        switch (node)
        {
            case FtsScope scope:
                return WalkDf(scope.Child, NarrowFields(fields, scope.Columns));
            case FtsAnd and:
            {
                long min = long.MaxValue;
                foreach (var child in and.Children)
                {
                    var value = WalkDf(child, fields);
                    if (value < min) min = value;
                }
                return min == long.MaxValue ? 0 : min;
            }
            case FtsOr or:
            {
                long sum = 0;
                foreach (var child in or.Children) sum += WalkDf(child, fields);
                return sum;
            }
            case FtsPhrase phrase:
                return AtomDf(phrase.Tokens, phrase.PrefixLast, fields);
            case FtsTerm term:
                return AtomDf(new[] { term.Token }, term.Prefix, fields);
            default:
                return 0;
        }
    }

    /// <summary>列作用域收窄：与已有字段族取交集；列名全部不认识时退回原字段族。</summary>
    private static IReadOnlyList<FieldId>? NarrowFields(
        IReadOnlyList<FieldId>? fields, IReadOnlyList<string> columns)
    {
        var mapped = new List<FieldId>(columns.Count);
        foreach (var column in columns)
        {
            if (EraQueryPlan.ColumnFields.TryGetValue(column, out var field)) mapped.Add(field);
        }
        if (mapped.Count == 0) return fields;
        if (fields is null) return mapped;
        var keep = new List<FieldId>(mapped.Count);
        foreach (var field in mapped)
        {
            if (fields.Contains(field)) keep.Add(field);
        }
        return keep.Count > 0 ? keep : mapped;
    }

    /// <summary>某段的歌词置信度位图（首次需要时构建并缓存）。</summary>
    internal LyricsMask GetLyricsMask(SegmentReaders segment)
    {
        lock (_lyricsMaskLock)
        {
            if (_lyricsMasks.TryGetValue(segment.SegmentId, out var mask)) return mask;
            mask = LyricsMask.Build(segment.Docs);
            _lyricsMasks[segment.SegmentId] = mask;
            return mask;
        }
    }

    /// <summary>打开一个 EraStore 索引文件。</summary>
    /// <exception cref="InvalidDataException">Header / CommitSlot / Manifest 损坏</exception>
    public StoreReader(string path)
    {
        if (string.IsNullOrWhiteSpace(path))
            throw new ArgumentException("path must not be empty", nameof(path));
        if (!File.Exists(path))
            throw new FileNotFoundException("EraStore index file not found", path);

        // 零拷贝 mmap：查询期只做文件页缺页，匿名 RSS 不随索引体积增长（§8.0 rss_query）。
        // 同一文件被增量写入时，本视图保持打开时的长度快照；提交世代变化由 SearchSession 重开。
        _stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
        _mapped = MemoryMappedFile.CreateFromFile(
            _stream, null, 0, MemoryMappedFileAccess.Read, HandleInheritability.None, leaveOpen: true);
        _view = _mapped.CreateViewAccessor(0, 0, MemoryMappedFileAccess.Read);
        _manager = new MappedMemoryManager(_view, checked((int)_stream.Length));
        _file = _manager.Memory;
        _manifest = RecoverManifest();
        _segmentIds = _manifest.Sections
            .Where(s => s.Kind == SectionKind.DocStore)
            .Select(s => s.SegmentId)
            .Distinct()
            .OrderBy(id => id)
            .ToArray();
        _sections = new Dictionary<(SectionKind, ushort), SectionRef>(_manifest.Sections.Count);
        foreach (var s in _manifest.Sections)
            _sections[(s.Kind, s.SegmentId)] = s;

        // 墓碑（T3.10）：增量写入把旧版本标成死行而不重写段，查询必须按段过滤。
        _deadBySegment = new Dictionary<ushort, HashSet<int>>();
        foreach (var s in _manifest.Sections)
        {
            if (s.Kind != SectionKind.Tombs) continue;
            var docStore = _sections.TryGetValue((SectionKind.DocStore, s.SegmentId), out var docs)
                ? (int)docs.Docs
                : 0;
            var dead = new HashSet<int>(Tombstones.Read(_file.Slice((int)s.Offset, (int)s.Length), docStore));
            if (_deadBySegment.TryGetValue(s.SegmentId, out var existing)) existing.UnionWith(dead);
            else _deadBySegment[s.SegmentId] = dead;
        }
    }

    /// <summary>
    /// 只读打开 Manifest（不加载段体）。索引器用它判断 EraStore 是否缺失 / 落后 / 缺元数据；
    /// 任何 IO / 格式问题都返回 null，由调用方决定是否全量重建。
    /// </summary>
    public static Manifest? TryReadManifest(string path)
    {
        if (string.IsNullOrWhiteSpace(path) || !File.Exists(path)) return null;
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            if (stream.Length < EraFormat.DataStart) return null;

            var header = new byte[EraFormat.HeaderSize];
            stream.ReadExactly(header);
            ValidateHeader(header);

            var raw = new byte[EraFormat.CommitSlotCount * EraFormat.CommitSlotSize];
            stream.ReadExactly(raw);

            CommitSlot? best = null;
            Manifest? bestManifest = null;
            var hasBest = false;

            for (var i = 0; i < EraFormat.CommitSlotCount; i++)
            {
                var slot = ParseSlot(raw.AsSpan(i * EraFormat.CommitSlotSize, EraFormat.CommitSlotSize));
                if (slot.Gen < 1 || slot.ManifestLength == 0
                    || slot.ManifestLength > EraFormat.MaxManifestBytes
                    || slot.ManifestOffset < EraFormat.DataStart) continue;

                var end = slot.ManifestOffset + slot.ManifestLength;
                if (end < slot.ManifestOffset || end > (ulong)stream.Length) continue;

                stream.Position = (long)slot.ManifestOffset;
                var bytes = new byte[slot.ManifestLength];
                stream.ReadExactly(bytes);
                if (Crc32C.Compute(bytes) != slot.ManifestCrc) continue;

                Manifest manifest;
                try { manifest = Manifest.Parse(bytes); }
                catch (InvalidDataException) { continue; }
                if (manifest.Gen != slot.Gen) continue;

                if (!hasBest || slot.SlotSeq > best!.SlotSeq)
                {
                    best = slot;
                    bestManifest = manifest;
                    hasBest = true;
                }
            }
            return bestManifest;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            return null;
        }
    }

    /// <summary>
    /// 只读最新有效提交的 gen（不解析 Manifest）：供查询会话判断同一文件是否被增量更新。
    /// 文件缺失 / 损坏返回 false。
    /// </summary>
    public static bool TryReadCommitGen(string path, out ulong gen)
    {
        gen = 0;
        if (string.IsNullOrWhiteSpace(path) || !File.Exists(path)) return false;
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            if (stream.Length < EraFormat.DataStart) return false;

            var header = new byte[EraFormat.HeaderSize];
            stream.ReadExactly(header);
            ValidateHeader(header);

            var raw = new byte[EraFormat.CommitSlotCount * EraFormat.CommitSlotSize];
            stream.ReadExactly(raw);

            var bestSeq = ulong.MinValue;
            var found = false;
            for (var i = 0; i < EraFormat.CommitSlotCount; i++)
            {
                var slot = ParseSlot(raw.AsSpan(i * EraFormat.CommitSlotSize, EraFormat.CommitSlotSize));
                if (slot.Gen < 1 || slot.ManifestLength == 0
                    || slot.ManifestOffset < EraFormat.DataStart
                    || slot.ManifestOffset + slot.ManifestLength > (ulong)stream.Length) continue;
                if (!found || slot.SlotSeq >= bestSeq)
                {
                    bestSeq = slot.SlotSeq;
                    gen = slot.Gen;
                    found = true;
                }
            }
            return found;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or InvalidDataException)
        {
            return false;
        }
    }

    /// <summary>当前世代号（≥1 表示有有效提交）。</summary>
    public ulong Gen => _manifest.Gen;

    /// <summary>段数（DocStore 段数 = 物理段数）。</summary>
    public int SegmentCount => _segmentIds.Length;

    /// <summary>所有段 doc 数之和（bm25 需要）。</summary>
    public uint TotalDocs => _manifest.DocCount;

    /// <summary>原始 Manifest（供上层做 anchors 检查）。</summary>
    public Manifest Manifest => _manifest;

    /// <summary>
    /// 取某段的某类 section body（只读视图，引用整文件 byte[] 切片，零拷贝）。
    /// </summary>
    public ReadOnlyMemory<byte> GetSectionBody(SectionKind kind, ushort segmentId)
    {
        if (!_sections.TryGetValue((kind, segmentId), out var section))
            throw new InvalidOperationException($"missing {kind} (seg={segmentId})");
        return _file.Slice((int)section.Offset, (int)section.Length);
    }

    /// <summary>
    /// 可选段体：存在时返回切片，否则返回空。用于 <see cref="SectionKind.Positions"/>——
    /// 一个段的所有词条都免位置时，Builder 不写 Positions 段（不是损坏）；
    /// 空内存交给 <see cref="PostingsReader"/> 时按「该段没有任何位置块」处理。
    /// </summary>
    public bool TryGetSectionBody(
        SectionKind kind, ushort segmentId, out ReadOnlyMemory<byte> body)
    {
        if (_sections.TryGetValue((kind, segmentId), out var section))
        {
            body = _file.Slice((int)section.Offset, (int)section.Length);
            return true;
        }
        body = ReadOnlyMemory<byte>.Empty;
        return false;
    }

    /// <summary>
    /// 按 Manifest 里的段引用直接取段体（供去碎片等「逐引用原样复制」的路径使用：
    /// 不经过 <c>(kind, seg)</c> 字典，重复引用 / 未知顺序也能逐条复制）。
    /// </summary>
    public ReadOnlyMemory<byte> GetSectionBody(SectionRef section)
    {
        ArgumentNullException.ThrowIfNull(section);
        var end = section.Offset + section.Length;
        if (end < section.Offset || end > (ulong)_file.Length)
            throw new InvalidDataException($"segment reference out of range (off={section.Offset}, len={section.Length})");
        return _file.Slice((int)section.Offset, (int)section.Length);
    }

    /// <summary>
    /// 读取全部活文档的增量状态（T3.10）：<c>track_id → mtime / 侧车锚点</c>。
    /// 只读 DocStore 的 track 与状态列，不碰倒排 / 歌词；避免生产增量再依赖 SQLite 状态表。
    /// </summary>
    public Dictionary<string, EraTrackState> LoadTrackState()
    {
        var state = new Dictionary<string, EraTrackState>(StringComparer.Ordinal);
        foreach (var seg in OpenPerSegment())
        {
            var count = seg.Docs.Count;
            for (var doc = 0; doc < count; doc++)
            {
                if (!seg.IsLive(doc)) continue;
                var id = seg.Docs.TrackId(doc);
                if (id.Length == 0) continue;
                state[id] = new EraTrackState
                {
                    Mtime = seg.Docs.Mtime(doc),
                    LrcMtime = seg.Docs.LrcMtime(doc),
                    LrcSize = seg.Docs.LrcSize(doc),
                    MetaHash = seg.Docs.MetaHash(doc),
                };
            }
        }
        return state;
    }

    /// <summary>每段三元组（按 SegmentId 升序）。</summary>
    public List<SegmentReaders> OpenPerSegment()
    {
        var list = new List<SegmentReaders>(_segmentIds.Length);
        foreach (var seg in _segmentIds)
        {
            // Positions 是可选段：整段所有词条免位置时不存在（Builder 只在非空时追加）。
            // 空内存 = 该段没有位置块；DocStore / Dict / DictIndex / Postings 仍必须存在。
            TryGetSectionBody(SectionKind.Positions, seg, out var positions);
            list.Add(new SegmentReaders(
                seg,
                new DocStoreReader(GetSectionBody(SectionKind.DocStore, seg)),
                new TermDictReader(
                    GetSectionBody(SectionKind.Dict, seg),
                    GetSectionBody(SectionKind.DictIndex, seg)),
                new PostingsReader(
                    GetSectionBody(SectionKind.Postings, seg),
                    positions),
                _deadBySegment.TryGetValue(seg, out var dead) ? dead : null));
        }
        return list;
    }

    /// <summary>
    /// 各字段平均文档长度（下标 = FieldId - 1），bm25 的 <c>avgdl</c>。
    ///
    /// <para>对齐 FTS5 <c>bm25()</c> 的语义：某列的平均长度 = 全库该列 token 总数 / 行数
    /// （**空列也计入分母**，用 10 行实测验证过）。首次调用时全量扫描 DocLen 表，之后缓存。</para>
    /// </summary>
    public ReadOnlySpan<double> AverageDocLengths()
    {
        if (_avgDocLens is not null) return _avgDocLens;

        var sums = new long[12];
        var docs = OpenPerSegment();
        foreach (var seg in docs)
        {
            var count = seg.Docs.Count;
            for (var doc = 0; doc < count; doc++)
            {
                if (!seg.IsLive(doc)) continue;
                for (var fi = 0; fi < 12; fi++)
                    sums[fi] += seg.Docs.DocLen(doc, (FieldId)(fi + 1));
            }
        }

        var avg = new double[12];
        if (TotalDocs > 0)
        {
            for (var fi = 0; fi < 12; fi++)
                avg[fi] = (double)sums[fi] / TotalDocs;
        }
        _avgDocLens = avg;
        return avg;
    }

    public void Dispose()
    {
        ((IDisposable)_manager).Dispose();
        _view.Dispose();
        _mapped.Dispose();
        // CreateFromFile 用了 leaveOpen: true：FileStream 必须在这里显式关闭。
        // 否则每次索引更新（打开新世代 / 读增量状态 / 合并 / 去碎片）都会漏一个
        // 文件句柄，长期运行后表现为句柄数上涨、Windows 上旧世代文件删不掉。
        _stream.Dispose();
    }

    /* ------------------------------------------------------------------ */
    /* Manifest 恢复（复用 EraStore.IndexFile 的 CommitSlot 逻辑）          */
    /* ------------------------------------------------------------------ */

    private Manifest RecoverManifest()
    {
        if (_file.Length < EraFormat.DataStart)
            throw new InvalidDataException("EraStore index file shorter than Header + dual slots");

        ValidateHeader(_file.Span[..EraFormat.HeaderSize]);

        CommitSlot? best = null;
        Manifest? bestManifest = null;
        var hasBest = false;

        for (var i = 0; i < EraFormat.CommitSlotCount; i++)
        {
            CommitSlot slot;
            try { slot = ReadSlot(i); }
            catch (InvalidDataException) { continue; }

            var manifest = TryReadManifest(slot);
            if (manifest is null || slot.Gen != manifest.Gen) continue;

            if (!hasBest || slot.SlotSeq > best!.SlotSeq)
            {
                best = slot;
                bestManifest = manifest;
                hasBest = true;
            }
        }
        if (!hasBest || bestManifest is null)
            throw new InvalidDataException("EraStore index has no valid commit");

        return bestManifest;
    }

    private static void ValidateHeader(ReadOnlySpan<byte> header) => IndexFile.ValidateHeader(header);

    private CommitSlot ReadSlot(int index)
    {
        if ((uint)index >= EraFormat.CommitSlotCount)
            throw new ArgumentOutOfRangeException(nameof(index));
        var at = EraFormat.CommitSlotOffset + index * EraFormat.CommitSlotSize;
        if (at + EraFormat.CommitSlotSize > _file.Length)
            throw new InvalidDataException("commit slot out of range");
        return ParseSlot(_file.Span.Slice(at, EraFormat.CommitSlotSize));
    }

    /// <summary>解析 32B 提交槽（布局见设计文档 §3.3.0.1）。</summary>
    private static CommitSlot ParseSlot(ReadOnlySpan<byte> raw)
    {
        if (raw.Length < EraFormat.CommitSlotSize)
            throw new InvalidDataException("commit slot too short");
        return new CommitSlot
        {
            Gen = BinaryPrimitives.ReadUInt64LittleEndian(raw),
            ManifestOffset = BinaryPrimitives.ReadUInt64LittleEndian(raw[8..]),
            ManifestLength = BinaryPrimitives.ReadUInt32LittleEndian(raw[16..]),
            ManifestCrc = BinaryPrimitives.ReadUInt32LittleEndian(raw[20..]),
            SlotSeq = BinaryPrimitives.ReadUInt64LittleEndian(raw[24..]),
        };
    }

    private Manifest? TryReadManifest(CommitSlot slot)
    {
        if (slot.Gen < 1) return null;
        if (slot.ManifestLength == 0 || slot.ManifestLength > EraFormat.MaxManifestBytes) return null;
        if (slot.ManifestOffset < EraFormat.DataStart) return null;
        var end = slot.ManifestOffset + slot.ManifestLength;
        if (end < slot.ManifestOffset || end > (ulong)_file.Length) return null;

        var bytes = _file.Slice((int)slot.ManifestOffset, (int)slot.ManifestLength);
        if (Crc32C.Compute(bytes.Span) != slot.ManifestCrc) return null;
        try { return Manifest.Parse(bytes.Span); }
        catch (InvalidDataException) { return null; }
    }
}

/// <summary>
/// 把只读 mmap 视图包装成 <see cref="ReadOnlyMemory{Byte}"/>，保持既有 section 切片 API 不变。
/// 生命周期由 <see cref="StoreReader"/> 的 Dispose 负责（先释放指针，再关视图 / 映射）。
/// </summary>
internal sealed unsafe class MappedMemoryManager : MemoryManager<byte>
{
    private readonly MemoryMappedViewAccessor _view;
    private byte* _pointer;
    private readonly int _length;

    public MappedMemoryManager(MemoryMappedViewAccessor view, int length)
    {
        _view = view;
        _length = length;
        _view.SafeMemoryMappedViewHandle.AcquirePointer(ref _pointer);
    }

    public override Span<byte> GetSpan()
    {
        if (_pointer == null) throw new ObjectDisposedException(nameof(MappedMemoryManager));
        return new Span<byte>(_pointer, _length);
    }

    public override MemoryHandle Pin(int elementIndex = 0)
    {
        if (_pointer == null) throw new ObjectDisposedException(nameof(MappedMemoryManager));
        return new MemoryHandle(_pointer + elementIndex);
    }

    public override void Unpin() { }

    protected override void Dispose(bool disposing)
    {
        if (_pointer == null) return;
        if (disposing) _view.SafeMemoryMappedViewHandle.ReleasePointer();
        _pointer = null;
    }
}

/// <summary>一条活文档的增量状态（DocStore v2 状态列 + v6 元数据哈希）。</summary>
internal sealed class EraTrackState
{
    public long Mtime { get; set; }
    public long LrcMtime { get; set; }
    public long LrcSize { get; set; }

    /// <summary>元数据内容哈希（DocStore v6）；0 = 旧夹具 / 未提供。</summary>
    public ulong MetaHash { get; set; }
}

/// <summary>一段 EraStore 的三元组（DocStore + TermDict + Postings）。</summary>
internal sealed class SegmentReaders
{
    public readonly ushort SegmentId;
    public readonly DocStoreReader Docs;
    public readonly TermDictReader Dict;
    public readonly PostingsReader Postings;

    /// <summary>该段墓碑标记的死 doc（null = 无墓碑）。</summary>
    private readonly HashSet<int>? _dead;

    public SegmentReaders(
        ushort segmentId, DocStoreReader docs, TermDictReader dict, PostingsReader postings,
        HashSet<int>? dead = null)
    {
        SegmentId = segmentId;
        Docs = docs;
        Dict = dict;
        Postings = postings;
        _dead = dead;
    }

    /// <summary>该 doc 是否仍是活行（T3.10：增量写入只加墓碑、不重写旧段）。</summary>
    public bool IsLive(int doc) => _dead is null || !_dead.Contains(doc);
}
