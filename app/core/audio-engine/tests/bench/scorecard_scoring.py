#!/usr/bin/env python3
# ArchoeraMvsync Audio Framework
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
"""scorecard_scoring.py — speed/memory/correctness 评分与总分等级。

从 scorecard.py 原样抽出（评分/分档层）；权重取自 scorecard_config。
"""

from scorecard_config import W_CORR, W_SPEED


def grade(total):
    if total >= 95:
        return "A+"
    if total >= 90:
        return "A"
    if total >= 80:
        return "B"
    if total >= 70:
        return "C"
    return "D"


def score_speed(dur, wall):
    if not dur or wall <= 0:
        return 0.0
    r = dur / wall
    return round(W_SPEED * min(1.0, r / 50.0), 1)


def score_memory(rss_kb, floor_kb):
    ov = (rss_kb - floor_kb) / 1000.0
    for thr, s in ((3.0, 30.0), (10.0, 26.0), (25.0, 20.0), (60.0, 12.0)):
        if ov <= thr:
            return s
    return 4.0


def score_corr_lossless(eq, ref_note):
    return W_CORR if eq else 0.0


def score_corr_lossy(corr, len_abs, ref_frames, rms16):
    corr = abs(corr)  # 纯反号不可闻（speex 极性分歧等）→ 用 |corr| 计分，避免误伤
    if corr >= 0.999 and len_abs <= max(2, ref_frames * 0.001):
        return 20.0
    if corr >= 0.999 and len_abs <= max(2, ref_frames * 0.01):
        return 19.0
    if corr >= 0.99:
        return 16.0
    if corr >= 0.95:
        return 12.0
    if corr >= 0.9:
        return 8.0
    return 0.0
