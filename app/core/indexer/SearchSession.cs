// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Globalization;
using Microsoft.Data.Sqlite;

namespace Archoera.Indexer;

/// <summary>
/// 只读查询会话：缓存一个 EraStore 读取器（按 <c>search.era/</c> 路径复用），
/// 在库内执行「主趟 → 拼音宽松 → 日文读音 → 跨语言 → 模糊 → 中文容错」六段渐进查询。
/// S1 起这六趟由 <see cref="SearchPlanCompiler"/> 编译成有序 <see cref="Step"/>，
/// <see cref="ExecuteUncached"/> 只保留 Plan 一条执行路径。
///
/// <para><b>T3.0</b>：查询期不再打开 <c>search.db</c>；analyzer / 能力 / 选项全部来自
/// EraStore Manifest。源曲库 <c>library.db</c> 只做 snippet / highlight / 陈旧曲目过滤的
/// 只读访问。EraStore 缺失（旧索引）时查询返回空结果，索引器会在下一次运行强制全量重建。</para>
///
/// 所有调用在静态锁下串行——Dart 侧只在 UI isolate 查询，锁只用于防御。
/// </summary>
internal sealed partial class SearchSession : IDisposable
{
    private static readonly object Sync = new();
    private static SearchSession? _cached;

    private static long _cacheHits;
    private static long _cacheMisses;

    private readonly EraStore.StoreReader? _era;

    /// <summary>构造时 CURRENT 指向的文件名（null = 无 EraStore）；用于每次查询前检测重建。</summary>
    private readonly string? _eraName;

    /// <summary>构造时的提交世代（T3.10 增量写同一文件）；用于检测同文件增量更新。</summary>
    private readonly ulong _eraGen;

    private readonly string _path;
    private readonly string? _libraryDbPath;

    /// <summary>查询元数据（来自 EraStore Manifest；缺失时用保守默认值）。</summary>
    private readonly StoreMeta _meta;

    /// <summary>索引能力集合（Manifest 写入优先，旧文件按 <see cref="IndexCapabilities.FromMeta"/> 推导）。</summary>
    private readonly IReadOnlySet<string> _capabilities;

    /// <summary>模糊层词典（首次需要时从 EraStore 词典扫描并缓存）。</summary>
    private List<string>? _fuzzyVocabulary;

    /// <summary>
    /// 精确度复核用的段视图缓存（SegmentId → 段）。只在字面元数据步（Meta / scope=all 的
    /// Mixed）、单步命中 ≤ 2k 时读 DocStore 的归一列；与 <see cref="_fuzzyVocabulary"/>
    /// 一样随会话（提交世代）失效。
    /// </summary>
    private Dictionary<ushort, EraStore.SegmentReaders>? _normSegments;

    /// <summary>查询结果 LRU 容量（优化计划 §4-2：128 条 top-k）。</summary>
    internal const int CacheCapacity = 128;

    /// <summary>单条结果超过该条数时不入缓存（防大 limit 的宽命中把内存放大到百 MB 级）。</summary>
    internal const int MaxCachedItems = 500;

    /// <summary>EraStore 索引目录名（与 <see cref="IndexerEngine"/> 写入侧共用同一常量）。</summary>

    private readonly Dictionary<string, LinkedListNode<CachedQuery>> _cacheIndex =
        new(StringComparer.Ordinal);

    /// <summary>LRU 顺序：头部最新、尾部最旧。</summary>
    private readonly LinkedList<CachedQuery> _cacheOrder = new();

    private SearchSession(string path, string? libraryDbPath)
    {
        _path = Path.GetFullPath(path);
        _libraryDbPath = string.IsNullOrWhiteSpace(libraryDbPath)
            ? null
            : Path.GetFullPath(libraryDbPath);

        // T3.0: EraStore 是唯一查询路径（search.db 同目录下的 search.era/，由 CURRENT 指向最新段文件）。
        // 缺失 / 损坏时结果为空；索引器会在下一次运行强制全量重建（见 IndexerEngine）。
        var eraDir = Path.Combine(Path.GetDirectoryName(_path) ?? ".", IndexerEngine.EraStoreDirName);
        _eraName = EraStore.CurrentPointer.Read(eraDir);
        var eraFile = _eraName is { } eraName ? Path.Combine(eraDir, eraName) : null;
        if (eraFile is not null && File.Exists(eraFile))
        {
            try
            {
                _era = new EraStore.StoreReader(eraFile);
            }
            catch (Exception ex)
            {
                Log.LogWarn("indexer", $"cannot open EraStore index, query returns an empty result: {ex.Message}");
                _era = null;
            }
        }
        else
        {
            _era = null;
        }

        _meta = _era is null ? ConservativeMeta() : MetaFromManifest(_era.Manifest);
        // 能力 = Manifest 声明（旧文件按 meta 推导）− 数据包降级（§5.5.6）：
        // 缺 def_* 就不再走跨语言步，缺读音表就不再走读音步，方案协商会沿降级链下落。
        var capabilities = new HashSet<string>(
            _era is not null && _era.Manifest.Capabilities.Count > 0
                ? _era.Manifest.Capabilities
                : (IEnumerable<string>)IndexCapabilities.FromMeta(_meta),
            StringComparer.Ordinal);
        foreach (var degraded in DataPack.Current.DegradedCapabilities)
            capabilities.Remove(degraded);
        _capabilities = capabilities;
        _eraGen = _era?.Gen ?? 0;

    }

    /// <summary>EraStore 缺失时的保守元数据：不裁剪任何语言趟，analyzer / 世代按 0。</summary>
    private static StoreMeta ConservativeMeta() => new()
    {
        SchemaVersion = EraStore.Manifest.CurrentMetaVersion,
        AppliedGeneration = 0,
    };

    /// <summary>把 Manifest 的查询元数据还原成 <see cref="StoreMeta"/>（编译 / 能力协商共用）。</summary>
    internal static StoreMeta MetaFromManifest(EraStore.Manifest manifest)
    {
        var bits = manifest.OptionsBits;
        bool Has(int bit) => (bits & bit) != 0;
        return new StoreMeta
        {
            SchemaVersion = EraStore.Manifest.CurrentMetaVersion,
            AnalyzerVersion = manifest.Anchors.AnalyzerVersion,
            IndexLrc = Has(EraStore.ManifestOptionsBits.IndexLrc),
            Pinyin = Has(EraStore.ManifestOptionsBits.Pinyin),
            PinyinLyrics = Has(EraStore.ManifestOptionsBits.LyricsPinyin),
            RomajiLyrics = Has(EraStore.ManifestOptionsBits.RomajiLyrics),
            InitialsLyrics = Has(EraStore.ManifestOptionsBits.InitialsLyrics),
            AppliedGeneration = (long)manifest.Gen,
            HasJapanese = Has(EraStore.ManifestOptionsBits.HasJapanese),
            HasKorean = Has(EraStore.ManifestOptionsBits.HasKorean),
            HasHan = Has(EraStore.ManifestOptionsBits.HasHan),
            HasLatin = Has(EraStore.ManifestOptionsBits.HasLatin),
        };
    }

    /// <summary>释放缓存会话（重建索引 / 删除索引 / 退出查询前调用）。</summary>
    public static void CloseCached()
    {
        lock (Sync)
        {
            _cached?.Dispose();
            _cached = null;
        }
    }

    /// <summary>测试接缝：本进程累计的缓存命中次数（<see cref="DebugResetCacheStats"/> 清零）。</summary>
    internal static long DebugCacheHits => Interlocked.Read(ref _cacheHits);

    /// <summary>测试接缝：本进程累计的缓存未命中次数。</summary>
    internal static long DebugCacheMisses => Interlocked.Read(ref _cacheMisses);

    /// <summary>测试接缝：当前缓存的条目数（无会话时为 0）。</summary>
    internal static int DebugCacheCount
    {
        get
        {
            lock (Sync) return _cached?._cacheIndex.Count ?? 0;
        }
    }

    /// <summary>测试接缝：清零命中 / 未命中计数（不清空缓存内容）。</summary>
    internal static void DebugResetCacheStats()
    {
        Interlocked.Exchange(ref _cacheHits, 0);
        Interlocked.Exchange(ref _cacheMisses, 0);
    }

    /// <summary>
    /// 测试接缝：临时覆盖方案的策略快照（<c>null</c> = 用方案自带策略）。
    /// Q4 / Q8 的开关效应只能靠它验证（生产方案注册表固定）。
    /// </summary>
    internal static SearchPolicy? DebugPolicyOverride = null;

    /// <summary>执行一次查询；索引路径或源曲库路径变化时自动切换会话。</summary>
    public static SearchResult Run(string path, SearchRequest request, string? libraryDbPath = null)
    {
        // §5.5.6 基础归一化表缺失 → 拒绝查询（不是「悄悄少召回」）。查询入口也要拦，
        // 否则旧索引会继续被读，用户会看到与新数据包不一致的结果。
        DataPack.Current.ThrowIfFoundationMissing();
        lock (Sync)
        {
            var full = Path.GetFullPath(path);
            var library = string.IsNullOrWhiteSpace(libraryDbPath)
                ? null
                : Path.GetFullPath(libraryDbPath);
            // EraStore 每次全量重建都会换文件名（CURRENT 随之更新）；增量写入则复用同一文件、
            // 只推进提交世代。查询前同时比对指针与世代，避免继续读旧快照。
            var eraDir = Path.Combine(Path.GetDirectoryName(full) ?? ".", IndexerEngine.EraStoreDirName);
            var eraName = EraStore.CurrentPointer.Read(eraDir);
            var eraGen = eraName is not null
                && EraStore.StoreReader.TryReadCommitGen(Path.Combine(eraDir, eraName), out var gen)
                ? gen
                : 0UL;
            if (_cached is null
                || !string.Equals(_cached._path, full, StringComparison.Ordinal)
                || !string.Equals(_cached._libraryDbPath, library, StringComparison.Ordinal)
                || !string.Equals(_cached._eraName, eraName, StringComparison.Ordinal)
                || _cached._eraGen != eraGen)
            {
                _cached?.Dispose();
                _cached = new SearchSession(full, library);
            }
            return _cached.Execute(request);
        }
    }

    /// <summary>
    /// 执行一次查询（带结果 LRU 缓存，见优化计划 §4-2）。
    ///
    /// 输入去抖 250ms + 退格重放会产生同一查询的连续重复调用；命中直接返回上次的
    /// top-k（含 passes），不再走 FTS。缓存由会话实例持有，重建 / 删除 / 关闭索引时
    /// 都由 <see cref="CloseCached"/> 连同会话一起丢弃，无需额外失效逻辑。
    /// 返回的 <see cref="SearchResult"/> 视作只读：调用方（FFI 序列化 / 测试）不得修改。
    /// 线程安全：所有调用在 <see cref="Run"/> 的静态锁下串行，实例内无需再加锁。
    /// </summary>
    private SearchResult Execute(SearchRequest request)
    {
        var useCache = request.Cache;
        var key = BuildCacheKey(request);
        if (useCache && _cacheIndex.TryGetValue(key, out var node))
        {
            _cacheOrder.Remove(node);
            _cacheOrder.AddFirst(node);
            Interlocked.Increment(ref _cacheHits);
            return ApplyStaleFilter(node.Value.Result);
        }

        Interlocked.Increment(ref _cacheMisses);
        var result = ExecuteUncached(request);
        if (!useCache || result.Items.Count > MaxCachedItems) return ApplyStaleFilter(result);

        _cacheIndex[key] = _cacheOrder.AddFirst(new CachedQuery(key, result));
        if (_cacheIndex.Count > CacheCapacity)
        {
            var oldest = _cacheOrder.Last!;
            _cacheOrder.RemoveLast();
            _cacheIndex.Remove(oldest.Value.Key);
        }
        return ApplyStaleFilter(result);
    }

    /// <summary>
    /// 查询期过滤源曲库已删除的曲目（T2.9 / N12）：缓存里保留原始 top-k，
    /// 每次返回时按 <c>library.db</c> 当前内容派生，避免删除后仍吐幽灵结果。
    /// 库不存在 / 不可读 / 表缺失时**失败开放**（不过滤），只记 debug 日志。
    /// </summary>
    private SearchResult ApplyStaleFilter(SearchResult result)
    {
        if (_libraryDbPath is null || result.Items.Count == 0) return result;
        if (!File.Exists(_libraryDbPath)) return result;

        try
        {
            var wanted = result.Items
                .Select(hit => hit.TrackId)
                .Distinct(StringComparer.Ordinal)
                .ToList();
            var alive = new HashSet<string>(StringComparer.Ordinal);
            using var conn = new SqliteConnection(
                LibraryDb.ConnectionString(_libraryDbPath, readOnly: true));
            conn.Open();

            // 分批 IN：SQLite 变量上限保守取 400，结果页通常一批就够。
            for (var start = 0; start < wanted.Count; start += 400)
            {
                var chunk = wanted.Skip(start).Take(400).ToList();
                using var cmd = conn.CreateCommand();
                var names = new List<string>(chunk.Count);
                for (var i = 0; i < chunk.Count; i++)
                {
                    names.Add("@p" + i);
                    cmd.Parameters.AddWithValue("@p" + i, chunk[i]);
                }
                cmd.CommandText = $"SELECT id FROM tracks WHERE id IN ({string.Join(',', names)})";
                using var reader = cmd.ExecuteReader();
                while (reader.Read()) alive.Add(reader.GetString(0));
            }

            return alive.Count == wanted.Count ? result : result.WithoutTracks(alive);
        }
        catch (Exception ex) when (ex is SqliteException or IOException or UnauthorizedAccessException)
        {
            Log.LogWarn("indexer", $"stale track filter skipped (library.db unreadable): {ex.Message}");
            return result;
        }
    }

    /// <summary>
    /// 缓存键：查询串（trim + 小写）+ 全部影响结果的请求参数 + 会话的 AnalyzerVersion。
    ///
    /// 不做 <see cref="Analyzer"/> 的完整归一化：中文容错趟的变体是先从**原串**取
    /// CJK 子序列再逐个分析的（见 <c>SearchQuery.CjkVariants</c>），深归一化会让两个
    /// 原串落到同一键却可能产出不同变体。trim + 小写只消除对结果无影响的差异
    /// （两侧编译都会归一化 / 去空白）。
    /// </summary>
    private string BuildCacheKey(SearchRequest request)
        => string.Join('\u0001',
            request.Query.Trim().ToLowerInvariant(),
            request.Metadata ? "meta" : request.Lyrics ? "lyrics" : "all",
            request.Scheme ?? "",
            request.Limit.ToString(CultureInfo.InvariantCulture),
            request.Offset.ToString(CultureInfo.InvariantCulture),
            request.Fuzzy ? "fuzzy" : "exact",
            request.MinExact.ToString(CultureInfo.InvariantCulture),
            request.CandidateCap.ToString(CultureInfo.InvariantCulture),
            request.Explain ? "explain" : "plain",
            request.Snippet ? "snippet" : "nosnippet",
            request.Highlight ? "highlight" : "nohighlight",
            request.CursorRaw ?? "",
            ((int)request.TotalMode).ToString(CultureInfo.InvariantCulture),
            _meta.AnalyzerVersion.ToString(CultureInfo.InvariantCulture));

    /// <summary>LRU 条目：键 + 已合并去重的 top-k 结果（只读共享）。</summary>
    private sealed record CachedQuery(string Key, SearchResult Result);

    public void Dispose()
    {
        // 先把会话内可能较大的缓存引用断开，再释放 mmap：GC 不必等整棵对象图
        // 自然不可达就能回收（重建 / 增量换世代时立刻生效）。
        _fuzzyVocabulary = null;
        _normSegments = null;
        _cacheIndex.Clear();
        _cacheOrder.Clear();
        _era?.Dispose();
        MemoryTrim.Request();
    }
}
