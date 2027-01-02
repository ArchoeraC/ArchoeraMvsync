// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Text;
using System.Text.Json;
using Archoera.Indexer.Ffi;

namespace Archoera.Indexer.Tests;

/// <summary>
/// C ABI v2（`era_search_*`）契约测试：请求解析（D.2）、响应 / 错误 JSON（D.3 / D.4）、
/// 句柄生命周期与错误码映射（D.1）。
///
/// <para>导出层以同源方式编入测试程序集，因此这里直接调 <see cref="IndexerFfi"/> 的
/// **托管入口**（<c>[UnmanagedCallersOnly]</c> 方法不能被托管代码调用，导出符号只是
/// 转发同名托管方法）。指针参数用 <c>fixed</c> 传入，输出一律经
/// <c>era_search_free</c>（<see cref="IndexerFfi.Free"/>）释放。</para>
///
/// <para>入口是 <see cref="Run"/>（由 <c>tests/Program.cs</c> 接线，本文件不改它）。</para>
/// </summary>
internal static class SearchApiTests
{
    public static void Run()
    {
        ApiVersionHandshake();
        RequestParsing();
        OptionsJson();
        ScopeMapping();
        ResponseShape();
        ErrorShape();
        HandleLifecycle();
    }

    /* ------------------------------------------------------------------ */
    /* 版本握手                                                            */
    /* ------------------------------------------------------------------ */

    private static void ApiVersionHandshake()
        => Program.Check("ABI: era_search_api_version()==2", IndexerFfi.ApiVersion() == 2,
            IndexerFfi.ApiVersion().ToString());

    /* ------------------------------------------------------------------ */
    /* era_index_run options_json（T3.4 V4）                               */
    /* ------------------------------------------------------------------ */

    private static unsafe void OptionsJson()
    {
        var defaults = ParseOptions("{}");
        Program.Check("options: derived columns are all off by default",
            defaults is { InitialsLyrics: false, Pinyin: false, LyricsPinyin: false },
            DescribeOptions(defaults));
        Program.Check("options: a missing key -> initialsLyrics=false (backwards compatible)",
            ParseOptions("""{"index_lrc":true,"pinyin":false}""") is
                { InitialsLyrics: false, IndexLrc: true, Pinyin: false });
        Program.Check("options: initialsLyrics=true takes effect",
            ParseOptions("""{"initialsLyrics":true}""") is { InitialsLyrics: true });
        Program.Check("options: initialsLyrics=false takes effect",
            ParseOptions("""{"initialsLyrics":false}""") is { InitialsLyrics: false });
        Program.Check("options: the initials_lyrics alias works",
            ParseOptions("""{"initials_lyrics":true}""") is { InitialsLyrics: true });
        Program.Check("options: lyrics_pinyin=true takes effect",
            ParseOptions("""{"lyrics_pinyin":true}""") is { LyricsPinyin: true });
        Program.Check("options: the lyricsPinyin alias works",
            ParseOptions("""{"lyricsPinyin":true}""") is { LyricsPinyin: true });
        Program.Check("options: a non-boolean lyrics_pinyin is ignored and defaults are kept",
            ParseOptions("""{"lyrics_pinyin":"yes"}""") is { LyricsPinyin: false });
        Program.Check("options: a non-boolean initialsLyrics is ignored and defaults are kept",
            ParseOptions("""{"initialsLyrics":"yes"}""") is { InitialsLyrics: false });
        Program.Check("options: invalid JSON -> the parse fails", ParseOptions("{not json") is null);

        static string DescribeOptions(IndexerOptions? options)
            => options is null
                ? "(null)"
                : $"initials={options.InitialsLyrics} pinyin={options.Pinyin} "
                    + $"lyricsPinyin={options.LyricsPinyin}";
    }

    private static unsafe IndexerOptions? ParseOptions(string json)
    {
        fixed (byte* p = Utf8Z(json))
        {
            return IndexerFfi.TryParseOptions(p, out var options, out _) ? options : null;
        }
    }

    /* ------------------------------------------------------------------ */
    /* 请求解析（D.2）                                                     */
    /* ------------------------------------------------------------------ */

    private static void RequestParsing()
    {
        var (request, error) = Parse("""{"query":"爱"}""");
        Program.Check("request: a missing api -> code 1", request is null && error?.Code == 1,
            error?.Message ?? "(no error)");
        Program.Check("request: a missing api sets detail.reason==unsupported_api",
            error?.Reason == "unsupported_api" && error.Field == "api",
            error?.Reason ?? "(null)");

        (request, error) = Parse("""{"api":1,"query":"爱"}""");
        Program.Check("request: api=1 -> code 1 (no api:1 compatibility)",
            request is null && error?.Code == 1 && error.Reason == "unsupported_api",
            error?.Message ?? "(no error)");

        (request, error) = Parse("""{"api":2,"query":"  晴天  "}""");
        Program.Check("request: the smallest valid request (query trimmed)",
            error is null && request?.Request.Query == "晴天", error?.Message ?? "(no error)");
        Program.Check("request: defaults are limit==20 and offset==0",
            request?.Request.Limit == 20 && request.Request.Offset == 0,
            $"{request?.Request.Limit}/{request?.Request.Offset}");
        Program.Check("request: the S1 defaults are Fuzzy=true and MinExact=1",
            request?.Request.Fuzzy == true && request.Request.MinExact == 1,
            $"{request?.Request.Fuzzy}/{request?.Request.MinExact}");
        Program.Check("request: CandidateCap takes its default (S1 does not expose it)",
            request?.Request.CandidateCap == SearchRequest.DefaultCandidateCap,
            request?.Request.CandidateCap.ToString());
        Program.Check("request: the scheme defaults to default@1",
            request?.SchemeRequested == SearchPolicy.SchemeId && request.Scheme == SearchPolicy.SchemeId,
            request?.SchemeRequested ?? "(null)");
        Program.Check("request: FilterTrackIds==null without a filter", request?.FilterTrackIds is null);

        (request, error) = Parse("""{"api":2,"query":"爱","scope":"lyric"}""");
        Program.Check("request: an invalid scope -> code 1",
            request is null && error?.Code == 1 && error.Field == "scope",
            error?.Message ?? "(no error)");

        (request, error) = Parse("""{"api":2,"query":"爱","limit":0}""");
        Program.Check("request: limit=0 -> 20", request?.Request.Limit == 20, request?.Request.Limit.ToString());

        (request, error) = Parse("""{"api":2,"query":"爱","limit":20000}""");
        Program.Check("request: limit=20000 -> 10000 with clamped set",
            request?.Request.Limit == SearchApiRequest.MaxLimit && request.Clamped == true,
            $"{request?.Request.Limit}/{request?.Clamped}");

        (request, error) = Parse("""{"api":2,"query":"爱","limit":50}""");
        Program.Check("request: limit=50 leaves clamped clear", request?.Clamped == false && request.Request.Limit == 50);

        // 超长查询按**码点**截断（不是 UTF-16 code unit）。
        var longCjk = new string('爱', SearchApiRequest.MaxQueryCodePoints + 50);
        (request, error) = Parse($$"""{"api":2,"query":"{{longCjk}}"}""");
        Program.Check("request: 250 characters truncate to 200 code points with queryTruncated",
            request?.Request.Query.Length == SearchApiRequest.MaxQueryCodePoints && request.QueryTruncated,
            $"{request?.Request.Query.Length}/{request?.QueryTruncated}");

        var emoji = string.Concat(Enumerable.Repeat("🎵", SearchApiRequest.MaxQueryCodePoints + 50));
        (request, error) = Parse($$"""{"api":2,"query":"{{emoji}}"}""");
        Program.Check("request: truncation never splits a surrogate pair (250 emoji -> 200 code points, 400 code units)",
            request?.Request.Query.Length == SearchApiRequest.MaxQueryCodePoints * 2
            && !char.IsHighSurrogate(request.Request.Query[^1]),
            $"{request?.Request.Query.Length}");

        (request, error) = Parse("""{"api":2,"query":"爱","limit":0,"offset":5}""");
        Program.Check("request: a valid offset passes through", request?.Request.Offset == 5, request?.Request.Offset.ToString());
        (request, error) = Parse("""{"api":2,"query":"爱","offset":-1}""");
        Program.Check("request: a negative offset -> code 1", request is null && error?.Code == 1, error?.Message);

        // 旧字段：5 个逐个拒绝（含值为 null 也算「出现」）。
        foreach (var field in new[] { "minExact", "candidateCap", "fuzzy", "ranking", "engine" })
        {
            (request, error) = Parse($$"""{"api":2,"query":"爱","{{field}}":null}""");
            var rejected = request is null && error is not null
                && error.Code == 1 && error.Reason == "deprecated_field" && error.Field == field;
            var detail = Root(SearchApiJson.Error(error ?? SearchApiError.Internal("(missing)")))
                .GetProperty("error").GetProperty("detail");
            Program.Check($"request: the legacy field {field} -> code 1 with detail.field",
                rejected && Str(detail, "reason") == "deprecated_field" && Str(detail, "field") == field,
                error?.Message ?? "(no error)");
        }

        // filter.trackIds：≤50k、每项 32 hex。
        const string validId = "0123456789abcdef0123456789abcdef";
        (request, error) = Parse(
            "{\"api\":2,\"query\":\"爱\",\"filter\":{\"trackIds\":[\"" + validId + "\"]}}");
        Program.Check("request: valid filter.trackIds pass through",
            error is null && request?.FilterTrackIds is { Count: 1 } ids && ids[0] == validId,
            error?.Message ?? "(no error)");

        (request, error) = Parse("""{"api":2,"query":"爱","filter":{"trackIds":["zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"]}}""");
        Program.Check("request: a filter entry that is not 32 hex characters -> code 1",
            request is null && error?.Code == 1 && error.Reason == "invalid_filter",
            error?.Message ?? "(no error)");

        (request, error) = Parse("""{"api":2,"query":"爱","filter":{"trackIds":["abc"]}}""");
        Program.Check("request: a filter entry shorter than 32 -> code 1", request is null && error?.Code == 1);

        // 手工拼 50001 项（每项 32 hex）：只测上限拒绝，不构造 50k 个不同 id。
        var oversized = new StringBuilder("""{"api":2,"query":"爱","filter":{"trackIds":""");
        oversized.Append('[');
        for (var i = 0; i <= SearchApiRequest.MaxFilterTrackIds; i++)
        {
            if (i > 0) oversized.Append(',');
            oversized.Append('"').Append(validId).Append('"');
        }
        oversized.Append("]}}");
        (request, error) = Parse(oversized.ToString());
        Program.Check("request: more than 50k filter entries -> code 1",
            request is null && error?.Code == 1 && error.Reason == "invalid_filter",
            error?.Message ?? "(no error)");

        (request, error) = Parse("""{"api":2,"query":"爱","cursor":"abc"}""");
        Program.Check("request: a non-empty cursor -> code 1",
            request is null && error?.Code == 1 && error.Field == "cursor", error?.Message);

        (request, error) = Parse("""{"api":2,"query":"爱","cursor":null}""");
        Program.Check("request: cursor=null is allowed", error is null && request is not null, error?.Message);

        (request, error) = Parse("""{"api":2,"query":"爱","total":"capped"}""");
        Program.Check("request: total=capped is allowed and passed through (T2.10)",
            error is null && request?.Request.TotalMode == SearchTotalMode.Capped, error?.Message);

        (request, error) = Parse("""{"api":2,"query":"爱","total":"none"}""");
        Program.Check("request: total=none is allowed", error is null && request is not null, error?.Message);

        (request, error) = Parse("""{"api":2,"query":"爱","scheme":"bogus@9"}""");
        Program.Check("request: an unknown scheme is echoed back and execution still uses default@1",
            request?.SchemeRequested == "bogus@9" && request.Scheme == SearchPolicy.SchemeId,
            request?.SchemeRequested ?? "(null)");

        (request, error) = Parse("""{"api":2,"query":"爱","explain":true,"highlight":true,"snippet":true}""");
        Program.Check("request: explain, highlight and snippet are parsed and passed to the execution layer",
            error is null
            && request is { Explain: true, Highlight: true, Snippet: true }
            && request.Request is { Explain: true, Highlight: true, Snippet: true },
            error?.Message ?? "(no error)");

        (request, error) = Parse("""{"api":2,"query":"爱","unknownField":1}""");
        Program.Check("request: unknown keys are ignored", error is null && request is not null, error?.Message);

        (request, error) = Parse("not json");
        Program.Check("request: invalid JSON -> code 1",
            request is null && error?.Code == 1 && error.Reason == "invalid_json", error?.Message);

        (request, error) = Parse("[1,2]");
        Program.Check("request: a non-object payload -> code 1", request is null && error?.Code == 1, error?.Message);
    }

    /* ------------------------------------------------------------------ */
    /* scope 映射                                                          */
    /* ------------------------------------------------------------------ */

    private static void ScopeMapping()
    {
        var (request, error) = Parse("""{"api":2,"query":"爱","scope":"lyrics"}""");
        Program.Check("scope: lyrics → Lyrics=true / Metadata=false",
            error is null && request?.Request.Lyrics == true && request.Request.Metadata == false,
            error?.Message ?? "(no error)");

        (request, error) = Parse("""{"api":2,"query":"爱","scope":"metadata"}""");
        Program.Check("scope: metadata → Metadata=true / Lyrics=false",
            error is null && request?.Request.Metadata == true && request.Request.Lyrics == false,
            error?.Message ?? "(no error)");

        (request, error) = Parse("""{"api":2,"query":"爱","scope":"all"}""");
        Program.Check("scope: all sets both to false",
            error is null && request?.Request.Metadata == false && request.Request.Lyrics == false,
            error?.Message ?? "(no error)");

        (request, error) = Parse("""{"api":2,"query":"爱"}""");
        Program.Check("scope: the default equals all",
            error is null && request?.Request.Metadata == false && request.Request.Lyrics == false,
            error?.Message ?? "(no error)");
    }

    /* ------------------------------------------------------------------ */
    /* 响应 / 错误 JSON（D.3 / D.4）                                        */
    /* ------------------------------------------------------------------ */

    private static void ResponseShape()
    {
        var result = new SearchResult();
        result.Items.Add(new SearchHit("0123456789abcdef0123456789abcdef", -1.2, SearchPassNames.Lexical));
        result.Items.Add(new SearchHit("fedcba9876543210fedcba9876543210", -0.5, SearchPassNames.PinyinLoose));
        result.Passes.DropTokens = 1;
        result.Passes.PinyinLoose = 1;

        var json = SearchApiJson.Success(
            result.Items, result.Passes, gen: 12, SearchPolicy.SchemeId, "default@1",
            clamped: false, queryTruncated: true);
        var root = Root(json);

        // T3.14：FFI 走 sink 直写（跳过 JSON string + byte[] 两次 LOH），
        // 必须与 string 路径字节完全一致。
        byte[]? sunk = null;
        var direct = SearchApiJson.Success(
            result.Items, result.Passes, gen: 12, SearchPolicy.SchemeId, "default@1",
            clamped: false, queryTruncated: true,
            sink: span => sunk = span.ToArray());
        Program.Check("response: the sink write matches the string bytes",
            direct.Length == 0 && sunk is not null
            && Encoding.UTF8.GetString(sunk) == json,
            $"{sunk?.Length}/{Encoding.UTF8.GetByteCount(json)}");

        Program.Check("response: api==2", Int(root, "api") == 2, json);
        Program.Check("response: gen comes from the handle meta", Int(root, "gen") == 12, json);
        Program.Check("response: scheme and schemeRequested",
            Str(root, "scheme") == SearchPolicy.SchemeId && Str(root, "schemeRequested") == "default@1", json);

        var items = root.GetProperty("items");
        Program.Check("response: item count and order", items.GetArrayLength() == 2
            && Str(items[0], "trackId") == "0123456789abcdef0123456789abcdef"
            && Str(items[1], "trackId") == "fedcba9876543210fedcba9876543210", json);
        Program.Check("response: item.score keeps the raw float",
            items[0].GetProperty("score").GetDouble() == -1.2
            && items[1].GetProperty("score").GetDouble() == -0.5, json);
        Program.Check("response: item.pass keeps its attribution",
            Str(items[0], "pass") == SearchPassNames.Lexical
            && Str(items[1], "pass") == SearchPassNames.PinyinLoose, json);

        var passes = root.GetProperty("passes");
        Program.Check("response: passes carries the six transition diagnostics",
            Int(passes, "dropTokens") == 1 && Int(passes, "pinyinLoose") == 1
            && Int(passes, "reading") == 0 && Int(passes, "crossLingual") == 0
            && Int(passes, "fuzzy") == 0 && Int(passes, "cjkFuzzy") == 0, json);

        Program.Check("response: total=-1 and totalExact=false",
            Int(root, "total") == -1 && Bool(root, "totalExact") == false, json);
        Program.Check("response: partial, clamped and queryTruncated",
            Bool(root, "partial") == false && Bool(root, "clamped") == false
            && Bool(root, "queryTruncated") == true, json);
        Program.Check("response: restart=false, next=null and trace=null",
            Bool(root, "restart") == false
            && root.GetProperty("next").ValueKind == JsonValueKind.Null
            && root.GetProperty("trace").ValueKind == JsonValueKind.Null, json);

        // T2.8：snippet 只写在有片段的条目上，空条目不构造对象。
        var snippets = new Dictionary<string, LyricSnippet>(StringComparer.Ordinal)
        {
            ["0123456789abcdef0123456789abcdef"] = new LyricSnippet
            {
                Field = "lyrics",
                Text = "…今天晴天…",
                Ranges = new[] { new SnippetRange(3, 5) },
                Truncated = false,
            },
        };
        var withSnippet = Root(SearchApiJson.Success(
            result.Items, result.Passes, gen: 12, SearchPolicy.SchemeId, "default@1",
            clamped: false, queryTruncated: false,
            explanations: null, trace: null, snippets: snippets));
        var snippetItems = withSnippet.GetProperty("items");
        var itemSnippet = snippetItems[0].GetProperty("snippet");
        var range = itemSnippet.GetProperty("ranges")[0];
        Program.Check("response: the snippet shape field/text/ranges/truncated",
            Str(itemSnippet, "field") == "lyrics"
            && Str(itemSnippet, "text") == "…今天晴天…"
            && Int(range, "start") == 3 && Int(range, "end") == 5
            && Bool(itemSnippet, "truncated") == false,
            withSnippet.ToString());
        Program.Check("response: entries without a snippet build none",
            !snippetItems[1].TryGetProperty("snippet", out _), withSnippet.ToString());

        // T2.7：highlight 只写在有区间的条目上，元素为 field/start/end/mode。
        var highlights = new Dictionary<string, TrackHighlight>(StringComparer.Ordinal)
        {
            ["0123456789abcdef0123456789abcdef"] = new TrackHighlight
            {
                Ranges = new[]
                {
                    new HighlightRange("title", 0, 2, "literal"),
                    new HighlightRange("artist", 0, 3, "reading"),
                },
                Truncated = true,
            },
        };
        var withHighlight = Root(SearchApiJson.Success(
            result.Items, result.Passes, gen: 12, SearchPolicy.SchemeId, "default@1",
            clamped: false, queryTruncated: false,
            explanations: null, trace: null, snippets: null, highlights: highlights));
        var highlightItems = withHighlight.GetProperty("items");
        var highlight = highlightItems[0].GetProperty("highlight");
        Program.Check("response: the highlight shape field/start/end/mode plus truncated",
            highlight.GetArrayLength() == 2
            && Str(highlight[0], "field") == "title"
            && Int(highlight[0], "start") == 0 && Int(highlight[0], "end") == 2
            && Str(highlight[0], "mode") == "literal"
            && Str(highlight[1], "field") == "artist"
            && Str(highlight[1], "mode") == "reading"
            && Bool(highlightItems[0], "highlightTruncated") == true,
            withHighlight.ToString());
        Program.Check("response: entries without a highlight build none",
            !highlightItems[1].TryGetProperty("highlight", out _)
            && !highlightItems[1].TryGetProperty("highlightTruncated", out _),
            withHighlight.ToString());
    }

    private static void ErrorShape()
    {
        var json = SearchApiJson.Error(SearchApiError.Deprecated("minExact"));
        var root = Root(json);
        var error = root.GetProperty("error");

        Program.Check("error: api==2 with code==1", Int(root, "api") == 2 && Int(error, "code") == 1, json);
        Program.Check("error: message is non-empty", Str(error, "message").Length > 0, json);
        Program.Check("error: code 1 is not retryable", Bool(error, "retryable") == false, json);

        var detail = error.GetProperty("detail");
        Program.Check("error: detail.reason plus detail.field",
            Str(detail, "reason") == "deprecated_field" && Str(detail, "field") == "minExact", json);

        // D.4 错误码 → retryable 映射（2/4/6/8 为 true）。
        var expected = new (int Code, bool Retryable)[]
        {
            (SearchApiCodes.InvalidRequest, false),
            (SearchApiCodes.NotReady, true),
            (SearchApiCodes.VersionMismatch, false),
            (SearchApiCodes.Busy, true),
            (SearchApiCodes.Io, false),
            (SearchApiCodes.OutOfMemory, true),
            (SearchApiCodes.Canceled, false),
            (SearchApiCodes.Internal, true),
        };
        var mappingOk = true;
        var detailText = new StringBuilder();
        foreach (var (code, retryable) in expected)
        {
            var candidate = new SearchApiError { Code = code, Message = "x", Reason = "r" };
            var body = Root(SearchApiJson.Error(candidate)).GetProperty("error");
            var ok = Int(body, "code") == code && Bool(body, "retryable") == retryable;
            mappingOk &= ok;
            if (!ok) detailText.Append(code).Append(' ');
        }
        Program.Check("error: the error code to retryable mapping (1/2/3/4/5/6/7/8)", mappingOk, detailText.ToString());

        // 错误 JSON 里 detail 不夹带路径 / 用户输入原文。
        Program.Check("error: detail contains no path",
            !json.Contains(Path.GetTempPath(), StringComparison.Ordinal), json);
    }

    /* ------------------------------------------------------------------ */
    /* 句柄生命周期 + 真实小库                                             */
    /* ------------------------------------------------------------------ */

    private static unsafe void HandleLifecycle()
    {
        const string idA = "0123456789abcdef0123456789abcdef";
        const string idB = "fedcba9876543210fedcba9876543210";

        var root = Path.Combine(
            Path.GetTempPath(), "archoera-search-api-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(root);
        try
        {
            var db = Path.Combine(root, "library.db");
            var index = Path.Combine(root, "search.db");

            EndToEnd.CreateLibrary(db, generation: 7);
            using (var conn = EndToEnd.Open(db))
            {
                // 单字查询会被限定在可见文本列（SearchQuery.RequireMetadataForSingleChar），
                // 故两首曲目的**标题**都含「爱」，保证 `query=爱` 有两条命中。
                EndToEnd.InsertTrack(conn, idA, Path.Combine(root, "a.mp3"), "爱你",
                    """[{"name":"周杰伦"}]""", null, "我爱你中国", 1);
                EndToEnd.InsertTrack(conn, idB, Path.Combine(root, "b.mp3"), "爱情",
                    """[{"name":"周杰伦"}]""", null, "为爱飞行", 2);
            }
            EndToEnd.RunEngine(db, index, full: true, lrc: false);

            var eraDir = Path.Combine(root, IndexerEngine.EraStoreDirName);
            var eraName = EraStore.CurrentPointer.Read(eraDir)!;
            var expectedGen = (int)(EraStore.StoreReader.TryReadManifest(Path.Combine(eraDir, eraName))?.Gen ?? 0);

            // ---- 未就绪 / 参数错误 ----
            // EraStore 按目录定位（<dir>/search.era）；缺失用例必须换一个空目录，
            // 否则会命中和 index 同目录的 era 索引。
            var emptyDir = Path.Combine(root, "no-index");
            Directory.CreateDirectory(emptyDir);
            var code = Open(Path.Combine(emptyDir, "search.db"), out var handle);
            Program.Check("handle: a missing index makes Open return 2 with out=NULL", code == 2 && handle == null, code.ToString());

            var badOptions = Open(index, out var badHandle, "{not json");
            Program.Check("handle: invalid options_json returns 1 with out=NULL",
                badOptions == 1 && badHandle == null, badOptions.ToString());

            var unknownOptions = Open(index, out var unknownHandle,
                """{"scheme":"x","cache_capacity":0,"whatever":1}""");
            Program.Check("handle: an unknown options key is ignored and returns 0",
                unknownOptions == 0 && unknownHandle != null, unknownOptions.ToString());
            IndexerFfi.Close(unknownHandle);

            var nullOptions = Open(index, out var nullOptionsHandle, "null");
            Program.Check("handle: options_json=null counts as defaults and returns 0",
                nullOptions == 0 && nullOptionsHandle != null, nullOptions.ToString());
            IndexerFfi.Close(nullOptionsHandle);

            // ---- 健康检查 ----
            var (missingHealthCode, missingHealthJson) = Health(Path.Combine(emptyDir, "search.db"));
            var missingHealth = Root(missingHealthJson);
            Program.Check("health: a missing index -> code 2 with ready=false",
                missingHealthCode == 2 && Int(missingHealth, "api") == 2 && Bool(missingHealth, "ready") == false,
                missingHealthJson);

            var (healthCode, healthJson) = Health(index);
            var health = Root(healthJson);
            Program.Check("health: ready reports api, gen, schemaVersion and analyzerVersion",
                healthCode == 0 && Int(health, "api") == 2 && Bool(health, "ready")
                && Int(health, "gen") == expectedGen && Int(health, "schemaVersion") == EraStore.Manifest.CurrentMetaVersion
                && Int(health, "analyzerVersion") == Analyzer.AnalyzerVersion, healthJson);
            Program.Check("health: no absolute path leaks",
                !healthJson.Contains(root, StringComparison.Ordinal), healthJson);

            // ---- 打开 + 查询 ----
            var openCode = Open(index, out var opened);
            Program.Check("handle: Open returns 0 with a non-null out", openCode == 0 && opened != null, openCode.ToString());

            var (runCode, runJson) = RunSearch(opened, """{"api":2,"query":"爱","scope":"all","limit":10}""");
            var run = Root(runJson);
            var items = run.GetProperty("items");
            Program.Check("query: Run returns 0", runCode == 0, runJson);
            Program.Check("query: 爱 gives 2 hits", items.GetArrayLength() == 2, runJson);
            Program.Check("query: api, gen and scheme come from the handle",
                Int(run, "api") == 2 && Int(run, "gen") == expectedGen
                && Str(run, "scheme") == SearchPolicy.SchemeId
                && Str(run, "schemeRequested") == SearchPolicy.SchemeId, runJson);
            Program.Check("query: the hit trackIds belong to the set regardless of order",
                items.EnumerateArray().All(item => Str(item, "trackId") is idA or idB), runJson);
            Program.Check("query: items carry score and pass",
                items[0].GetProperty("score").ValueKind == JsonValueKind.Number
                && Str(items[0], "pass").Length > 0, runJson);
            Program.Check("query: passes is an S1 transition field",
                run.GetProperty("passes").TryGetProperty("dropTokens", out _)
                && run.GetProperty("passes").TryGetProperty("cjkFuzzy", out _), runJson);

            // ---- filter.trackIds 后过滤 ----
            var (filterCode, filterJson) = RunSearch(opened,
                "{\"api\":2,\"query\":\"爱\",\"filter\":{\"trackIds\":[\"" + idA + "\"]}}");
            var filterItems = Root(filterJson).GetProperty("items");
            Program.Check("query: the filter keeps only trackIds from the hit set",
                filterCode == 0 && filterItems.GetArrayLength() == 1
                && Str(filterItems[0], "trackId") == idA, filterJson);

            var (emptyFilterCode, emptyFilterJson) = RunSearch(opened,
                """{"api":2,"query":"爱","filter":{"trackIds":[]}}""");
            Program.Check("query: an empty filter set -> zero hits with partial clear",
                emptyFilterCode == 0
                && Root(emptyFilterJson).GetProperty("items").GetArrayLength() == 0
                && Bool(Root(emptyFilterJson), "partial") == false, emptyFilterJson);

            // ---- 失败路径：旧字段 / 空句柄 ----
            var (legacyCode, legacyJson) = RunSearch(opened, """{"api":2,"query":"爱","minExact":1}""");
            var legacyDetail = Root(legacyJson).GetProperty("error").GetProperty("detail");
            Program.Check("query: a legacy field -> code 1 with a non-null out_json (error JSON)",
                legacyCode == 1 && legacyJson.Length > 0
                && Str(legacyDetail, "reason") == "deprecated_field"
                && Str(legacyDetail, "field") == "minExact", legacyJson);

            var (nullCode, nullJson) = RunSearch(null, """{"api":2,"query":"爱"}""");
            Program.Check("query: a null handle -> code 1 with error JSON",
                nullCode == 1 && Root(nullJson).GetProperty("error").GetProperty("detail")
                    .GetProperty("reason").GetString() == "invalid_handle", nullJson);

            var (emptyRequestCode, emptyRequestJson) = RunSearch(opened, "");
            Program.Check("query: empty request_json -> code 1",
                emptyRequestCode == 1 && emptyRequestJson.Length > 0, emptyRequestJson);

            var (emptyQueryCode, emptyQueryJson) = RunSearch(opened, """{"api":2,"query":"   "}""");
            Program.Check("query: an empty query returns no results without an error",
                emptyQueryCode == 0
                && Root(emptyQueryJson).GetProperty("items").GetArrayLength() == 0, emptyQueryJson);

            var (deadIndexCode, _) = RunSearch(opened, """{"api":2,"query":"爱","scope":"lyrics"}""");
            Program.Check("query: scope=lyrics runs", deadIndexCode == 0, deadIndexCode.ToString());

            // ---- close：幂等 / 空句柄安全 ----
            IndexerFfi.Close(opened);
            IndexerFfi.Close(opened);
            IndexerFfi.Close(null);
            Program.Check("handle: close is idempotent and a null handle is safe", true);

            var (closedCode, closedJson) = RunSearch(opened, """{"api":2,"query":"爱"}""");
            Program.Check("query: a closed handle -> code 1",
                closedCode == 1 && closedJson.Length > 0
                && Root(closedJson).GetProperty("error").GetProperty("detail")
                    .GetProperty("reason").GetString() == "invalid_handle", closedJson);

            // ---- T3.13：不写 v7 的 search.db，查询 / 健康检查只依赖 EraStore ----
            Program.Check("index: no v7 search.db is written and EraStore CURRENT exists",
                !File.Exists(index) && EraStore.CurrentPointer.Read(eraDir) is not null,
                $"search.db={File.Exists(index)} current={EraStore.CurrentPointer.Read(eraDir) ?? "(null)"}");

            // ---- EraStore Manifest 元数据版本过旧 → Open 3 ----
            var eraPath = Path.Combine(eraDir, eraName);
            SetEraMetaVersion(eraPath, 0);
            var oldMetaCode = Open(index, out var oldMetaHandle);
            Program.Check("handle: a manifest with metaVersion=0 makes Open return 3 with out=NULL",
                oldMetaCode == 3 && oldMetaHandle == null, oldMetaCode.ToString());
            var (oldMetaHealthCode, oldMetaHealthJson) = Health(index);
            Program.Check("health: a manifest with metaVersion=0 -> code 3 with ready=false",
                oldMetaHealthCode == 3 && Bool(Root(oldMetaHealthJson), "ready") == false, oldMetaHealthJson);

            SetEraMetaVersion(eraPath, EraStore.Manifest.CurrentMetaVersion);
            var restoredCode = Open(index, out var restoredHandle);
            Program.Check("handle: after restoring metaVersion Open returns 0", restoredCode == 0 && restoredHandle != null,
                restoredCode.ToString());
            IndexerFfi.Close(restoredHandle);
        }
        finally
        {
            SearchSession.CloseCached();
            EndToEnd.TryDelete(root);
        }
    }

    /* ------------------------------------------------------------------ */
    /* FFI 调用辅助（fixed 传指针；输出统一经 era_search_free 释放）        */
    /* ------------------------------------------------------------------ */

    private static (SearchApiRequest? Request, SearchApiError? Error) Parse(string json)
        => SearchApiRequest.Parse(json);

    private static byte[] Utf8Z(string text) => Encoding.UTF8.GetBytes(text + "\0");

    private static unsafe string Consume(byte* ptr, int length)
    {
        if (ptr == null) return "";
        var text = Encoding.UTF8.GetString(ptr, length);
        IndexerFfi.Free(ptr);
        return text;
    }

    private static unsafe int Open(string indexPath, out void* handle, string? optionsJson = null)
    {
        void* local = null;
        int code;
        fixed (byte* path = Utf8Z(indexPath))
        {
            if (optionsJson is null)
            {
                code = IndexerFfi.Open(path, null, &local);
            }
            else
            {
                fixed (byte* options = Utf8Z(optionsJson))
                {
                    code = IndexerFfi.Open(path, options, &local);
                }
            }
        }
        handle = local;
        return code;
    }

    private static unsafe (int Code, string Json) RunSearch(void* handle, string requestJson)
    {
        fixed (byte* request = Utf8Z(requestJson))
        {
            byte* outJson = null;
            var outLen = 0;
            var code = IndexerFfi.Run(handle, request, &outJson, &outLen);
            return (code, Consume(outJson, outLen));
        }
    }

    private static unsafe (int Code, string Json) Health(string indexPath)
    {
        fixed (byte* path = Utf8Z(indexPath))
        {
            byte* outJson = null;
            var outLen = 0;
            var code = IndexerFfi.Health(path, &outJson, &outLen);
            return (code, Consume(outJson, outLen));
        }
    }

    private static JsonElement Root(string json) => JsonDocument.Parse(json).RootElement;

    /// <summary>改写当前 EraStore Manifest 的 metaVersion 并提交新世代（模拟旧格式文件）。</summary>
    private static void SetEraMetaVersion(string eraPath, int metaVersion)
    {
        using var file = EraStore.IndexFile.Open(eraPath);
        var manifest = file.Current ?? throw new InvalidOperationException("the EraStore fixture has no valid commit");
        manifest.MetaVersion = metaVersion;
        manifest.Gen = file.Gen + 1;
        EraStore.IndexBuilder.FillFileBytes(manifest, file.Length);
        file.Commit(manifest);
    }

    private static long Int(JsonElement parent, string name)
        => parent.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.Number
            ? value.GetInt64()
            : long.MinValue;

    private static bool Bool(JsonElement parent, string name)
        => parent.TryGetProperty(name, out var value)
           && value.ValueKind is JsonValueKind.True or JsonValueKind.False
           && value.GetBoolean();

    private static string Str(JsonElement parent, string name)
        => parent.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            ? value.GetString() ?? ""
            : "";
}
