// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer.Tests;

internal static partial class EndToEnd
{
    /// <summary>
    /// S1：全量构建收尾压缩直接写**新世代文件**并切换 CURRENT——
    /// <c>EraCompacted=true</c> / <c>EraDefragged=false</c>，目录只剩 CURRENT 指向的一个文件，
    /// <c>fileBytes = liveBytes + Manifest</c>，查询结果与构建内容一致。
    ///
    /// <para>用 <see cref="IndexerOptions.FullBuildMaxSegmentBytesOverride"/> 把单段估算上限
    /// 调到 256 KiB，30 首「每首 3000 个唯一拉丁词」的夹具即可稳定留下 30 个段，触发
    /// ≥24 段的自动压缩。</para>
    /// </summary>
    private static void FullBuildCompactionWritesFreshGeneration(string root)
    {
        var work = Path.Combine(root, "compact");
        Directory.CreateDirectory(work);
        var db = Path.Combine(work, "library.db");
        var index = Path.Combine(work, "search.db");
        var music = Path.Combine(work, "m");
        Directory.CreateDirectory(music);

        const int tracks = 30;
        const int wordsPerTrack = 3000;
        CreateLibrary(db, generation: 1);
        using (var conn = Open(db))
        {
            for (var i = 0; i < tracks; i++)
            {
                var lyrics = string.Join(' ', Enumerable.Range(0, wordsPerTrack)
                    .Select(j => Word(1000 + i * wordsPerTrack + j)));
                InsertTrack(conn, "c" + i, Path.Combine(music, $"c{i}.mp3"), Word(i),
                    "[]", null, lyrics, 1000 + i);
            }
        }

        var result = RunEngine(db, index, full: true, new IndexerOptions
        {
            IndexLrc = false,
            Pinyin = false,
            FullBuildMaxSegmentBytesOverride = 256L * 1024,
        });

        Program.Check("S1 全量压缩: 触发自动压缩", result.EraCompacted,
            $"compacted={result.EraCompacted} seg={result.EraSegments}");
        Program.Check("S1 全量压缩: 夹具至少 24 段",
            result.EraSegmentsBeforeCompact >= EraStore.Merger.MergeTriggerSegments,
            result.EraSegmentsBeforeCompact.ToString());
        Program.Check("S1 全量压缩: 压回触发线以下",
            result.EraSegments < EraStore.Merger.MergeTriggerSegments,
            $"{result.EraSegmentsBeforeCompact}->{result.EraSegments}");
        Program.Check("S1 全量压缩: 不再需要 defrag（EraDefragged=false）",
            !result.EraDefragged, result.EraDefragged.ToString());

        var eraDir = EraDir(index);
        var current = EraStore.CurrentPointer.Read(eraDir);
        Program.Check("S1 全量压缩: CURRENT 指向新世代", current is not null, current ?? "(null)");
        Program.Check("S1 全量压缩: 目录只剩 CURRENT 指向的一个文件",
            EraGenerationFiles(eraDir).Length == 1, string.Join(',', EraGenerationFiles(eraDir)));

        var stats = EraStore.IndexStats.Collect(eraDir);
        var manifest = ReadManifest(index);
        var manifestBytes = manifest.ToJsonBytes().Length;
        Program.Check("S1 全量压缩: fileBytes = 活数据 + Manifest",
            stats.FileBytes == stats.LiveBytes + EraStore.EraFormat.DataStart + manifestBytes,
            $"file={stats.FileBytes} live={stats.LiveBytes} manifest={manifestBytes}");
        Program.Check("S1 全量压缩: overhead 只剩 Manifest",
            stats.OverheadBytes == manifestBytes, stats.OverheadBytes.ToString());
        Program.Check("S1 全量压缩: EraFileBytesAfter 与当前文件一致",
            result.EraFileBytesAfter == stats.FileBytes,
            $"{result.EraFileBytesAfter}/{stats.FileBytes}");
        Program.Check("S1 全量压缩: 活 doc 数不变", stats.Docs == tracks, stats.Docs.ToString());

        Program.Check("S1 全量压缩: 标题仍可命中",
            MatchContainsTrack(index, Analyzed(Word(0)), "c0"));
        Program.Check("S1 全量压缩: 歌词唯一词仍可命中",
            MatchContainsTrack(index, Analyzed(Word(1000)), "c0"));
        Program.Check("S1 全量压缩: 末曲仍可命中",
            MatchContainsTrack(index, Analyzed(Word(tracks - 1)), $"c{tracks - 1}"));
        Program.Check("S1 全量压缩: verify 通过",
            EraStore.IndexVerifier.Verify(eraDir).Ok,
            string.Join(" | ", EraStore.IndexVerifier.Verify(eraDir).Errors));
    }

    /// <summary>生成稳定唯一的纯小写拉丁词（5 字母，base-26）。</summary>
    private static string Word(int index)
    {
        var buffer = new char[5];
        var value = index;
        for (var i = buffer.Length - 1; i >= 0; i--)
        {
            buffer[i] = (char)('a' + value % 26);
            value /= 26;
        }
        return new string(buffer);
    }

    /// <summary>
    /// S7：没有脏曲时仍按阈值做有界维护（回收墓碑行 / 小段），达标后重复运行零写入。
    /// </summary>
    private static void AutoMaintainWithoutDirty(string root)
    {
        var work = Path.Combine(root, "auto-maintain");
        var db = Path.Combine(work, "library.db");
        var index = Path.Combine(work, "search.db");
        var dir = Path.Combine(work, "m");
        Directory.CreateDirectory(dir);

        CreateLibrary(db, generation: 1);
        using (var conn = Open(db))
        {
            for (var i = 1; i <= 4; i++)
            {
                InsertTrack(conn, HexId(i), Path.Combine(dir, $"m{i}.mp3"), $"维护歌{i}",
                    "[]", null, $"歌词行{i}", i);
            }
        }

        var full = RunEngine(db, index, full: true, lrc: false);
        Program.Check("维护: 全量构建压缩到 1 段", full.EraSegments == 1, full.EraSegments.ToString());

        var eraDir = EraDir(index);
        var current = EraStore.CurrentPointer.Read(eraDir);
        Program.Check("维护: CURRENT 可解析", current is not null, eraDir);
        var eraPath = Path.Combine(eraDir, current!);

        // 直接改写 2 首（同 track / 同 mtime，引擎不会判脏）并关闭合并：
        // 制造 2/6 = 33% 死行，超过 Merger.DeadRatioTrigger 的 20%。
        var upserts = new[]
        {
            MaintainDoc(1, "标题1", 1),
            MaintainDoc(2, "标题2", 2),
        };
        var applied = EraStore.IncrementalUpdater.Apply(
            eraPath, upserts, Array.Empty<byte[]>(), new EraStore.IncrementalOptions
            {
                Merge = false,
                DocsPerSegment = 100,
            });
        Program.Check("维护: 构造 2 段 + 2 死行",
            applied.SegmentCount == 2 && applied.DeadDocs == 2,
            $"{applied.SegmentCount}/{applied.DeadDocs}");

        // 无脏曲运行：Maintain 看到死行比例过阈值 → 合并回收。
        var maintained = RunEngine(db, index, full: false, lrc: false);
        var stats = EraStore.IndexStats.Collect(eraPath);
        Program.Check("维护: 无脏曲也触发合并", maintained.EraMerged && maintained.EraWritten,
            $"{maintained.EraMerged}/{maintained.EraWritten}");
        Program.Check("维护: 合并后回到 1 段 / 0 死行",
            maintained.EraSegments == 1 && stats.DeadDocs == 0,
            $"{maintained.EraSegments}/{stats.DeadDocs}");
        Program.Check("维护: 活 doc 仍为 4", stats.Docs == 4, stats.Docs.ToString());

        // 达标后再次运行：Maintain 只读 Manifest，不写文件。
        var clean = RunEngine(db, index, full: false, lrc: false);
        Program.Check("维护: 达标后重复运行零写入", !clean.EraWritten && clean.EraSegments == 1,
            $"{clean.EraWritten}/{clean.EraSegments}");
    }

    private static string HexId(int n) => n.ToString("x32");

    private static EraStore.AnalyzedDoc MaintainDoc(int n, string title, long mtime)
    {
        var track = Convert.FromHexString(HexId(n));
        var tokens = new Dictionary<EraStore.FieldId, string[]>
        {
            [EraStore.FieldId.Title] = new[] { "维护词" + n },
        };
        // S6：手工构造的 AnalyzedDoc 必须带与 DB 原始列一致的元数据哈希，
        // 否则引擎会把它判成脏曲，走不到「无脏曲维护」分支。
        var metaHash = EraStore.MetaHash.Compute("维护歌" + n, "[]", "");
        return new EraStore.AnalyzedDoc(
            track, new byte[16], 0, 0, tokens, title, "", "", mtime, MetaHash: metaHash);
    }
}
