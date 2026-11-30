#!/usr/bin/env python3
# ArchoeraMvsync
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# 本地曲库搜索索引器 P5 性能 harness —— 平台 / 环境探测。
#
# 只读探测：CPU 型号与核数、内存总量、工作盘介质、git HEAD、.NET / Python 版本。
# 依赖：Python 标准库；除 `git rev-parse` / `dotnet --version` 外不启动子进程。

from __future__ import annotations

import datetime
import os
import platform
import re
import subprocess

from run_bench_config import IDX


def cpu_info() -> tuple[str, int]:
    model = "unknown"
    try:
        with open("/proc/cpuinfo", encoding="utf-8", errors="replace") as f:
            for line in f:
                if line.startswith("model name"):
                    model = line.split(":", 1)[1].strip()
                    break
    except OSError:
        pass
    return model, os.cpu_count() or 0


def mem_total_gb() -> float:
    try:
        with open("/proc/meminfo", encoding="utf-8") as f:
            for line in f:
                if line.startswith("MemTotal:"):
                    return round(int(line.split()[1]) / 1024 / 1024, 2)
    except OSError:
        pass
    return 0.0


def disk_info(path: str) -> dict:
    """返回 (device, fstype, mount, rotational) 描述 path 所在文件系统。"""
    real = os.path.realpath(path)
    best = None
    try:
        with open("/proc/mounts", encoding="utf-8") as f:
            for line in f:
                parts = line.split()
                if len(parts) < 3:
                    continue
                dev, mp, fstype = parts[0], parts[1], parts[2]
                if real == mp or real.startswith(mp.rstrip("/") + "/"):
                    if best is None or len(mp) > len(best[1]):
                        best = (dev, mp, fstype)
    except OSError:
        pass
    if best is None:
        return {"device": "?", "fstype": "?", "mount": "?", "media": "unknown"}
    dev, mp, fstype = best
    media = "unknown"
    if dev.startswith("/dev/"):
        base = os.path.basename(dev)
        m = re.match(r"(nvme\d+n\d+|mmcblk\d+|[a-z]+)", base)
        for cand in ([m.group(1)] if m else []) + [base]:
            p = f"/sys/block/{cand}/queue/rotational"
            if os.path.exists(p):
                try:
                    media = "HDD(rotational)" if open(p).read().strip() == "1" else "SSD/NVMe(non-rotational)"
                except OSError:
                    pass
                break
    if fstype == "tmpfs":
        media = "tmpfs(RAM-backed)"
    return {"device": dev, "fstype": fstype, "mount": mp, "media": media}


def git_head() -> str:
    try:
        out = subprocess.run(["git", "-C", IDX, "rev-parse", "--short", "HEAD"],
                             capture_output=True, text=True, check=False)
        return out.stdout.strip() or "unknown"
    except OSError:
        return "unknown"


def collect_env(work: str, config: str, n: int, seed: int, vocab: int) -> dict:
    """采集写入 metrics.env 的全部环境字段（键序即 JSON 键序，勿随意调整）。"""
    return {
        "date": datetime.date.today().isoformat(),
        "git_head": git_head(),
        "work": work,
        "config": config,
        "n": n,
        "seed": seed,
        "vocab": vocab,
        "cpu": cpu_info()[0],
        "cores": cpu_info()[1],
        "mem_gb": mem_total_gb(),
        "os": platform.platform(),
        "disk": disk_info(work),
        "dotnet": subprocess.run(["dotnet", "--version"], capture_output=True, text=True).stdout.strip(),
        "python": platform.python_version(),
    }
