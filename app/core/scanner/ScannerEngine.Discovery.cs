// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.IO;

namespace Archoera.Scanner;

public sealed partial class ScannerEngine
{
    /// <summary>
    /// 递归收集音频文件，枚举过程中周期性上报进度
    /// </summary>
    private List<string> CollectFiles(List<string> dirs, ScanProgress progress, CancellationToken ct)
    {
        var result = new List<string>();
        var lastEmit = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        foreach (var dir in dirs)
        {
            if (ct.IsCancellationRequested) break;
            WalkAsync(dir, result, progress, ref lastEmit, ct);
            if (result.Count >= _maxScanFiles) break;
        }
        return result;
    }

    private void WalkAsync(string dir, List<string> result, ScanProgress progress, ref long lastEmit, CancellationToken ct)
    {
        IEnumerable<string> entries;
        try { entries = Directory.EnumerateFileSystemEntries(dir, "*", new EnumerationOptions { IgnoreInaccessible = true, RecurseSubdirectories = false }); }
        catch (UnauthorizedAccessException) { return; }
        catch (DirectoryNotFoundException) { return; }

        foreach (var full in entries)
        {
            if (ct.IsCancellationRequested) return;
            if (result.Count >= _maxScanFiles) return;

            try
            {
                var attr = File.GetAttributes(full);
                if (attr.HasFlag(FileAttributes.Directory))
                {
                    WalkAsync(full, result, progress, ref lastEmit, ct);
                }
                else
                {
                    var ext = Path.GetExtension(full).TrimStart('.').ToLowerInvariant();
                    if (_audioExt.Contains(ext))
                    {
                        result.Add(full);
                        // 每发现文件都更新 total，但限制广播频率（每 200ms 最多一次）
                        progress.Total = result.Count;
                        var now = NowMs();
                        if (now - lastEmit > 200)
                        {
                            EmitProgress(progress);
                            lastEmit = now;
                        }
                    }
                }
            }
            catch { /* 软链接/权限等跳过 */ }
        }
    }
}
