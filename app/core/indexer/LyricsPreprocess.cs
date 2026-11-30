// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Text;

namespace Archoera.Indexer;

/* ------------------------------------------------------------------ */
/* 歌词层共享预处理（T3.5 去重 / T3.8 V6 护栏）                        */
/* ------------------------------------------------------------------ */

/// <summary>
/// 一个歌词层（原文 / 译文 / 音译）预处理后的结果。
///
/// 统计项供 <see cref="LyricsStats"/> 与索引器共用：去重键、护栏触发口径必须**同源**，
/// 否则 CLI 诊断会与真实索引行为漂移。
/// </summary>
internal readonly struct LyricLayerText
{
    /// <summary>去重 + 护栏后的文本（<c>\n</c> 连接；空层为空串）。</summary>
    public string Text { get; init; }

    /// <summary>trim 后非空的行数（去重前；<c>dedupeRatio</c> 的分子）。</summary>
    public int RawLines { get; init; }

    /// <summary>归一化键去重后的行数（**截断前**；护栏判定的依据）。</summary>
    public int UniqueLines { get; init; }

    /// <summary>去重后、截断前的 UTF-8 字节数（护栏判定的依据）。</summary>
    public int DedupedBytes { get; init; }

    /// <summary>实际保留文本的 UTF-8 字节数。</summary>
    public int RetainedBytes { get; init; }

    /// <summary>唯一行数超过 <see cref="LyricsPreprocess.MaxUniqueLines"/>（已截尾）。</summary>
    public bool TruncatedByLines { get; init; }

    /// <summary>去重后文本超过 <see cref="LyricsPreprocess.MaxUtf8Bytes"/>（已截尾）。</summary>
    public bool TruncatedByBytes { get; init; }

    /// <summary>该层是否被任一护栏截断。</summary>
    public bool Truncated => TruncatedByLines || TruncatedByBytes;
}

/// <summary>
/// 歌词层共享预处理（T3.5 / T3.8 V6）：**去重**与**病态文本护栏**。
///
/// <para><b>为什么需要去重</b>：真实歌词里副歌 / 重复句极多，同一行文本在倒排里
/// 每出现一次就多一份 token + 位置（tf 与体积双涨），但检索语义完全等价。按行去重
/// 是无损压缩：命中集合与短语语义不变，只是不再重复存储。</para>
///
/// <para><b>去重键</b>：每行先 <see cref="string.Trim()"/>，再用
/// <see cref="Analyzer.Normalize"/> 归一（NFKC 兼容折叠 → 音标 / 异体折叠 → 小写 →
/// 繁转简），与索引词元的归一**同一函数**。故「大小写 / 全半角 / 异体 / 繁简」不同的行
/// 收敛为同一键，只保留**首次出现**（顺序 = 原文行序）；不同行不会误合并。
/// **只在单层内去重**，原文 / 译文 / 音译三层互不影响。</para>
///
/// <para><b>护栏</b>（§8.1 V6，逐层独立）：去重后最多
/// <see cref="MaxUniqueLines"/> 个唯一行、最多 <see cref="MaxUtf8Bytes"/> UTF-8 字节。
/// 超限从**尾部**截断（行数先截，再按 UTF-8 rune 边界截字节），并置对应 trigger。
/// 这一步是有损的，只对病态输入（脚本灌入 / 整页抓取）兜底，正常歌词不会触发
/// （30k 合成语料实测 p50 88 / p95 135 / 最大 151 行，远低于 4096）。</para>
///
/// <para><b>调用位置</b>：<see cref="IndexerEngine"/> 的 <c>BuildTokens</c> 在
/// <see cref="Analyzer.Analyze"/> 之前对三个歌词层各调用一次；<see cref="LyricsStats"/>
/// 用同一函数统计去重率与护栏触发数。<b>不触碰</b> <c>library.db</c> 源文本，
/// 片段 / 高亮仍读库原文。</para>
/// </summary>
internal static class LyricsPreprocess
{
    /// <summary>V6 护栏：每层去重后的唯一行上限（§8.1 V6）。</summary>
    internal const int MaxUniqueLines = 4096;

    /// <summary>V6 护栏：每层去重后的 UTF-8 字节上限（128 KiB，§8.1 V6）。</summary>
    internal const int MaxUtf8Bytes = 128 * 1024;

    /// <summary>
    /// 预处理一个歌词层：trim / 丢空行 → 归一化键去重（保序）→ 行数 / 字节护栏截尾。
    /// </summary>
    public static LyricLayerText Apply(string text)
    {
        if (string.IsNullOrEmpty(text))
        {
            return new LyricLayerText { Text = "" };
        }

        var rawLines = 0;
        var unique = new List<string>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var rawLine in text.Split('\n'))
        {
            var line = rawLine.Trim();
            if (line.Length == 0) continue;
            rawLines++;
            // 键与索引词元同源：Analyzer.Normalize（NFKC + 音标 / 异体折叠 + 小写 + 繁简）。
            if (!seen.Add(Analyzer.Normalize(line))) continue;
            unique.Add(line);
        }

        var truncatedByLines = unique.Count > MaxUniqueLines;
        var uniqueCount = unique.Count;
        if (truncatedByLines) unique.RemoveRange(MaxUniqueLines, unique.Count - MaxUniqueLines);

        var joined = string.Join('\n', unique);
        var dedupedBytes = Encoding.UTF8.GetByteCount(joined);
        var truncatedByBytes = dedupedBytes > MaxUtf8Bytes;
        var output = truncatedByBytes ? CutUtf8Tail(joined, MaxUtf8Bytes) : joined;

        return new LyricLayerText
        {
            Text = output,
            RawLines = rawLines,
            UniqueLines = uniqueCount,
            DedupedBytes = dedupedBytes,
            RetainedBytes = truncatedByBytes ? Encoding.UTF8.GetByteCount(output) : dedupedBytes,
            TruncatedByLines = truncatedByLines,
            TruncatedByBytes = truncatedByBytes,
        };
    }

    /// <summary>
    /// 按 UTF-8 字节预算截取前缀（不切断 rune / 代理对）。只保留完整行式尾部：
    /// 截断点若落在换行前会留下一个空行，这里顺手去掉末尾换行（纯格式整理，不改内容）。
    /// </summary>
    private static string CutUtf8Tail(string text, int maxBytes)
    {
        var bytes = 0;
        var utf16 = 0;
        foreach (var rune in text.EnumerateRunes())
        {
            var size = rune.Utf8SequenceLength;
            if (bytes + size > maxBytes) break;
            bytes += size;
            utf16 += rune.Utf16SequenceLength;
        }
        return text[..utf16].TrimEnd('\n');
    }
}
