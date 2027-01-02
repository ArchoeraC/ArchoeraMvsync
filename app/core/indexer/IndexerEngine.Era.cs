// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

public sealed partial class IndexerEngine
{
    /// <summary>
    /// 全量构建提交之后的有界自动压缩。预算按**构建耗时**折算
    /// （<see cref="FullBuildCompactBudgetFraction"/>，钳在
    /// <see cref="FullBuildCompactMinBudgetSeconds"/>–<see cref="FullBuildCompactMaxBudgetSeconds"/>），
    /// 最多 <see cref="FullBuildCompactMaxRounds"/> 轮；目标是「从数百个小段压回两位数」，
    /// 而不是追求单段——单段不是查询正确性的前提。
    ///
    /// <para>T3.15 实测（30k / 286 段，无 .lrc、本机 SSD）：构建本体 27–32 s；
    /// 默认 30% 预算（≈6.8 s）可归并到 2 段、查询 p50 ≈7.7 ms；若改回 §8.0 的 10%
    /// 预算（≈2.7 s）则停在 ≈180 段、p50 ≈19 ms。两种取值的取舍见
    /// <see cref="FullBuildCompactBudgetFraction"/>。</para>
    ///
    /// <para>失败只记 warn：压缩纯属物理整理，构建产物的 Manifest 已提交，
    /// 中断 / 异常不会让索引不可读。</para>
    /// </summary>
    private static EraStore.BuildCompactionResult? CompactEraAfterFullBuild(
        string eraPath, double buildSeconds)
    {
        var budget = Math.Clamp(
            buildSeconds * FullBuildCompactBudgetFraction,
            FullBuildCompactMinBudgetSeconds,
            FullBuildCompactMaxBudgetSeconds);
        try
        {
            var result = EraStore.BuildCompactor.Compact(eraPath, new EraStore.BuildCompactionOptions
            {
                BudgetSeconds = budget,
                MaxRounds = FullBuildCompactMaxRounds,
            });
            if (result.Compacted)
            {
                Log.LogInfo("indexer",
                    $"EraStore auto compaction after full build: {result.SegmentsBefore} -> {result.SegmentsAfter} segments"
                    + $" ({result.Rounds} rounds / merged {result.MergedSegments} segments / {result.ElapsedMs}ms, "
                    + $"build {buildSeconds:0.0}s, budget {budget:0.0}s)");
            }
            return result;
        }
        catch (Exception ex)
        {
            Log.LogWarn("indexer",
                $"EraStore auto compaction after full build failed (build output still usable): {ex.Message}");
            return null;
        }
    }

    /// <summary>
    /// 全量构建 + 自动压缩之后的**一次性去碎片**（A2）。只在压缩确实留下
    /// &gt;20% 活数据的垃圾时执行；任何失败只记 warn，不影响已提交的构建产物。
    /// </summary>
    private static EraStore.DefragResult? DefragEraAfterFullBuild(string eraPath)
    {
        try
        {
            var result = EraStore.Defragmenter.DefragIfGarbage(
                eraPath, FullBuildDefragOverheadRatio);
            if (result.Ran)
            {
                Log.LogInfo("indexer",
                    $"EraStore defrag after full build: {result.FileBytesBefore} -> {result.FileBytesAfter} bytes"
                    + $" (live {result.LiveBytes} bytes / reclaimed {result.OverheadBytesBefore - result.OverheadBytesAfter} bytes"
                    + $" / {result.ElapsedMs}ms)");
            }
            return result;
        }
        catch (Exception ex)
        {
            Log.LogWarn("indexer",
                $"EraStore defrag after full build failed (build output still usable): {ex.Message}");
            return null;
        }
    }

    /// <summary>
    /// 版本锚 + 选项位 + **数据包 id** 是否全部与当前构建条件一致。
    ///
    /// <para>数据包 id 单独成项（§5.5.2）：任一 tsv 内容变化 → 新 id → 这里返回 false →
    /// 即使 analyzer / options 都没变也强制全量重建。反过来，生成脚本变了但输出字节不变 →
    /// id 不变 → 不重建。</para>
    /// </summary>
    internal static bool EraAnchorsMatch(
        EraStore.Manifest manifest, IndexerOptions options, DataPack dataPack) =>
        manifest.Anchors.AnalyzerVersion == Analyzer.AnalyzerVersion
        && EraOptionsMatch(manifest, options)
        && string.Equals(manifest.Anchors.DataPackId, dataPack.Id, StringComparison.Ordinal);

    /// <summary>
    /// 构建选项是否“至少覆盖”用户当前请求：**只要求索引具备需要的列，不要求删除多余列**。
    ///
    /// 这样关闭某个派生列开关时**不会**因选项差异触发全量重建，现有索引继续可用
    /// （用户可保留旧索引，等下次「重建索引」再收敛）；只有开启索引里**没有**的能力
    /// （请求是 manifest 的超集）才触发重建。`full=true` 的手动重建仍按当前选项重写，
    /// 从而真正清掉已关闭的列。
    /// </summary>
    private static bool EraOptionsMatch(EraStore.Manifest manifest, IndexerOptions options)
    {
        var bits = manifest.OptionsBits;
        bool Has(int bit) => (bits & bit) != 0;
        if (options.IndexLrc && !Has(EraStore.ManifestOptionsBits.IndexLrc)) return false;
        if (options.Pinyin && !Has(EraStore.ManifestOptionsBits.Pinyin)) return false;
        if (options.LyricsPinyin && !Has(EraStore.ManifestOptionsBits.LyricsPinyin)) return false;
        if (options.RomajiLyrics && !Has(EraStore.ManifestOptionsBits.RomajiLyrics)) return false;
        if (options.InitialsLyrics && !Has(EraStore.ManifestOptionsBits.InitialsLyrics)) return false;
        return true;
    }

    private static StoreMeta MetaFromProfile(ScriptProfile profile, IndexerOptions options) => new()
    {
        // 能力推导需要真实分析器版本（initials_bigram 等按版本声明）；默认 0 会漏报。
        AnalyzerVersion = Analyzer.AnalyzerVersion,
        IndexLrc = options.IndexLrc,
        Pinyin = options.Pinyin,
        PinyinLyrics = options.LyricsPinyin,
        RomajiLyrics = options.RomajiLyrics,
        InitialsLyrics = options.InitialsLyrics,
        HasJapanese = profile.Japanese,
        HasKorean = profile.Korean,
        HasHan = profile.Han,
        HasLatin = profile.Latin,
    };

    /// <summary>
    /// 写入索引 Manifest 的能力集合：在 <see cref="IndexCapabilities.FromMeta"/> 基础上
    /// 去掉当前数据包已降级的能力（§5.5.6），让索引不宣称自己做不到的事。
    /// </summary>
    private static string[] EffectiveCapabilities(StoreMeta meta)
    {
        var caps = IndexCapabilities.FromMeta(meta).ToArray();
        var degraded = DataPack.Current.DegradedCapabilities;
        if (degraded.Count == 0) return caps;
        return caps.Where(cap => !degraded.Contains(cap)).ToArray();
    }

    /// <summary>全量构建收尾后把语言画像 / 能力写回 Manifest（构建时未知，需二次提交）。</summary>
    private static void UpdateEraManifestOptions(
        string eraPath, int optionsBits, IReadOnlyList<string> capabilities)
    {
        using var file = EraStore.IndexFile.Open(eraPath);
        var manifest = file.Current;
        if (manifest is null) return;
        if (manifest.OptionsBits == optionsBits
            && manifest.Capabilities.SequenceEqual(capabilities, StringComparer.Ordinal))
            return;
        manifest.OptionsBits = optionsBits;
        manifest.Capabilities.Clear();
        manifest.Capabilities.AddRange(capabilities);
        manifest.Gen = file.Gen + 1;
        EraStore.IndexBuilder.FillFileBytes(manifest, file.Length);
        file.Commit(manifest);
    }

    /// <summary>
    /// 全量构建 EraStore：按 <see cref="ContentChunkSize"/> 分块读库 + 分析并**流式**喂给
    /// <see cref="EraStore.IndexBuilder"/>。不得先把全库 <see cref="EraStore.AnalyzedDoc"/>
    /// 收进 List——48.7k 真实歌词下那会是 GiB 级常驻内存（T3.10 实测 5k 已近 1 GB）。
    /// </summary>
    private static (int LiveDocs, int Segments, ScriptProfile Profile, int TruncatedLayers, int TruncatedTracks)
        BuildFullEra(
            string eraDir, string eraName, string libraryPath, HashSet<string> seen,
            IndexerOptions options, long generation, int optionsBits, IReadOnlyList<string> capabilities,
            ScriptProfile seed)
    {
        var allIds = seen.ToList();
        var live = 0;
        var profile = seed;
        var truncatedLayers = 0;
        var truncatedTracks = 0;

        IEnumerable<EraStore.AnalyzedDoc> Enumerate()
        {
            for (var offset = 0; offset < allIds.Count; offset += EraBuildChunkSize)
            {
                var take = Math.Min(EraBuildChunkSize, allIds.Count - offset);
                var chunk = new List<DirtyTrack>(take);
                for (var i = offset; i < offset + take; i++)
                    chunk.Add(new DirtyTrack { Id = allIds[i] });

                var contents = ReadTrackContents(libraryPath, chunk, CancellationToken.None);
                foreach (var item in chunk)
                {
                    if (!contents.TryGetValue(item.Id, out var track)) continue;
                    var (tokens, truncated, lyricLines) = BuildTokens(track, options, generation);
                    if (truncated > 0)
                    {
                        truncatedLayers += truncated;
                        truncatedTracks++;
                    }
                    profile.Add(tokens);
                    live++;
                    yield return BuildEraDoc(track, tokens, lyricLines);
                }
            }
        }

        var eraPath = Path.Combine(eraDir, eraName);
        EraStore.IndexBuilder.Build(
            eraPath, Enumerate(),
            new EraStore.BuildOptions
            {
                Gen = 1,
                AnalyzerVersion = Analyzer.AnalyzerVersion,
                DataPackId = DataPack.Current.Id,
                OptionsBits = optionsBits,
                Capabilities = capabilities,
                // S2：生产默认给两条派生转写层免位置（与 bench 共用同一份清单）。
                // 显式改 BuildOptions.NoPositionFields 仍可覆盖，用于测试 / 诊断。
                NoPositionFields = EraStore.BuildDefaults.CreateNoPositionFields(),
                // 真实中文歌词（2–8 KB/曲、12 字段族）下单段累加器的实际内存约为估算值的
                // 6–8 倍；32 MB 估算会把峰值推到 200 MB+。4 MB 估算 ⇒ 约 25–35 MB 实际，
                // 段数随之增加（2048 条 section 上限可容纳 ~400 段）。
                // 测试可调小上限，在小型夹具上覆盖「多段 → 全量构建收尾压缩」路径。
                MaxSegmentBytes = options.FullBuildMaxSegmentBytesOverride > 0
                    ? options.FullBuildMaxSegmentBytesOverride
                    : 4L << 20,
            });
        var segments = EraStore.StoreReader.TryReadManifest(eraPath) is { } built
            ? CountEraSegments(built)
            : 0;
        return (live, segments, profile, truncatedLayers, truncatedTracks);
    }

    private static int CountEraSegments(EraStore.Manifest manifest)
    {
        var segments = new HashSet<ushort>();
        foreach (var section in manifest.Sections)
            if (section.Kind == EraStore.SectionKind.DocStore) segments.Add(section.SegmentId);
        return segments.Count;
    }

    /// <summary>删除上一代 EraStore 文件（保留 <paramref name="keep"/>）；读取中的旧文件失败则忽略。</summary>
    private static void CleanupEraFiles(string eraDir, string keep)
    {
        try
        {
            foreach (var file in Directory.EnumerateFiles(eraDir, "search-*.eraindex"))
            {
                if (string.Equals(Path.GetFileName(file), keep, StringComparison.Ordinal)) continue;
                try { File.Delete(file); }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>把构建选项 / 语言画像打包成 Manifest 选项位（与 <see cref="ManifestOptionsBits"/> 对应）。</summary>
    private static int BuildOptionsBits(StoreMeta meta)
    {
        var bits = 0;
        if (meta.IndexLrc) bits |= EraStore.ManifestOptionsBits.IndexLrc;
        if (meta.Pinyin) bits |= EraStore.ManifestOptionsBits.Pinyin;
        if (meta.PinyinLyrics) bits |= EraStore.ManifestOptionsBits.LyricsPinyin;
        if (meta.RomajiLyrics) bits |= EraStore.ManifestOptionsBits.RomajiLyrics;
        if (meta.InitialsLyrics) bits |= EraStore.ManifestOptionsBits.InitialsLyrics;
        if (meta.HasJapanese) bits |= EraStore.ManifestOptionsBits.HasJapanese;
        if (meta.HasKorean) bits |= EraStore.ManifestOptionsBits.HasKorean;
        if (meta.HasHan) bits |= EraStore.ManifestOptionsBits.HasHan;
        if (meta.HasLatin) bits |= EraStore.ManifestOptionsBits.HasLatin;
        return bits;
    }
}
