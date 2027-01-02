// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Text;
using System.Text.Json;

namespace Archoera.Indexer;

internal sealed partial class SearchApiRequest
{
    /* ------------------------------------------------------------------ */
    /* 解析工具                                                            */
    /* ------------------------------------------------------------------ */

    private static (List<string>? Ids, SearchApiError? Error) ParseFilter(JsonElement root)
    {
        if (!root.TryGetProperty("filter", out var filterElement)
            || filterElement.ValueKind == JsonValueKind.Null)
        {
            return (null, null);
        }
        if (filterElement.ValueKind != JsonValueKind.Object)
            return (null, SearchApiError.Invalid("filter must be an object or null", "invalid_filter", "filter"));

        if (!filterElement.TryGetProperty("trackIds", out var idsElement)
            || idsElement.ValueKind == JsonValueKind.Null)
        {
            return (null, null);
        }
        if (idsElement.ValueKind != JsonValueKind.Array)
            return (null, SearchApiError.Invalid(
                "filter.trackIds must be a string array", "invalid_filter", "filter.trackIds"));

        var length = idsElement.GetArrayLength();
        if (length > MaxFilterTrackIds)
        {
            return (null, SearchApiError.Invalid(
                $"filter.trackIds exceeds the limit of {MaxFilterTrackIds} entries", "invalid_filter", "filter.trackIds"));
        }

        var ids = new List<string>(length);
        foreach (var item in idsElement.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.String)
                return (null, SearchApiError.Invalid(
                    "filter.trackIds elements must be strings", "invalid_filter", "filter.trackIds"));
            var id = item.GetString() ?? "";
            if (!IsHex32(id))
            {
                return (null, SearchApiError.Invalid(
                    "filter.trackIds elements must be 32-char hex", "invalid_filter", "filter.trackIds"));
            }
            ids.Add(id);
        }
        return (ids, null);
    }

    /// <summary>读可选 bool；出现但不是 bool → 码 1。</summary>
    private static bool TryReadBool(JsonElement root, string name, out bool value, out SearchApiError? error)
    {
        value = false;
        error = null;
        if (!root.TryGetProperty(name, out var element)) return true;
        if (element.ValueKind is not (JsonValueKind.True or JsonValueKind.False))
        {
            error = SearchApiError.Invalid($"{name} must be a boolean", "invalid_type", name);
            return false;
        }
        value = element.GetBoolean();
        return true;
    }

    /// <summary>严格 32 位十六进制（大小写皆可；track_id 是 scanner 的纯托管 MD5）。</summary>
    internal static bool IsHex32(string value)
    {
        if (value.Length != 32) return false;
        foreach (var c in value)
        {
            var hex = (c >= '0' && c <= '9')
                || (c >= 'a' && c <= 'f')
                || (c >= 'A' && c <= 'F');
            if (!hex) return false;
        }
        return true;
    }

    /// <summary>
    /// 按**码点**（而非 UTF-16 code unit）截断：Dart 的 <c>String.length</c> 是 UTF-16，
    /// 但契约写的是「码点」，emoji / 补充平面字符不能被切半个代理对。
    /// </summary>
    private static string TruncateCodePoints(string text, int max, out bool truncated)
    {
        truncated = false;
        if (text.Length <= max) return text;

        var count = 0;
        var builder = new StringBuilder(Math.Min(text.Length, max * 2));
        foreach (var rune in text.EnumerateRunes())
        {
            if (count == max)
            {
                truncated = true;
                break;
            }
            builder.Append(rune.ToString());
            count++;
        }
        return truncated ? builder.ToString() : text;
    }
}
