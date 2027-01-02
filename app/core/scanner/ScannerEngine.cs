// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Collections.Concurrent;
using System.Diagnostics;
using Archoera.Lyrics;

namespace Archoera.Scanner;

/// <summary>
/// 扫描引擎核心
///
/// 职责：
/// 1. 递归收集目录下的音频文件（带安全限制，自动去重）
/// 2. 全量/增量分流：全量清空重建，增量加载快照到内存
/// 3. 用 TagLibSharp 并行解析元数据 + 提取封面 + 提取歌词
/// 4. 有界队列批量写入 SQLite（直写）
/// 5. 快照残留清理（已从磁盘删除的曲目）
/// 6. trained 文件统一移入 quarantine 目录
/// 7. 通过 stdout 输出 JSON 进度（TS 层监听）
///
/// 崩溃安全：
///   - _scanner_errors 表持久化失败计数，crash 后不丢失"已知坏文件"状态
///   - _scanner_trained 表持久化待隔离标记，crash 后扫描引擎重启时可继续
/// </summary>
public sealed partial class ScannerEngine
{
    /// <summary>支持的音频扩展名（小写，无点）</summary>
    /// <remarks>
    /// 2026-09-04 扩容：wma/mka/mpc/mpp/mp2/aifc——均为「内核可自研解码」
    /// 且 TagLibSharp 2.3.0 实测可提元数据/时长（见 docs/format-support-matrix.md §2）。
    /// 2026-09-22（方向③ F3）：补 mp1——MPEG Audio Layer I，与 mp2 同族；内核
    /// fmt/mp3 的 layer12 路径与 TagLibSharp 2.3.0 **均按内容解析**、可直提时长。
    /// 注：asf/dts/ac3/mlp/amr/awb/latm/caf/au/w64/shn 内核可解但 TagLib 无元数据，
    /// 若需收录须走「内核 Info 兜底」（产品决策项），暂不进白名单。
    /// </remarks>
    private static readonly HashSet<string> AudioExt = new(StringComparer.OrdinalIgnoreCase)
    {
        "mp3", "flac", "ogg", "opus", "oga", "m4a", "aac", "wav",
        "ape", "wv", "dsf", "dsd", "dff", "mp4", "aiff", "aif",
        // 2026-09-04：自研解码族（TagLib 实测可提元数据）
        "wma", "mka", "mpc", "mpp", "mp+", "mp2", "aifc",
        // 2026-09-22：MPEG Audio Layer I（与 mp2 同族；TagLib/内核均按内容解析）
        "mp1",
        // 2026-09-04 追加：m4b（音频书=mp4 容器）/ webm（音频，内核 matroska 已认）
        "m4b", "webm",
        // 2026-09-10：Speex（Ogg 容器，内核可解；probe-only 元数据）
        "spx",
        // 2026-09-10：TTA（内核 probe-only 元数据 + ID3v2/v1）
        "tta",
        // 2026-09-10：TAK（内核 probe-only 元数据 + APEv2）
        "tak",
    };

    private readonly IScannerDatabase _db;
    private readonly string _coverCacheDir;
    private readonly string _quarantineDir;
    private readonly AdaptiveBatchSize _adaptiveBatch;
    private readonly bool _incremental;

    /// <summary>生效的音频扩展名集合（内置白名单 ∪ 用户额外扩展名）。</summary>
    private readonly HashSet<string> _audioExt;

    /// <summary>进度回调（FFI 模式注入；CLI 模式为 null 时走 stdout JSON）</summary>
    private readonly Action<ScanProgress>? _progressSink;

    private readonly long _maxFileSizeBytes;
    private readonly int _maxScanFiles;
    private readonly int _maxScanErrors;
    private readonly int _maxParallelism;

    /// <summary>是否执行离线 EBU R128 响度分析（--analyze-loudness；默认关闭）。</summary>
    private readonly bool _analyzeLoudness;

    public ScannerEngine(
        IScannerDatabase db,
        string coverCacheDir,
        string quarantineDir,
        int batchSize = 50,
        bool incremental = true,
        long? maxFileSizeBytes = null,
        int? maxScanFiles = null,
        int? maxScanErrors = null,
        int? maxParallelism = null,
        IReadOnlyCollection<string>? extraExtensions = null,
        Action<ScanProgress>? progressSink = null,
        bool analyzeLoudness = false)
    {
        _db = db;
        _coverCacheDir = coverCacheDir;
        _quarantineDir = quarantineDir;
        _adaptiveBatch = new AdaptiveBatchSize(batchSize); // batchSize = 0 不限，作为用户上限
        _incremental = incremental;
        _progressSink = progressSink;
        _analyzeLoudness = analyzeLoudness;

        // 扩展名白名单：内置 + 用户额外追加（去点、小写、去重由 HashSet 保证）
        _audioExt = (extraExtensions is { Count: > 0 })
            ? new HashSet<string>(AudioExt, StringComparer.OrdinalIgnoreCase)
            : AudioExt;
        if (extraExtensions is { Count: > 0 })
        {
            foreach (var e in extraExtensions)
            {
                var ext = e.TrimStart('.').ToLowerInvariant();
                if (ext.Length > 0) _audioExt.Add(ext);
            }
        }

        // 安全限制：默认与 C++ 刮削器保持一致
        _maxFileSizeBytes = maxFileSizeBytes ?? (500L * 1024 * 1024);
        _maxScanFiles = maxScanFiles ?? 50000;
        _maxScanErrors = maxScanErrors ?? 50;

        // 并发数：优先构造函数参数 → 环境变量 → AdaptiveConcurrency
        if (maxParallelism.HasValue)
            _maxParallelism = maxParallelism.Value;
        else if (int.TryParse(Environment.GetEnvironmentVariable("SCANNER_MAX_PARALLELISM"), out var envP))
            _maxParallelism = envP;
        else
            _maxParallelism = AdaptiveConcurrency.ForIOBound();
        if (_maxParallelism < 1) _maxParallelism = AdaptiveConcurrency.ForIOBound();

        // 内核并发协商：把 scanner 依自身指标（AdaptiveConcurrency/内存/可用内存）
        // 算出的并行度下发给自研内核（metadata 池/限流参考）。内核不可用时静默跳过。
        KernelMetadata.SetConcurrency(_maxParallelism);
        LogInfo(KernelMetadata.Available
            ? $"kernel metadata direct bridge: available (structured ABI, no JSON), negotiated concurrency={_maxParallelism}"
            : "kernel metadata direct bridge: unavailable, metadata falls back to TagLibSharp");
    }

    /// <summary>
    /// 启动扫描
    ///
    /// 扫描流程：
    ///   1. 递归收集文件
    ///   2. 全量/增量分流：全量清空重建，增量加载快照到内存
    ///   3. 并行解析文件，从内存快照 TryRemove（不变跳过），错误文件标记 trained
    ///   4. 批量 upsert 新/变更的数据
    ///   5. 快照残留 = 磁盘已删除 → 清理 DB 记录
    ///   6. trained 文件统一移入 quarantine 目录并清理 DB 记录
    /// </summary>
    public ScanResult Scan(List<string> dirs, CancellationToken ct = default)
    {
        var sw = Stopwatch.StartNew();
        var result = new ScanResult();
        var progress = new ScanProgress { Scanning = true, StartedAt = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() };
        var counters = new ScanCounters();

        // 1. 收集文件（自动去重，防止重叠目录导致同一文件被处理两次）
        LogInfo($"start scan (incremental={_incremental}, parallelism={_maxParallelism}): {string.Join(", ", dirs)}");

        // .lrc 侧车目录清单：缓存只在**本轮扫描内**有效（开跑前清空，长驻 FFI 进程不持有陈旧清单）；
        // 告警走本模块日志。清单每目录建一次 + 本轮信任目录 mtime → 每曲探测 0 次 stat
        // （只有真有侧车的曲目才 stat 那一两个文件），总成本 O(目录数 + 侧车数)。
        LrcReader.Warn = LogWarn;
        LrcReader.BeginScan();

        var files = CollectFiles(dirs, progress, ct);
        if (files.Count > _maxScanFiles)
        {
            LogWarn($"file count {files.Count} exceeds limit {_maxScanFiles}, truncating");
            files = files.Take(_maxScanFiles).ToList();
        }
        progress.Total = files.Count;
        EmitProgress(progress);
        LogInfo($"found {files.Count} audio files");

        // 2. 全量扫描模式：清空所有曲目记录 + 错误记录
        //    增量扫描模式：加载 tracks 快照到内存做比对（无需 _scanner_blueprint 表）
        var trackSnapshot = PrepareDatabase(ct);

        // 4. 并行解析 + 有界队列批量写入（BlockingCollection，满则背压阻塞解析线程）
        var queue = new BlockingCollection<TrackMetadata>(new ConcurrentQueue<TrackMetadata>(), 1024);
        var writerThread = new Thread(() => WriterLoop(queue, counters, ct))
        { IsBackground = true, Name = "scanner-writer" };
        writerThread.Start();

        var errorSnapshot = LoadErrorSnapshot(ct);

        ParseFilesParallel(files, progress, counters, trackSnapshot, errorSnapshot, queue, ct);

        writerThread.Join();
        result.Scanned = Volatile.Read(ref counters.Scanned);
        result.Upserted = Volatile.Read(ref counters.Upserted);
        result.Errors = Volatile.Read(ref counters.Errors);
        result.Trained = Volatile.Read(ref counters.Trained);

        if (!ct.IsCancellationRequested)
        {
            try
            {
                _db.MergeStagedTracksAsync(ct).GetAwaiter().GetResult();
            }
            catch (Exception ex)
            {
                LogError($"merge staging tracks failed: {ex.Message}");
                Interlocked.Increment(ref counters.Errors);
            }
        }

        // 4. 清理快照残留（＝磁盘已删除的文件）
        if (!ct.IsCancellationRequested && trackSnapshot != null && !trackSnapshot.IsEmpty)
        {
            var stale = trackSnapshot.Keys.ToList();
            try
            {
                var deleted = _db.DeleteTracksByPathsAsync(stale, ct).GetAwaiter().GetResult();
                if (deleted > 0)
                {
                    result.Deleted = deleted;
                    LogInfo($"cleared {deleted} stale records");
                }
            }
            catch (Exception ex)
            {
                LogError($"clear stale records failed: {ex.Message}");
            }
        }

        // 5. 排空写队列，确保所有 trained 标记和错误记录已持久化
        try { _db.FlushAsync(ct).GetAwaiter().GetResult(); }
        catch (Exception ex) { LogWarn($"drain write queue failed: {ex.Message}"); }

        // 6. 统一处理隔离文件：移入 quarantine 目录并清理数据库记录
        if (!ct.IsCancellationRequested)
        {
            try { QuarantineTrainedFiles(ct); }
            catch (Exception ex) { LogError($"quarantine handling failed: {ex.Message}"); }
        }

        result.Total = files.Count;
        result.Canceled = ct.IsCancellationRequested;
        sw.Stop();
        var lrcBackfilled = Volatile.Read(ref counters.LrcBackfilled);
        var lrcNote = lrcBackfilled > 0 ? $", sidecar first probe={lrcBackfilled}" : "";
        LogInfo($"scan done: {result.Scanned}/{result.Total} (upsert={result.Upserted}, delete={result.Deleted}, trained={result.Trained}, errors={result.Errors}{lrcNote}, {sw.ElapsedMilliseconds}ms)");
        return result;
    }
}
