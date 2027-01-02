// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using Archoera.Indexer.EraStore;

namespace Archoera.Indexer.Tests;

/// <summary>
/// A2：EraStore 去碎片 / 世代重写。
///
/// <para>覆盖：多段 + 垃圾索引整理后 <c>fileBytes ≈ liveBytes + Manifest</c>、
/// <c>stats.overheadBytes</c> 只剩 Manifest、<c>verify</c> 通过、查询（track id + score）
/// 与整理前完全一致；提交前中断不改 CURRENT / 旧文件；整理后增量写入仍正常；
/// 自动触发只在「可见垃圾」时发生（纯净小索引不动）。</para>
/// </summary>
internal static class EraStoreDefragTests
{
    private const int DocCount = 36;

    private static readonly (string Name, string Expr)[] Expressions =
    {
        ("word", "\"alpha\""),
        ("AND", "\"alpha\" AND \"beta\""),
        ("prefix", "\"gam\"*"),
        ("column scope", "{artist_tok} : \"singer\""),
        ("unique term", "\"uniq17\""),
        ("empty hit", "\"未登录词\""),
    };

    public static void Run()
    {
        DefragsGarbageAndPreservesQueries();
        AbortBeforeSwitchKeepsOldGeneration();
        IncrementalAfterDefrag();
        AutoTriggerRequiresVisibleGarbage();
    }

    /// <summary>
    /// 1. 36 个 1-doc 段 → 合并成 1 段（文件里留下 36 段旧字节）→ 去碎片：
    /// 文件缩回活数据大小、overhead 只剩 Manifest、查询完全一致。
    /// </summary>
    private static void DefragsGarbageAndPreservesQueries()
    {
        var dir = NewDir();
        try
        {
            var path = Path.Combine(dir, "search-1.eraindex");
            IndexBuilder.Build(path, Corpus(DocCount), Options(docsPerSegment: 1));
            var originalQueries = CaptureQueries(dir);
            var built = IndexStats.Collect(dir);
            var originalGen = built.Gen;

            MergeAll(path, DocCount);
            var garbage = IndexStats.Collect(dir);
            Program.Check("defrag: merging really leaves garbage",
                garbage.OverheadBytes > garbage.LiveBytes * 0.2,
                $"overhead={garbage.OverheadBytes} live={garbage.LiveBytes}");
            Program.Check("defrag: after merging the file is clearly larger than the live data",
                garbage.FileBytes > garbage.LiveBytes * 1.5,
                $"{garbage.LiveBytes} / {garbage.FileBytes}");
            CheckQueriesIdentical("defrag (after merge)", originalQueries, CaptureQueries(dir));

            var result = Defragmenter.Defrag(path);

            Program.Check("defrag: a rewrite ran", result.Ran, result.Ran.ToString());
            Program.Check("defrag: the gen increments", result.Gen > originalGen, $"{originalGen}->{result.Gen}");
            Program.Check("defrag: the returned file name is CURRENT",
                CurrentName(dir) == result.GenerationName, $"{CurrentName(dir)}/{result.GenerationName}");
            Program.Check("defrag: the directory keeps a single generation file",
                GenerationFiles(dir).Length == 1, string.Join(',', GenerationFiles(dir)));

            var after = IndexStats.Collect(dir);
            Program.Check("defrag: liveBytes is unchanged",
                after.LiveBytes == garbage.LiveBytes, $"{garbage.LiveBytes}->{after.LiveBytes}");
            Program.Check("defrag: fileBytes falls back to live data + manifest",
                after.FileBytes < garbage.FileBytes * 0.75
                    && after.FileBytes <= after.LiveBytes + EraFormat.DataStart + 64 * 1024,
                $"{garbage.FileBytes}->{after.FileBytes}（live={after.LiveBytes}）");

            var manifest = StoreReader.TryReadManifest(IndexPaths.Resolve(dir))
                ?? throw new InvalidDataException("no valid manifest after the rewrite");
            var manifestBytes = manifest.ToJsonBytes().Length;
            Program.Check("defrag: overheadBytes is only the manifest",
                after.OverheadBytes == manifestBytes,
                $"overhead={after.OverheadBytes} manifest={manifestBytes}");
            Program.Check("defrag: DocCount is unchanged", after.Docs == DocCount, after.Docs.ToString());

            CheckQueriesIdentical("defrag", originalQueries, CaptureQueries(dir));
            var report = IndexVerifier.Verify(dir);
            Program.Check("defrag: verify passes", report.Ok, string.Join(" | ", report.Errors));
            Program.Check("defrag: the segment count stays 1", after.Segments == 1, after.Segments.ToString());
        }
        finally
        {
            Cleanup(dir);
        }
    }

    /// <summary>
    /// 2. 在 CURRENT 原子切换前注入中止：旧世代仍是当前、文件字节不变、
    /// 新文件（尚未被引用）被尽力清理。
    /// </summary>
    private static void AbortBeforeSwitchKeepsOldGeneration()
    {
        var dir = NewDir();
        try
        {
            var path = Path.Combine(dir, "search-1.eraindex");
            IndexBuilder.Build(path, Corpus(DocCount), Options(docsPerSegment: 1));
            MergeAll(path, DocCount);

            var beforeQueries = CaptureQueries(dir);
            var beforeGen = IndexStats.Collect(dir).Gen;
            var beforeBytes = new FileInfo(IndexPaths.Resolve(dir)).Length;
            var beforeName = CurrentName(dir);
            var beforeFiles = GenerationFiles(dir);

            var threw = false;
            try
            {
                Defragmenter.Defrag(path, new DefragOptions
                {
                    Progress = p =>
                    {
                        // 新文件已提交、CURRENT 尚未切换：模拟进程在此刻崩溃。
                        if (p.Phase == "switch") throw new OperationCanceledException("simulated abort");
                    },
                });
            }
            catch (OperationCanceledException)
            {
                threw = true;
            }

            Program.Check("defrag (aborted): the abort propagates", threw, threw.ToString());
            Program.Check("defrag (aborted): CURRENT is not switched",
                CurrentName(dir) == beforeName, $"{beforeName}->{CurrentName(dir)}");
            Program.Check("defrag (aborted): the old file bytes are unchanged",
                new FileInfo(IndexPaths.Resolve(dir)).Length == beforeBytes,
                $"{beforeBytes}->{new FileInfo(IndexPaths.Resolve(dir)).Length}");
            Program.Check("defrag (aborted): the generation number is unchanged",
                IndexStats.Collect(dir).Gen == beforeGen, IndexStats.Collect(dir).Gen.ToString());
            Program.Check("defrag (aborted): no new generation is left behind",
                GenerationFiles(dir).SequenceEqual(beforeFiles, StringComparer.Ordinal),
                string.Join(',', GenerationFiles(dir)));

            CheckQueriesIdentical("defrag (aborted)", beforeQueries, CaptureQueries(dir));
            Program.Check("defrag (aborted): verify passes", IndexVerifier.Verify(dir).Ok,
                string.Join(" | ", IndexVerifier.Verify(dir).Errors));
        }
        finally
        {
            Cleanup(dir);
        }
    }

    /// <summary>
    /// 3. 整理后的增量写入：新段号（旧最大 + 1）、段引用 / 锚点 / Manifest 元数据仍正常。
    /// </summary>
    private static void IncrementalAfterDefrag()
    {
        var dir = NewDir();
        try
        {
            var path = Path.Combine(dir, "search-1.eraindex");
            IndexBuilder.Build(path, Corpus(DocCount), Options(docsPerSegment: 1));
            MergeAll(path, DocCount);
            var beforeDefrag = StoreReader.TryReadManifest(path)
                ?? throw new InvalidDataException("no valid manifest before the rewrite");
            var maxSegment = MaxSegment(beforeDefrag);

            var result = Defragmenter.Defrag(path);
            Program.Check("defrag (incremental): the rewrite ran", result.Ran, result.Ran.ToString());

            var newDoc = MakeDoc(900, "afterdefrag", "singer",
                (FieldId.Title, new[] { "afterdefrag" }));
            var inc = IncrementalUpdater.Apply(
                dir, new[] { newDoc }, Array.Empty<byte[]>(),
                new IncrementalOptions { Merge = false, DocsPerSegment = 100 });

            Program.Check("defrag (incremental): only 1 new segment", inc.SegmentsAdded == 1, inc.SegmentsAdded.ToString());
            Program.Check("defrag (incremental): 37 live docs", inc.LiveDocs == DocCount + 1, inc.LiveDocs.ToString());

            var manifest = StoreReader.TryReadManifest(IndexPaths.Resolve(dir))
                ?? throw new InvalidDataException("no valid manifest after the incremental run");
            Program.Check("defrag (incremental): the new segment id = old max + 1",
                MaxSegment(manifest) == maxSegment + 1, $"{maxSegment}->{MaxSegment(manifest)}");
            Program.Check("defrag (incremental): anchors are preserved",
                manifest.Anchors.AnalyzerVersion == beforeDefrag.Anchors.AnalyzerVersion
                && manifest.Anchors.TokenizerVersion == beforeDefrag.Anchors.TokenizerVersion
                && manifest.Anchors.DataPackId == beforeDefrag.Anchors.DataPackId,
                $"analyzer={manifest.Anchors.AnalyzerVersion} dataPack={manifest.Anchors.DataPackId}");
            Program.Check("defrag (incremental): metaVersion and optionsBits are preserved",
                manifest.MetaVersion == beforeDefrag.MetaVersion
                && manifest.OptionsBits == beforeDefrag.OptionsBits,
                $"{manifest.MetaVersion}/{manifest.OptionsBits}");
            Program.Check("defrag (incremental): the new term matches",
                Query(dir, "\"afterdefrag\"").SequenceEqual(new[] { TrackHex(900) }),
                string.Join(',', Query(dir, "\"afterdefrag\"")));
            Program.Check("defrag (incremental): the old track still matches",
                Query(dir, "\"uniq17\"").SequenceEqual(new[] { TrackHex(17) }),
                string.Join(',', Query(dir, "\"uniq17\"")));
            Program.Check("defrag (incremental): verify passes", IndexVerifier.Verify(dir).Ok,
                string.Join(" | ", IndexVerifier.Verify(dir).Errors));
        }
        finally
        {
            Cleanup(dir);
        }
    }

    /// <summary>
    /// 4. 自动触发：纯净小索引（overhead 只是 Manifest）不动；出现垃圾且超过
    /// 20 % 活数据时整理；比例门槛生效（即使有垃圾，门槛调高也不动）。
    /// </summary>
    private static void AutoTriggerRequiresVisibleGarbage()
    {
        var dir = NewDir();
        try
        {
            var path = Path.Combine(dir, "search-1.eraindex");
            IndexBuilder.Build(path, Corpus(6), Options(docsPerSegment: 3));
            var clean = IndexStats.Collect(dir);
            Program.Check("auto trigger: a clean fixture with 2 segments and 6 live docs",
                clean.Segments == 2 && clean.Docs == 6, $"{clean.Segments}/{clean.Docs}");

            var bytes = new FileInfo(path).Length;
            var gen = clean.Gen;
            var skipped = Defragmenter.DefragIfGarbage(path, minOverheadRatio: 0.2);
            var afterSkip = new FileInfo(path);
            Program.Check("auto trigger: a clean small index is untouched",
                !skipped.Ran && afterSkip.Length == bytes && IndexStats.Collect(dir).Gen == gen,
                $"{skipped.Ran}/{bytes}->{afterSkip.Length}/{gen}->{IndexStats.Collect(dir).Gen}");

            var skippedZero = Defragmenter.DefragIfGarbage(
                path, minOverheadRatio: 0.2, minGarbageBytes: 0);
            Program.Check("auto trigger: with no garbage even an absolute floor of 0 leaves it untouched",
                !skippedZero.Ran && new FileInfo(path).Length == bytes,
                $"{skippedZero.Ran}/{bytes}->{new FileInfo(path).Length}");

            // 合并全部段：追加新段，旧段成为垃圾。
            MergeAll(path, clean.Segments);
            var garbled = IndexStats.Collect(dir);
            Program.Check("auto trigger: merging leaves visible garbage",
                garbled.OverheadBytes > garbled.LiveBytes * 0.2,
                $"overhead={garbled.OverheadBytes} live={garbled.LiveBytes}");

            var greedy = Defragmenter.DefragIfGarbage(path, minOverheadRatio: 10.0, minGarbageBytes: 0);
            Program.Check("auto trigger: no rewrite while the ratio stays below the threshold", !greedy.Ran, greedy.Ran.ToString());

            var ran = Defragmenter.DefragIfGarbage(path, minOverheadRatio: 0.2, minGarbageBytes: 0);
            Program.Check("auto trigger: it rewrites once garbage exceeds 20% of the live data", ran.Ran, $"{ran.FileBytesBefore}->{ran.FileBytesAfter}");
            Program.Check("auto trigger: after the rewrite overhead is only the manifest",
                IndexStats.Collect(dir).OverheadBytes < 8 * 1024,
                IndexStats.Collect(dir).OverheadBytes.ToString());
            Program.Check("auto trigger: verify passes", IndexVerifier.Verify(dir).Ok,
                string.Join(" | ", IndexVerifier.Verify(dir).Errors));
        }
        finally
        {
            Cleanup(dir);
        }
    }

    /* ------------------------------------------------------------------ */

    private static void MergeAll(string path, int segments)
    {
        Merger.Merge(path, Enumerable.Range(0, segments).ToList(), new MergeOptions());
    }

    private static Dictionary<string, Dictionary<string, double>> CaptureQueries(string indexPath)
    {
        using var reader = new StoreReader(IndexPaths.Resolve(indexPath));
        var captured = new Dictionary<string, Dictionary<string, double>>(StringComparer.Ordinal);
        foreach (var (name, expr) in Expressions)
        {
            var map = new Dictionary<string, double>(StringComparer.Ordinal);
            foreach (var candidate in EraQueryPlan.Execute(reader, expr, 0))
                map[candidate.TrackIdHex] = candidate.Score;
            captured[name] = map;
        }
        return captured;
    }

    private static void CheckQueriesIdentical(
        string label,
        Dictionary<string, Dictionary<string, double>> before,
        Dictionary<string, Dictionary<string, double>> after)
    {
        foreach (var (name, _) in Expressions)
        {
            var expected = before[name];
            var actual = after[name];
            var ok = expected.Count == actual.Count;
            var detail = $"{expected.Count}/{actual.Count}";
            if (ok)
            {
                foreach (var (track, score) in expected)
                {
                    if (!actual.TryGetValue(track, out var got))
                    {
                        ok = false;
                        detail = $"missing {track}";
                        break;
                    }
                    if (!Close(score, got))
                    {
                        ok = false;
                        detail = $"{track} {score:R}/{got:R}";
                        break;
                    }
                }
            }
            Program.Check($"{label}: queries identical {name}", ok, detail);
        }
    }

    private static bool Close(double a, double b)
    {
        var scale = Math.Max(1.0, Math.Max(Math.Abs(a), Math.Abs(b)));
        return Math.Abs(a - b) <= 1e-12 * scale;
    }

    private static string[] Query(string indexPath, string expression)
    {
        using var reader = new StoreReader(IndexPaths.Resolve(indexPath));
        return EraQueryPlan.Execute(reader, expression, 0)
            .Select(candidate => candidate.TrackIdHex)
            .ToArray();
    }

    private static string CurrentName(string dir) => CurrentPointer.Read(dir) ?? "(null)";

    private static string[] GenerationFiles(string dir) =>
        Directory.GetFiles(dir, "search-*.eraindex")
            .Select(Path.GetFileName)
            .Where(name => name is not null)
            .Select(name => name!)
            .OrderBy(name => name, StringComparer.Ordinal)
            .ToArray();

    private static int MaxSegment(Manifest manifest) =>
        manifest.Sections.Select(s => (int)s.SegmentId).DefaultIfEmpty(-1).Max();

    /* ------------------------------------------------------------------ */
    /* 语料                                                                */
    /* ------------------------------------------------------------------ */

    private static List<AnalyzedDoc> Corpus(int count)
    {
        var docs = new List<AnalyzedDoc>(count);
        for (var i = 0; i < count; i++)
        {
            var doc = MakeDoc(i, "uniq" + i, i % 2 == 0 ? "singer" : "other",
                (FieldId.Title, new[] { new[] { "alpha", "beta", "gamma" }[i % 3], "uniq" + i }),
                (FieldId.Lyrics, new[] { "alpha", "beta", "uniq" + i }));
            docs.Add(doc);
        }
        return docs;
    }

    private static AnalyzedDoc MakeDoc(
        int index, string unique, string artist, params (FieldId Field, string[] Tokens)[] fields)
    {
        var tokens = new Dictionary<FieldId, string[]> { [FieldId.Artist] = new[] { artist } };
        foreach (var (field, values) in fields) tokens[field] = values;
        return new AnalyzedDoc(
            TrackBytes(index), RevBytes(index), (ushort)(index & 0x7), (byte)(index & 0x03), tokens,
            $"title {unique}", artist, $"album{index}");
    }

    private static byte[] TrackBytes(int index)
    {
        var track = new byte[16];
        var value = index + 1;
        for (var i = 0; i < 4; i++) track[i] = (byte)(value >> (8 * (3 - i)));
        for (var i = 4; i < 16; i++) track[i] = (byte)(index * 17 + i);
        return track;
    }

    private static string TrackHex(int index) =>
        Convert.ToHexString(TrackBytes(index)).ToLowerInvariant().PadLeft(32, '0');

    private static byte[] RevBytes(int index)
    {
        var rev = new byte[16];
        for (var i = 0; i < 16; i++) rev[i] = (byte)(index * 31 + i * 7);
        return rev;
    }

    private static BuildOptions Options(int docsPerSegment) => new()
    {
        DocsPerSegment = docsPerSegment,
        Gen = 1,
        FileUuid = Enumerable.Range(0, 16).Select(i => (byte)(0xE0 + i)).ToArray(),
        CreatedMs = 1_760_000_000_000,
        NormalizerVersion = 1,
        TokenizerVersion = 4,
        AnalyzerVersion = 15,
        OptionsBits = ManifestOptionsBits.IndexLrc | ManifestOptionsBits.HasHan,
        Capabilities = new[] { "surface_text", "phonetic_meta" },
    };

    private static string NewDir()
    {
        var dir = Path.Combine(Path.GetTempPath(), "archoera-defrag-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        return dir;
    }

    private static void Cleanup(string dir)
    {
        try
        {
            Directory.Delete(dir, recursive: true);
        }
        catch (IOException)
        {
            // 临时目录清理失败不影响测试结论。
        }
    }
}
