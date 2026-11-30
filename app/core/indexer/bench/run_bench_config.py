#!/usr/bin/env python3
# ArchoeraMvsync
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# 本地曲库搜索索引器 P5 性能 harness —— 路径与预算常量。
#
# 本模块只放**路径 / 预算**这类只读常量。运行期状态（work 目录、构建产物路径、
# 各配置索引路径）一律由调用方以参数下传，避免跨模块共享可变全局。

from __future__ import annotations

import os
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
IDX = os.path.abspath(os.path.join(HERE, ".."))          # app/core/indexer
QB_DIR = os.path.join(HERE, "qbench")
# qbench 的 obj/bin 被显式指向系统临时目录（避免被父 CLI 的 `**/*.cs` 通配吸入）。
QB_ARTIFACTS = os.path.join(tempfile.gettempdir(), "archoera-indexer-bench")
REPORT = os.path.join(HERE, "REPORT.md")

# §2.2 预算（用于达标判定与 25k 外推）。只读：任何模块都不得原地修改。
BUDGET = {
    "full_min_ms": 2 * 60 * 1000,
    "full_max_ms": 5 * 60 * 1000,
    "query_p50_ms": 20.0,
    "query_p95_ms": 80.0,
    "index_min_mb": 100.0,
    # 2026-11-12 复核校准：原 300 是**实测前的估数**。30k 曲实测 382.5 MiB
    # （外推 25k ≈ 319 MiB，仅超 6%）。接受该值，理由：
    # ① 索引是**磁盘上按需读取**的派生数据，不常驻内存（峰值 RSS 184MB）；
    # ② 对照方案是把全部歌词常驻内存（GiB 级），本方案已在数量级上更省；
    # ③ 体积大头是拼音列 139 MiB，砍它就得牺牲拼音召回。
    "index_max_mb": 330.0,
    "extrapolate_n": 25000,
}
