#!/usr/bin/env python3
# ArchoeraMvsync Audio Framework
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
"""scorecard.py — EraAudio 自研解码内核「行业对比基准 + 评分」一次跑完驱动器。

背景
----
对 app/core/audio-engine 自研 Zig 解码内核（EraAudio，--engine-mode 1）做行业对比，
对比对象为「专业库 / 行业基准」：
  1) 系统 FFmpeg n9.0.1：即引擎 Stable 路径（--engine-mode 0），双端同一管线可苹果对苹果；
  2) 独立专业 CLI：flac -d（libFLAC 官方参考）、lame --decode（LAME 参考解码）、
     speexdec（libspeex 参考）；
  3) FFmpeg 内嵌专业库路由：libopus / libvorbis / libspeex / libmp3lame（-c:a lib* 强制解码）。

自研侧测量口径 = build/archoera-audio-engine --engine-mode 1（构建顺序
`zig build -Doptimize=ReleaseFast` → `cmake --build build`；勿用 Debug kernel）。

测量方法（解码→PCM 直通，**不重编码**）
----------------------------------------
  * 引擎两行（era/stable）都用 `--player-file out.wav --no-limiter`：
    skip_encoder（不编码 Opus），输出 float32 WAV、跟随源采样率/声道 → 本质是
    「解码→(恒等)重采样→float 落盘」，去掉 Opus 编码对解码耗时测量的主导污染；
  * 独立工具 / FFmpeg CLI 直接解码到 s16 raw / wav；
  * wall=time.monotonic（阻塞 waitpid 计时，不做 50ms 轮询量化）；
    user+sys=getrusage(RUSAGE_CHILDREN) 差值；
    峰值 RSS=/proc/<pid>/status VmRSS 轮询（thread，约 2ms）；
  * ×RT（文中列）= 墙钟 / 源时长（越小越快）；实时倍数 R = 1/×RT。
  * 公平口径开关：`--ffmpeg-f32 --ffmpeg-threads 1` 让 ffmpeg 速度行解码→pcm_f32le/f32le
    （与 era/stable 的 f32 输出同口径）且单流单线程；CSV 记录 ff_f32 / ff_threads 列。

正确性口径
----------
  * lossless（flac/wav/wv/tta/mka）：**逐位**——同一源，era float32 WAV 数据 md5
    == stable float32 WAV == FFmpeg `-f f32le`；FFmpeg s16 与 flac -d s16 md5 亦一致
    （无独立 CLI 的格式注明仅 ffmpeg 路由参考）；
  * lossy（mp3/opus/vorbis/aac/ac3/eac3/dts/mp2/speex）：长度（每声道帧数）对齐 +
    对参考解码器 PCM（libopus/libvorbis/lame/speexdec/ffmpeg native）做 corr / rms。
    比对 Opus 请用 libopus（系统 ffmpeg native 与 libopus 在低码率 SILK/HYBRID 有静态差）。

评分方案（行业口径，阈值写死可复现；总分 100 = speed40 + memory30 + correctness20 + coverage10）
--------------------------------
  speed(40)：R=源时长/墙钟；score = 40·min(1, R/50) —— ≥50× 实时即满分阶梯，<50× 线性递减
    （≥100×→40、50×→40、25×→20、10×→8、1×→0.8）。
  memory(30)：floor_kb = 该引擎全部行中的最小峰值 RSS（实测平台值，era≈34MB、stable≈37MB、
    独立工具≈自身平台）；overhead = rss−floor。
    ≤+3MB→30；≤+10MB→26；≤+25MB→20；≤+60MB→12；否则→4。
    （整文件整读型解码 RSS 会随文件体积涨；本语料全部为有界流式/固定缓冲，故未用体积梯度。）
  correctness(20)：
    lossless：era 数据 md5 == stable == ffmpeg（f32）且（格式支持时）s16 参考逐位 → 20；
      仅 ffmpeg 参考且 f32 逐位 → 20（注明参考面）。任何失配按 lossy 阈值降档。
    lossy：lenAbs≤0.1%·refFrames 且 |corr|≥0.999→20；lenAbs≤1% 且 |corr|≥0.999→19；
      |corr|≥0.99→16；|corr|≥0.95→12；|corr|≥0.9→8；否则 0。
      （|corr| 计分：s16 参考极性分歧类解码器反号不可闻，避免误伤；
       corr 取中间 1%–99% 带、每帧双声道平均；rms16/max16 供参考。）
  coverage(10)：era 行「自研内核接管(native) 且 rc=0 且全长解码」→10；回退 FFmpeg→0
    （记 flag，仍按 ffmpeg 实测内容计速/计内存但不记自研正确性）。
  等级：A+≥95、A≥90、B≥80、C≥70、D<70。

输出
----
  scorecard.py --corpus DIR --engine BIN [--csv out.csv --md out.md --workdir /tmp/sc_wd]
  - 自动生成缺失语料（ind.* / base200.wav / base16k.wav，ffmpeg 自造，幂等）；
  - CSV 原始+评分行；Markdown 汇总（语料/工具/评分表/结论骨架）。
"""

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import time

import scorecard_measure
from scorecard_analyze import (
    apply_lossless_bit_exact,
    apply_lossy_corr,
    build_measurement_rows,
    finalize_scores,
)
from scorecard_config import DEFAULT_ENGINE, FORMATS, HERE
from scorecard_io import ensure_corpus, file_frames, probe
from scorecard_measure import build_cmd, measure_adaptive, measure_reps
from scorecard_report import (
    footer_line,
    header_lines,
    notes_lines,
    raw_table_lines,
    score_table_lines,
    write_csv,
)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--corpus", default="/tmp/eng")
    ap.add_argument("--engine", default=DEFAULT_ENGINE)
    ap.add_argument("--csv", default=os.path.join(HERE, "data", "SCORE_results.csv"))
    ap.add_argument("--md", default=os.path.join(HERE, "SCORE_results.md"))
    ap.add_argument("--workdir", default=os.path.join(HERE, ".tmp_scorecard_wd"))
    ap.add_argument("--reps", type=int, default=1,
                    help="每项采样次数；>1 时去极值取均值（更稳，更慢）")
    ap.add_argument("--pin", default="", help="taskset CPU 列表（如 0-15 固定 P 核降噪）")
    ap.add_argument("--timeout-s", type=float, default=180.0)
    ap.add_argument("--no-gen", action="store_true", help="不自动生成缺失语料")
    ap.add_argument("--build-tag", default="")
    ap.add_argument("--ffmpeg-f32", action="store_true",
                    help="公平口径：ffmpeg 速度行解码输出 pcm_f32le/f32le（与 era/stable 的 "
                         "f32 输出对齐；lossless 逐位直接用它判等）")
    ap.add_argument("--ffmpeg-threads", default="",
                    help="公平口径：ffmpeg 命令加 -threads N（置于 -i 前限制解码线程数，如 1）")
    a = ap.parse_args()

    scorecard_measure.PIN = a.pin
    scorecard_measure.FFMPEG_F32 = a.ffmpeg_f32
    scorecard_measure.FFMPEG_THREADS = a.ffmpeg_threads
    engine = os.path.abspath(a.engine)
    if not os.path.isfile(engine):
        print(f"error: engine not found {engine}", file=sys.stderr)
        return 1
    if not a.no_gen:
        ensure_corpus(a.corpus)
    os.makedirs(os.path.dirname(a.csv) or ".", exist_ok=True)
    if os.path.isdir(a.workdir):
        shutil.rmtree(a.workdir, ignore_errors=True)
    os.makedirs(a.workdir, exist_ok=True)

    date = time.strftime("%Y-%m-%d")
    tag = a.build_tag or f"rel-{date}"

    tool_ver = {
        "ffmpeg": subprocess.run(["ffmpeg", "-version"], capture_output=True,
                                 text=True).stdout.splitlines()[0],
        "flac": subprocess.run(["flac", "--version"], capture_output=True,
                               text=True).stdout.splitlines()[0],
        "lame": subprocess.run(["lame", "--version"], capture_output=True,
                               text=True).stdout.splitlines()[0],
        "speexdec": "speexdec 1.2.1",
    }
    for t in ("ffmpeg", "flac", "lame", "speexdec"):
        if subprocess.run(["which", t], capture_output=True).returncode != 0:
            print(f"warn: tool missing {t}", file=sys.stderr)

    fields = ["date", "build_tag", "format", "file", "codec", "cls", "sr", "ch",
              "dur_s", "engine", "takeover", "rc", "wall_s", "user_s", "rss_kb",
              "frames", "ref_frames", "len_abs", "xrt", "speed", "corr",
              "rms16", "max16", "bit_exact", "mem_floor_kb", "memory",
              "correctness", "coverage", "total", "grade", "note",
              "ff_f32", "ff_threads"]
    os.makedirs(a.workdir, exist_ok=True)
    t_run = time.monotonic()
    run_dir = tempfile.mkdtemp(prefix="sc_run_", dir=a.workdir)

    # 第 1 遍：解码测量（所有 format × engine）
    measured = {}   # (fmt_key, eng) -> res(dict with out info)
    for fi, fmt in enumerate(FORMATS, 1):
        path = os.path.join(a.corpus, fmt["file"])
        meta = probe(path)
        dur = meta.get("dur") or 0.0
        sr = meta.get("sr", "")
        ch = int(meta.get("ch") or 0)
        codec = fmt.get("codec") or meta.get("codec", "")
        for eng in fmt["engines"]:
            outp = os.path.join(run_dir, f"pcm_{fmt['key'].replace('/', '_')}_{eng}")
            argv, kind, outfile = build_cmd(eng, path, outp, engine)
            errf = outfile + ".stderr"
            res = (measure_reps(argv, a.reps, a.timeout_s, err_path=errf)
                   if a.reps > 1 else measure_adaptive(argv, a.timeout_s, err_path=errf))
            # 需要额外一次 ffmpeg -f f32le 辅助路由（lossless 逐位证据），并入同一 engine 行
            extra_f32 = None
            if res["rc"] == 0 and fmt["cls"] == "lossless" and eng in ("ffmpeg", "era", "stable"):
                if eng == "ffmpeg":
                    if scorecard_measure.FFMPEG_F32:
                        extra_f32 = (res, outfile)  # 速度行本身即 f32le raw
                    else:
                        argv2, k2, o2 = build_cmd("ffmpeg-f32", path, outp + ".f32", engine)
                        r2 = (measure_reps(argv2, a.reps, a.timeout_s, err_path=o2 + ".stderr")
                              if a.reps > 1 else measure_adaptive(argv2, a.timeout_s, err_path=o2 + ".stderr"))
                        extra_f32 = (r2, o2)
                else:
                    extra_f32 = (res, outfile)  # f32wav 本身即 f32
            # 解析 takeover
            take = ""
            if eng in ("era", "stable"):
                try:
                    with open(errf) as fh:
                        log = fh.read()
                    native_log = ("自研内核接管" in log) or ("EraAudio: 接管" in log)
                    take = "native" if (native_log and eng == "era") else \
                           ("native" if native_log else "ffmpeg")
                except OSError:
                    take = ""
            elif eng == "ffmpeg":
                take = "ffmpeg"
            frames = None
            if res["rc"] == 0:
                try:
                    frames = file_frames(kind, outfile, ch)
                except Exception:
                    frames = None
            measured[(fmt["key"], eng)] = {
                "res": res, "kind": kind, "outfile": outfile, "frames": frames,
                "take": take, "extra_f32": extra_f32, "dur": dur, "sr": sr,
                "ch": ch, "codec": codec,
            }
            st = f"[{fi}/{len(FORMATS)}] {fmt['key']:<10} {eng:<16} rc={res['rc']} " \
                 f"wall={res['wall_s']:.3f}s rss={res['peak_rss_kb']}KB"
            print(st, file=sys.stderr)

    # 第 2 遍：正确性分析 + 评分 + 落 CSV/md
    floors = {}   # engine -> floor_kb（最小 rss，实测平台值）
    for (fk, eng), m in measured.items():
        res = m["res"]
        if res["rc"] == 0:
            floors.setdefault(eng, []).append(res["peak_rss_kb"])
    floor_kb = {e: min(v) for e, v in floors.items()}

    md_lines = header_lines(tag, engine, a.corpus, tool_ver)
    csv_rows = build_measurement_rows(date, tag, FORMATS, a.corpus, measured, floor_kb)
    for row in csv_rows:
        row["ff_f32"] = "1" if scorecard_measure.FFMPEG_F32 else "0"
        row["ff_threads"] = scorecard_measure.FFMPEG_THREADS or ""
    apply_lossless_bit_exact(csv_rows, FORMATS, measured, a.corpus, run_dir)
    apply_lossy_corr(csv_rows, FORMATS, measured)
    finalize_scores(csv_rows)

    # 写 CSV
    write_csv(a.csv, fields, csv_rows)

    md_lines += score_table_lines(csv_rows)
    md_lines += raw_table_lines(csv_rows)
    md_lines += notes_lines()
    md_lines.append(footer_line(time.monotonic() - t_run, a.csv))
    with open(a.md, "w") as fh:
        fh.write("\n".join(md_lines) + "\n")
    print(f"written {a.csv}\nwritten {a.md}")
    shutil.rmtree(run_dir, ignore_errors=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
