#!/usr/bin/env python3
# ArchoeraMvsync Audio Framework
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
"""scorecard_metrics.py — PCM 相关性/RMS/长度指标与 s16 归一化。

从 scorecard.py 原样抽出（指标计算层）。
"""

import math

from scorecard_config import CORR_N


def corr_metrics(a, b, ch, a_int=False, b_int=True, n_frames=CORR_N):
    """a,b 交错样点（同 sr/ch）。在 **16bit LSB 域** 计算（float 通道 ×32768 对齐 int16）。
    返回 (corr, rms16, max16, len_a, len_b, band)——corr 取 1%..99% 中带、步进采样 ≤n_frames。"""
    fa, fb = len(a) // ch, len(b) // ch
    n = min(fa, fb)
    if n <= 1000:
        lo, hi = 0, n
    else:
        lo, hi = n // 100, n - n // 100
    band = hi - lo
    step = max(1, band // n_frames)
    if step <= 0:
        step = 1
    npts = 0
    sa = sb = sas = sbs = sab = 0.0
    sdif2 = 0.0
    sdmax = 0.0
    for k in range(0, band, step):
        f = lo + k
        for c in range(ch):
            x = a[f * ch + c]
            y = b[f * ch + c]
            if a_int:
                x16 = float(x)
            else:
                x16 = x * 32768.0
            if b_int:
                y16 = float(y)
            else:
                y16 = y * 32768.0
            sa += x16
            sb += y16
            sas += x16 * x16
            sbs += y16 * y16
            sab += x16 * y16
            npts += 1
    corr = 0.0
    if npts > 2:
        num = sab - sa * sb / npts
        da = sas - sa * sa / npts
        db = sbs - sb * sb / npts
        if da > 0 and db > 0:
            corr = num / math.sqrt(da * db)
    # rms16/max16：同带内轻扫 ≤8192 点
    step2 = max(1, band // 8192)
    cnt2 = 0
    for k in range(0, band, step2):
        f = lo + k
        for c in range(ch):
            x = a[f * ch + c]
            y = b[f * ch + c]
            if a_int:
                x16 = float(x)
            else:
                x16 = x * 32768.0
            if b_int:
                y16 = float(y)
            else:
                y16 = y * 32768.0
            d = x16 - y16
            sdif2 += d * d
            ad = abs(d)
            if ad > sdmax:
                sdmax = ad
            cnt2 += 1
    rms16 = math.sqrt(sdif2 / max(1, cnt2))
    return {"corr": round(corr, 6), "rms16": round(rms16, 3),
            "max16": round(sdmax, 1), "len_a": fa, "len_b": fb, "band": band}


def norm(arr, ch):
    """array('h') s16 → 归一化 array('f')（写回）。"""
    import array
    out = array.array("f", (x / 32768.0 for x in arr))
    return out
