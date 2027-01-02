// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

using System.Diagnostics;

namespace Archoera.Indexer;

internal sealed partial class SearchSession
{
    private SearchResult ExecuteUncached(SearchRequest request)
    {
        var result = new SearchResult();
        var tokens = Analyzer.AnalyzeQuery(request.Query);
        var resolved = SchemeRegistry.Resolve(request.Scheme, _capabilities);
        // 测试接缝：策略覆盖只换 policy，方案 id / 能力协商结果保持不变。
        var scheme = DebugPolicyOverride is { } overridePolicy
            ? resolved.Scheme with { Policy = overridePolicy }
            : resolved.Scheme;
        result.SchemeId = resolved.Scheme.Id;
        // explain / 健康页的 `missing`：方案协商缺的能力 + 数据包降级的能力（§5.5.6）。
        var missing = resolved.Missing;
        var degraded = DataPack.Current.DegradedCapabilities;
        if (degraded.Count > 0)
        {
            missing = missing.Concat(degraded)
                .Distinct(StringComparer.Ordinal)
                .OrderBy(name => name, StringComparer.Ordinal)
                .ToArray();
        }
        result.MissingCaps = missing;
        var plan = SearchPlanCompiler.Compile(request, tokens, _meta, scheme);
        // N15 / RP §3.5.7：计划期收缩只在超长查询上触发，记一条 debug 便于回放核对。
        if (tokens.VisibleCharCount >= plan.Policy.MaxPlanQueryCodePoints)
        {
            Log.LogDebug("indexer",
                $"query too long ({tokens.VisibleCharCount} code points >= {plan.Policy.MaxPlanQueryCodePoints}): only the literal main pass runs");
        }

        // S2 / T2.1：不再「按趟次先到者保留」，而是把每步命中摊成带证据的候选，
        // 同 track 合并取最高 kind，最后一次桶序排序取 top-k（唯一排序入口）。
        var candidates = new Dictionary<string, Candidate>(StringComparer.Ordinal);

        // 候选召回上限（每步）：
        // - 分页 / 计数请求必须让**每一页看到同一候选集**，否则跨页排序会漂移；
        // - total=exact 要数全量 → 不截断；total=capped 只需数到 10001 → 每步取到该上限；
        // - 普通查询保持旧成本特征（limit + offset）。
        var take = request.Cursor is not null || request.TotalMode == SearchTotalMode.Exact
            ? -1
            : request.TotalMode == SearchTotalMode.Capped
                ? SearchPaging.CappedTotal + 1
                : request.Limit <= 0 ? -1 : (int)Math.Min(int.MaxValue,
                    (long)request.Limit + Math.Max(0, request.Offset));

        // explain 只在请求开启时收集：表达式按 pass 留档，供结果侧逐列归因（T2.3 / T2.7）。
        var explain = request.Explain;
        var probesByPass = explain
            ? new Dictionary<string, List<StepProbe>>(StringComparer.Ordinal)
            : null;
        var stepTraces = explain ? new List<StepTrace>() : null;
        var skippedTraces = explain ? new List<TraceSkip>() : null;
        var confidenceTraces = explain ? new List<ConfidenceFilterTrace>() : null;

        void Trace(Step traced, int returned, string state, string? reason, double ms)
        {
            if (stepTraces is null) return;
            stepTraces.Add(new StepTrace
            {
                I = stepTraces.Count,
                Step = traced.Id,
                Kind = SearchExplainBuilder.KindName(traced.Kind),
                FieldId = SearchExplainBuilder.FamilyId(traced.Family),
                Op = SearchExplainBuilder.OpName(traced.Op),
                Returned = returned,
                State = state,
                Reason = reason,
                Ms = ms,
            });
            if (reason is not null)
                skippedTraces!.Add(new TraceSkip { I = stepTraces.Count - 1, Reason = reason });
        }

        // 步骤门（RequiresMainMiss / RequiresFuzzy）保留：S2 只换排序与合并规则，
        // 不改召回范围（StepDominated 剪枝随方案注册表在 T2.4 再启用）。
        var steps = plan.Steps;
        var dropsOrdered = false;
        byte[]? exactQuery = null;
        var exactQueryComputed = false;
        // Q4：主趟的「强证据」候选数。只有弱证据（Partial）时按策略继续跑兜底趟，
        // 强证据出现即恢复旧的 MinExact 短路。合并可能把强 kind 降级成 Partial
        // （Partial 的 kind 序在拼音之前），所以合并后要双向更新计数。
        var strongCandidates = 0;
        for (var index = 0; index < steps.Count; index++)
        {
            var step = steps[index];
            if (step.Gate.RequiresMainMiss && candidates.Count >= request.MinExact
                && (!plan.Policy.RequireStrongKindForShortCircuit || strongCandidates > 0))
            {
                Trace(step, 0, "skipped", "min_exact", 0);
                continue;
            }
            if (step.Gate.RequiresFuzzy && !request.Fuzzy)
            {
                Trace(step, 0, "skipped", "fuzzy_off", 0);
                continue;
            }

            // 丢词候选按 title / artist 命中分布重排：只在门真正打开、且遇到第一个
            // drop step 时探测一次（保持旧实现的查询成本特征）。
            if (step.DropIndex >= 0 && !dropsOrdered)
            {
                dropsOrdered = true;
                var (titleCounts, artistCounts) =
                    ProbeFieldAffinity(request.Query, plan.DropCandidates.Count);
                steps = SearchPlanCompiler.OrderDropSteps(plan, titleCounts, artistCounts);
                step = steps[index];
            }

            var expression = SearchPlanCompiler.ResolveDeferredExpression(
                step, tokens, request.Metadata, request.Lyrics, _meta.InitialsLyrics,
                LoadEraVocabulary, plan.IncludePrefix, plan.Policy.MinPinyinPrefixTokenLength);

            if (expression is null)
            {
                // 旧 pass 计数：字面 / 丢词 / 拼音 / 读音 / 跨语言只在表达式非空时计；
                // 模糊趟只要执行就计（表达式由词表延迟生成）；中文容错按 step 声明计。
                if (step.NeedsFuzzyVocabulary || step.CountPassOnNullExpression)
                    CountPass(result.Passes, step.Pass);
                Trace(step, 0, "skipped", "empty_expression", 0);
                continue;
            }

            // Q8：计划 / 执行的 df 预算（默认关闭）。估算为墓碑无关近似，只用于跳过
            // 「必然宽命中」的步骤；阈值 = factor × cap × capMultiplier（默认 4×cap）。
            if (plan.Policy.DfBudgetFactor > 0
                && _era is not null
                && _era.EstimateDf(expression) > plan.Policy.DfBudgetFactor
                    * step.Cap * plan.Policy.DfBudgetCapMultiplier)
            {
                Trace(step, 0, "skipped", "df_budget", 0);
                continue;
            }

            CountPass(result.Passes, step.Pass);

            if (probesByPass is not null)
            {
                if (!probesByPass.TryGetValue(step.Pass, out var list))
                    probesByPass[step.Pass] = list = new List<StepProbe>(1);
                list.Add(new StepProbe(step.Terms.ToArray(), expression));
            }

            var watch = explain ? Stopwatch.StartNew() : null;
            var evidence = SearchRanker.FromStep(step, plan.Terms.Count);
            var confidencePolicy = ConfidencePolicyFor(step, request);

            // 字面精确度复核（T3.11）：表达式可能命中 title / artist / album 字面列、
            // 且搜索文本就是查询原文的步骤（Meta / scope=all 的 Mixed）才复核；
            // 歌词整行相等复核（Q1）：字面主趟且 scope 覆盖歌词列（Lyrics / Mixed）时
            // 读 DocStore v5 的 lyrics_digest，补上歌词族 exactness=none 的缺口。
            // 查询归一形每请求只算一次（惰性）。宽命中步由 ExecuteMatch 按 cap 跳过。
            var checkExactness = MayMatchMetadataLiteral(step, request);
            var checkLyricDigest = MayMatchLyricLiteral(step, request);
            if ((checkExactness || checkLyricDigest) && !exactQueryComputed)
            {
                exactQueryComputed = true;
                exactQuery = SearchExactness.NormalizeQuery(request.Query);
            }

            var matched = ExecuteMatch(
                expression, take, step, evidence, step.ReadingSequences,
                checkExactness ? exactQuery : null, checkLyricDigest ? exactQuery : null,
                confidencePolicy);
            foreach (var candidate in matched)
            {
                if (candidates.TryGetValue(candidate.TrackId, out var existing))
                {
                    var wasStrong = SearchRanker.IsStrongKind(existing.Evidence.Kind);
                    SearchRanker.Merge(existing, candidate);
                    var nowStrong = SearchRanker.IsStrongKind(existing.Evidence.Kind);
                    if (!wasStrong && nowStrong) strongCandidates++;
                    else if (wasStrong && !nowStrong) strongCandidates--;
                }
                else
                {
                    candidates.Add(candidate.TrackId, candidate);
                    if (SearchRanker.IsStrongKind(candidate.Evidence.Kind))
                        strongCandidates++;
                }
            }
            watch?.Stop();
            Trace(step, matched.Count, "ran", null, watch?.Elapsed.TotalMilliseconds ?? 0);
            if (confidenceTraces is not null && confidencePolicy != EraStore.LyricsConfidencePolicy.None)
            {
                confidenceTraces.Add(new ConfidenceFilterTrace
                {
                    I = stepTraces!.Count - 1,
                    Policy = confidencePolicy == EraStore.LyricsConfidencePolicy.HighOnly
                        ? "crossLingual"
                        : "all",
                    Layers = confidencePolicy == EraStore.LyricsConfidencePolicy.HighOnly
                        ? new[] { "low", "medium" }
                        : new[] { "low" },
                });
            }
        }

        var ordered = new List<Candidate>(candidates.Values);
        SearchRanker.Sort(ordered);

        // total（T2.10）：none → -1；capped → 最多 10001；exact → 合并去重后的全量。
        switch (request.TotalMode)
        {
            case SearchTotalMode.Capped:
                result.Total = Math.Min(ordered.Count, SearchPaging.CappedTotal);
                result.TotalExact = false;
                break;
            case SearchTotalMode.Exact:
                result.Total = ordered.Count;
                result.TotalExact = true;
                break;
            default:
                result.Total = -1;
                result.TotalExact = false;
                break;
        }

        var offset = Math.Max(0, request.Offset);
        var limit = request.Limit <= 0 ? int.MaxValue : request.Limit;
        var start = offset;
        var schemeHash = SearchPaging.SchemeHash(resolved.Scheme.Id);
        if (request.Cursor is { } cursor)
        {
            // 世代 / 方案失配 → 游标失效：清空本页，让 UI 从第一页重查（D.5）。
            if (cursor.Gen != _meta.AppliedGeneration || cursor.SchemeHash != schemeHash)
            {
                result.Restart = true;
                start = ordered.Count;
            }
            else
            {
                var position = ordered.FindIndex(candidate => candidate.DocId == cursor.DocId);
                if (position < 0)
                {
                    // 同一世代下位置消失（候选集被重建 / 过滤变化）：按失效处理，不回半页。
                    result.Restart = true;
                    start = ordered.Count;
                }
                else
                {
                    start = position + 1;
                }
            }
        }

        for (var i = start; i < ordered.Count && result.Items.Count < limit; i++)
            result.Items.Add(new SearchHit(ordered[i].TrackId, ordered[i].Bm25, ordered[i].Pass));

        // next 指向本页最后一条在全序里的位置；没有更多时为 null。
        if (!result.Restart && result.Items.Count > 0
            && SearchPaging.HasMore(start, result.Items.Count, ordered.Count))
        {
            var lastIndex = start + result.Items.Count - 1;
            result.Next = SearchPaging.Encode(ordered[lastIndex], _meta.AppliedGeneration, schemeHash);
        }

        if (explain)
        {
            var explanations = new Dictionary<string, SearchExplanation>(StringComparer.Ordinal);
            if (_era is not null)
            {
                var probe = new EraExplainProbe(_era);
                var explained = Math.Min(result.Items.Count, SearchExplainBuilder.MaxExplained);
                for (var i = 0; i < explained; i++)
                {
                    var candidate = ordered[start + i];
                    explanations[candidate.TrackId] = SearchExplainBuilder.Build(
                        candidate, plan.Terms.Count, probesByPass!, probe);
                }
            }
            result.Explanations = explanations;
            result.Trace = new SearchTrace
            {
                Steps = stepTraces!,
                Skipped = skippedTraces!,
                Confidence = confidenceTraces!,
            };
        }

        // 歌词片段只在缓存未命中时截取，随结果一起缓存（缓存键已含 snippet 开关）。
        if (request.Snippet && _libraryDbPath is not null)
            result.Snippets = SearchSnippet.Build(_libraryDbPath, result.Items, request.Query);

        // 高亮同样只在缓存未命中时计算；缓存键已含 highlight / snippet 开关。
        if (request.Highlight && _libraryDbPath is not null)
            result.Highlights = SearchHighlight.Build(
                _libraryDbPath, result.Items, request.Query, request.Snippet);
        return result;
    }

    /// <summary>把趟次名映射到 <see cref="PassCounts"/> 字段（未列出的趟不计）。</summary>
    private static void CountPass(PassCounts passes, string pass)
    {
        switch (pass)
        {
            case SearchPassNames.DropTokens: passes.DropTokens = 1; break;
            case SearchPassNames.PinyinLoose: passes.PinyinLoose = 1; break;
            case SearchPassNames.Reading: passes.Reading = 1; break;
            case SearchPassNames.CrossLingual: passes.CrossLingual = 1; break;
            case SearchPassNames.Fuzzy: passes.Fuzzy = 1; break;
            case SearchPassNames.Typo2: passes.Fuzzy = 1; break;
            case SearchPassNames.CjkFuzzy: passes.CjkFuzzy = 1; break;
        }
    }
}
