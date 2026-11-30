// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Diagnostics;
using System.Text;
using System.Text.Json;
using Archoera.Lyrics;
using Archoera.Text;
using Microsoft.Data.Sqlite;

namespace Archoera.Indexer;

/// <summary>
/// 增量调度 + 分层分析 + 写 EraStore（设计文档 §3 / §4 / §6）。
///
/// 数据源：只读 <c>library.db</c> 的 <c>tracks</c> 表（scanner 写的源真值）；
/// 输出：<c>&lt;index 目录&gt;/search.era/</c>。**不修改 scanner / library.db**。
///
/// **两阶段**（设计文档 §2.2「增量 ≈ K 成正比」）：
/// <list type="number">
///   <item><b>脏集探测</b>：只读轻量列 <c>id/path/file_mtime</c> + 元数据三列
///         <c>title/artists/album</c>（只为算内容哈希，不读歌词大列），
///         结合既有 DocStore 状态与 <c>.lrc</c> <c>(mtime,size)</c> 判定脏 <c>track_id</c>；
///         全量模式所有 id 皆脏。</item>
///   <item><b>取内容 + 分析</b>：仅按脏 id 分块取完整列（<c>WHERE id IN (…)</c>，块大小
///         <see cref="ContentChunkSize"/>）并写入 EraStore；无脏曲零内容读取。</item>
/// </list>
/// 删除判定仍只用阶段一的 id 集合（<c>state</c> 中不在 <c>tracks</c> 的 <c>track_id</c>）。
/// 脏集规则（确定性，无 sleep / 轮询）：
/// <list type="bullet">
///   <item>新增/变更 = <c>track_id</c> 不在索引，或 <c>file_mtime ≠ indexed_mtime</c>；</item>
///   <item>元数据内容哈希（S6）与已索引不符：直接改 <c>title/artists/album</c> 而不碰音频文件也能发现；</item>
///   <item><c>.lrc</c> 侧车 <c>(mtime,size)</c> 与已索引不符（含子开关关→开 / 开→关的清理）；</item>
///   <item>Manifest 元数据版本 / analyzer 锚 / 拼音开关不一致 → 强制全量。</item>
/// </list>
/// 同步执行（run-to-completion），由调用方在后台线程调度；通过
/// <see cref="Action{T}"/> 上报进度、<see cref="CancellationToken"/> 取消。
/// </summary>
public sealed partial class IndexerEngine
{
    private const int ProgressEvery = 50;

    /// <summary>EraStore 索引目录名（与 search.db 同目录；内含 CURRENT + search-&lt;gen&gt;.eraindex）。</summary>
    internal const string EraStoreDirName = "search.era";

    /// <summary>阶段二按脏 id 取内容的单次分块大小（减少 SQL 往返；参数化、id 为 TEXT）。</summary>
    private const int ContentChunkSize = 500;

    /// <summary>全量 EraStore 构建的取内容分块（比增量更小：歌词常驻 + 分析结果同时占内存）。</summary>
    private const int EraBuildChunkSize = 200;

    /// <summary>
    /// 全量构建后自动压缩（<see cref="EraStore.BuildCompactor"/>）的时间预算占本次构建耗时的比例。
    ///
    /// <para>取值是「查询延迟 vs 全量构建耗时」的显式取舍，两组实测（30k / 286 段，
    /// 构建本体 ≈27 s，本机 SSD）：</para>
    /// <list type="bullet">
    /// <item>0.10（§8.0「构建不快于现状 10%」）：≈2.7 s → 180 段，查询 p50 ≈19 ms（不达门禁）。</item>
    /// <item>0.30（默认）：≈6.8 s → 2 段，查询 p50 ≈7.7 ms（达门禁），构建 +25%。</item>
    /// </list>
    ///
    /// <para>选 0.30 的理由：全量构建是**一次性、后台、启动预热**路径（重建 / 首次建库），
    /// 而查询延迟在每次搜索都可见；§8.0 的 10% 条款针对「去重不得让构建变慢」，不是
    /// 禁止一次有界的收尾整理。若某平台必须严守 10%，把本常量改回 0.10 即可，代价是
    /// 稳态段数停在 ≈180，需等后续增量构建的自动合并继续收敛。</para>
    /// </summary>
    private const double FullBuildCompactBudgetFraction = 0.30;

    /// <summary>自动压缩预算下限 / 上限（秒）；极小构建至少给 1 s，大构建最多 15 s。</summary>
    private const double FullBuildCompactMinBudgetSeconds = 1.0;
    private const double FullBuildCompactMaxBudgetSeconds = 15.0;

    /// <summary>自动压缩最多轮数（每轮一次独立提交，轮间不持有写句柄）。</summary>
    private const int FullBuildCompactMaxRounds = 2;

    /// <summary>
    /// 全量构建后自动去碎片的触发线（仅当自动压缩**未走新世代路径**、退化为同文件追加时
    /// 兜底）：garbage &gt; <c>0.20 × liveBytes</c>（且不少于
    /// <see cref="EraStore.Defragmenter.MinAutoGarbageBytes"/>）。S1 起正常压缩直接产出
    /// 只含活段体的新世代，不再进入本分支。
    /// </summary>
    private const double FullBuildDefragOverheadRatio = 0.20;

    private readonly Action<IndexerProgress>? _progress;

    /// <summary>
    /// 阶段二「取内容」SQL 的执行次数（分块查询计数）。
    /// 测试用：增量无脏曲时应为 0，证明未读取歌词 / 元数据大列。
    /// </summary>
    internal int ContentQueries { get; private set; }

    public IndexerEngine(Action<IndexerProgress>? progress = null)
    {
        _progress = progress;
    }
}
