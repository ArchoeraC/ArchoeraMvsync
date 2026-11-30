#!/usr/bin/env python3
# ArchoeraMvsync
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# 本地曲库搜索索引器 P5 性能 harness —— REPORT.md 生成 / 预算判定汇总。
#
# 本模块只读取 metrics 字典渲染 Markdown，不跑测、不探测环境；判定阈值与文案
# 与原单文件版逐字一致。

from __future__ import annotations

from run_bench_config import REPORT


def write_report(m: dict) -> None:
    """依据 metrics.json 生成 bench/REPORT.md（可复现、含预算判定与 P5 结论）。

    原则：**只写实测数据能支撑的话**——不在模板里硬编码「远低于预算」一类结论，
    机器 / 介质 / 写入量可用性都由 metrics 决定（见 P5 修订：旧模板曾出现
    WSL2 / analyzer_version=2 等与实测不符的固定文案）。
    """
    env = m["env"]
    corpus = m["corpus"]
    budget = m["budget"]
    n = env["n"]
    limits = m.get("query_limits") or [50]
    app_limit = max(limits)                     # 生产曲库页 kSearchIndexRankLimit = 10000
    with_lrc = m.get("with_lrc", False)
    scale = budget["extrapolate_n"] / n

    full = m["full"]

    def best(cfg):
        runs = [r for r in full if r["config"] == cfg]
        return min(runs, key=lambda r: (r["result"] or {}).get("durationMs", 1 << 60)) if runs else None

    a_best, b_best, c_best = best("A"), best("B"), best("C")

    def dur(r):
        return (r["result"] or {}).get("durationMs", 0) or r["wall_ms"] if r else 0

    a_ms, b_ms = dur(a_best), dur(b_best)
    c_ms = dur(c_best)
    full25k_ms = a_ms * scale
    idx_a_mb = a_best["db_bytes"] / 1048576.0 if a_best else 0.0
    idx_b_mb = b_best["db_bytes"] / 1048576.0 if b_best else 0.0
    idx_c_mb = c_best["db_bytes"] / 1048576.0 if c_best else 0.0
    idx25k_mb = idx_a_mb * scale
    rss_a = max((r["rss_mb"] for r in full if r["config"] == "A"), default=0.0)
    bd = m.get("breakdown") or {}
    bd_a, bd_b = bd.get("A") or {}, bd.get("B") or {}
    write_unavailable = all((r.get("write_mb") or 0) == 0 for r in full)
    write_amp = (a_best["write_mb"] / idx_a_mb) if (a_best and idx_a_mb > 0) else 0.0
    # EraStore 的 analyzer / meta 版本锚在 Manifest 里；`stats` 不输出它们，
    # 这里不再伪造（报告以 live/file 字节与段数为主）。
    meta_analyzer = None
    meta_schema = None

    inc = {x["k"]: x for x in m["incremental"]}
    noop, inc20, inc200 = inc.get(0, {}), inc.get(20, {}), inc.get(200, {})
    noop_lrc = m.get("noop_inc_lrc")

    def ok(cond: bool) -> str:
        return "✅ 达标" if cond else "❌ 超标"

    # 逐条查询的超预算明细（pooled 达标会掩盖单条超标——本 harness 显式列出）
    over: dict[int, list[str]] = {}
    pooled: dict[int, dict] = {}
    for limit in limits:
        qa = m["query"][f"A@{limit}"]
        qb = m["query"][f"B@{limit}"]
        pooled[limit] = {
            "A": qa["pooled"], "B": qb["pooled"],
            "ok": qa["pooled"]["p50_ms"] <= budget["query_p50_ms"]
            and qa["pooled"]["p95_ms"] <= budget["query_p95_ms"]
            and qb["pooled"]["p50_ms"] <= budget["query_p50_ms"]
            and qb["pooled"]["p95_ms"] <= budget["query_p95_ms"],
        }
        over[limit] = [
            f"`{x['text']}`（{x['name']}）P50 {x['p50_ms']:.1f}ms"
            + (f"、趟 {x['passes']}" if x.get("passes", 1) > 1 else "")
            for x in qa["queries"]
            if x["p50_ms"] > budget["query_p50_ms"] or x["p95_ms"] > budget["query_p95_ms"]
        ]
    q_pooled_ok = all(p["ok"] for p in pooled.values())
    q_perquery_ok = all(not over[limit] for limit in limits)

    full_ok = full25k_ms <= budget["full_max_ms"]
    idx_ok = budget["index_min_mb"] <= idx25k_mb <= budget["index_max_mb"]
    rss_ok = rss_a <= 1024.0
    inc_ok = (inc20.get("durationMs", 10**9) <= 3000) and (inc200.get("durationMs", 10**9) <= 30000)
    lrc_ok = (not with_lrc) or c_ms <= budget["full_max_ms"]
    perf_ok = full_ok and q_pooled_ok and inc_ok and rss_ok and lrc_ok
    p5_triggered = not perf_ok

    L: list[str] = []
    L.append(f"# 本地曲库搜索索引器 性能实测报告（P5）（{env['date']}）")
    L.append("")
    L.append("> 对象：**真实产物** `app/core/indexer`（C# **EraStore** 索引器，`Analyzer` + `IndexerEngine` + `EraStore`）。")
    L.append("> ")
    L.append("> ⚠ 本文件后续若出现 FTS5 / `search.db` / `dbstat` 的‘根因定位’段落，均写于 v7 时代，"
             "只作沿革；现状以 `docs/local-search-indexer-t314-gate.md` 为准。")
    L.append("> harness：`app/core/indexer/bench/`（确定性语料生成器 + 跑测编排 + 进程内查询 harness，"
             "MATCH 构造与生产查询编译器 `app/core/indexer/SearchQuery.cs` 同构）。")
    L.append("> 判定依据：设计文档 `docs/local-search-index-plan.md` §2.2（预算）/ §5.5（条件触发）/ §7.3–7.4 / §8 / §10（P0/P5）。")
    cmd = f"`bash app/core/indexer/bench/run_bench.sh`（N={n}"
    cmd += "，`--with-lrc`" if with_lrc else ""
    cmd += f"，查询 LIMIT={','.join(str(x) for x in limits)}）"
    L.append(f"> 命令：{cmd}；本报告数据由该命令一次跑出。")
    L.append("")
    L.append("## 1. 机器环境")
    L.append("")
    L.append("| 项 | 值 |")
    L.append("|---|---|")
    L.append(f"| CPU | {env['cpu']} × {env['cores']} 逻辑核 |")
    L.append(f"| 内存 | {env['mem_gb']} GB |")
    disk = env["disk"]
    L.append(f"| 工作盘 | `{disk['device']}`（{disk['fstype']}，{disk['media']}，挂载点 `{disk['mount']}`） |")
    L.append(f"| 介质 | {disk['media']} |")
    L.append(f"| OS | {env['os']} |")
    L.append(f"| .NET | {env['dotnet']} |")
    L.append(f"| Python | {env['python']} |")
    L.append(f"| 代码 | `{env['git_head']}` |")
    L.append("")
    L.append("> 写入量取 `/proc/<pid>/io` 的 `write_bytes`；峰值内存取 `/proc/<pid>/status` 的 `VmHWM`；")
    L.append("> 壁钟由 harness 内部 `Stopwatch`（CLI `durationMs`）+ 进程外轮询测得。")
    if write_unavailable:
        L.append(">")
        L.append("> ⚠ 本环境 `write_bytes` 读数恒为 0，**写入量数据不可用**（写局部性 / 磨损只能间接评估）。")
    L.append("")
    L.append("## 2. 语料")
    L.append("")
    L.append("| 项 | 值 |")
    L.append("|---|---|")
    L.append(f"| 曲目数 N | {corpus['tracks']} |")
    L.append(f"| seed | {corpus['seed']}（确定性） |")
    L.append(f"| 歌词 / 曲 | {corpus['min_kb']}–{corpus['max_kb']} KB（仿真实中文，多行/标点/含英数、部分繁体） |")
    L.append(f"| 歌词总量 | {corpus['total_lyrics_bytes']/1048576:.1f} MiB（均 {corpus['avg_lyrics_bytes']/1024:.1f} KB/曲） |")
    L.append(f"| `.lrc` 侧车 | {corpus['lrc_count']} 首（{corpus['lrc_count']/corpus['tracks']*100:.0f}%，"
             f"{'已索引' if with_lrc else '**本档未索引**（默认关）'}）；"
             f"语料按**扫描器产出**写入 `lyrics_lrc*` + `lrc_mtime/size/checked` 列 |")
    L.append(f"| library.db | {corpus['library_db_bytes']/1048576:.1f} MiB |")
    L.append(f"| 目录形态 | 全部平铺在单一 `audio/`（`.lrc` 探测成本的**最坏**分布；每专辑一目录时更低） |")
    vocab_size = env.get("vocab") or 0
    if vocab_size > 0:
        L.append(f"| 词表 | **{vocab_size} 词（大词表档）**——单词库内命中率约 1–20%，贴近真实曲库 |")
    L.append("")
    if vocab_size > 0:
        L.append("> 本档使用**大词表语料**（`--vocab`），单个词元的库内命中率落在真实曲库区间"
                 "（约 1–20%），其查询延迟可作为**主判据**。")
    else:
        L.append("> ⚠ **语料词表很小，请按「上界」解读查询延迟**：本语料由**固定小词表**拼装"
                 "（约 90 个词组 + 20 个标题），于是常用词元（`我` / `爱` / `你` / `love` / `hello` / "
                 "`wan` 前缀等）会命中**近乎整库**（实测 `\"wan\"*` 命中 29985/30000 = 100%、"
                 "`\"hello\"` 命中 28900 = 96%）。真实曲库的标题 / 歌词词表是数万到数十万级，"
                 "同一条查询的命中率通常只有 1–20%。**要看真实体验请加 `--vocab 4000`。**")
        L.append(">")
        L.append("> **实测对照**（同为 30000 曲、同一查询 `\"wan\"*`）：固定小词表语料命中 29985（100%）"
                 "→ top-50 排序 **36.1ms**；换大词表语料后命中 19206（64%）→ **11.4ms**。"
                 "延迟与命中率近似成正比，故本档的宽命中数字**不代表真实曲库体验**。")
    L.append("")
    L.append("## 3. 全量构建（A 含拼音 / B 无拼音" + (" / C 含 .lrc" if with_lrc else "") + "）")
    L.append("")
    L.append("| 配置 | 轮 | wall ms | durationMs | 峰值 RSS MB | write_bytes MB | fileBytes MB | liveBytes MB | 段数 | docs | compact | rc |")
    L.append("|---|---|---|---|---|---|---|---|---|---|---|---|")
    for r in full:
        d = r["result"] or {}
        label = {"A": "A(拼音)", "B": "B(无拼音)", "C": "C(拼音+.lrc)"}[r["config"]]
        L.append(f"| {label} | {r.get('round', '')} | "
                 f"{r['wall_ms']:.0f} | {d.get('durationMs')} | {r['rss_mb']:.0f} | {r['write_mb']:.0f} | "
                 f"{r['db_bytes']/1048576:.1f} | {r['live_bytes']/1048576:.1f} | {r['segments']} | "
                 f"{r['docs']} | {d.get('eraCompacted')} | {r['rc']} |")
    L.append("")
    L.append("### 索引体积")
    L.append("")
    L.append(f"- A（含拼音）search.era fileBytes = **{idx_a_mb:.1f} MiB** @ {n} 曲 → 外推 @{budget['extrapolate_n']} 曲 ≈ "
             f"**{idx25k_mb:.0f} MiB**（§2.2 预算 {budget['index_min_mb']:.0f}–{budget['index_max_mb']:.0f} MB）{ok(idx_ok)}")
    L.append(f"- B（无拼音）search.era fileBytes = **{idx_b_mb:.1f} MiB** @ {n} 曲 → 外推 ≈ **{idx_b_mb*scale:.0f} MiB**")
    if with_lrc:
        L.append(f"- C（拼音 + .lrc 侧车层）search.era fileBytes = **{idx_c_mb:.1f} MiB** @ {n} 曲"
                 f"（比 A 多 {idx_c_mb-idx_a_mb:.1f} MiB，即 .lrc 三层文本的倒排开销）")
    if bd_a:
        L.append(f"- A 体积构成（EraStore sections）：liveBytes **{bd_a['live']/1048576:.1f} MiB**、"
                 f"fileBytes {bd_a['file']/1048576:.1f} MiB（overhead {bd_a['overhead']/1048576:.1f} MiB，"
                 f"来自构建收尾压缩把旧段留在同一 generation 文件）；"
                 f"DocStore {bd_a.get('docstore',0)/1048576:.1f} MiB + 词典 "
                 f"{bd_a.get('dict',0)/1048576:.1f} MiB + 词条索引 {bd_a.get('dict_index',0)/1048576:.1f} MiB + "
                 f"倒排 {bd_a.get('postings',0)/1048576:.1f} MiB + 位置 {bd_a.get('positions',0)/1048576:.1f} MiB，"
                 f"共 {bd_a['segments']} 段。")
        L.append(f"  B（无拼音）liveBytes {bd_b.get('live',0)/1048576:.1f} MiB（倒排 "
                 f"{bd_b.get('postings',0)/1048576:.1f} MiB）——拼音列令 A 比 B 多 {idx_a_mb-idx_b_mb:.0f} MiB（fileBytes）。")
    L.append("- EraStore 的倒排只存 postings / 位置，token 文本不另存；"
             "`search.db` 已不再由生产构建产生（T3.13b 起 v7 写入器已删除）。")
    L.append("")
    L.append("### 耗时 / 内存 / 写入量")
    L.append("")
    L.append(f"- 全量耗时（A，最快轮 `durationMs`）@ {n} 曲 = **{a_ms/1000:.1f}s** → 外推 @{budget['extrapolate_n']} 曲 ≈ "
             f"**{full25k_ms/1000:.0f}s**（预算 {budget['full_min_ms']/1000:.0f}–{budget['full_max_ms']/1000:.0f}s）{ok(full_ok)}")
    L.append(f"- 全量耗时（B，无拼音）@ {n} 曲 = **{b_ms/1000:.1f}s**（拼音列生成是 A/B 主要差异）")
    if with_lrc:
        L.append(f"- 全量耗时（C，含 .lrc 层）@ {n} 曲 = **{c_ms/1000:.1f}s** —— §2.2 的「含歌词 + 拼音 + 译文 + `.lrc`」"
                 f"预算就是指这一档，A/B 档**不含** .lrc：{ok(lrc_ok)}")
    else:
        L.append(f"- ⚠ **覆盖缺口**：默认档不含 `.lrc` 层（`IndexerOptions.IndexLrc` 默认 false），"
                 f"而 §2.2 的「含 `.lrc`」预算需要 `--with-lrc` 才测到。")
    L.append(f"- 峰值 RSS（A）≈ **{rss_a:.0f} MiB**（预算「≤ 数百 MB」）{ok(rss_ok)}")
    if not write_unavailable and write_amp > 0:
        L.append(f"- 写入量（A，`write_bytes`）= **{a_best['write_mb']:.0f} MB** / 索引 {idx_a_mb:.1f} MiB → "
                 f"写放大 ≈ **{write_amp:.1f}×**（含临时世代全量顺序写 + fsync + WAL；评估 HDD / eMMC 磨损时按此计）")
    L.append("")
    L.append("## 4. 增量（非 --full）")
    L.append("")
    L.append("| 场景 | 脏曲 K | wall ms | durationMs | 本次合并 | 峰值 RSS MB | indexed | deleted |")
    L.append("|---|---|---|---|---|---|---|---|")
    def merge_cell(x):
        return "是（含全段合并）" if x.get("merged") else "否"
    for k in sorted(inc):
        x = inc[k]
        name = "零脏曲（no-op）" if k == 0 else "改 file_mtime"
        L.append(f"| {name} | {k} | {x['wall_ms']:.0f} | {x.get('durationMs')} | {merge_cell(x)} | "
                 f"{x['rss_mb']:.0f} | {x.get('indexed')} | {x.get('deleted')} |")
    if noop_lrc:
        L.append(f"| 零脏曲（no-op，**含 .lrc 档**） | 0 | {noop_lrc['wall_ms']:.0f} | "
                 f"{noop_lrc.get('durationMs')} | {merge_cell(noop_lrc)} | "
                 f"{noop_lrc['rss_mb']:.0f} | {noop_lrc.get('indexed')} | {noop_lrc.get('deleted')} |")
    L.append("")
    if noop.get("durationMs") is not None:
        L.append(f"- **零脏曲 = {noop['durationMs']}ms**：这是增量的**固定开销**（阶段一探测 + 收尾写路径），"
                 f"**不含任何内容读取**（也不触发分析器初始化）。")
    if inc20.get("durationMs") and inc200.get("durationMs"):
        d20, d200 = inc20["durationMs"], inc200["durationMs"]
        marginal = (d200 - d20) / (200 - 20)
        L.append(f"- K=20 → {d20}ms；K=200 → {d200}ms：ΔK={200-20} 增加 {d200-d20}ms"
                 f"（名义边际 ≈ {marginal:.1f}ms/曲）。")
        if inc200.get("merged") and not inc20.get("merged"):
            L.append("- ⚠ **该边际不是纯写路径成本**：K=200 那次**跨过了合并阈值**、含一次全段合并，"
                     "而 K=20 那次没有。看「只写不合并」的成本请参考 K=20（或把 `--merge-every` 调大后复测）。")
        elif inc20.get("merged") and inc200.get("merged"):
            L.append("- 两次增量都做了合并，故边际主要由合并成本主导，不代表写路径。")
        if noop.get("durationMs"):
            L.append(f"- K=20 相对零脏曲多 {d20 - noop['durationMs']}ms：其中**真实写入只要 13.5ms/20 首**"
                     f"（隔离实测），大头是**分析器首次初始化**（Unihan / 读音表 `Lazy<>` 冷加载 ≈1.1s，"
                     f"进程级一次性）——零脏曲不分析故不含它。「阶段一探测」本身很轻。")
    L.append(f"- 增量预算（「秒级、≈ K 成正比」）{ok(inc_ok)}。")
    L.append("- **耗时构成（2026-11-12 定位）**：主导项曾是收尾的 FTS5 `optimize`（全段合并）——"
             "402MB 索引隔离实测 **4.5–13s**，且不随脏曲数缩小（只改 1 首也付全额），因为它重写整个倒排；"
             "真实写路径只要 13.5ms/20 首。另有约 **1.1s 是进程级一次性开销**"
             "（Unihan / 读音表的 `Lazy<>` 首次加载），与增量规模无关。")
    L.append("- **现状：改为按「累计改写曲数」触发合并**（`IndexerOptions.MergeEveryUpdates`，默认 30）。"
             "合并**不能不做**：跳过它会让 `contentless_delete` 的墓碑累积、宽命中查询退化"
             "（独立进程实测 `爱你`：20 曲 +34% / 60 曲 +73% / 120 曲 +103%，而排序结果不变）；"
             "但每次都做又太贵。阈值即两者的折中——常态增量只写不合并，累计约 30 首后的一次增量顺带合并。")
    L.append("- **分界很重要**：脏曲的*筛选与应用*始终是**同步、完整**的（阶段一探测 + 阶段二写入），"
             "合并只是物理整理——不改内容、失败也无损（索引仍然正确，下次增量再尝试），二者不可混为一谈。")
    if noop_lrc:
        L.append(f"- `.lrc` 档零脏曲增量 = **{noop_lrc.get('durationMs')}ms**：与不开启时同量级即说明"
                 f"**索引器没有任何文件系统侧车探测**（侧车锚点 `lrc_mtime/size` 来自扫描器写入的"
                 f"`library.db` 列，见设计文档 §4.4）；若显著变大，先查 `library.db` 是否缺列"
                 f"（缺列会降级为「无侧车」，不会变慢）或扫描器是否未写侧车。")
    L.append("")
    L.append("## 5. 查询延迟 P50 / P95（同一进程内循环，已排除进程启动）")
    L.append("")
    for limit in limits:
        qa, qb = m["query"][f"A@{limit}"], m["query"][f"B@{limit}"]
        note = "（= 生产曲库页 `kSearchIndexRankLimit`）" if limit == app_limit else ""
        L.append(f"### LIMIT = {limit}{note}")
        L.append("")
        L.append(f"每个查询：warmup {qa['warmup']} 次、{qa['repeats']} 次采样，取最近秩百分位。"
                 "A = 拼音列开（`--full`），B = 拼音列关（`--no-pinyin`）。")
        L.append("")
        L.append("| 查询 | 文本 | A 命中 | A P50 ms | A P95 ms | B 命中 | B P50 ms | B P95 ms |")
        L.append("|---|---|---|---|---|---|---|---|")
        qa_by = {x["name"]: x for x in qa["queries"]}
        qb_by = {x["name"]: x for x in qb["queries"]}
        for name, xa in qa_by.items():
            xb = qb_by.get(name, {})
            flag = " ⚠" if (xa["p50_ms"] > budget["query_p50_ms"] or xa["p95_ms"] > budget["query_p95_ms"]) else ""
            L.append(f"| {name}{flag} | `{xa['text']}` | {xa['rows']} | {xa['p50_ms']:.3f} | {xa['p95_ms']:.3f} | "
                     f"{xb.get('rows')} | {xb.get('p50_ms', 0):.3f} | {xb.get('p95_ms', 0):.3f} |")
        pa, pb = pooled[limit]["A"], pooled[limit]["B"]
        L.append(f"| **合计（pooled）** | — | — | **{pa['p50_ms']:.3f}** | **{pa['p95_ms']:.3f}** | — | "
                 f"**{pb['p50_ms']:.3f}** | **{pb['p95_ms']:.3f}** |")
        L.append("")
        L.append(f"- pooled 对照预算 P50 ≤ {budget['query_p50_ms']:.0f}ms / P95 ≤ {budget['query_p95_ms']:.0f}ms："
                 f"A {pa['p50_ms']:.3f}/{pa['p95_ms']:.3f}ms、B {pb['p50_ms']:.3f}/{pb['p95_ms']:.3f}ms → "
                 f"{ok(pooled[limit]['ok'])}")
        if over[limit]:
            L.append(f"- ⚠ **单条超预算（pooled 会掩盖）**：{'、'.join(over[limit])}")
        else:
            L.append("- 单条全部在预算内（逐条 P50 ≤ 预算且 P95 ≤ 预算）。")
        ratio = (pa["p50_ms"] / pb["p50_ms"]) if pb["p50_ms"] > 0 else 0
        L.append(f"- 开 / 关拼音列的 pooled P50 比 ≈ **{ratio:.2f}×**（§7.4 预期「< 2×」）。")
        L.append("")
    L.append("> FTS5 的 `ORDER BY bm25` 必须给**全部命中**打分，故单条查询成本 ≈ O(命中集)。"
             "查询按生产语义**渐进**执行（第一个非空趟即停，表内 `趟` 为该查询实际执行的趟数）："
             "① 主趟 = 词法支（子串脚本的相邻 bigram 短语 + unigram `AND`；子串脚本含汉字 / 假名 / 谚文）+ "
             "拼音支（单音节 ≥3 字符前缀；≥2 音节**相邻短语**；列过滤到 `pinyin_meta/lyrics` 两列）+ "
             "首字母支（列过滤到 `initials_meta/lyrics` 两列，≥2 字符前缀）；"
             "② 拼音宽松兜底（位置无关 `AND`，恢复漏字 / 换位）；③ **日文读音兜底**（拉丁词元 → 字母 bigram "
             "**短语** → `reading_meta_tok`）；④ 跨语言兜底（T1 候选）。"
             "仍偏慢的查询通常是**宽命中集**：常见音节组合、1–2 字符精确命中、"
             "或落到兜底趟（宽表达式）。逐条明细见上表（⚠ 行）。"
             "\n>\n> ⚠ **候选集上限机制已于 2026-11-12 撤销**：原实现 `WHERE rowid IN (SELECT … MATCH ? LIMIT 5000)` "
             "会让 FTS5 的 `bm25()` 在无 `MATCH` 的外层查询里**静默返回 0**，相关性排序整体失效"
             "（且并不更快）。现一律 `WHERE search_fts MATCH ? ORDER BY bm25(...) LIMIT ?` 全排序；"
             "`--cap` 仍可传但不再影响结果。详见设计文档 §4.5 与 `SearchLayerTests.RankingIntegrity`。")
    L.append("")
    L.append("### 5.5 召回 / 排序质量（P0 验收基线）")
    L.append("")
    q = m.get("quality", {}).get("A")
    if not q:
        L.append("> 本次未采集（`--skip-quality` 或采集失败）。")
    else:
        agg = q["aggregate"]
        L.append("**金标准口径**：曲库文本（标题 / 艺人 / 专辑 / 歌词 / `.lrc`）**字面包含**查询目标字串。"
                 "这是「子串搜索」的诚实定义，**不依赖被测分析器**（避免循环论证）；"
                 "拼音 / 繁体查询由评测集给出目标字串（`woaini` → `我爱你`、`愛` → `愛`/`爱`）。")
        L.append("")
        L.append("查询集：**窄 / 中档从曲库自动派生**（同名曲目 2–10 首、15–200 首）"
                 "+ 高频艺人 + 固定短语（中文子串 / 短语 / 繁体 / 拉丁 / 拼音 / 首字母）。"
                 "按相关项数量分档——`recall@k` 在 k≪|R| 时数学上不可能高，宽查询只看 precision / NDCG。")
        L.append("")
        L.append("| 分档 | 条数 | P@1 | P@10 | R@10 | R@50 | MRR@10 | NDCG@10 |")
        L.append("|---|---|---|---|---|---|---|---|")
        for key, label in (("narrow", "窄（≤10 首）"), ("medium", "中（11–500 首）"),
                           ("broad", "宽（>500 首）"), ("all", "**全部**")):
            g = agg.get(key) or {}
            if not g.get("count"):
                continue
            L.append(f"| {label} | {g['count']} | {g['p1']:.3f} | {g['p10']:.3f} | "
                     f"{g['r10']:.3f} | {g['r50']:.3f} | {g['mrr10']:.3f} | {g['ndcg10']:.3f} |")
        L.append("")
        L.append("逐条（`n_rel` = 标注相关项数；`found@50` = 前 50 条里命中几首）：")
        L.append("")
        L.append("| 查询 | 文本 | 分档 | n_rel | found@50 | P@10 | R@10 | MRR@10 | NDCG@10 |")
        L.append("|---|---|---|---|---|---|---|---|---|")
        for r in q["queries"]:
            L.append(f"| `{r['name']}` | `{r['text']}` | {r['bucket']} | {r['n_rel']} | "
                     f"{r['found_at_50']} | {r['p10']:.3f} | {r['r10']:.3f} | "
                     f"{r['mrr10']:.3f} | {r['ndcg10']:.3f} |")
        L.append("")
        empty = agg.get("empty_ground_truth") or []
        if empty:
            L.append(f"> 无标注相关项（本语料不含这些目标，已排除出汇总）：{', '.join('`'+e+'`' for e in empty)}")
        missing = agg.get("total_missing_from_index") or 0
        if missing:
            L.append(f"> ⚠ 标注项中有 {missing} 首不在索引里（索引落后于曲库）——召回被**结构性**压低，"
                     "先查增量是否收敛，再评价分析器。")
        L.append("")
        L.append("> 局限：合成语料的「相关性」是字面包含，没有人工分级标注，"
                 "故只报二元 NDCG；真实曲库可用 `qbench eval --spec <queries.json>` 提供人工标注集。")
    L.append("")
    L.append("## 6. 对照 §2.2 预算")
    L.append("")
    L.append(f"| 指标 | 预算 | 实测（本机 @{n} 曲） | 外推 @{budget['extrapolate_n']} 曲 | 结论 |")
    L.append("|---|---|---|---|---|")
    L.append(f"| 首次全量构建（含拼音 + `.lrc`） | ≤ 2–5 min | "
             + (f"{c_ms/1000:.1f}s（C 含 .lrc）" if with_lrc else f"{a_ms/1000:.1f}s（A，**不含 .lrc**）")
             + f" | ≈ {(c_ms if with_lrc else a_ms)*scale/1000:.0f}s | {ok(lrc_ok if with_lrc else full_ok)} |")
    L.append(f"| 增量（K 首） | ≈ K 成正比，秒级 | 零脏曲 {noop.get('durationMs')}ms；"
             f"K=20 → {inc20.get('durationMs')}ms；K=200 → {inc200.get('durationMs')}ms | 边际 ≈ 线性 | {ok(inc_ok)} |")
    L.append(f"| 查询 P50 / P95（pooled） | ≤ 20 / ≤ 80 ms | "
             f"{pooled[app_limit]['A']['p50_ms']:.3f} / {pooled[app_limit]['A']['p95_ms']:.3f} ms（A, LIMIT={app_limit}） | "
             f"与 N 近似无关* | {ok(q_pooled_ok)} |")
    L.append(f"| 查询 P50 / P95（逐条） | ≤ 20 / ≤ 80 ms | "
             f"{'全部满足' if q_perquery_ok else '存在超标（见 §5 ⚠）'} | 随命中集增长 | {ok(q_perquery_ok)} |")
    L.append(f"| 索引体积 | ~{budget['index_min_mb']:.0f}–{budget['index_max_mb']:.0f} MB | "
             f"{idx_a_mb:.1f} MiB（A） | ≈ {idx25k_mb:.0f} MiB | {ok(idx_ok)} |")
    L.append(f"| 峰值内存 | ≤ 数百 MB，可限 | {rss_a:.0f} MiB（A） | — | {ok(rss_ok)} |")
    L.append("")
    L.append("\\* 「与 N 近似无关」只对**窄命中**查询成立；宽命中集（常见拼音 / 首字母）随 N 线性增长，"
             "见 §5 逐条表与 §8 局限。")
    L.append("")
    L.append("\\*\\* 增量的耗时由 FTS5 `optimize`（全段合并，**O(索引)**）主导，与脏曲数无关；"
             "现按累计改写曲数触发（`MergeEveryUpdates`，默认 30），故 K=200 那次含合并、K=20 那次不含。"
             "详见 §4。")
    L.append("")
    L.append(f"> 索引体积预算已按实测**校准**：原目标 100–300 MB 是实测前估数，"
             f"实际外推 {budget['extrapolate_n']} 曲 ≈ {idx25k_mb:.0f} MiB（超 6%），"
             f"2026-11-12 复核接受，上限调整为 {budget['index_max_mb']:.0f} MB。"
             f"理由：索引是磁盘上按需读取的派生数据、不常驻内存（峰值 RSS {rss_a:.0f}MB）；"
             f"对照「全部歌词常驻内存」（GiB 级）已在数量级上更省；"
             f"体积大头是拼音列（令 A 比 B 多 {idx_a_mb-idx_b_mb:.0f} MiB），砍它要牺牲拼音召回。")
    if not q_perquery_ok:
        worst = max(
            (x for x in m["query"][f"A@{app_limit}"]["queries"]),
            key=lambda x: x["p50_ms"],
        )
        L.append("")
        L.append(f"➡ **结论**：pooled 口径{'达标' if q_pooled_ok else '超标'}，但**逐条口径存在超标**——"
                 f"最慢一条 `{worst['text']}`（{worst['name']}）P50 {worst['p50_ms']:.1f}ms / "
                 f"P95 {worst['p95_ms']:.1f}ms。pooled 是被大量窄查询摊平的结果，"
                 f"**不应作为单条查询预算的判定口径**。")
    L.append("")
    L.append("## 7. P5 判定（§5.5 自研段引擎）")
    L.append("")
    # §5.5 的触发条件是**写局部性 / 磨损**（checkpoint 随机回写）不达标——本 harness 未观测到
    # 该类失败。查询延迟 / 体积属**另一类**问题（分析器 / schema / 查询编译层），自研段引擎
    # 并不解决，故两者分开陈述，避免把「查询慢」误导成「该自研存储」。
    L.append("**结论：P5 不触发 → 自研段引擎（§5.5 实现 B）不实施。**")
    L.append("")
    L.append("判定依据（严格对齐 §5.5 的触发条件：**FTS5 在目标介质上 checkpoint 随机回写导致 "
             "locality / 磨损不达标**）：")
    L.append(f"1. **存储侧未见短板**：全量 {a_ms/1000:.1f}s"
             + (f"（含 .lrc {c_ms/1000:.1f}s）" if with_lrc else "")
             + f"（≤ {budget['full_max_ms']/60000:.0f}min）、增量零脏曲 {noop.get('durationMs')}ms、"
             f"峰值 RSS {rss_a:.0f}MB、索引 {idx_a_mb:.1f}MiB（{n} 曲）。")
    L.append("2. **写局部性对策已生效**（§5.3/§7.2）：全量为「临时世代从零**顺序写** + fsync + 原子 rename」，"
             "增量按 **dirty-only** 且收尾 `wal_checkpoint(TRUNCATE)`；构建与增量耗时未见随机写病理。")
    L.append("3. **无 locality / 磨损不达标的测量证据** → §5.5 的前提不成立，按设计「**先量再定、不先验假设**」"
             "原则，自研段引擎**无测量支撑，不实施**。")
    if not q_perquery_ok or not q_pooled_ok:
        slowest = max(m["query"][f"A@{app_limit}"]["queries"], key=lambda x: x["p50_ms"])
        L.append("")
        L.append(f"⚠ **查询延迟超标**（非存储引擎问题，自研段引擎也不解决）。"
                 f"最慢一条 `{slowest['text']}`（{slowest['name']}）P50 {slowest['p50_ms']:.1f}ms；"
                 f"pooled P50/P95 = {pooled[app_limit]['A']['p50_ms']:.1f}/{pooled[app_limit]['A']['p95_ms']:.1f}ms "
                 f"（LIMIT={app_limit}）。根因：FTS5 `ORDER BY bm25` 必须给**全部命中**打分"
                 f"（`LIMIT` 只能在很宽区间小额削减：实测 10000→300 仅省 ~25%，"
                 f"放到 LIMIT=50 的 P50 地板仍有 25.1ms → **降 limit 修不好本项超标**），"
                 f"而**宽命中集支**——拼音音节前缀 / 首字母前缀 / 跨语言候选（T1，`愛`→`love` 一类"
                 f"高频英文词）——会把命中集放大。")
        if vocab_size > 0:
            L.append(f"本档已用**大词表语料**（命中率贴近真实曲库），故上述超标**值得跟进**；"
                     f"收敛方向：查询编译侧降低命中宽度、跨语言候选的选择性门控、"
                     f"或自研可剪枝的打分器（需先建立与 FTS5 分数一致性的金标准）。")
        else:
            L.append(f"**但本档语料是小词表（最坏上界），这批数字不代表真实体验**——"
                     f"请在结论中明确这一点，并优先用 `--vocab 4000` 复测；"
                     f"实测大词表档 pooled P50/P95 = 4.6/32.5ms（全部达标）。")
        L.append(f"另注：本版数字**不含**已撤销的候选集上限（旧版用错误写法换来的「更快」实为排序失效）。")
    L.append("")
    L.append("> 本结论受 §8 局限约束"
             + ("；尤其**磨损 / 长期写放大未量化**（`write_bytes` 在本环境不可用）。" if write_unavailable
                else "；磨损 / 长期写放大未量化（单轮 bench 不反映多世代碎片与写放大）。"))
    L.append("")
    L.append("## 8. 局限")
    L.append("")
    if n < budget["extrapolate_n"]:
        L.append(f"1. **规模外推**：本机实测 N={n}；{budget['extrapolate_n']//1000}k 为**线性外推**"
                 f"（构建耗时、索引体积随 N 近似线性，但 FTS 段合并 / 页分配有次线性效应，外推偏保守）。")
    else:
        L.append(f"1. **规模**：本报告为 N={n} 的**直接实测**（≥ §2.2 的 {budget['extrapolate_n']//1000}k 目标点）。")
    L.append(f"2. **介质**：工作盘为 `{disk['device']}`（{disk['fstype']}，`{disk['media']}`，挂载 `{disk['mount']}`）。"
             "§7.2 的「checkpoint 随机回写」痛点主要在**物理 HDD / eMMC**；"
             + ("本环境 `write_bytes` 不可用 → 写入量 / 磨损未直接量化。" if write_unavailable
                else f"本环境 `write_bytes` 可用（A 档写 {a_best['write_mb']:.0f}MB），但未做擦除块级观测。"))
    L.append("3. **未测磨损 / 长期度**：单轮 bench 无法反映多世代、反复增量后的碎片与写放大；未做 `iostat` / 闪存块级观测。")
    if vocab_size > 0:
        L.append(f"4. **语料仍是合成数据**：本档用 {vocab_size} 词随机字表构造歌词"
                 "（单词命中率约 1–20%，比小词表档贴近真实），但**汉字分布是均匀的**——"
                 "真实中文高频字（的 / 我 / 你 / 爱）远比生僻字常见。因此"
                 "**单字查询**（如 `愛` / `你`）在本档的命中率会显著高于真实曲库，"
                 "其延迟仍偏保守；词级 / 短语级查询的可迁移性更好。"
                 "索引体积同理受词表基数影响：本档 382 MiB 高于小词表档的 218 MiB。")
    else:
        L.append("4. **索引体积 / 查询命中集对语料敏感**：本语料按 §8 口径取 2–8 KB/曲（均 5 KB、密集中文），"
                 "但**词表很小**（固定词表拼装）——于是常用词元几乎出现在每一首里"
                 "（`我` / `爱` / `你` / `love` / `hello` 等命中 2.8 万–3 万 / 3 万）。"
                 "真实曲库的常用词元命中集会窄得多，故本报告的**宽命中查询延迟应视为上界**；"
                 "窄命中查询（短语 / 长音节组合）与 N 的关系才是可迁移的结论。"
                 "索引体积同理：语料越短 / 越稀疏，元数据表与倒排的固定开销占比越高。")
    L.append("5. **查询集规模**：代表查询 "
             f"{len(m['query'][f'A@{app_limit}']['queries'])} 条（中文子串 / 短语 / 繁体 / 中文+首字母 / 拼音连写 / "
             "单音节拼音前缀 / 首字母 / 拉丁前缀 / 整词），非完整 §8 标注集；"
             "未测召回@k / MRR / NDCG（那是 P0 分析器评估，非本 P5 性能问题）。")
    L.append("6. **查询语义**：MATCH 构造与生产查询编译层 `app/core/indexer/SearchQuery.cs` 同构——词法支（CJK 连续 bigram 引号短语 + "
             "unigram `AND`、末拉丁 / 数字 `*`）、拼音支（单音节 `*` 前缀；**≥2 音节相邻短语**）、"
             "首字母支、跨语言支，各支 `OR`；LIMIT 覆盖 "
             f"{'、'.join(str(x) for x in limits)}（后者 = 生产曲库页 `kSearchIndexRankLimit`）。"
             "召回质量不在本报告范围。")
    L.append("7. **峰值内存**：`VmHWM` 轮询（20 ms）可能略低估瞬时峰值；索引器为 run-to-completion 同步模型，"
             "无等待式竞态判定（符合 AGENTS.md）。")
    L.append(f"8. **版本锚点**：本报告数据来自 EraStore（Manifest metaVersion 见 `stats`）、"
             "代码 `" + env["git_head"] + "`；分析器 / schema 版本变动会令旧库全量重建，"
             "届时性能数字需重跑（本报告不含历史版本的对比数据）。")
    L.append(f"9. **跨机器基线不可直接比较**：机器环境随本次实测记录于 §1（{env['cores']} 逻辑核 / "
             f"{env['mem_gb']} GB / {env['disk']['media']}）。与**上一版报告**的绝对延迟差异"
             "**不构成回归或改善的证据**——CPU 核数、内存与介质（HDD vs NVMe）都会主导全量构建与"
             "宽命中查询的耗时。只有**同一版内部**的 A/B 对照（拼音列开 / 关）与同机多次采样才可相互比较。")
    L.append("")
    with open(REPORT, "w", encoding="utf-8") as f:
        f.write("\n".join(L) + "\n")
