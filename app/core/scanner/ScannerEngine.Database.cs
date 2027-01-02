// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO;

namespace Archoera.Scanner;

public sealed partial class ScannerEngine
{
    /// <summary>
    /// 全量扫描模式：清空所有曲目记录 + 错误记录；
    /// 增量扫描模式：加载 tracks 快照到内存做比对（无需 _scanner_blueprint 表）。
    /// 返回增量模式下的曲目快照，全量模式为 null。
    /// </summary>
    private ConcurrentDictionary<string, TrackSnapshot>? PrepareDatabase(CancellationToken ct)
    {
        ConcurrentDictionary<string, TrackSnapshot>? trackSnapshot = null;
        if (!_incremental)
        {
            LogInfo("full scan mode: clear all track records + parse error records");
            try { _db.ClearAllTracksAsync(ct).GetAwaiter().GetResult(); }
            catch (Exception ex) { LogWarn($"clear tracks failed: {ex.Message}"); }
            try { _db.ClearParseErrorsAsync(ct).GetAwaiter().GetResult(); }
            catch (Exception ex) { LogWarn($"clear parse error records failed: {ex.Message}"); }
            try { _db.ClearStagedTracksAsync(ct).GetAwaiter().GetResult(); }
            catch (Exception ex) { LogWarn($"clear staging failed: {ex.Message}"); }
        }
        else
        {
            LogInfo("incremental scan mode: loading existing track snapshot...");
            try { trackSnapshot = _db.LoadTrackSnapshotAsync(ct).GetAwaiter().GetResult(); }
            catch (Exception ex) { LogWarn($"load snapshot failed, falling back to full scan: {ex.Message}"); }
            try { _db.ClearStagedTracksAsync(ct).GetAwaiter().GetResult(); }
            catch (Exception ex) { LogWarn($"clear staging failed: {ex.Message}"); }
        }
        return trackSnapshot;
    }

    // 2.5 一次性加载错误路径快照到内存（全量模式已清空，增量模式加载 fail_count >= 3 的路径）
    //     避免并行循环中每文件查 DB 导致的锁竞争串行化
    private Dictionary<string, ErrorFileState> LoadErrorSnapshot(CancellationToken ct)
    {
        var errorSnapshot = new Dictionary<string, ErrorFileState>(StringComparer.Ordinal);
        if (_incremental)
        {
            try
            {
                errorSnapshot = _db.LoadErrorSnapshotAsync(ct).GetAwaiter().GetResult();
                LogInfo($"loaded error snapshot: {errorSnapshot.Count} error path states");
            }
            catch (Exception ex) { LogWarn($"load error snapshot failed: {ex.Message}"); }
        }
        return errorSnapshot;
    }

    /// <summary>
    /// 统一处理已标记 trained 的文件：
    /// 1. 从 _scanner_trained 表读出所有待隔离路径
    /// 2. 将文件从原始位置移入 quarantine 目录（以 MD5 前缀防重名）
    /// 3. 从 tracks 表删除对应记录（如果是之前解析成功的文件后损坏）
    /// 4. 从 _scanner_errors 表删除对应错误记录
    /// 5. 清空 _scanner_trained 表
    /// </summary>
    private void QuarantineTrainedFiles(CancellationToken ct)
    {
        var paths = _db.GetTrainedPathsAsync(ct).GetAwaiter().GetResult();
        if (paths.Count == 0) return;

        LogInfo($"start quarantine of {paths.Count} corrupted files -> {_quarantineDir}");
        Directory.CreateDirectory(_quarantineDir);

        var moved = 0;
        var failedMove = new List<string>();

        foreach (var path in paths)
        {
            if (ct.IsCancellationRequested) break;

            try
            {
                if (!File.Exists(path))
                {
                    // 文件已被手动删除，只清记录
                    moved++;
                    continue;
                }

                // 以 MD5(path) + 原文件名 防止重名冲突
                var hash = Md5Hex(path);
                var name = Path.GetFileName(path);
                var dest = Path.Combine(_quarantineDir, $"{hash}_{name}");

                // 如果目标已存在（理论上不会），追加数字后缀
                var counter = 1;
                while (File.Exists(dest))
                {
                    dest = Path.Combine(_quarantineDir, $"{hash}_{counter}_{name}");
                    counter++;
                }

                File.Move(path, dest);
                moved++;
            }
            catch (Exception ex)
            {
                LogWarn($"quarantine file failed {path}: {ex.Message}");
                failedMove.Add(path);
            }
        }

        // 清理 tracks 和 errors 中所有已标记 trained 的记录
        try
        {
            var delTracks = _db.DeleteTracksByPathsAsync(paths, ct).GetAwaiter().GetResult();
            if (delTracks > 0) LogInfo($"cleared {delTracks} track records after quarantine");
        }
        catch (Exception ex) { LogWarn($"clear quarantined track records failed: {ex.Message}"); }

        try
        {
            var delErrors = _db.DeleteParseErrorsByPathsAsync(paths, ct).GetAwaiter().GetResult();
            if (delErrors > 0) LogInfo($"cleared {delErrors} parse error records after quarantine");
        }
        catch (Exception ex) { LogWarn($"clear quarantined error records failed: {ex.Message}"); }

        _db.ClearTrainedAsync(ct).GetAwaiter().GetResult();

        if (failedMove.Count > 0)
            LogWarn($"quarantine done: {moved}/{paths.Count} ok, {failedMove.Count} move failed (records cleared)");
        else
            LogInfo($"quarantine done: {moved} files moved into {_quarantineDir}");
    }

    /// <summary>
    /// 写线程：从有界队列攒批写入 SQLite，根据写入耗时 + 系统内存动态调整批量大小。
    /// 目标每批写入 ~300ms，快则加量、慢则减量，每批都评估。
    /// </summary>
    private void WriterLoop(BlockingCollection<TrackMetadata> queue, ScanCounters counters, CancellationToken ct)
    {
        var dynamicBatchSize = _adaptiveBatch.Initial();
        LogInfo($"writer thread started, initial batch size: {dynamicBatchSize}");
        var batch = new List<TrackMetadata>(dynamicBatchSize);

        foreach (var track in queue.GetConsumingEnumerable())
        {
            batch.Add(track);
            if (batch.Count >= dynamicBatchSize)
            {
                var elapsedMs = FlushBatch(batch, counters, ct);
                var previous = dynamicBatchSize;
                dynamicBatchSize = _adaptiveBatch.Adjust(previous, elapsedMs);
                if (dynamicBatchSize != previous)
                    LogInfo($"batch adjusted: {previous} -> {dynamicBatchSize} (last batch took {elapsedMs:F0}ms)");
            }
        }
        if (batch.Count > 0)
            FlushBatch(batch, counters, ct);
    }

    private double FlushBatch(List<TrackMetadata> batch, ScanCounters counters, CancellationToken ct)
    {
        var sw = Stopwatch.StartNew();
        try
        {
            _db.StageTracksAsync(batch, ct).GetAwaiter().GetResult();
        }
        catch (Exception ex)
        {
            LogError($"batch write failed: {ex.Message}");
            Interlocked.Add(ref counters.Errors, batch.Count);
        }
        finally
        {
            batch.Clear();
        }
        return sw.Elapsed.TotalMilliseconds;
    }
}
