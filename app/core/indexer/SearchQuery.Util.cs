// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Text;
using Archoera.Text;

namespace Archoera.Indexer;

internal static partial class SearchQuery
{
    /* ------------------------------------------------------------------ */
    /* 工具                                                                */
    /* ------------------------------------------------------------------ */

    /// <summary>查询是否含不属于索引脚本的字母或数字（拉丁词 / 数字；中文容错趟的门控）。</summary>
    private static bool HasNonIndexedLetterOrDigit(string text)
    {
        if (string.IsNullOrEmpty(text)) return false;
        foreach (var rune in text.EnumerateRunes())
        {
            if (Rune.IsLetterOrDigit(rune)
                && (rune.Value > char.MaxValue || !IsIndexedScript((char)rune.Value)))
            {
                return true;
            }
        }
        return false;
    }

    /// <summary>需要子串索引的脚本：汉字 + 假名 + 谚文（与 Dart <c>isIndexedScript</c> 一致）。</summary>
    private static bool IsIndexedScript(char c)
        => ScriptRanges.IsCjk(c) || ScriptRanges.IsSubstringScript(c);

    private static bool HasIndexedScript(string token)
        => token.EnumerateRunes().Any(r => r.Value <= char.MaxValue && IsIndexedScript((char)r.Value));

    /// <summary>取查询中的 CJK / 假名 / 谚文子序列（去其它字符，保序）。</summary>
    private static string CjkSubsequence(string query)
    {
        var buffer = new StringBuilder(query.Length);
        foreach (var ch in query)
        {
            if (IsIndexedScript(ch)) buffer.Append(ch);
        }
        return buffer.ToString();
    }
}
