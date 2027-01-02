// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

/// <summary>
/// `era_search_*` 统一返回码（D.4）。所有 <c>era_*</c> 入口共用这一张表，
/// 调用方据此决定「修请求 / 重建 / 降级 LIKE / 重试」。
/// </summary>
internal static class SearchApiCodes
{
    /// <summary>成功。</summary>
    public const int Ok = 0;

    /// <summary>请求 / JSON 无效（旧字段出现也走这里）。</summary>
    public const int InvalidRequest = 1;

    /// <summary>索引不存在或未就绪。</summary>
    public const int NotReady = 2;

    /// <summary>版本 / 能力不符。</summary>
    public const int VersionMismatch = 3;

    /// <summary>忙（写任务进行中 / 文件锁被占）。S1 尚未使用，留给 S3 的写任务。</summary>
    public const int Busy = 4;

    /// <summary>IO / 磁盘满 / 只读。</summary>
    public const int Io = 5;

    /// <summary>out of memory。</summary>
    public const int OutOfMemory = 6;

    /// <summary>canceled（正常路径，不告警）。</summary>
    public const int Canceled = 7;

    /// <summary>内部错误（bug）。</summary>
    public const int Internal = 8;

    /// <summary>D.4 的 <c>retryable</c> 列：2 / 4 / 6 / 8 可重试。</summary>
    public static bool IsRetryable(int code)
        => code is NotReady or Busy or OutOfMemory or Internal;
}

/// <summary>
/// 错误载荷（D.4）。<c>detail</c> 只放**可安全展示 / 记录**的结构化信息：
/// 不放绝对路径、不放用户输入原文（<see cref="Field"/> 只放字段名）。
/// </summary>
internal sealed class SearchApiError
{
    public int Code { get; init; } = SearchApiCodes.InvalidRequest;
    public string Message { get; init; } = "";

    /// <summary>D.4 的 <c>retryable</c>（由 <see cref="Code"/> 推出，不单独传）。</summary>
    public bool Retryable => SearchApiCodes.IsRetryable(Code);

    /// <summary><c>detail.reason</c>：机器可读的细分原因（<c>deprecated_field</c> 等）。</summary>
    public string? Reason { get; init; }

    /// <summary><c>detail.field</c>：出错的请求字段名。</summary>
    public string? Field { get; init; }

    /// <summary><c>detail.expected</c>：期望值（仅标量；表述不了时留空）。</summary>
    public long? Expected { get; init; }

    /// <summary><c>detail.actual</c>：实际值（仅标量；表述不了时留空）。</summary>
    public long? Actual { get; init; }

    public static SearchApiError Invalid(string message, string? reason = null, string? field = null)
        => new() { Code = SearchApiCodes.InvalidRequest, Message = message, Reason = reason, Field = field };

    /// <summary>旧字段（<c>minExact</c> / <c>candidateCap</c> / <c>fuzzy</c> / <c>ranking</c> / <c>engine</c>）出现。</summary>
    public static SearchApiError Deprecated(string field)
        => new()
        {
            Code = SearchApiCodes.InvalidRequest,
            Message = $"request field {field} was removed in ABI v2 (do not send legacy fields, semantics are defined by api:2)",
            Reason = "deprecated_field",
            Field = field,
        };

    public static SearchApiError UnsupportedApi(long? actual)
        => new()
        {
            Code = SearchApiCodes.InvalidRequest,
            Message = "request api must be 2 (no api:1 compatibility)",
            Reason = "unsupported_api",
            Field = "api",
            Expected = SearchApiRequest.ApiVersion,
            Actual = actual,
        };

    public static SearchApiError NotReady(string message)
        => new() { Code = SearchApiCodes.NotReady, Message = message, Reason = "index_not_ready" };

    public static SearchApiError VersionMismatch(string message)
        => new() { Code = SearchApiCodes.VersionMismatch, Message = message, Reason = "version_mismatch" };

    public static SearchApiError Io(string message)
        => new() { Code = SearchApiCodes.Io, Message = message, Reason = "io_error" };

    public static SearchApiError OutOfMemory()
        => new() { Code = SearchApiCodes.OutOfMemory, Message = "out of memory", Reason = "out_of_memory" };

    public static SearchApiError Canceled()
        => new() { Code = SearchApiCodes.Canceled, Message = "canceled", Reason = "canceled" };

    public static SearchApiError Internal(string message)
        => new() { Code = SearchApiCodes.Internal, Message = message, Reason = "internal_error" };
}
