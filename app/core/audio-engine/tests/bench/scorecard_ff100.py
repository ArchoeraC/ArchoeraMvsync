#!/usr/bin/env python3
# ArchoeraMvsync Audio Framework
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
"""scorecard_ff100.py — 读取 scorecard.py 的 CSV，按「FFmpeg=100」口径汇总。

口径
----
  score = 100 * ffmpeg_wall / era_wall   （FFmpeg=100，越高越好；>100 表示 EraAudio 更快）
  ×RT   = wall / 源时长（scorecard CSV 的 xrt 列，越小越快）。
  输入 CSV 应由 `scorecard.py --ffmpeg-f32 --ffmpeg-threads 1` 生成（ffmpeg 速度行解码→
  pcm_f32le/f32le，与 era/stable 的 f32 输出对齐，且单流单线程）；CSV 的 ff_f32 /
  ff_threads 列会作为公平口径门禁核对。

门禁（逐轮逐格式，全部通过才计总体）
------------------------------------
  * era / ffmpeg 行 rc=0；
  * 帧数对齐：era.frames == ffmpeg.frames，有损格式另核 ref_frames / len_abs；
  * 无损：bit_exact == yes（era==stable==ffmpeg(f32) 逐位，s16 参考面在 scorecard 内另核）；
  * 有损：|corr| >= 0.999 且 len_abs <= max(1, 0.1% * ref_frames)（对 era 行）；
  * 公平口径：ff_f32=1 且 ff_threads=1。

内存（RSS）与正确性只作附注展示，不计入速度分。原始 scorecard CSV 保留作为原始证据。
"""

import argparse
import csv
import math
import os
import statistics
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from scorecard_config import FORMATS  # noqa: E402

CORR_MIN = 0.999


def fnum(v, default=None):
    try:
        if v is None or v == "":
            return default
        return float(v)
    except (TypeError, ValueError):
        return default


def inum(v, default=None):
    try:
        if v is None or v == "":
            return default
        return int(float(v))
    except (TypeError, ValueError):
        return default


def med(vals):
    vs = [v for v in vals if v is not None]
    return statistics.median(vs) if vs else None


def fmt_num(v, nd=4):
    return "—" if v is None else f"{v:.{nd}f}"


def load_rows(path):
    with open(path, newline="") as fh:
        return list(csv.DictReader(fh))


def format_order(rows):
    keys = []
    for f in FORMATS:
        keys.append(f["key"])
    for r in rows:
        fk = r.get("format", "")
        if fk and fk not in keys:
            keys.append(fk)
    return keys


def check_round(path):
    """解析一轮 CSV，返回 {format: {...度量、门禁、正确性...}} + 元信息。"""
    rows = load_rows(path)
    by = {}
    for r in rows:
        by[(r.get("format"), r.get("engine"))] = r
    meta = {
        "csv": path,
        "build_tag": next((r.get("build_tag", "") for r in rows), ""),
        "date": next((r.get("date", "") for r in rows), ""),
        "ff_f32": next((r.get("ff_f32", "") for r in rows), ""),
        "ff_threads": next((r.get("ff_threads", "") for r in rows), ""),
    }
    res = {}
    for fk in format_order(rows):
        era = by.get((fk, "era"))
        ff = by.get((fk, "ffmpeg"))
        if era is None or ff is None:
            res[fk] = {"present": False, "gate": ["缺 era/ffmpeg 行"], "gate_ok": False}
            continue
        dur = fnum(era.get("dur_s"), 0.0) or 0.0
        cls = era.get("cls", "")
        ff_wall = fnum(ff.get("wall_s"))
        era_wall = fnum(era.get("wall_s"))
        ff_rc = inum(ff.get("rc"), -1)
        era_rc = inum(era.get("rc"), -1)
        ff_frames = inum(ff.get("frames"))
        era_frames = inum(era.get("frames"))
        ref_frames = inum(era.get("ref_frames"))
        len_abs = fnum(era.get("len_abs"))
        era_corr = fnum(era.get("corr"))
        ff_corr = fnum(ff.get("corr"))
        bit_exact = era.get("bit_exact", "")
        ff_bit = ff.get("bit_exact", "")
        ff_f32 = ff.get("ff_f32", "")
        ff_threads = ff.get("ff_threads", "")

        fails = []
        if era_rc != 0:
            fails.append(f"era rc={era_rc}")
        if ff_rc != 0:
            fails.append(f"ffmpeg rc={ff_rc}")
        if not (era_frames and ff_frames and era_frames == ff_frames):
            fails.append(f"帧数不对齐 era={era_frames} ff={ff_frames}")
        if ref_frames is not None and era_frames is not None and ref_frames != era_frames:
            fails.append(f"参考帧数不符 era={era_frames} ref={ref_frames}")
        len_tol = max(1.0, 0.001 * ref_frames) if ref_frames else 1.0
        if len_abs is not None and len_abs > len_tol:
            fails.append(f"len_abs={len_abs}>{len_tol}")
        if cls == "lossless":
            if bit_exact != "yes" or ff_bit != "yes":
                fails.append(f"lossless 非逐位 era={bit_exact or '—'} ff={ff_bit or '—'}")
        else:
            if era_corr is None or abs(era_corr) < CORR_MIN:
                fails.append(f"lossy corr={era_corr}")
        if ff_f32 != "1":
            fails.append(f"非公平口径 ff_f32={ff_f32 or '缺列'}")
        if ff_threads != "1":
            fails.append(f"非公平口径 ff_threads={ff_threads or '缺列'}")

        ratio = (ff_wall / era_wall) if (ff_wall and era_wall) else None
        res[fk] = {
            "present": True,
            "cls": cls,
            "dur_s": dur,
            "ff_wall": ff_wall,
            "era_wall": era_wall,
            "ratio": ratio,
            "score": 100.0 * ratio if ratio is not None else None,
            "ff_xrt": fnum(ff.get("xrt")),
            "era_xrt": fnum(era.get("xrt")),
            "ff_frames": ff_frames,
            "era_frames": era_frames,
            "ref_frames": ref_frames,
            "len_abs": len_abs,
            "bit_exact": bit_exact,
            "era_corr": era_corr,
            "ff_corr": ff_corr,
            "era_rss_kb": inum(era.get("rss_kb")),
            "ff_rss_kb": inum(ff.get("rss_kb")),
            "era_user": fnum(era.get("user_s")),
            "ff_user": fnum(ff.get("user_s")),
            "takeover": era.get("takeover", ""),
            "gate": fails,
            "gate_ok": not fails,
        }
    return meta, res


def geo_mean(vals):
    vs = [v for v in vals if v is not None and v > 0]
    if not vs:
        return None
    return math.exp(sum(math.log(v) for v in vs) / len(vs))


def arith_mean(vals):
    vs = [v for v in vals if v is not None]
    return sum(vs) / len(vs) if vs else None


def main():
    ap = argparse.ArgumentParser(description="scorecard CSV → FFmpeg=100 汇总")
    ap.add_argument("--csv", nargs="+", required=True,
                    help="scorecard.py 产出的轮次 CSV（按轮次顺序）")
    ap.add_argument("--baseline-csv", nargs="*", default=[],
                    help="旧二进制（--engine /tmp/era-baseline）的 scorecard CSV，取 era 行对比")
    ap.add_argument("--baseline-label", default="旧 era baseline")
    ap.add_argument("--out", default="", help="Markdown 输出路径（缺省打印 stdout）")
    ap.add_argument("--env", default="", help="附加运行元数据（多行文本，原样写入）")
    ap.add_argument("--title", default="EraAudio vs FFmpeg（FFmpeg=100）全量基准")
    a = ap.parse_args()

    rounds = [check_round(p) for p in a.csv]
    formats = format_order(load_rows(a.csv[0]))
    n = len(rounds)
    all_fmts = [fk for fk in formats
                if any(r[1].get(fk, {}).get("present") for r in rounds)]

    # ---- 每格式跨轮聚合
    agg = {}
    for fk in all_fmts:
        rows = [r[1][fk] for r in rounds if fk in r[1] and r[1][fk].get("present")]
        ff_walls = [x["ff_wall"] for x in rows]
        era_walls = [x["era_wall"] for x in rows]
        scores = [x["score"] for x in rows]
        m_ff = med(ff_walls)
        m_era = med(era_walls)
        score_med = (100.0 * m_ff / m_era) if (m_ff and m_era) else None
        agg[fk] = {
            "rows": rows,
            "cls": rows[0]["cls"] if rows else "",
            "ff_wall_med": m_ff,
            "era_wall_med": m_era,
            "score_med": score_med,
            "score_list": scores,
            "score_min": min(scores) if scores else None,
            "score_max": max(scores) if scores else None,
            "score_median_of_rounds": med(scores),
            "ff_xrt_med": med([x["ff_xrt"] for x in rows]),
            "era_xrt_med": med([x["era_xrt"] for x in rows]),
            "frames": rows[0]["era_frames"] if rows else None,
            "ref_frames": rows[0]["ref_frames"] if rows else None,
            "len_abs": rows[0]["len_abs"] if rows else None,
            "bit_exact": rows[0]["bit_exact"] if rows else None,
            "era_corr": med([x["era_corr"] for x in rows]),
            "ff_corr": med([x["ff_corr"] for x in rows]),
            "era_rss_kb": med([x["era_rss_kb"] for x in rows]),
            "ff_rss_kb": med([x["ff_rss_kb"] for x in rows]),
            "all_gate_ok": all(x["gate_ok"] for x in rows) and len(rows) == n,
            "gates": [x["gate"] for x in rows if x["gate"]],
        }

    # ---- 总体（每轮 geo/arith + 中位口径）
    per_round_overall = []
    for i, (meta, rres) in enumerate(rounds):
        sc = [rres[fk]["score"] for fk in all_fmts
              if fk in rres and rres[fk].get("present") and rres[fk]["score"] is not None]
        per_round_overall.append({
            "round": i + 1, "csv": meta["csv"], "n": len(sc),
            "geo": geo_mean(sc), "arith": arith_mean(sc),
            "min": min(sc) if sc else None, "max": max(sc) if sc else None,
        })
    med_scores = [agg[fk]["score_med"] for fk in all_fmts]
    geo = geo_mean(med_scores)
    arith = arith_mean(med_scores)
    round_geos = [x["geo"] for x in per_round_overall]
    round_ariths = [x["arith"] for x in per_round_overall]
    gates_ok = all(agg[fk]["all_gate_ok"] for fk in all_fmts)
    total_gates = [g for fk in all_fmts for g in agg[fk]["gates"]]

    # ---- baseline 对比
    baseline = {}
    if a.baseline_csv:
        bmaps = []
        for p in a.baseline_csv:
            rows = load_rows(p)
            bmaps.append({(r.get("format"), r.get("engine")): r for r in rows})
        for fk in all_fmts:
            walls = []
            for bm in bmaps:
                br = bm.get((fk, "era"))
                if br and br.get("rc") == "0":
                    w = fnum(br.get("wall_s"))
                    if w:
                        walls.append(w)
            if walls:
                bw = med(walls)
                nw = agg[fk]["era_wall_med"]
                baseline[fk] = {
                    "wall_med": bw,
                    "new_wall_med": nw,
                    "speedup": (bw / nw) if nw else None,
                    "delta_pct": ((nw - bw) / bw * 100.0) if (nw and bw) else None,
                    "rounds": len(walls),
                }

    # ---- 渲染
    L = []
    P = L.append
    P(f"# {a.title}")
    P("")
    P(f"- 轮数：{n}；每格式：{', '.join(fk for fk in all_fmts)}")
    P("- 口径：`score = 100 * ffmpeg_wall / era_wall`（FFmpeg=100，越高越好；>100 表示 EraAudio 更快）；"
      "`×RT = wall / 源时长`（越小越快）。")
    P("- 输入 CSV：")
    for i, (meta, _) in enumerate(rounds):
        P(f"  - R{i + 1}: `{meta['csv']}`（build_tag=`{meta['build_tag']}`，"
          f"ff_f32={meta['ff_f32'] or '—'}，ff_threads={meta['ff_threads'] or '—'}）")
    if a.baseline_csv:
        for p in a.baseline_csv:
            P(f"  - baseline: `{p}`")
    if a.env:
        P("")
        P("```text")
        P(a.env.rstrip())
        P("```")
    P("")

    P("## 1. 每格式中位结果（主表，FFmpeg=100）")
    P("")
    hdr = ("| 格式 | 类 | ffmpeg wall(s) | era wall(s) | ffmpeg/era | **score** "
           "| 各轮 score | ffmpeg ×RT | era ×RT | 帧数 era/ff | 参考帧 | 门禁 |")
    P(hdr)
    P("|---|---|---|---|---|---|---|---|---|---|---|---|")
    for fk in all_fmts:
        g = agg[fk]
        rounds_sc = " / ".join(f"{s:.1f}" for s in g["score_list"] if s is not None)
        gate = "PASS" if g["all_gate_ok"] else "FAIL"
        fr = (f"{g['frames']}/{g['rows'][0]['ff_frames']}"
              if g["rows"] else "—")
        ratio_med = ((g['ff_wall_med'] / g['era_wall_med'])
                     if g['ff_wall_med'] and g['era_wall_med'] else None)
        P(f"| {fk} | {g['cls']} | {fmt_num(g['ff_wall_med'])} | {fmt_num(g['era_wall_med'])} "
          f"| {fmt_num(ratio_med, 3)} "
          f"| **{fmt_num(g['score_med'], 1)}** | {rounds_sc or '—'} "
          f"| {fmt_num(g['ff_xrt_med'], 5)} | {fmt_num(g['era_xrt_med'], 5)} "
          f"| {fr} | {g['ref_frames'] if g['ref_frames'] is not None else '—'} | {gate} |")
    P("")

    P("## 2. 每轮逐格式 score（原始逐轮）")
    P("")
    P("| 格式 | " + " | ".join(f"R{i + 1} score" for i in range(n))
      + " | 中位 | 范围[min, max] |")
    P("|---|" + "---|" * (n + 3))
    for fk in all_fmts:
        g = agg[fk]
        cells = []
        for i in range(n):
            rr = rounds[i][1].get(fk)
            cells.append(fmt_num(rr["score"], 1) if rr and rr.get("present") else "—")
        rng = (f"[{g['score_min']:.1f}, {g['score_max']:.1f}]"
               if g["score_min"] is not None else "—")
        P(f"| {fk} | " + " | ".join(cells)
          + f" | {fmt_num(g['score_med'], 1)} | {rng} |")
    P("")

    P("## 3. 总体")
    P("")
    P(f"- **几何平均（15 格式中位 score）**：{fmt_num(geo, 1)}")
    P(f"- **算术平均（15 格式中位 score）**：{fmt_num(arith, 1)}")
    P(f"- 每轮几何平均：{', '.join(f'{x:.1f}' for x in round_geos if x)}；"
      f"中位 {fmt_num(med(round_geos), 1)}，范围 "
      f"[{fmt_num(min(round_geos), 1)}, {fmt_num(max(round_geos), 1)}]")
    P(f"- 每轮算术平均：{', '.join(f'{x:.1f}' for x in round_ariths if x)}；"
      f"中位 {fmt_num(med(round_ariths), 1)}，范围 "
      f"[{fmt_num(min(round_ariths), 1)}, {fmt_num(max(round_ariths), 1)}]")
    fastest = max(all_fmts, key=lambda k: agg[k]["score_med"] or -1)
    slowest = min(all_fmts, key=lambda k: agg[k]["score_med"] or 1e9)
    P(f"- 最高分格式：**{fastest}** {fmt_num(agg[fastest]['score_med'], 1)}；"
      f"最低分格式：**{slowest}** {fmt_num(agg[slowest]['score_med'], 1)}")
    P(f"- 门禁：**{'全部通过' if gates_ok else '存在失败'}**"
      + ("" if gates_ok else f"（{len(total_gates)} 项：{'; '.join(total_gates[:10])}）"))
    P("")
    P("| 轮次 | CSV | 格式数 | 几何平均 | 算术平均 | 最低 | 最高 |")
    P("|---|---|---|---|---|---|---|")
    for x in per_round_overall:
        P(f"| R{x['round']} | `{x['csv']}` | {x['n']} | {fmt_num(x['geo'], 1)} "
          f"| {fmt_num(x['arith'], 1)} | {fmt_num(x['min'], 1)} | {fmt_num(x['max'], 1)} |")
    P("")

    if baseline:
        P(f"## 4. EraAudio 自身：本轮 vs {a.baseline_label}")
        P("")
        P("| 格式 | baseline era wall(s) | 本轮 era wall(s) | speedup(base/new) | 变化 |")
        P("|---|---|---|---|---|")
        for fk in all_fmts:
            b = baseline.get(fk)
            if not b:
                continue
            P(f"| {fk} | {fmt_num(b['wall_med'])} | {fmt_num(b['new_wall_med'])} "
              f"| {fmt_num(b['speedup'], 3)}× | {b['delta_pct']:+.1f}% |")
        all_b = [b["speedup"] for b in baseline.values() if b["speedup"]]
        all_d = [b["delta_pct"] for b in baseline.values() if b["delta_pct"] is not None]
        eq_b = len(all_b)
        if all_b:
            g_b = math.exp(sum(math.log(v) for v in all_b) / len(all_b))
            a_b = sum(all_b) / len(all_b)
            P(f"| **几何平均 speedup** | | | **{g_b:.3f}×** | "
              f"{math.exp(sum(math.log(1 + v / 100.0) for v in all_d) / len(all_d)) * 100 - 100:+.1f}% |")
            P(f"| **算术平均 speedup** | | | **{a_b:.3f}×** | "
              f"{sum(all_d) / len(all_d):+.1f}% |")
        P("")
        brounds = ", ".join("%s:%d" % (fk, baseline[fk]["rounds"]) for fk in baseline)
        P(f"（baseline 样本轮数：{brounds}；speedup>1 表示本轮更快。）")
        P("")

    P("## 5. 附注：正确性与内存（不计入速度分）")
    P("")
    P("| 格式 | 类 | bit-exact | era \\|corr\\| | len_abs | era RSS(MB) | ffmpeg RSS(MB) | 判定 |")
    P("|---|---|---|---|---|---|---|---|")
    for fk in all_fmts:
        g = agg[fk]
        corr = (f"{abs(g['era_corr']):.6f}" if g["era_corr"] is not None else "—")
        rss_e = (g["era_rss_kb"] / 1024.0) if g["era_rss_kb"] else None
        rss_f = (g["ff_rss_kb"] / 1024.0) if g["ff_rss_kb"] else None
        ok = "PASS" if g["all_gate_ok"] else "FAIL"
        P(f"| {fk} | {g['cls']} | {g['bit_exact'] or '—'} | {corr} "
          f"| {g['len_abs'] if g['len_abs'] is not None else '—'} "
          f"| {fmt_num(rss_e, 1)} | {fmt_num(rss_f, 1)} | {ok} |")
    P("")
    P("- 无损门禁：`bit_exact=yes` 即 era f32 WAV data md5 == stable == ffmpeg f32le，"
      "且 scorecard 内另用 ffmpeg s16 与 `flac -d` 逐位核对 s16 参考面。")
    P("- 有损门禁：`|corr|≥0.999` 且 `len_abs≤max(1, 0.1%*ref_frames)`（era 对参考引擎 PCM；"
      "帧数 era==ffmpeg==ref 对齐）。`ffmpeg corr` 附带参考：个别格式（speex）ffmpeg native "
      "与参考 libspeex 存在极性/实现差，不作门禁。")
    P("- 内存（RSS）与正确性仅作附注，不计入速度分；速度分仅由 wall 决定。")
    P("")

    md = "\n".join(L) + "\n"
    if a.out:
        os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
        with open(a.out, "w") as fh:
            fh.write(md)
        print(f"written {a.out}")
    else:
        sys.stdout.write(md)
    return 0 if gates_ok else 2


if __name__ == "__main__":
    sys.exit(main())
