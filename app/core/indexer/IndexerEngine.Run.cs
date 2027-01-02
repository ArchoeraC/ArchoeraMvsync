// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Diagnostics;

namespace Archoera.Indexer;

public sealed partial class IndexerEngine
{
    /// <summary>
    /// 构建 / 增量更新 EraStore 索引（唯一写入路径）。
    /// </summary>
    /// <param name="libraryPath">源 <c>library.db</c> 路径（只读）。</param>
    /// <param name="indexPath">目标索引路径（<c>search.db</c> 仅作目录锚点）。</param>
    /// <param name="full">true = 强制全量；false = 增量（版本不符时自动升级为全量）。</param>
    public IndexerResult Run(
        string libraryPath, string indexPath, bool full, IndexerOptions options,
        CancellationToken cancellationToken = default)
    {
        var stopwatch = Stopwatch.StartNew();
        if (!File.Exists(libraryPath))
            throw new FileNotFoundException("source library not found", libraryPath);

        // §5.5.6 基础表硬门禁：nfkc / accent_fold / variant_fold 缺一即拒绝构建。
        // 这三张表影响**所有**词元，缺了就不能「降级成可用的索引」——宁可报错让用户重装。
        var dataPack = DataPack.Current;
        dataPack.ThrowIfFoundationMissing();

        if (options.IndexLrc && !LibraryHasLrcColumns(libraryPath))
        {
            Log.LogWarn("indexer",
                "library.db has no .lrc sidecar columns (lyrics_lrc/lrc_mtime): this build assumes no sidecars. "
                + "run a media scan first (the scanner parses sidecars into the library), then rerun the indexer");
        }

        var eraDir = Path.Combine(Path.GetDirectoryName(Path.GetFullPath(indexPath)) ?? ".", EraStoreDirName);
        var currentName = EraStore.CurrentPointer.Read(eraDir);
        var eraPath = currentName is null ? null : Path.Combine(eraDir, currentName);

        EraStore.Manifest? manifest = null;
        var state = new Dictionary<string, EraStore.EraTrackState>(StringComparer.Ordinal);
        // full=true 时不需要旧世代状态：接下来一定会清空 manifest / state 并全量重写。
        // 之前无条件 LoadTrackState() 会在每次“选项变化 / 手动重建”时把 48k 曲目的
        // track 映射完整读进内存，既慢又把构建峰值抬高。
        if (!full && eraPath is not null && File.Exists(eraPath))
        {
            manifest = EraStore.StoreReader.TryReadManifest(eraPath);
            if (manifest is not null)
            {
                try
                {
                    using var reader = new EraStore.StoreReader(eraPath);
                    state = reader.LoadTrackState();
                }
                catch (Exception ex)
                {
                    Log.LogWarn("indexer", $"read EraStore incremental state failed, rebuilding fully: {ex.Message}");
                    manifest = null;
                    state.Clear();
                }
            }
        }

        var eraFull = full
            || manifest is null
            || manifest.MetaVersion < EraStore.Manifest.CurrentMetaVersion
            || !EraAnchorsMatch(manifest, options, dataPack);
        if (eraFull)
        {
            var detail = $"full={full} manifest={(manifest is null ? "null" : "ok")}"
                + (manifest is null
                    ? ""
                    : $" meta={manifest.MetaVersion} analyzer={manifest.Anchors.AnalyzerVersion}"
                        + $" bits={manifest.OptionsBits} dataPack={manifest.Anchors.DataPackId}"
                        + $" pack={dataPack.Id}");
            if (full) Log.LogInfo("indexer", $"EraStore full rebuild: {detail}");
            else Log.LogWarn("indexer", $"EraStore not ready / metadata mismatch, rebuilding fully: {detail}");
            manifest = null;
            state.Clear();
        }

        var profile = manifest is null ? new ScriptProfile() : ScriptProfile.FromManifest(manifest);
        long generation = ReadScannerGeneration(libraryPath);
        var total = CountTracks(libraryPath);
        int processed = 0, indexed = 0, deleted = 0;
        // V6 护栏触发计数：layers = (曲目, 层) 维度；tracks = 受影响曲目数（去重）。
        int lyricsTruncatedLayers = 0, lyricsTruncatedTracks = 0;

        void Fire(string phase, string current) => _progress?.Invoke(new IndexerProgress
        {
            Phase = phase,
            Total = total,
            Processed = processed,
            Indexed = indexed,
            Deleted = deleted,
            Current = current,
            LyricsTruncatedLayers = lyricsTruncatedLayers,
            LyricsTruncatedTracks = lyricsTruncatedTracks,
        });

        Fire("collect", eraFull ? "full" : "incremental");

        var dirty = new List<DirtyTrack>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var probe in ReadTrackProbes(libraryPath, cancellationToken))
        {
            cancellationToken.ThrowIfCancellationRequested();
            processed++;
            seen.Add(probe.Id);

            var isDirty = eraFull;
            if (!isDirty)
            {
                if (!state.TryGetValue(probe.Id, out var existing))
                {
                    isDirty = true;
                }
                else
                {
                    isDirty = existing.Mtime != probe.Mtime
                        || (options.IndexLrc
                            ? existing.LrcMtime != probe.LrcMtime || existing.LrcSize != probe.LrcSize
                            : existing.LrcMtime != 0 || existing.LrcSize != 0)
                        // S6：直接改 library.db 的元数据（不碰音频）时 file_mtime 不变，靠内容哈希发现。
                        || existing.MetaHash != probe.MetaHash;
                }
            }

            // 全量构建由 BuildFullEra 流式读内容，不需要先把所有脏曲收集到列表。
            if (!eraFull && isDirty) dirty.Add(new DirtyTrack { Id = probe.Id, Path = probe.Path });
            if (processed % ProgressEvery == 0) Fire("collect", probe.Path);
        }
        total = seen.Count;

        var eraDocs = new List<EraStore.AnalyzedDoc>(eraFull ? 0 : dirty.Count);
        if (!eraFull)
        {
            // 增量路径只分析脏曲；全量构建由 BuildFullEra 分块流式分析，
            // 不能先把全库 AnalyzedDoc 收进 List（48.7k 真实歌词会到 GiB 级）。
            for (var offset = 0; offset < dirty.Count; offset += ContentChunkSize)
            {
                cancellationToken.ThrowIfCancellationRequested();
                var chunk = dirty.GetRange(offset, Math.Min(ContentChunkSize, dirty.Count - offset));
                var contents = ReadTrackContents(libraryPath, chunk, cancellationToken);
                ContentQueries++;
                foreach (var item in chunk)
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    if (!contents.TryGetValue(item.Id, out var track))
                    {
                        Log.LogWarn("indexer", $"track disappeared during indexing, skipped: {item.Id}");
                        continue;
                    }
                    var (tokens, truncatedLayers, lyricLines) = BuildTokens(track, options, generation);
                    if (truncatedLayers > 0)
                    {
                        lyricsTruncatedLayers += truncatedLayers;
                        lyricsTruncatedTracks++;
                    }
                    profile.Add(tokens);
                    eraDocs.Add(BuildEraDoc(track, tokens, lyricLines));
                    indexed++;
                    if (indexed % ProgressEvery == 0) Fire("index", item.Path);
                }
            }
        }

        var deletes = new List<byte[]>();
        foreach (var trackId in state.Keys)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (seen.Contains(trackId)) continue;
            deletes.Add(EncodeTrackId(trackId).Bytes);
            deleted++;
        }

        Fire("commit", "");

        var wroteEra = false;
        var eraIncremental = false;
        var eraMerged = false;
        var eraSegments = 0;
        var eraLive = 0;
        var eraDead = 0;
        var eraCompacted = false;
        var eraSegmentsBeforeCompact = 0;
        var eraCompactMs = 0L;
        var eraDefragged = false;
        var eraDefragMs = 0L;
        var eraFileBytesAfter = 0L;

        (int Live, int Segments) BuildFullNow()
        {
            var eraName = $"search-{DateTime.UtcNow.Ticks}.eraindex";
            var eraPath = Path.Combine(eraDir, eraName);
            var build = BuildFullEra(
                eraDir, eraName, libraryPath, seen, options, generation,
                0, Array.Empty<string>(), new ScriptProfile());
            profile = build.Profile;
            lyricsTruncatedLayers = build.TruncatedLayers;
            lyricsTruncatedTracks = build.TruncatedTracks;
            var fullManifest = EraStore.StoreReader.TryReadManifest(eraPath);
            if (fullManifest is not null)
            {
                var meta = MetaFromProfile(profile, options);
                UpdateEraManifestOptions(
                    eraPath,
                    BuildOptionsBits(meta), EffectiveCapabilities(meta));
            }

            // 全量构建按 4 MB 累加器落段，真实歌词库会留下数百个小段。这里在**构建已提交、
            // CURRENT 已指向新世代之后**做一次有界压缩（见 BuildCompactor）：压缩失败 / 被
            // 中断只损失本次压缩，构建产物本身仍然有效；旧世代文件在压缩完成后才清理。
            var segments = build.Segments;
            var compaction = CompactEraAfterFullBuild(eraPath, stopwatch.Elapsed.TotalSeconds);
            if (compaction is { Compacted: true })
            {
                eraCompacted = true;
                eraSegmentsBeforeCompact = compaction.SegmentsBefore;
                eraCompactMs = compaction.ElapsedMs;
                segments = compaction.SegmentsAfter;
                eraMerged = true;
                Fire("compact", $"{compaction.SegmentsBefore}->{compaction.SegmentsAfter}");

                // S1：压缩直接写只含活段体的新世代并切换 CURRENT，产出文件没有旧段 / 旧
                // Manifest 垃圾，因此不需要再去碎片复制一遍。仅当某些路径退回「就地追加」
                // （RewroteGeneration=false）时才走原来的 defrag 兜底。
                if (compaction.RewroteGeneration)
                {
                    eraFileBytesAfter = compaction.FileBytes;
                }
                else
                {
                    var defrag = DefragEraAfterFullBuild(eraPath);
                    if (defrag is { Ran: true })
                    {
                        eraDefragged = true;
                        eraDefragMs = defrag.ElapsedMs;
                        eraFileBytesAfter = defrag.FileBytesAfter;
                    }
                }
            }

            // 去碎片会把 CURRENT 指向新的世代文件名；清理必须以切换后的 CURRENT 为准，
            // 否则会误删刚整理好的文件。
            var keep = EraStore.CurrentPointer.Read(eraDir) ?? eraName;
            CleanupEraFiles(eraDir, keep);
            return (build.LiveDocs, segments);
        }

        try
        {
            Directory.CreateDirectory(eraDir);
            if (eraFull)
            {
                var built = BuildFullNow();
                eraSegments = built.Segments;
                eraLive = built.Live;
                indexed = built.Live;
                wroteEra = true;
            }
            else if (eraDocs.Count > 0 || deletes.Count > 0)
            {
                if (eraPath is null || !File.Exists(eraPath))
                    throw new InvalidDataException("EraStore CURRENT missing, falling back to a full build");
                var meta = MetaFromProfile(profile, options);
                // 关闭派生列只写偏好、不重建：增量新段的选项位必须与旧 Manifest 取并集，
                // 否则旧段里仍在的列会被误报为“不存在”，查询会直接跳过它们。
                // 用户显式全量重建时才按当前选项收敛（BuildFullNow 不受此影响）。
                var bits = BuildOptionsBits(meta);
                var caps = new List<string>(EffectiveCapabilities(meta));
                if (manifest is not null)
                {
                    bits |= manifest.OptionsBits;
                    foreach (var cap in manifest.Capabilities)
                        if (!caps.Contains(cap, StringComparer.Ordinal)) caps.Add(cap);
                }
                var inc = EraStore.IncrementalUpdater.Apply(
                    eraPath, eraDocs, deletes,
                    new EraStore.IncrementalOptions
                    {
                        OptionsBits = bits,
                        Capabilities = caps,
                        // 增量新段必须与全量同一套免位置布局，否则同一曲库会按写入时间
                        // 出现两种短语语义；旧段不受影响（既有索引仍可读，无需重建）。
                        NoPositionFields = EraStore.BuildDefaults.CreateNoPositionFields(),
                    });
                eraIncremental = true;
                eraMerged = inc.Merged;
                eraSegments = inc.SegmentCount;
                eraLive = (int)inc.LiveDocs;
                eraDead = inc.DeadDocs;
                wroteEra = true;
            }
            else if (options.AutoMaintain && eraPath is not null && File.Exists(eraPath))
            {
                // S7：没有任何脏曲 / 删除时，仍按阈值做一次有界维护（回收墓碑行与小段）。
                // Maintain 先读 Manifest；未达阈值时不写文件，因此干净索引的重复运行仍零写入。
                var meta = MetaFromProfile(profile, options);
                var maintained = EraStore.IncrementalUpdater.Maintain(
                    eraPath,
                    new EraStore.IncrementalOptions
                    {
                        OptionsBits = BuildOptionsBits(meta),
                        Capabilities = EffectiveCapabilities(meta),
                        NoPositionFields = EraStore.BuildDefaults.CreateNoPositionFields(),
                    });
                eraMerged = maintained.Merged;
                eraSegments = maintained.SegmentCount;
                wroteEra = maintained.Merged;
                if (maintained.Merged)
                {
                    Fire("maintain", maintained.SegmentCount.ToString(
                        System.Globalization.CultureInfo.InvariantCulture));
                    Log.LogInfo("indexer",
                        $"EraStore no-dirty maintenance: {maintained.SegmentCount} segments after merge");
                }
            }

            var keep = EraStore.CurrentPointer.Read(eraDir);
            if (keep is not null) CleanupEraFiles(eraDir, keep);
        }
        catch (Exception ex)
        {
            Log.LogWarn("indexer", $"EraStore write failed, falling back to a full rebuild: {ex.Message}");
            try
            {
                var built = BuildFullNow();
                eraIncremental = false;
                eraMerged = false;
                eraSegments = built.Segments;
                eraLive = built.Live;
                indexed = built.Live;
                wroteEra = true;
            }
            catch (Exception inner)
            {
                Log.LogWarn("indexer", $"EraStore full rebuild failed too, retried on the next run: {inner.Message}");
            }
        }

        stopwatch.Stop();
        Fire("done", "");
        return new IndexerResult
        {
            Total = total,
            Indexed = indexed,
            Deleted = deleted,
            Skipped = total - indexed,
            Full = eraFull,
            Generation = generation,
            DurationMs = stopwatch.ElapsedMilliseconds,
            EraWritten = wroteEra,
            EraIncremental = eraIncremental,
            EraMerged = eraMerged,
            EraSegments = eraSegments,
            EraSegmentsBeforeCompact = eraCompacted ? eraSegmentsBeforeCompact : eraSegments,
            EraCompacted = eraCompacted,
            EraCompactMs = eraCompactMs,
            EraDefragged = eraDefragged,
            EraDefragMs = eraDefragMs,
            EraFileBytesAfter = eraFileBytesAfter,
            EraLiveDocs = eraLive,
            EraDeadDocs = eraDead,
            LyricsTruncatedLayers = lyricsTruncatedLayers,
            LyricsTruncatedTracks = lyricsTruncatedTracks,
            // 超长词条已改为哈希词条（EraStore.TermCodec），不再丢弃；字段保留 ABI 兼容。
            OversizeTokens = 0,
        };
    }
}
