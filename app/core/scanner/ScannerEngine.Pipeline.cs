// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Collections.Concurrent;
using Archoera.Lyrics;

namespace Archoera.Scanner;

public sealed partial class ScannerEngine
{
    /// <summary>
    /// 并行解析已收集的文件：从内存快照 TryRemove（媒体与侧车都不变才跳过），
    /// 错误文件标记 trained，成功解析的曲目写入有界队列交给写线程。
    /// </summary>
    private void ParseFilesParallel(
        List<string> files,
        ScanProgress progress,
        ScanCounters counters,
        ConcurrentDictionary<string, TrackSnapshot>? trackSnapshot,
        Dictionary<string, ErrorFileState> errorSnapshot,
        BlockingCollection<TrackMetadata> queue,
        CancellationToken ct)
    {
        var parserOptions = new ParallelOptions
        {
            MaxDegreeOfParallelism = _maxParallelism,
            CancellationToken = ct,
        };

        // seenPaths：线程安全地跟踪已处理文件，防止 Parallel.ForEachAsync 重复处理
        var seenPaths = new ConcurrentDictionary<string, byte>(StringComparer.OrdinalIgnoreCase);

        var lastEmit = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        var currentPath = string.Empty;

        try
        {
            Parallel.For(0, files.Count, parserOptions, i =>
            {
                var file = files[i];
                ct.ThrowIfCancellationRequested();

                // 防止重复处理：同一路径只处理一次
                if (!seenPaths.TryAdd(file, 0))
                    return;

                Volatile.Write(ref currentPath, file);

                var fi = SafeFileInfo(file);

                // ---- .lrc 侧车：与媒体是否变化**无关**（媒体未变但侧车新增 / 改动，
                //      或存量库首轮补齐：lrc_checked 为空时也要补一次）----
                var sidecars = LrcReader.Find(file);
                var sidecarState = (LrcMtime: sidecars.Mtime, LrcSize: sidecars.Size);
                var lrcUnchanged = false;

                // 增量扫描：从内存快照 TryRemove，媒体与侧车都没变才跳过
                bool shouldSkip = false;
                TrackSnapshot cached = default;
                if (trackSnapshot != null && fi != null && fi.Exists)
                {
                    if (trackSnapshot.TryRemove(file, out cached))
                    {
                        var unchanged = cached.Mtime > 0
                            && cached.Mtime == ToUnixMs(fi.LastWriteTimeUtc)
                            && cached.Size == fi.Length;
                        lrcUnchanged = cached.LrcChecked
                            && cached.LrcMtime == sidecarState.LrcMtime
                            && cached.LrcSize == sidecarState.LrcSize;
                        if (unchanged && lrcUnchanged) shouldSkip = true;
                    }
                }
                if (shouldSkip)
                {
                    Interlocked.Increment(ref counters.Scanned);
                    TryEmitProgress(ref lastEmit, progress, counters, Volatile.Read(ref currentPath));
                    return;
                }

                // 媒体未变、只有侧车要补：只更新侧车列（不重解析标签、不覆盖元数据）。
                var fiUnchanged = fi != null && fi.Exists && cached.Mtime > 0
                    && cached.Mtime == ToUnixMs(fi.LastWriteTimeUtc) && cached.Size == fi.Length;
                if (fiUnchanged)
                {
                    var sidecarOnly = new TrackMetadata
                    {
                        Id = Md5Hex(file),
                        Path = file,
                        SidecarOnly = true,
                    };
                    ApplySidecarTexts(sidecarOnly, sidecars);
                    if (_incremental && !cached.LrcChecked)
                        Interlocked.Increment(ref counters.LrcBackfilled);
                    queue.Add(sidecarOnly, ct);
                    Interlocked.Increment(ref counters.Scanned);
                    Interlocked.Increment(ref counters.Upserted);
                    TryEmitProgress(ref lastEmit, progress, counters, Volatile.Read(ref currentPath));
                    return;
                }

                // 错误文件跳过检查：从内存快照判断连续解析失败 >= 3 次 → 标记隔离
                // （避免每文件查 DB，消除锁竞争串行化瓶颈）
                var currentMtime = fi?.Exists == true ? ToUnixMs(fi.LastWriteTimeUtc) : 0;
                if (errorSnapshot.TryGetValue(file, out var errorState) &&
                    errorState.FailCount >= 3 &&
                    errorState.MtimeAtLastFail == currentMtime)
                {
                    LogWarn($"mark corrupted file (trained, pending quarantine): {file}");
                    try { _db.MarkTrainedAsync(file, ct).GetAwaiter().GetResult(); }
                    catch (Exception ex) { LogWarn($"mark quarantine failed {file}: {ex.Message}"); }
                    Interlocked.Increment(ref counters.Trained);
                    Interlocked.Increment(ref counters.Scanned);
                    TryEmitProgress(ref lastEmit, progress, counters, Volatile.Read(ref currentPath));
                    return;
                }

                var track = ParseFile(file, out var parseReason);
                if (track != null)
                {
                    // 侧车变了（或首轮补齐）才读文件：未变时留空 → merge 的 COALESCE 保留既有值，
                    // 避免每次媒体变更都重读一遍 .lrc。
                    if (!lrcUnchanged)
                    {
                        ApplySidecarTexts(track, sidecars);
                        if (_incremental && !cached.LrcChecked)
                            Interlocked.Increment(ref counters.LrcBackfilled);
                    }

                    if (errorSnapshot.ContainsKey(file))
                    {
                        try { _db.ClearParseErrorAsync(file, ct).GetAwaiter().GetResult(); }
                        catch (Exception ex) { LogWarn($"clear parse error record failed {file}: {ex.Message}"); }
                        try { _db.UnmarkTrainedAsync(file, ct).GetAwaiter().GetResult(); }
                        catch (Exception ex) { LogWarn($"clear trained mark failed {file}: {ex.Message}"); }
                    }
                    Interlocked.Exchange(ref counters.ConsecutiveErrors, 0);
                    queue.Add(track, ct);
                    Interlocked.Increment(ref counters.Upserted);
                }
                else
                {
                    var errCount = Interlocked.Increment(ref counters.ConsecutiveErrors);
                    Interlocked.Increment(ref counters.Errors);
                    // 记录解析失败到 _scanner_errors 表（含具体原因）
                    try
                    {
                        var fileFailCount = _db.RecordParseErrorAsync(file, parseReason ?? "parse_failed", ct).GetAwaiter().GetResult();
                        if (fileFailCount >= 3)
                        {
                            LogWarn($"abnormal file reached quarantine threshold, marked trained: {file}");
                            _db.MarkTrainedAsync(file, ct).GetAwaiter().GetResult();
                            Interlocked.Increment(ref counters.Trained);
                        }
                    }
                    catch (Exception ex)
                    {
                        LogWarn($"record abnormal file failed {file}: {ex.Message}");
                    }
                    if (errCount >= _maxScanErrors)
                    {
                        LogError($"consecutive failures reached limit {_maxScanErrors}, scan aborted");
                        throw new InvalidOperationException($"more than {_maxScanErrors} consecutive parse failures");
                    }
                }

                Interlocked.Increment(ref counters.Scanned);
                TryEmitProgress(ref lastEmit, progress, counters, Volatile.Read(ref currentPath));
            });
        }
        catch (OperationCanceledException)
        {
            // 正常取消，不记为错误
        }
        catch (AggregateException ae) when (ae.InnerExceptions.All(e => e is OperationCanceledException))
        {
            // Parallel.For 取消时可能包装为 AggregateException(OCE) —— 视为正常取消
        }
        catch (Exception ex)
        {
            LogError($"scan failed: {ex.Message}");
            Interlocked.Increment(ref counters.Errors);
        }
        finally
        {
            queue.CompleteAdding();
        }
    }
}
