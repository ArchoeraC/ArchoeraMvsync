// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Buffers;
using System.Text;
using System.Text.Json;

namespace Archoera.Indexer;

/// <summary>
/// 查询响应 v2 的序列化（D.3 / D.4）。与 <see cref="IndexerJson"/> 一样手写
/// <see cref="Utf8JsonWriter"/>（AOT 安全、无源生成依赖），但形状独立：
/// CLI 继续用 <see cref="IndexerJson.QueryResult"/> 的旧格式，FFI 用这里的 v2。
/// </summary>
internal static partial class SearchApiJson
{
    private static readonly JsonWriterOptions WriterOptions = new() { Indented = false };

    /// <summary>
    /// 线程内复用的 JSON 缓冲。10k 命中的响应约 2–3 MB，若每次都新建
    /// <see cref="ArrayBufferWriter{T}"/> 会反复进 LOH，NativeAOT 进程的匿名 RSS
    /// 会随查询次数上涨；这里保留一块「高水位」缓冲，下一次查询直接覆盖。
    /// </summary>
    [ThreadStatic] private static ScratchWriter? t_scratch;

    private static string Write(Action<Utf8JsonWriter> body, Action<ReadOnlySpan<byte>>? sink = null)
    {
        if (sink is not null)
        {
            var scratch = t_scratch ??= new ScratchWriter();
            scratch.Reset();
            using (var writer = new Utf8JsonWriter(scratch, WriterOptions))
            {
                body(writer);
                writer.Flush();
            }
            sink(scratch.WrittenSpan);
            // 宽响应缓冲（~0.7 MB）用完即收：保留会让匿名 RSS 多占 0.5–1 MB，
            // 而下一次宽查询重新增长的成本远低于多留一整个大对象。
            scratch.ShrinkRetention();
            return string.Empty;
        }

        var buffer = new ArrayBufferWriter<byte>();
        using var w2 = new Utf8JsonWriter(buffer, WriterOptions);
        body(w2);
        w2.Flush();
        return Encoding.UTF8.GetString(buffer.WrittenSpan);
    }

    /// <summary>可增长、线程内复用的 <see cref="IBufferWriter{T}"/>（只增不减）。</summary>
    private sealed class ScratchWriter : IBufferWriter<byte>
    {
        private byte[] _buffer = new byte[64 * 1024];
        private int _written;

        public ReadOnlySpan<byte> WrittenSpan => _buffer.AsSpan(0, _written);

        public void Reset() => _written = 0;

        /// <summary>超过 512 KB 的缓冲缩回 64 KB（由调用方在响应写出后调用）。</summary>
        public void ShrinkRetention()
        {
            if (_buffer.Length <= 512 * 1024) return;
            _buffer = new byte[64 * 1024];
            _written = 0;
        }

        public void Advance(int count) => _written += count;

        public Memory<byte> GetMemory(int sizeHint = 0)
        {
            Ensure(sizeHint);
            return _buffer.AsMemory(_written);
        }

        public Span<byte> GetSpan(int sizeHint = 0)
        {
            Ensure(sizeHint);
            return _buffer.AsSpan(_written);
        }

        private void Ensure(int sizeHint)
        {
            var need = Math.Max(sizeHint, 1);
            if (_buffer.Length - _written >= need) return;
            var next = Math.Max(_buffer.Length * 2, _written + need);
            Array.Resize(ref _buffer, next);
        }
    }

    /// <summary>
    /// 成功响应（D.3 的 S1 子集）。
    ///
    /// <para><b>过渡字段 <c>passes</c></b>：S1 仍输出（Dart 查询日志在读它）；
    /// S2.5 改成 <c>explain</c> / <c>trace</c> 后删除。同理 <c>score</c> / <c>pass</c>
    /// 只作诊断与归因，顺序才是契约。</para>
    ///
    /// <para>S2 已产出 <c>explain</c> / <c>trace</c>（仅前 50 条、仅请求开启时）、
    /// <c>highlight</c>（仅前 50 条、仅请求开启时）与 <c>snippet</c>（仅前 10 条、仅请求开启时）；
    /// T2.10 起 <c>total</c> / <c>next</c> / <c>restart</c> 由会话计算后原样写出。</para>
    /// </summary>
    public static string Success(
        IReadOnlyList<SearchHit> items,
        PassCounts passes,
        long gen,
        string scheme,
        string schemeRequested,
        bool clamped,
        bool queryTruncated,
        IReadOnlyDictionary<string, SearchExplanation>? explanations = null,
        SearchTrace? trace = null,
        IReadOnlyDictionary<string, LyricSnippet>? snippets = null,
        IReadOnlyDictionary<string, TrackHighlight>? highlights = null,
        long total = -1,
        bool totalExact = false,
        bool restart = false,
        string? next = null,
        Action<ReadOnlySpan<byte>>? sink = null) => Write(w =>
    {
        w.WriteStartObject();
        w.WriteNumber("api", SearchApiRequest.ApiVersion);
        w.WriteNumber("gen", gen);
        w.WriteString("scheme", scheme);
        w.WriteString("schemeRequested", schemeRequested);

        w.WritePropertyName("items");
        w.WriteStartArray();
        foreach (var hit in items)
        {
            w.WriteStartObject();
            w.WriteString("trackId", hit.TrackId);
            w.WriteNumber("score", hit.Score);
            // 命中原由归因（精度审计 §6.3）：Dart 侧据此区分字面命中与兜底命中。
            w.WriteString("pass", hit.Pass);
            if (explanations is not null
                && explanations.TryGetValue(hit.TrackId, out var explanation))
            {
                w.WritePropertyName("explain");
                WriteExplain(w, explanation);
            }
            if (highlights is not null
                && highlights.TryGetValue(hit.TrackId, out var highlight))
            {
                w.WritePropertyName("highlight");
                WriteHighlight(w, highlight);
                w.WriteBoolean("highlightTruncated", highlight.Truncated);
            }
            if (snippets is not null
                && snippets.TryGetValue(hit.TrackId, out var snippet))
            {
                w.WritePropertyName("snippet");
                WriteSnippet(w, snippet);
            }
            w.WriteEndObject();
        }
        w.WriteEndArray();

        // S1 过渡诊断字段（S2.5 由 explain / trace 取代后删除）。
        w.WritePropertyName("passes");
        w.WriteStartObject();
        w.WriteNumber("dropTokens", passes.DropTokens);
        w.WriteNumber("pinyinLoose", passes.PinyinLoose);
        w.WriteNumber("reading", passes.Reading);
        w.WriteNumber("crossLingual", passes.CrossLingual);
        w.WriteNumber("fuzzy", passes.Fuzzy);
        w.WriteNumber("cjkFuzzy", passes.CjkFuzzy);
        w.WriteEndObject();

        // T2.10：total / next / restart 由 SearchSession 计算（none → -1）。
        w.WriteNumber("total", total);
        w.WriteBoolean("totalExact", totalExact);
        w.WriteBoolean("partial", false);
        w.WriteBoolean("clamped", clamped);
        w.WriteBoolean("queryTruncated", queryTruncated);
        w.WriteBoolean("restart", restart);
        if (next is null)
        {
            w.WriteNull("next");
        }
        else
        {
            w.WriteString("next", next);
        }
        if (trace is null)
        {
            w.WriteNull("trace");
        }
        else
        {
            w.WritePropertyName("trace");
            WriteTrace(w, trace);
        }
        w.WriteEndObject();
    }, sink);

    /// <summary>
    /// 降级检索响应（T2.12，<c>era_search_fallback</c>）：与 <see cref="Success"/> 同形，
    /// 但 <c>scheme</c> 固定 <c>fallback@1</c>，不产出 <c>explain</c> / <c>trace</c>，
    /// 不实现游标（<c>next=null</c> / <c>restart=false</c>），<c>total</c> 为全量匹配数。
    /// </summary>
    public static string Fallback(
        IReadOnlyList<SearchHit> items,
        string schemeRequested,
        bool clamped,
        bool queryTruncated,
        long total,
        IReadOnlyDictionary<string, LyricSnippet>? snippets = null,
        IReadOnlyDictionary<string, TrackHighlight>? highlights = null,
        Action<ReadOnlySpan<byte>>? sink = null) => Write(w =>
    {
        w.WriteStartObject();
        w.WriteNumber("api", SearchApiRequest.ApiVersion);
        w.WriteNumber("gen", 0);
        w.WriteString("scheme", SearchFallback.SchemeId);
        w.WriteString("schemeRequested", schemeRequested);

        w.WritePropertyName("items");
        w.WriteStartArray();
        foreach (var hit in items)
        {
            w.WriteStartObject();
            w.WriteString("trackId", hit.TrackId);
            w.WriteNumber("score", hit.Score);
            w.WriteString("pass", hit.Pass);
            if (highlights is not null
                && highlights.TryGetValue(hit.TrackId, out var highlight))
            {
                w.WritePropertyName("highlight");
                WriteHighlight(w, highlight);
                w.WriteBoolean("highlightTruncated", highlight.Truncated);
            }
            if (snippets is not null
                && snippets.TryGetValue(hit.TrackId, out var snippet))
            {
                w.WritePropertyName("snippet");
                WriteSnippet(w, snippet);
            }
            w.WriteEndObject();
        }
        w.WriteEndArray();

        // 与正式查询同形的诊断字段（fallback 不执行任何兜底趟，全部为 0）。
        w.WritePropertyName("passes");
        w.WriteStartObject();
        w.WriteNumber("dropTokens", 0);
        w.WriteNumber("pinyinLoose", 0);
        w.WriteNumber("reading", 0);
        w.WriteNumber("crossLingual", 0);
        w.WriteNumber("fuzzy", 0);
        w.WriteNumber("cjkFuzzy", 0);
        w.WriteEndObject();

        w.WriteNumber("total", total);
        w.WriteBoolean("totalExact", true);
        w.WriteBoolean("partial", false);
        w.WriteBoolean("clamped", clamped);
        w.WriteBoolean("queryTruncated", queryTruncated);
        w.WriteBoolean("restart", false);
        w.WriteNull("next");
        w.WriteNull("trace");
        w.WriteEndObject();
    }, sink);

    /// <summary>
    /// 装饰响应（T2.11，<c>era_search_decorate</c>）：按 trackId 给出高亮 / 片段，
    /// 不含命中列表与排序信息。缺失的曲目直接不出现在对象里（失败开放）。
    /// </summary>
    public static string Decorate(
        IReadOnlyDictionary<string, TrackHighlight> highlights,
        IReadOnlyDictionary<string, LyricSnippet> snippets) => Write(w =>
    {
        w.WriteStartObject();
        w.WriteNumber("api", SearchApiRequest.ApiVersion);

        w.WritePropertyName("highlights");
        w.WriteStartObject();
        foreach (var pair in highlights)
        {
            w.WritePropertyName(pair.Key);
            WriteHighlight(w, pair.Value);
        }
        w.WriteEndObject();

        w.WritePropertyName("snippets");
        w.WriteStartObject();
        foreach (var pair in snippets)
        {
            w.WritePropertyName(pair.Key);
            WriteSnippet(w, pair.Value);
        }
        w.WriteEndObject();

        w.WriteEndObject();
    });
}
