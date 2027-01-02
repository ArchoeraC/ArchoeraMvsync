#!/usr/bin/env python3
# ArchoeraMvsync
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# 本地曲库搜索索引器 P5 性能 harness —— 子进程执行与计时 / EraStore 统计采集。
#
# 计时口径不变：
#   - 壁钟取进程外 `time.monotonic()`（含进程启动）；
#   - 峰值内存取 `/proc/<pid>/status` 的 `VmHWM`，写入量取 `/proc/<pid>/io` 的 `write_bytes`，
#     20 ms 轮询取最大值；
#   - CLI 自报的 `durationMs` 从 stdout 最后一条 `{"type":"done"}` JSON 里取。

from __future__ import annotations

import json
import os
import subprocess
import time

from run_bench_cli import full_build_cmd, incremental_cmd, quality_cmd, query_cmd


def _sample(pid: int, acc: dict) -> None:
    try:
        with open(f"/proc/{pid}/status", encoding="utf-8") as f:
            for line in f:
                if line.startswith("VmHWM:"):
                    acc["rss_mb"] = max(acc["rss_mb"], int(line.split()[1]) / 1024.0)
                    break
    except OSError:
        return
    try:
        with open(f"/proc/{pid}/io", encoding="utf-8") as f:
            for line in f:
                if line.startswith("write_bytes:"):
                    acc["write_mb"] = max(acc["write_mb"], int(line.split()[1]) / 1048576.0)
                    break
    except OSError:
        return


def run_measured(cmd: list[str], tag: str, work: str) -> dict:
    """运行子进程，轮询 VmHWM / write_bytes；stdout→文件（避免进度 JSON 灌满管道）。"""
    so = os.path.join(work, f"{tag}.stdout")
    se = os.path.join(work, f"{tag}.stderr")
    acc = {"rss_mb": 0.0, "write_mb": 0.0}
    with open(so, "w", encoding="utf-8") as outf, open(se, "w", encoding="utf-8") as errf:
        t0 = time.monotonic()
        proc = subprocess.Popen(cmd, stdout=outf, stderr=errf)
        while proc.poll() is None:
            _sample(proc.pid, acc)
            time.sleep(0.02)
        wall_ms = (time.monotonic() - t0) * 1000.0
    rc = proc.returncode

    result = None
    with open(so, encoding="utf-8", errors="replace") as f:
        for line in reversed(f.read().splitlines()):
            line = line.strip()
            if not line.startswith("{"):
                continue
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                continue
            if obj.get("type") == "done":
                result = obj
                break
    return {
        "tag": tag,
        "wall_ms": round(wall_ms, 1),
        "rss_mb": round(acc["rss_mb"], 1),
        "write_mb": round(acc["write_mb"], 1),
        "rc": rc,
        "result": result,
        "stdout": so,
        "stderr": se,
    }


def era_dir_for(index_path: str) -> str:
    """`<index 所在目录>/search.era/`——T3.13 起唯一查询库（`search.db` 只是目录锚点）。"""
    return os.path.join(os.path.dirname(os.path.abspath(index_path)), "search.era")


def era_stats(cli: str, index_path: str) -> dict | None:
    """跑 `indexer stats --index <search.era/>` 取 EraStore 的 JSON（文档数 / 段数 / 体积 / 分节）。"""
    era = era_dir_for(index_path)
    if not os.path.isdir(era):
        return None
    try:
        proc = subprocess.run(
            ["dotnet", cli, "stats", "--index", era],
            capture_output=True, text=True, timeout=180,
        )
    except Exception:
        return None
    for line in proc.stdout.splitlines():
        line = line.strip()
        if line.startswith("{"):
            try:
                return json.loads(line)
            except json.JSONDecodeError:
                return None
    return None


# EraStore 分节 kind → 名称（EraStore/Format.cs 的 SectionKind）。
ERA_SECTION_NAMES = {1: "docstore", 2: "dict", 3: "dict_index", 4: "postings", 5: "positions"}


def era_breakdown(stats: dict | None) -> dict | None:
    """把 `stats.sections` 按 kind 汇总，并带上 live / file / overhead 与段数。"""
    if not stats:
        return None
    out = {
        "live": stats.get("liveBytes", 0),
        "file": stats.get("fileBytes", 0),
        "overhead": stats.get("overheadBytes", 0),
        "segments": stats.get("segments", 0),
        "docs": stats.get("docs", 0),
    }
    for sec in stats.get("sections", []):
        name = ERA_SECTION_NAMES.get(sec.get("kind"), f"kind{sec.get('kind')}")
        out[name] = out.get(name, 0) + sec.get("bytes", 0)
    return out


# ---------------------------------------------------------------------------
# 三类跑测场景（全量 / 查询延迟 / 召回质量 / 增量）
# ---------------------------------------------------------------------------

def full_round(cli: str, library: str, work: str, label: str, index: str,
               extra: list[str], rnd: int) -> dict:
    """跑一轮 `--full`，并补齐 EraStore 的 file/live 字节、段数与 docs。"""
    cmd = full_build_cmd(cli, library, index, extra)
    print(f"-- full {label} round {rnd}: {' '.join(x for x in cmd[3:])}")
    r = run_measured(cmd, f"full_{label}_r{rnd}", work)
    r["round"] = rnd
    st = era_stats(cli, index)
    r["db_bytes"] = (st or {}).get("fileBytes", 0)
    r["live_bytes"] = (st or {}).get("liveBytes", 0)
    r["segments"] = (st or {}).get("segments")
    r["docs"] = (st or {}).get("docs")
    d = r["result"] or {}
    print(f"   wall={r['wall_ms']:.0f}ms durationMs={d.get('durationMs')} "
          f"rss={r['rss_mb']:.0f}MB write={r['write_mb']:.0f}MB "
          f"file={r['db_bytes']/1048576:.0f}MB live={r['live_bytes']/1048576:.0f}MB "
          f"segments={r['segments']} docs={r['docs']} compact={d.get('eraCompacted')}")
    return r


def query_run(qb: str, work: str, index: str, label: str, pinyin_on: bool,
              limit: int, repeats: int, warmup: int) -> dict:
    """跑一档查询延迟（同一进程内循环，已排除 dotnet 启动）。"""
    out = os.path.join(work, f"qbench_{label}_{limit}.json")
    # 先删旧结果：qbench 若失败（表达式语法错 / 崩溃），绝不能把**上一轮的 JSON**
    # 当成这一轮的结果写进报告（曾经踩过：报告数字与上轮逐位相同）。
    if os.path.exists(out):
        os.remove(out)
    cmd = query_cmd(qb, index, label, pinyin_on, repeats, warmup, limit, out)
    print(f"-- query latency {label} limit={limit} (pinyin={'on' if pinyin_on else 'off'}) ...")
    r = run_measured(cmd, f"qbench_{label}_{limit}", work)
    if r["rc"] != 0 or not os.path.exists(out):
        raise SystemExit(
            f"qbench failed (rc={r['rc']}, no output JSON): "
            f"see {work}/qbench_{label}_{limit}.stderr")
    with open(out, encoding="utf-8") as f:
        data = json.load(f)
    p = data["pooled"]
    print(f"   pooled p50={p['p50_ms']:.3f}ms p95={p['p95_ms']:.3f}ms (n={p['count']})")
    return data


def quality_run(qb: str, work: str, library: str, index: str, label: str) -> dict:
    """P0 召回 / 排序质量：用曲库字面包含做金标准，在增量改写前跑。"""
    out = os.path.join(work, f"qeval_{label}.json")
    if os.path.exists(out):
        os.remove(out)
    cmd = quality_cmd(qb, library, index, out)
    print(f"-- recall / ranking quality {label} ...")
    r = run_measured(cmd, f"qeval_{label}", work)
    if r["rc"] != 0 or not os.path.exists(out):
        raise SystemExit(
            f"qbench eval failed (rc={r['rc']}, no output JSON): see {work}/qeval_{label}.stderr")
    with open(out, encoding="utf-8") as f:
        data = json.load(f)
    agg = data["aggregate"]["all"]
    if agg.get("count"):
        print(f"   P@1={agg['p1']:.3f} P@10={agg['p10']:.3f} "
              f"NDCG@10={agg['ndcg10']:.3f} MRR@10={agg['mrr10']:.3f} "
              f"(n={agg['count']})")
    return data


def incremental(cli: str, library: str, work: str, label: str, index: str,
                extra: list[str], k: int = 0) -> dict:
    """跑一次增量（`k` 只用于结果标注，应为本次已 bump 的脏曲数）。"""
    cmd = incremental_cmd(cli, library, index, extra)
    print(f"-- incremental {label} ...")
    r = run_measured(cmd, f"inc_{label}", work)
    d = r["result"] or {}
    print(f"   wall={r['wall_ms']:.0f}ms durationMs={d.get('durationMs')} "
          f"indexed={d.get('indexed')} deleted={d.get('deleted')}")
    return {"k": k, **(r["result"] or {}), "wall_ms": r["wall_ms"],
            "rss_mb": r["rss_mb"], "write_mb": r["write_mb"], "rc": r["rc"]}
