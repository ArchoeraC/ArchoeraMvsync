#!/usr/bin/env python3
# ArchoeraMvsync Audio Framework
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
"""scorecard_report.py — CSV 落盘与 Markdown 汇总渲染。

从 scorecard.py 原样抽出（报告渲染层）；文本、表格与统计口径保持不变。
"""

import csv
import time

from scorecard_config import (
    ENGINE_LABEL,
    ENGINES_ORDER,
    FORMATS,
    STANDALONE_NOTE,
    W_CORR,
    W_COV,
    W_MEM,
    W_SPEED,
)
from scorecard_scoring import grade


def header_lines(tag, engine, corpus, tool_ver):
    """报告头部（生成时间/版本/权重/阈值说明）。"""
    lines = []
    L = lines.append
    L("# EraAudio 行业对比基准与评分（scorecard.py 自动汇总）")
    L("")
    L(f"- 生成: {time.strftime('%F %T')}   构建快照: `{tag}`")
    L(f"- 引擎: `{engine}`   语料: `{corpus}`")
    L(f"- 工具: ffmpeg {tool_ver['ffmpeg'].split(' ',2)[2] if len(tool_ver['ffmpeg'].split())>2 else ''}"
      f" / {tool_ver['flac']} / {tool_ver['lame']} / speexdec 1.2.1")
    L("- 引擎行 = `--player-file` 解码→float32 PCM（skip encoder，不重编码）；CLI 行 = 解码→s16。")
    L(f"- 权重: speed {W_SPEED} / memory {W_MEM} / correctness {W_CORR} / coverage {W_COV}。")
    L(f"- 阈值: speed 40·min(1,R/50)(R=实时倍数)；memory 相对各引擎最小 RSS 平台值 "
      f"(≤+3/10/25/60MB→30/26/20/12)；correctness lossless 逐位=满分、lossy len≤0.1% 且 |corr|≥0.999=满分"
      f"（反号不可闻按 |corr|）。")
    L("")
    return lines


def avg_rows(csv_rows, eng_filter=None, fmt_filter=None):
    """按引擎/格式筛选后对各分项取平均（仅 rc=0 行）。"""
    sel = [r for r in csv_rows
           if (eng_filter is None or r["engine"] == eng_filter)
           and (fmt_filter is None or r["format"] in fmt_filter)
           and r["rc"] == 0]
    if not sel:
        return 0.0, 0.0, 0.0, 0.0, 0.0
    n = len(sel)
    return (sum(r["speed"] for r in sel) / n,
            sum(r["memory"] for r in sel) / n,
            sum(r["correctness"] for r in sel) / n,
            sum(r["coverage"] for r in sel) / n,
            sum(r["total"] for r in sel) / n)


def score_table_lines(csv_rows):
    """§1 每格式×每引擎得分表 + §2 各引擎平均与归一结论。"""
    lines = []
    L = lines.append
    L("## 1. 每格式 × 每引擎 综合得分")
    L("")
    L("| 格式 | " + " | ".join(ENGINE_LABEL[e] for e in ENGINES_ORDER) + " |")
    L("|---|" + "---|" * len(ENGINES_ORDER))
    for fmt in FORMATS:
        fk = fmt["key"]
        cells = []
        for e in ENGINES_ORDER:
            r = next((r for r in csv_rows if r["format"] == fk and r["engine"] == e), None)
            if r is None:
                cells.append("—")
            else:
                cells.append(f"{r['total']}({r['grade']})")
        L(f"| {fk} | " + " | ".join(cells) + " |")
    L("")

    # 每引擎平均
    L("## 2. 自研内核总体得分（对 FFmpeg 归一）")
    L("")
    L("| 引擎 | 平均 speed(40) | 平均 memory(30) | 平均 correctness(20) | "
      "平均 coverage(10) | 平均总分 |")
    L("|---|---|---|---|---|---|")
    sums = {}
    for e in ENGINES_ORDER:
        sums[e] = avg_rows(csv_rows, e)
    for e in ENGINES_ORDER:
        s = sums[e]
        if s[4] == 0 and not any(r["engine"] == e for r in csv_rows):
            continue
        L(f"| {ENGINE_LABEL.get(e,e)} | {s[0]:.1f} | {s[1]:.1f} | {s[2]:.1f} | "
          f"{s[3]:.1f} | {s[4]:.1f} |")
    era = sums.get("era", (0,) * 5)
    stable = sums.get("stable", (0,) * 5)
    L("")
    if stable[4]:
        L(f"**归一结论**：EraAudio 平均总分 {era[4]:.1f}（{grade(era[4])}） vs "
          f"Stable/FFmpeg {stable[4]:.1f}（{grade(stable[4])}） → "
          f"相对 FFmpeg = **{era[4] / stable[4] * 100:.1f}%**（Δ{era[4] - stable[4]:+.1f} 分）")
    L("")
    return lines


def raw_table_lines(csv_rows):
    """§3 原始关键测量表。"""
    lines = []
    L = lines.append
    L("## 3. 原始关键测量（wall 秒 / ×RT / RSS MB / 帧数对齐）")
    L("")
    L("| 格式 | 引擎 | ×RT | wall(s) | RSS(MB) | 帧数 | 参考帧数 | corr | bit-exact | 得分 |")
    L("|---|---|---|---|---|---|---|---|---|---|")
    for row in csv_rows:
        xrt = row["xrt"]
        rssm = (row["rss_kb"] / 1000.0) if row["rss_kb"] != "" else 0.0
        L(f"| {row['format']} | {ENGINE_LABEL.get(row['engine'], row['engine'])} "
          f"| {xrt} | {row['wall_s']} | {rssm:.1f} | {row['frames']} "
          f"| {row['ref_frames']} | {row['corr']} | {row['bit_exact']} | {row['total']} |")
    L("")
    return lines


def notes_lines():
    """§4 参考面与未覆盖项说明。"""
    lines = []
    L = lines.append
    L("## 4. 参考面与未覆盖项说明（诚实记录）")
    L("")
    for fk, note in STANDALONE_NOTE.items():
        L(f"- **{fk}**：{note}")
    L("- 其余小语种（ape/shn/tak/als/dst/mpc/wma/dsf/dff 等）未纳入本轮行业矩阵，"
      "以 `format-support-matrix.md` 为准；本轮聚焦播放器主流 15 轨。")
    L("- EraAudio 自研测量均为 `--engine-mode 1` 且 **native 接管**（takeover=原生），无回退；"
      "构建顺序 `zig build -Doptimize=ReleaseFast` → `cmake --build build`（ReleaseFast kernel）。")
    L("")
    return lines


def footer_line(elapsed_s, csv_path):
    """耗时与产物脚注。"""
    return f"总耗时 {elapsed_s:.0f}s。产物：`{csv_path}`。"


def write_csv(path, fields, rows):
    with open(path, "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        for row in rows:
            w.writerow(row)
