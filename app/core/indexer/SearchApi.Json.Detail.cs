// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Text.Json;

namespace Archoera.Indexer;

internal static partial class SearchApiJson
{
    /// <summary>单条命中的 <c>highlight</c>（D.3.2）：字段 / UTF-16 半开区间 / 模式。</summary>
    public static void WriteHighlight(Utf8JsonWriter w, TrackHighlight highlight)
    {
        w.WriteStartArray();
        foreach (var range in highlight.Ranges)
        {
            w.WriteStartObject();
            w.WriteString("field", range.Field);
            w.WriteNumber("start", range.Start);
            w.WriteNumber("end", range.End);
            w.WriteString("mode", range.Mode);
            w.WriteEndObject();
        }
        w.WriteEndArray();
    }

    /// <summary>单条命中的 <c>snippet</c>（D.3.2）：字段 / 窗口文本 / 相对区间 / 截断标记。</summary>
    public static void WriteSnippet(Utf8JsonWriter w, LyricSnippet snippet)
    {
        w.WriteStartObject();
        w.WriteString("field", snippet.Field);
        w.WriteString("text", snippet.Text);
        w.WritePropertyName("ranges");
        w.WriteStartArray();
        foreach (var range in snippet.Ranges)
        {
            w.WriteStartObject();
            w.WriteNumber("start", range.Start);
            w.WriteNumber("end", range.End);
            w.WriteEndObject();
        }
        w.WriteEndArray();
        w.WriteBoolean("truncated", snippet.Truncated);
        w.WriteEndObject();
    }

    /// <summary>单条命中的 <c>explain</c>（D.3.1）。</summary>
    public static void WriteExplain(Utf8JsonWriter w, SearchExplanation explanation)
    {
        w.WriteStartObject();
        w.WriteNumber("version", explanation.Version);
        w.WriteString("kind", explanation.Kind);
        w.WriteString("field", explanation.Field);
        w.WriteString("fieldId", explanation.FieldId);
        // S2 诊断：排序用的保守字段之外的逐列探测结果（S3 与 field 合并）。
        w.WriteString("resolvedField", explanation.ResolvedField);
        w.WriteString("resolvedFieldId", explanation.ResolvedFieldId);
        // T4.2：歌词命中的层 / 置信度（additive；非歌词命中 layer 为空串、confidence=none）。
        w.WriteString("layer", explanation.Layer);
        w.WriteString("confidence", explanation.Confidence);
        w.WriteNumber("matched", explanation.Matched);
        w.WriteNumber("total", explanation.Total);
        w.WriteNumber("coverage", explanation.Coverage);
        w.WriteString("exact", explanation.Exact);
        w.WriteNumber("proximity", explanation.Proximity);
        w.WriteBoolean("positioned", explanation.Positioned);
        w.WritePropertyName("bucket");
        w.WriteStartArray();
        foreach (var value in explanation.Bucket) w.WriteNumberValue(value);
        w.WriteEndArray();
        w.WriteNumber("bm25", explanation.Bm25);
        w.WritePropertyName("lexicalSources");
        w.WriteStartArray();
        foreach (var source in explanation.LexicalSources)
        {
            w.WriteStartObject();
            w.WriteString("step", source.Step);
            w.WriteString("kind", source.Kind);
            w.WriteString("field", source.Field);
            w.WriteNumber("matched", source.Matched);
            w.WriteBoolean("positioned", source.Positioned);
            w.WriteEndObject();
        }
        w.WriteEndArray();
        w.WriteEndObject();
    }

    /// <summary>执行轨迹（D.3.3；S2 只输出 steps / skipped）。</summary>
    public static void WriteTrace(Utf8JsonWriter w, SearchTrace trace)
    {
        w.WriteStartObject();
        w.WritePropertyName("steps");
        w.WriteStartArray();
        foreach (var step in trace.Steps)
        {
            w.WriteStartObject();
            w.WriteNumber("i", step.I);
            w.WriteString("step", step.Step);
            w.WriteString("kind", step.Kind);
            w.WriteString("fieldId", step.FieldId);
            w.WriteString("op", step.Op);
            w.WriteNumber("returned", step.Returned);
            w.WriteString("state", step.State);
            if (step.Reason is not null) w.WriteString("reason", step.Reason);
            w.WriteNumber("ms", Math.Round(step.Ms, 3));
            w.WriteEndObject();
        }
        w.WriteEndArray();
        w.WritePropertyName("skipped");
        w.WriteStartArray();
        foreach (var skip in trace.Skipped)
        {
            w.WriteStartObject();
            w.WriteNumber("i", skip.I);
            w.WriteString("reason", skip.Reason);
            w.WriteEndObject();
        }
        w.WriteEndArray();
        // T4.2（additive）：被层置信度过滤的步骤。旧字段 steps / skipped 语义不变。
        w.WritePropertyName("confidence");
        w.WriteStartArray();
        foreach (var filtered in trace.Confidence)
        {
            w.WriteStartObject();
            w.WriteNumber("i", filtered.I);
            w.WriteString("policy", filtered.Policy);
            w.WritePropertyName("layers");
            w.WriteStartArray();
            foreach (var layer in filtered.Layers) w.WriteStringValue(layer);
            w.WriteEndArray();
            w.WriteEndObject();
        }
        w.WriteEndArray();
        w.WritePropertyName("truncated");
        w.WriteStartArray();
        w.WriteEndArray();
        w.WriteBoolean("deadlineHit", trace.DeadlineHit);
        w.WriteEndObject();
    }

    /// <summary>错误响应（D.4）：失败也是 JSON（不是 NULL），方便调用方记日志。</summary>
    public static string Error(SearchApiError error) => Write(w =>
    {
        w.WriteStartObject();
        w.WriteNumber("api", SearchApiRequest.ApiVersion);
        w.WritePropertyName("error");
        w.WriteStartObject();
        w.WriteNumber("code", error.Code);
        w.WriteString("message", error.Message);
        w.WriteBoolean("retryable", error.Retryable);
        w.WritePropertyName("detail");
        w.WriteStartObject();
        if (error.Reason is not null) w.WriteString("reason", error.Reason);
        if (error.Field is not null) w.WriteString("field", error.Field);
        if (error.Expected.HasValue) w.WriteNumber("expected", error.Expected.Value);
        if (error.Actual.HasValue) w.WriteNumber("actual", error.Actual.Value);
        w.WriteEndObject();
        w.WriteEndObject();
        w.WriteEndObject();
    });

    /// <summary>
    /// 健康检查（就绪）：不泄露绝对路径，只给调用方需要的版本与世代。
    /// T4.2 追加 <c>lyricsConfidence</c> 计数（高 / 中 / 低 / 无；按曲目取最高层置信度）。
    /// T4.3 追加 <c>dataPack</c>（数据包 id / 文件状态 / 降级能力）与顶层 <c>missing</c>
    /// （数据包降级导致的能力缺失，§5.5.6：不能静默少召回）。
    /// </summary>
    public static string HealthReady(
        StoreMeta meta, EraStore.LayerConfidenceCounts? confidence = null,
        DataPackHealth? dataPack = null) => Write(w =>
    {
        w.WriteStartObject();
        w.WriteNumber("api", SearchApiRequest.ApiVersion);
        w.WriteBoolean("ready", true);
        w.WriteNumber("gen", meta.AppliedGeneration);
        w.WriteNumber("schemaVersion", meta.SchemaVersion);
        w.WriteNumber("analyzerVersion", meta.AnalyzerVersion);
        // 构建选项（只加不删；旧调用方忽略未知键）：T3.4 V4 开关随之可见。
        w.WriteBoolean("initialsLyrics", meta.InitialsLyrics);
        w.WritePropertyName("lyricsConfidence");
        w.WriteStartObject();
        w.WriteNumber("high", confidence?.High ?? 0);
        w.WriteNumber("medium", confidence?.Medium ?? 0);
        w.WriteNumber("low", confidence?.Low ?? 0);
        w.WriteNumber("none", confidence?.None ?? 0);
        w.WriteEndObject();
        if (dataPack is not null) WriteDataPack(w, dataPack);
        w.WriteEndObject();
    });

    /// <summary>数据包诊断块（additive；键名固定，Dart 侧按 <c>dataPack.id</c> 比对）。</summary>
    private static void WriteDataPack(Utf8JsonWriter w, DataPackHealth dataPack)
    {
        w.WritePropertyName("dataPack");
        w.WriteStartObject();
        w.WriteString("id", dataPack.Id);
        w.WriteString("storedId", dataPack.StoredId);
        w.WriteBoolean("match", dataPack.Match);
        w.WriteBoolean("present", dataPack.Present);
        w.WriteBoolean("foundationOk", dataPack.FoundationOk);
        w.WriteStartArray("missing");
        foreach (var name in dataPack.Missing) w.WriteStringValue(name);
        w.WriteEndArray();
        w.WriteStartArray("corrupt");
        foreach (var name in dataPack.Corrupt) w.WriteStringValue(name);
        w.WriteEndArray();
        w.WriteStartArray("degradedCapabilities");
        foreach (var capability in dataPack.Degraded) w.WriteStringValue(capability);
        w.WriteEndArray();
        w.WriteEndObject();

        // 与 explain 的 `missing` 同名：设置页 / 健康页不用再理解「文件 → 能力」的映射。
        w.WriteStartArray("missing");
        foreach (var capability in dataPack.Degraded) w.WriteStringValue(capability);
        w.WriteEndArray();
    }

    /// <summary>健康检查（未就绪 / 版本不符）：保持 <c>api</c> + <c>ready</c> 的最小同构形状。</summary>
    public static string HealthNotReady(DataPackHealth? dataPack = null) => Write(w =>
    {
        w.WriteStartObject();
        w.WriteNumber("api", SearchApiRequest.ApiVersion);
        w.WriteBoolean("ready", false);
        if (dataPack is not null) WriteDataPack(w, dataPack);
        w.WriteEndObject();
    });
}
