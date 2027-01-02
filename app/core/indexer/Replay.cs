// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

namespace Archoera.Indexer;

/// <summary>
/// S0 回放 harness：把「查询集 + 语料」固化成可复现的基线，供 S1 行为等价重构做 before/after 对比
/// （设计文档 §6.7）。
///
/// 四个子命令：
/// <list type="bullet">
///   <item><c>run</c>：读 JSONL 查询集，逐条走生产查询路径 <see cref="SearchSession"/>，
///         输出 §6.7.4 结构的基线 JSON（每条只留前 100 个 trackId）。</item>
///   <item><c>corpus</c>：按 <c>sha256(track_id)</c> 升序从真实库切前 N 首，生成可复现的子集库
///         与 corpus hash（§6.7.3）。</item>
///   <item><c>sample</c>：从桌面端查询日志抽样回放集（§6.7.1 / §6.7.6）：
///         固定 14 条 + 按频次加权、无放回、确定性抽 N 条，输出可直接喂给 <c>run</c> 的 JSONL；
///         日志不足时可用 <c>--library</c> 从曲库派生标题 / 歌手 / 专辑（可选歌词行）补齐。</item>
///   <item><c>compare</c>：比较两份 §6.7.4 基线 JSON（S0/S1 固化基线 vs 新跑结果），
///         逐条给出 id 名次变化 / 空态 / overlap@10；完全一致才退出 0（§6.4 的 S1 门禁）。</item>
/// </list>
///
/// stdout：结果 JSON；stderr：人类日志与错误。exit code：0=成功（<c>compare</c> 还要求完全一致），
/// 1=参数 / 运行错误，或 <c>compare</c> 发现任何 ids / 顺序 / 空态差异。
/// </summary>
internal static partial class Replay
{
    public static int Run(string[] args)
    {
        if (args.Length == 0)
        {
            Console.Error.WriteLine(Usage);
            return 1;
        }

        return args[0].ToLowerInvariant() switch
        {
            "run" => RunQueries(args[1..]),
            "corpus" => BuildCorpus(args[1..]),
            "sample" => RunSample(args[1..]),
            "compare" => CompareRuns(args[1..]),
            "-h" or "--help" => PrintHelp(),
            _ => Fail($"unknown replay subcommand: {args[0]}"),
        };
    }
}
