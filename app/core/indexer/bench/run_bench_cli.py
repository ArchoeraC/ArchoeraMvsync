#!/usr/bin/env python3
# ArchoeraMvsync
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# 本地曲库搜索索引器 P5 性能 harness —— 命令行参数与子进程命令构造。
#
# 纯构造：不跑任何东西（`build_all` 除外，它执行 dotnet build）。
# 参数名 / 默认值 / help 文案与原单文件版逐字一致。

from __future__ import annotations

import argparse
import os
import subprocess

from run_bench_config import HERE, IDX, QB_ARTIFACTS


def build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(description="本地曲库搜索索引器 P5 性能 harness")
    ap.add_argument("--tracks", type=int, default=10000, help="语料曲目数 N（默认 10000）")
    ap.add_argument("--seed", type=int, default=20261013)
    ap.add_argument("--rounds", type=int, default=2, help="每种全量配置的轮数")
    ap.add_argument("--repeats", type=int, default=60, help="每个查询的重复次数")
    ap.add_argument("--warmup", type=int, default=5)
    ap.add_argument("--incremental-k", default="20,200", help="增量曲目数（逗号分隔）")
    ap.add_argument("--work", default=os.path.join(HERE, ".work"), help="工作目录（生成物）")
    ap.add_argument("--config", default="Release", help=".NET 构建配置")
    ap.add_argument("--with-lrc", action="store_true",
                    help="追加 .lrc 侧车层一档（全量 + 零脏曲增量；§2.2 预算含 .lrc，默认跑不到）")
    ap.add_argument("--query-limits", default="50,10000",
                    help="查询 harness 的 LIMIT 列表（逗号分隔；生产曲库页用 10000，见 "
                         "kSearchIndexRankLimit）")
    ap.add_argument("--vocab", type=int, default=0,
                    help="大词表规模（0=原固定小词表，只能作最坏上界；"
                         "4000 左右可得到贴近真实曲库的命中率）")
    ap.add_argument("--reuse-corpus", action="store_true", help="复用已有 library.db，不重新生成")
    ap.add_argument("--skip-build", action="store_true", help="跳过 dotnet build（复用产物）")
    return ap


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    return build_parser().parse_args(argv)


# ---------------------------------------------------------------------------
# 构建产物路径
# ---------------------------------------------------------------------------

def qbench_dll(config: str) -> str:
    return os.path.join(QB_ARTIFACTS, "bin", config, "net10.0", "archoera-indexer-qbench.dll")


def cli_dll(config: str) -> str:
    return os.path.join(IDX, "bin", config, "net10.0", "archoera-indexer.dll")


def build_all(config: str) -> tuple[str, str]:
    """构建 CLI 与 qbench，返回 (cli_dll, qbench_dll)。"""
    subprocess.run(["dotnet", "build", "indexer.csproj", "-c", config, "-v", "quiet", "-nologo"],
                   cwd=IDX, check=True)
    subprocess.run(["dotnet", "build", os.path.join("qbench", "QueryBench.csproj"),
                    "-c", config, "-v", "quiet", "-nologo"], cwd=HERE, check=True)
    cli = cli_dll(config)
    qb = qbench_dll(config)
    for p in (cli, qb):
        if not os.path.exists(p):
            raise SystemExit(f"构建产物缺失: {p}")
    return cli, qb


# ---------------------------------------------------------------------------
# 子进程命令构造（调用方负责执行与计时）
# ---------------------------------------------------------------------------

def full_build_cmd(cli: str, library: str, index: str, extra: list[str]) -> list[str]:
    return ["dotnet", cli, "build", "--full", "--db", library, "--index", index] + extra


def incremental_cmd(cli: str, library: str, index: str, extra: list[str]) -> list[str]:
    return ["dotnet", cli, "build", "--db", library, "--index", index] + extra


def query_cmd(qb: str, index: str, label: str, pinyin_on: bool, repeats: int,
              warmup: int, limit: int, out: str) -> list[str]:
    return ["dotnet", qb, "--index", index, "--label", label,
            "--pinyin", "on" if pinyin_on else "off",
            "--repeats", str(repeats), "--warmup", str(warmup),
            "--limit", str(limit), "--out", out]


def quality_cmd(qb: str, library: str, index: str, out: str) -> list[str]:
    return ["dotnet", qb, "eval", "--library", library, "--index", index,
            "--limit", "50", "--out", out]
