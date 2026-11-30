// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

/// <summary>
/// 一条计划步骤的**表达式形状**（T2.5 kind 分类的唯一来源）。
///
/// <para>值与 <see cref="MatchKind"/> 一一对应（不含 Reading / CrossLingual / Typo：
/// 那三档由「哪一趟」决定，不来自字面 / 拼音 / 首字母的表达式形状）。</para>
/// </summary>
internal enum QueryShapeKind
{
    Exact,
    Phrase,
    Prefix,
    Partial,
    PinyinExact,
    PinyinPhrase,
    Initials,
}

/// <summary>
/// 形状判定结果：<see cref="Kind"/> + 短语块词元数（诊断 / 邻近度用）。
///
/// <para><see cref="PhraseTokens"/> 为 0 表示该形状没有「位置连续的多词短语」——
/// 邻近度因此算不出（散落 AND / 前缀 / 拼音 / 首字母），由执行器另算。</para>
/// </summary>
internal readonly record struct QueryShape(
    QueryShapeKind Kind,
    int PhraseTokens = 0,
    int Terms = 0);
