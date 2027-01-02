// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Text.Json;

namespace Archoera.Indexer;

/// <summary>
/// 查询请求 v2 的**纯解析**（D.2）：只做 JSON → 强类型，不碰存储、不查库。
///
/// <para>解析结果的 <see cref="Request"/> 是既有 <see cref="SearchRequest"/>（**不改其语义**）：
/// S1 默认开启兜底趟（<c>Fuzzy=true</c> / <c>MinExact=1</c> / 默认 candidateCap），
/// 等价于旧的 <c>default@1</c>。v2 新增的 <c>api</c> / <c>limit</c> 截断 / <c>filter</c> 等
/// 只存在于本类的附加字段里，由 FFI 层用于响应与后过滤。</para>
///
/// <para><b>不做 api:1 兼容</b>（§2.2）：<c>api</c> 必须为 2；<c>minExact</c> /
/// <c>candidateCap</c> / <c>fuzzy</c> / <c>ranking</c> / <c>engine</c> 出现即码 1，
/// 目的就是让「忘了删旧字段」的调用方立刻暴露，而不是静默按新语义跑。</para>
/// </summary>
internal sealed partial class SearchApiRequest
{
    /// <summary>当前 C ABI / 载荷版本。</summary>
    public const int ApiVersion = 2;

    /// <summary><c>query</c> 的码点上限（超出截断并置 <c>queryTruncated</c>）。</summary>
    public const int MaxQueryCodePoints = 200;

    /// <summary><c>limit</c> 缺省 / <c>&lt;1</c> 时的条数。</summary>
    public const int DefaultLimit = 20;

    /// <summary><c>limit</c> 上限（超出压到该值并置 <c>clamped</c>）。</summary>
    public const int MaxLimit = 10000;

    /// <summary><c>filter.trackIds</c> 的元素上限。</summary>
    public const int MaxFilterTrackIds = 50000;

    /// <summary>出现即拒绝的旧字段（D.2「拒绝的旧字段」）。</summary>
    private static readonly string[] DeprecatedFields =
    {
        "minExact", "candidateCap", "fuzzy", "ranking", "engine",
    };

    /// <summary>交给 <see cref="SearchSession"/> 的既有强类型请求（默认值见类注释）。</summary>
    public SearchRequest Request { get; init; } = new();

    /// <summary>请求里的 <c>api</c> 值：解析成功即恒为 2（随对象保存，供响应头复用）。</summary>
    public int Api => ApiVersion;

    /// <summary>实际生效的方案 id（S1 恒为 <see cref="SearchPolicy.SchemeId"/>）。</summary>
    public string Scheme { get; init; } = SearchPolicy.SchemeId;

    /// <summary>请求里的原值（缺省 / 未知值都原样回显，供诊断）。</summary>
    public string SchemeRequested { get; init; } = SearchPolicy.SchemeId;

    /// <summary><c>query</c> 超过 200 码点被截断。</summary>
    public bool QueryTruncated { get; init; }

    /// <summary><c>limit</c> 被压到 <see cref="MaxLimit"/>。</summary>
    public bool Clamped { get; init; }

    /// <summary>
    /// <c>filter.trackIds</c>（已校验：≤50k 且每项 32 hex）。
    ///
    /// <para>S1 只在**结果上做后过滤**（先按库范围召回，再按集合裁剪）；
    /// 不按 <c>2×limit</c> 放宽召回，因此过滤后可能不足 <c>limit</c> 条——
    /// 这是用户显式过滤的结果，不置 <c>partial</c>。放宽召回留到 T3。</para>
    /// </summary>
    public IReadOnlyList<string>? FilterTrackIds { get; init; }

    /// <summary>返回前 50 条命中的 <c>explain</c> 与执行 <c>trace</c>（S2 / T2.3）。</summary>
    public bool Explain { get; init; }

    /// <summary>解析后保留但 S1 不产出对应字段（T2.7）。</summary>
    public bool Highlight { get; init; }

    /// <summary>返回前 10 条命中的歌词片段（T2.8：查询期只读 <c>library.db</c> 截取）。</summary>
    public bool Snippet { get; init; }

    /// <summary>
    /// 解析请求 JSON；成功返回 <c>(request, null)</c>，失败返回 <c>(null, error)</c>（码 1）。
    /// 非法 JSON / 非对象同样是码 1（不是异常）。
    /// </summary>
    public static (SearchApiRequest? Request, SearchApiError? Error) Parse(string json)
    {
        JsonDocument doc;
        try
        {
            doc = JsonDocument.Parse(json);
        }
        catch (JsonException)
        {
            return (null, SearchApiError.Invalid("request_json is not valid JSON", "invalid_json"));
        }

        using (doc)
        {
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
                return (null, SearchApiError.Invalid("request_json must be a JSON object", "invalid_request"));

            // 旧字段先查：它们的出现本身就是「调用方还没跟上 v2」的强信号，
            // 优先于其它字段错误报出来（detail.field 直接指名字段）。
            foreach (var name in DeprecatedFields)
            {
                if (root.TryGetProperty(name, out _)) return (null, SearchApiError.Deprecated(name));
            }

            // api：必须存在且 == 2。
            if (!root.TryGetProperty("api", out var apiElement))
                return (null, SearchApiError.UnsupportedApi(null));
            if (apiElement.ValueKind != JsonValueKind.Number || !apiElement.TryGetInt64(out var apiValue)
                || apiValue != ApiVersion)
            {
                return (null, SearchApiError.UnsupportedApi(
                    apiElement.ValueKind == JsonValueKind.Number && apiElement.TryGetInt64(out var actual)
                        ? actual
                        : null));
            }

            // query：trim 后按**码点**截断到 200。
            var query = "";
            if (root.TryGetProperty("query", out var queryElement))
            {
                if (queryElement.ValueKind != JsonValueKind.String)
                    return (null, SearchApiError.Invalid("query must be a string", "invalid_type", "query"));
                query = (queryElement.GetString() ?? "").Trim();
            }
            query = TruncateCodePoints(query, MaxQueryCodePoints, out var queryTruncated);

            // scope：all | metadata | lyrics。
            var metadata = false;
            var lyrics = false;
            if (root.TryGetProperty("scope", out var scopeElement))
            {
                if (scopeElement.ValueKind != JsonValueKind.String)
                    return (null, SearchApiError.Invalid("scope must be a string", "invalid_type", "scope"));
                var scope = scopeElement.GetString();
                if (string.Equals(scope, "metadata", StringComparison.OrdinalIgnoreCase))
                {
                    metadata = true;
                }
                else if (string.Equals(scope, "lyrics", StringComparison.OrdinalIgnoreCase))
                {
                    lyrics = true;
                }
                else if (!string.Equals(scope, "all", StringComparison.OrdinalIgnoreCase))
                {
                    return (null, SearchApiError.Invalid(
                        "scope must be all / metadata / lyrics", "invalid_scope", "scope"));
                }
            }

            // limit：<1 → 20；>10000 → 10000 + clamped。
            var limit = DefaultLimit;
            var clamped = false;
            if (root.TryGetProperty("limit", out var limitElement))
            {
                if (limitElement.ValueKind != JsonValueKind.Number || !limitElement.TryGetDouble(out var limitValue))
                    return (null, SearchApiError.Invalid("limit must be a number", "invalid_type", "limit"));
                var truncatedLimit = limitValue >= long.MaxValue ? long.MaxValue : (long)Math.Truncate(limitValue);
                if (truncatedLimit < 1)
                {
                    limit = DefaultLimit;
                }
                else if (truncatedLimit > MaxLimit)
                {
                    limit = MaxLimit;
                    clamped = true;
                }
                else
                {
                    limit = (int)truncatedLimit;
                }
            }

            // offset：≥0（S1 保留扩展位，负数按参数错误拒绝）。
            var offset = 0;
            if (root.TryGetProperty("offset", out var offsetElement))
            {
                if (offsetElement.ValueKind != JsonValueKind.Number || !offsetElement.TryGetDouble(out var offsetValue))
                    return (null, SearchApiError.Invalid("offset must be a number", "invalid_type", "offset"));
                if (offsetValue < 0)
                    return (null, SearchApiError.Invalid("offset must not be negative", "invalid_offset", "offset"));
                offset = offsetValue >= int.MaxValue ? int.MaxValue : (int)Math.Truncate(offsetValue);
            }

            // total：none | capped | exact（缺省 / null → none）。
            var totalMode = SearchTotalMode.None;
            if (root.TryGetProperty("total", out var totalElement)
                && totalElement.ValueKind != JsonValueKind.Null)
            {
                if (totalElement.ValueKind != JsonValueKind.String)
                    return (null, SearchApiError.Invalid("total must be a string", "invalid_type", "total"));
                var totalText = totalElement.GetString();
                if (!SearchPaging.TryParseTotalMode(totalText, out totalMode))
                {
                    return (null, SearchApiError.Invalid(
                        "total must be none / capped / exact", "invalid_total", "total"));
                }
            }

            // cursor：不透明 base64url(32B)；非法 / 超长 → 码 1（D.2 / D.5）。
            string? cursorRaw = null;
            SearchCursor? cursor = null;
            if (root.TryGetProperty("cursor", out var cursorElement)
                && cursorElement.ValueKind != JsonValueKind.Null)
            {
                if (cursorElement.ValueKind != JsonValueKind.String)
                    return (null, SearchApiError.Invalid("cursor must be a string or null", "invalid_type", "cursor"));
                cursorRaw = cursorElement.GetString() ?? "";
                if (cursorRaw.Length == 0)
                    return (null, SearchApiError.Invalid("cursor must not be an empty string", "invalid_cursor", "cursor"));
                if (cursorRaw.Length > SearchPaging.MaxCursorChars)
                {
                    return (null, SearchApiError.Invalid(
                        $"cursor exceeds the {SearchPaging.MaxCursorChars} character limit", "invalid_cursor", "cursor"));
                }
                if (!SearchPaging.TryDecode(cursorRaw, out var decoded))
                    return (null, SearchApiError.Invalid("invalid cursor (not a v1 32-byte cursor)", "invalid_cursor", "cursor"));
                cursor = decoded;
            }

            // explain / highlight / snippet：接受但 S1 不产出（T2.7 / T2.8）。
            if (!TryReadBool(root, "explain", out var explain, out var boolError)
                || !TryReadBool(root, "highlight", out var highlight, out boolError)
                || !TryReadBool(root, "snippet", out var snippet, out boolError))
            {
                return (null, boolError);
            }

            // scheme：未知值回退默认执行，但响应里保留 schemeRequested（T2.4）。
            var schemeRequested = SearchPolicy.SchemeId;
            if (root.TryGetProperty("scheme", out var schemeElement))
            {
                if (schemeElement.ValueKind != JsonValueKind.String)
                    return (null, SearchApiError.Invalid("scheme must be a string", "invalid_type", "scheme"));
                schemeRequested = schemeElement.GetString() ?? "";
            }
            var scheme = SchemeRegistry.TryGet(schemeRequested, out var resolvedScheme)
                ? resolvedScheme
                : SchemeRegistry.Default;

            var (filterIds, filterError) = ParseFilter(root);
            if (filterError is not null) return (null, filterError);

            var request = new SearchRequest
            {
                Query = query,
                Metadata = metadata,
                Lyrics = lyrics,
                Scheme = schemeRequested,
                Limit = limit,
                Offset = offset,
                // S2 默认启用兜底趟（default@1）：v2 不再暴露 fuzzy / minExact 开关。
                Fuzzy = true,
                MinExact = 1,
                CandidateCap = SearchRequest.DefaultCandidateCap,
                Explain = explain,
                Snippet = snippet,
                Highlight = highlight,
                Cursor = cursor,
                CursorRaw = cursorRaw,
                TotalMode = totalMode,
            };

            return (new SearchApiRequest
            {
                Request = request,
                Scheme = scheme.Id,
                SchemeRequested = schemeRequested,
                QueryTruncated = queryTruncated,
                Clamped = clamped,
                FilterTrackIds = filterIds,
                Explain = explain,
                Highlight = highlight,
                Snippet = snippet,
            }, null);
        }
    }
}
