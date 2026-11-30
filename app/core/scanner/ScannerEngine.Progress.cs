// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.IO;
using Archoera.Hash;

namespace Archoera.Scanner;

public sealed partial class ScannerEngine
{
    private sealed class ScanCounters
    {
        public int Scanned;
        public int Upserted;
        public int Errors;
        public int Trained;
        public int ConsecutiveErrors;

        /// <summary>
        /// 本轮**首次**探测侧车的曲目数（增量扫描）。用于「升级补齐」的可见性：
        /// 旧库的 <c>lrc_checked</c> 为空 → 本轮把侧车列补上（只读 <c>.lrc</c>，不重解析标签）。
        /// </summary>
        public int LrcBackfilled;
    }

    private void TryEmitProgress(ref long lastEmit, ScanProgress p, ScanCounters counters, string current)
    {
        var now = NowMs();
        var prev = Interlocked.Read(ref lastEmit);
        if (now - prev <= 500) return;
        if (Interlocked.CompareExchange(ref lastEmit, now, prev) != prev) return;

        EmitProgress(new ScanProgress
        {
            Scanning = p.Scanning,
            StartedAt = p.StartedAt,
            Total = p.Total,
            Scanned = Volatile.Read(ref counters.Scanned),
            Current = current,
            Upserted = Volatile.Read(ref counters.Upserted),
            Errors = Volatile.Read(ref counters.Errors),
            Trained = Volatile.Read(ref counters.Trained),
        });
    }

    private void EmitProgress(ScanProgress p)
    {
        if (_progressSink != null)
        {
            _progressSink(p);
            return;
        }
        // CLI 模式：stdout 输出 JSON（TS 层监听）
        Console.WriteLine(ScannerJson.Progress(p));
    }

    /* ------------------------------------------------------------------ */
    /* 工具                                                                */
    /* ------------------------------------------------------------------ */

    private static string Md5Hex(string input) => Md5.Hex(input);

    private static long ToUnixMs(DateTime dt)
    {
        return new DateTimeOffset(dt).ToUnixTimeMilliseconds();
    }

    private static long NowMs() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();

    private static string? FirstNonEmpty(params string?[] values)
    {
        foreach (var v in values)
        {
            if (!string.IsNullOrWhiteSpace(v)) return v;
        }
        return null;
    }

    private static int? ParseInt(string? s)
        => int.TryParse(s?.Trim(), out var v) && v > 0 ? v : null;

    private static int? ParseYear(string? s)
    {
        if (string.IsNullOrWhiteSpace(s)) return null;
        var t = s.Trim();
        return t.Length >= 4 && int.TryParse(t.AsSpan(0, 4), out var y) && y > 0 ? y : null;
    }

    private static FileInfo? SafeFileInfo(string path)
    {
        try { return new FileInfo(path); }
        catch { return null; }
    }

    private static void LogInfo(string msg) => Log.LogInfo("scanner", msg);
    private static void LogWarn(string msg) => Log.LogWarn("scanner", msg);
    private static void LogError(string msg) => Log.LogError("scanner", msg);
}
