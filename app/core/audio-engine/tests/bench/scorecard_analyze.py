#!/usr/bin/env python3
# ArchoeraMvsync Audio Framework
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
"""scorecard_analyze.py — 测量结果 → CSV 行、逐位/有损正确性判定与总分汇总。

从 scorecard.py 的「第 2 遍」原样抽出（指标计算/评分装配层）。
"""

import os
import subprocess

from scorecard_config import W_CORR, W_COV
from scorecard_io import load_f32_data, load_f32_raw, load_s16_raw, load_s16_wav, md5_file, parse_wav, probe
from scorecard_metrics import corr_metrics
from scorecard_scoring import grade, score_corr_lossy, score_memory, score_speed


def build_measurement_rows(date, tag, formats, corpus, measured, floor_kb):
    """按 format × engine 生成未评分的原始行（memory/speed 已填，correctness 待判）。"""
    csv_rows = []
    for fmt in formats:
        fk = fmt["key"]
        path = os.path.join(corpus, fmt["file"])
        meta = probe(path)
        dur = meta.get("dur") or 0.0
        ch = int(meta.get("ch") or 0)
        for eng in fmt["engines"]:
            m = measured[(fk, eng)]
            res, kind, outfile, frames = (m["res"], m["kind"], m["outfile"],
                                          m["frames"])
            rss = res["peak_rss_kb"]
            wall = res["wall_s"]
            fl = floor_kb.get(eng, rss)
            row = {
                "date": date, "build_tag": tag, "format": fk,
                "file": fmt["file"], "codec": fmt.get("codec", ""),
                "cls": fmt["cls"], "sr": meta.get("sr", ""), "ch": ch,
                "dur_s": round(dur, 3), "engine": eng, "takeover": m["take"],
                "rc": res["rc"], "wall_s": wall, "user_s": res["user_s"],
                "rss_kb": rss, "frames": frames or "", "ref_frames": "",
                "len_abs": "", "xrt": round(wall / dur, 5) if dur else "",
                "speed": score_speed(dur, wall) if res["rc"] == 0 else 0.0,
                "corr": "", "rms16": "", "max16": "", "bit_exact": "",
                "mem_floor_kb": fl, "memory": 0.0, "correctness": 0.0,
                "coverage": 0.0, "total": 0.0, "grade": "", "note": "",
            }
            if res["rc"] == 0:
                row["memory"] = score_memory(rss, fl)
            csv_rows.append(row)
    return csv_rows


def apply_lossless_bit_exact(csv_rows, formats, measured, corpus, run_dir):
    """lossless 逐位判定：era/stable == ffmpeg(f32)，并核对 s16 参考面。"""
    def data_md5_f32(path):
        return md5_file(path, 44) if parse_wav(path)["off"] == 44 else \
            md5_file(path, parse_wav(path)["off"])

    for fmt in formats:
        if fmt["cls"] != "lossless":
            continue
        fk = fmt["key"]
        mera = measured.get((fk, "era"))
        mstab = measured.get((fk, "stable"))
        mff = measured.get((fk, "ffmpeg"))
        if not (mera and mstab and mff and mera["res"]["rc"] == 0
                and mstab["res"]["rc"] == 0 and mff["res"]["rc"] == 0):
            continue
        era_md5 = data_md5_f32(mera["outfile"]) if mera["kind"] == "f32wav" else ""
        stab_md5 = data_md5_f32(mstab["outfile"]) if mstab["kind"] == "f32wav" else ""
        ff_f32 = mff.get("extra_f32")
        ff32_md5 = ""
        if ff_f32 and ff_f32[0]["rc"] == 0 and os.path.isfile(ff_f32[1]):
            ff32_md5 = md5_file(ff_f32[1])
        eq_engine = bool(era_md5 and era_md5 == stab_md5)
        eq_ff = bool(era_md5 and ff32_md5 and era_md5 == ff32_md5)
        s16_ref_md5 = None
        # s16 参考面：ffmpeg s16 文件（同一 ffmpeg 行双输出内尚无，故另起 CLI）
        extra = subprocess.run(
            ["ffmpeg", "-y", "-loglevel", "error", "-i",
             os.path.join(corpus, fmt["file"]), "-map", "a:0", "-vn",
             "-c:a", "pcm_s16le", "-f", "s16le",
             os.path.join(run_dir, "s16ref_" + fk)],
            capture_output=True)
        if extra.returncode == 0:
            s16_ref_md5 = md5_file(os.path.join(run_dir, "s16ref_" + fk))
        ref_eq = True
        if fmt["ref"] == "flac-d":
            mfd = measured.get((fk, "flac-d"))
            if mfd and mfd["res"]["rc"] == 0:
                ref_eq = md5_file(mfd["outfile"]) == s16_ref_md5
        elif fmt["ref"] == "ffmpeg":
            ref_eq = True  # s16 参考即同一 ffmpeg 路由
        ok = eq_engine and eq_ff and ref_eq
        for eng in fmt["engines"]:
            for row in csv_rows:
                if row["format"] == fk and row["engine"] == eng:
                    row["bit_exact"] = "yes" if ok else "no"
                    row["note"] = ("era==stable==ffmpeg(f32) 逐位"
                                   + ("；s16 与 flac -d 一致" if fmt["ref"] == "flac-d" else ""))
                    row["correctness"] = W_CORR if ok else 0.0


def apply_lossy_corr(csv_rows, formats, measured):
    """lossy 长度 + corr（对参考引擎 PCM）。"""
    for fmt in formats:
        fk = fmt["key"]
        if fmt["cls"] != "lossy":
            continue
        ref_eng = fmt["ref"]
        mref = measured.get((fk, ref_eng))
        if not (mref and mref["res"]["rc"] == 0):
            for row in csv_rows:
                if row["format"] == fk:
                    row["note"] = (row["note"] + "；参考解码失败").strip("；")
            continue
        ref_path, ref_kind, ref_ch = mref["outfile"], mref["kind"], mref["ch"]
        # 载入参考
        if ref_kind in ("s16raw", "s16wav"):
            ref_arr = load_s16_raw(ref_path) if ref_kind == "s16raw" else \
                load_s16_wav(ref_path)
        elif ref_kind == "f32raw":
            ref_arr = load_f32_raw(ref_path)
        else:
            ref_arr = load_f32_data(ref_path)[0]
        ref_frames = len(ref_arr) // ref_ch
        ref_int = ref_kind in ("s16raw", "s16wav")
        for eng in fmt["engines"]:
            m = measured.get((fk, eng))
            if not m or m["res"]["rc"] != 0 or not m["outfile"]:
                continue
            corr = rms16 = max16 = ""
            len_abs = ""
            if m["kind"] in ("f32wav", "f32raw"):
                arr = load_f32_data(m["outfile"])[0] if m["kind"] == "f32wav" else \
                    load_f32_raw(m["outfile"])
                cm = corr_metrics(arr, ref_arr, m["ch"], a_int=False, b_int=ref_int)
                corr, rms16, max16 = cm["corr"], cm["rms16"], cm["max16"]
                len_abs = abs(cm["len_a"] - ref_frames)
            elif m["kind"] in ("s16raw", "s16wav"):
                arr = load_s16_raw(m["outfile"]) if m["kind"] == "s16raw" else \
                    load_s16_wav(m["outfile"])
                cm = corr_metrics(arr, ref_arr, m["ch"], a_int=True, b_int=ref_int)
                corr, rms16, max16 = cm["corr"], cm["rms16"], cm["max16"]
                len_abs = abs(cm["len_a"] - ref_frames)
            for row in csv_rows:
                if row["format"] == fk and row["engine"] == eng:
                    row["corr"] = corr if corr != "" else ""
                    row["rms16"] = rms16 if rms16 != "" else ""
                    row["max16"] = max16 if max16 != "" else ""
                    row["ref_frames"] = ref_frames
                    row["len_abs"] = len_abs if len_abs != "" else ""
                    if corr != "" and ref_frames:
                        sc = score_corr_lossy(float(corr), len_abs, ref_frames,
                                              float(rms16) if rms16 != "" else 0)
                        row["correctness"] = sc
                    else:
                        row["correctness"] = 0.0


def finalize_scores(csv_rows):
    """coverage + total + grade + xrt 归一。"""
    for row in csv_rows:
        eng = row["engine"]
        if eng == "era":
            row["coverage"] = W_COV if row["takeover"] == "native" and row["rc"] == 0 \
                else 0.0
        elif row["rc"] == 0:
            row["coverage"] = W_COV
        else:
            row["coverage"] = 0.0
        total = (row["speed"] or 0.0) + (row["memory"] or 0.0) + \
                (row["correctness"] or 0.0) + (row["coverage"] or 0.0)
        row["total"] = round(total, 1)
        row["grade"] = grade(total)
        row["xrt"] = round(float(row["xrt"]), 5) if row["xrt"] != "" else ""
