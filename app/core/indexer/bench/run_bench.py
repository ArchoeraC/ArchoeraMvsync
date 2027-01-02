#!/usr/bin/env python3
# ArchoeraMvsync
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# 本地曲库搜索索引器 P5 性能 harness —— 跑测编排器（入口）。
#
# 用**真实产物**（app/core/indexer，EraStore 索引器）量化：
#   - 全量构建耗时 / 峰值 RSS / 写入字节（A 组含拼音；B 组 --no-pinyin）；
#   - `search.era/` 体积（live / file / 段数 / 分节）；
#   - 增量（改 K 首 file_mtime）耗时（K=20 与 K=200，验证与 K 成正比）；
#   - 查询延迟 P50 / P95（同一进程内循环，排除 dotnet 启动；A/B 两组各一次）；
# 并对照设计文档 §2.2 预算，判定 P5（§5.5 自研段引擎）是否触发，产出 bench/REPORT.md。
#
# 依赖：Python 标准库 + 本机 .NET 11 SDK。不新增第三方依赖。
# 生成物（library.db / search.era / qbench bin/obj）落 bench/.work（已 gitignore），不入库。
#
# 模块划分（同目录）：
#   run_bench_config.py  路径 / 预算常量
#   run_bench_env.py     平台 / 环境探测
#   run_bench_cli.py     命令行参数 / 子进程命令构造 / dotnet build
#   run_bench_corpus.py  工作目录预检 / 语料与 library.db 准备 / 脏曲标记
#   run_bench_exec.py    执行与计时 / EraStore 统计 / 各跑测场景
#   run_bench_report.py  REPORT.md 生成与预算判定
# 本文件只做流程编排并保持 `python3 run_bench.py …` 入口。

from __future__ import annotations

import json
import os
import sys

from run_bench_cli import (build_all, cli_dll, parse_args, qbench_dll)
from run_bench_config import BUDGET, REPORT
from run_bench_corpus import (bump_mtimes, library_db_path, precheck_work_space,
                              prepare_corpus)
from run_bench_env import collect_env
from run_bench_exec import (era_breakdown, era_stats, full_round, incremental,
                            quality_run, query_run)
from run_bench_report import write_report


def main(argv: list[str] | None = None) -> int:
    a = parse_args(argv)

    work = os.path.abspath(a.work)
    corpus_dir = os.path.join(work, "corpus")
    os.makedirs(work, exist_ok=True)

    # 空间预检：索引体积 ≈ 13 KiB/曲（@30k 曲实测 382 MiB），全量构建还会写临时世代
    # + WAL，峰值约为索引的 2–3 倍。空间不足时先给**可操作**的提示，而不是半路 ENOSPC。
    precheck_work_space(work, a.tracks)

    env = collect_env(work=work, config=a.config, n=a.tracks, seed=a.seed, vocab=a.vocab)

    print(f"== env: {env['cpu']} x{env['cores']} / {env['mem_gb']} GB / "
          f"{env['disk']['device']} ({env['disk']['media']}) / .NET {env['dotnet']}")

    # 语料
    manifest = prepare_corpus(corpus_dir, a.tracks, a.seed, a.vocab, a.reuse_corpus)

    library = library_db_path(corpus_dir)

    # 构建
    if a.skip_build:
        cli, qb = cli_dll(a.config), qbench_dll(a.config)
    else:
        print("== building CLI and qbench ...")
        cli, qb = build_all(a.config)
    for p in (cli, qb):
        if not os.path.exists(p):
            raise SystemExit(f"build artifact missing: {p}")

    # A / B / C 各自一个目录：EraStore 目录固定为 `<index 所在目录>/search.era/`，
    # 三个配置若共用一个 work 根，后建的会覆盖前一个的查询库（T3.13 起 search.era 是
    # 唯一查询路径，覆盖即等于「A 的延迟 / 召回其实量的是 B」）。
    index_a = os.path.join(work, "A", "search.db")
    index_b = os.path.join(work, "B", "search.db")
    index_c = os.path.join(work, "C", "search.db")
    for p in (index_a, index_b, index_c):
        os.makedirs(os.path.dirname(p), exist_ok=True)

    full_runs = []
    for rnd in range(1, a.rounds + 1):
        full_runs.append(dict(config="A", pinyin=True,
                              **full_round(cli, library, work, "A", index_a, [], rnd)))
    for rnd in range(1, a.rounds + 1):
        full_runs.append(dict(config="B", pinyin=False,
                              **full_round(cli, library, work, "B", index_b, ["--no-pinyin"], rnd)))
    # C 组（可选）：含 .lrc 侧车层——§2.2 的全量预算明确含 .lrc，默认档跑不到。
    if a.with_lrc:
        full_runs.append(dict(config="C", pinyin=True,
                              **full_round(cli, library, work, "C(含 .lrc)", index_c,
                                           ["--index-lrc"], 1)))

    # 索引体积构成（在增量改写 A 之前量取）
    breakdown = {
        "A": era_breakdown(era_stats(cli, index_a)),
        "B": era_breakdown(era_stats(cli, index_b)),
    }
    if a.with_lrc:
        breakdown["C"] = era_breakdown(era_stats(cli, index_c))

    # 查询延迟（在刚全量并 optimize 过的索引上；A/B 各按 limit 逐档）
    limits = [int(x) for x in str(a.query_limits).split(",") if x.strip()]

    query = {}
    for limit in limits:
        query[f"A@{limit}"] = query_run(qb, work, index_a, f"A", True, limit,
                                         a.repeats, a.warmup)
        query[f"B@{limit}"] = query_run(qb, work, index_b, "B", False, limit,
                                         a.repeats, a.warmup)

    # P0 召回 / 排序质量：必须在**增量改写 index_a 之前**跑。
    # 延迟达标不等于搜索可用——§4.5 那次排序整体失效在 qbench 里只表现为「更快」，
    # 本项用字面标注做金标准，专门盯「快而错」。
    quality = {"A": quality_run(qb, work, library, index_a, "A")}

    # 增量：先量**零脏曲**（固定开销 = 阶段一探测 + 收尾写路径），再量 K 首。
    incremental_runs = []
    noop_inc = incremental(cli, library, work, "noop", index_a, [])
    incremental_runs.append(noop_inc)
    noop_inc_lrc = (incremental(cli, library, work, "noop_lrc", index_c, ["--index-lrc"])
                    if a.with_lrc else None)

    offset = 0
    for k in [int(x) for x in a.incremental_k.split(",") if x.strip()]:
        bump_mtimes(library, offset, k)
        offset += k
        incremental_runs.append(incremental(cli, library, work, f"K{k}", index_a, [], k=k))

    metrics = {
        "env": env,
        "corpus": manifest,
        "full": full_runs,
        "incremental": incremental_runs,
        "noop_inc_lrc": noop_inc_lrc,
        "query": query,
        "quality": quality,
        "query_limits": limits,
        "breakdown": breakdown,
        "budget": BUDGET,
        "with_lrc": a.with_lrc,
    }
    with open(os.path.join(work, "metrics.json"), "w", encoding="utf-8") as f:
        json.dump(metrics, f, ensure_ascii=False, indent=2)

    write_report(metrics)
    print(f"== report written to {REPORT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
