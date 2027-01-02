#!/usr/bin/env python3
# ArchoeraMvsync Audio Framework
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
"""scorecard_measure.py — 子进程解码测量（wall/user/sys/峰值 RSS）与引擎命令构造。

从 scorecard.py 原样抽出（测量层）。PIN 为模块级配置，由 main 在运行前写入。
"""

import os
import resource
import shutil
import subprocess
import threading
import time


def read_vmrss_kb(pid):
    try:
        with open(f"/proc/{pid}/status") as fh:
            for line in fh:
                if line.startswith("VmRSS:"):
                    return int(line.split()[1])
    except (OSError, ValueError, IndexError):
        pass
    return None


def rss_sampler(pid, stop, out_peak, interval_s=0.002):
    peak = 0
    while not stop.is_set():
        v = read_vmrss_kb(pid)
        if v is not None and v > peak:
            peak = v
        stop.wait(interval_s)
    v = read_vmrss_kb(pid)
    if v is not None and v > peak:
        peak = v
    out_peak.append(peak)


PIN = ""
# 公平口径开关（scorecard.py --ffmpeg-f32 / --ffmpeg-threads 写入）：
#   FFMPEG_F32=True 时 ffmpeg 速度行解码输出 pcm_f32le/f32le（与 era/stable 的 f32 输出对齐，
#   避免 s16 量化路径差异）；FFMPEG_THREADS 非空时作为 -threads N 置于 -i 前限制解码线程数。
FFMPEG_F32 = False
FFMPEG_THREADS = ""


def run_measured(argv, timeout_s=180.0, err_path=None):
    """执行一次解码并测量 wall/user/sys/peakRSS。返回 dict。

    注：不用 Popen.wait(timeout=...)：带超时等待内部是退避轮询（最长 50ms 间隔），
    会让短程解码的 wall 被量化/叠加最多 ~50ms 的固定延迟；这里用阻塞 waitpid
    + 定时器看门狗，wall 只含进程真实存活时间。
    """
    if err_path is None:
        err_path = argv[-1] + ".stderr"
    if PIN and shutil.which("taskset"):
        argv = ["taskset", "-c", PIN] + list(argv)
    ru0 = resource.getrusage(resource.RUSAGE_CHILDREN)
    errf = open(err_path, "w")
    t0 = time.monotonic()
    proc = subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=errf)
    stop = threading.Event()
    timed_out = threading.Event()
    peak = []
    th = threading.Thread(target=rss_sampler, args=(proc.pid, stop, peak), daemon=True)
    th.start()

    def _watchdog():
        timed_out.set()
        try:
            proc.kill()
        except OSError:
            pass

    timer = threading.Timer(timeout_s, _watchdog)
    timer.daemon = True
    timer.start()
    proc.wait()
    wall = time.monotonic() - t0
    timer.cancel()
    stop.set()
    th.join(timeout=2)
    errf.close()
    if timed_out.is_set():
        return {"rc": -9, "timeout": True, "wall_s": timeout_s,
                "peak_rss_kb": (peak or [0])[0], "user_s": 0.0, "sys_s": 0.0}
    ru1 = resource.getrusage(resource.RUSAGE_CHILDREN)
    return {"rc": proc.returncode, "wall_s": round(wall, 4),
            "user_s": round(ru1.ru_utime - ru0.ru_utime, 4),
            "sys_s": round(ru1.ru_stime - ru0.ru_stime, 4),
            "peak_rss_kb": (peak or [0])[0], "timeout": False}


def measure_adaptive(argv, timeout_s=180.0, short_s=0.6, max_reps=3, err_path=None):
    """短程(<0.6s)自动多次取样取最优 wall（长程单次），RSS 取跨次峰值。"""
    reps = []
    for i in range(max_reps):
        r = run_measured(argv, timeout_s, err_path=err_path)
        reps.append(r)
        if r["rc"] != 0 or r["wall_s"] >= short_s:
            break
    best = min(reps, key=lambda r: (r["rc"] != 0, r["wall_s"]))
    best = dict(best)
    best["peak_rss_kb"] = max(r["peak_rss_kb"] for r in reps)
    return best


def measure_reps(argv, reps, timeout_s=180.0, err_path=None):
    """reps 次采样：wall/cpu 去一个最高与最低后取均值；RSS 取跨次峰值。"""
    rs = [run_measured(argv, timeout_s, err_path=err_path) for _ in range(max(1, reps))]
    ok = [r for r in rs if r["rc"] == 0] or rs

    def trim(vals):
        v = sorted(vals)
        if len(v) >= 3:
            v = v[1:-1]
        return sum(v) / len(v)

    bad = next((r["rc"] for r in rs if r["rc"] != 0), 0)
    return {"rc": bad, "timeout": False,
            "wall_s": round(trim([r["wall_s"] for r in ok]), 4),
            "user_s": round(trim([r["user_s"] for r in ok]), 4),
            "sys_s": round(trim([r["sys_s"] for r in ok]), 4),
            "peak_rss_kb": max(r["peak_rss_kb"] for r in rs)}


# ---------------------------------------------------------------- engine cmds

def build_cmd(eng, inp, out, engine_bin):
    """返回 (argv, kind, out_path)。kind: f32wav|f32raw|s16raw|s16wav"""
    base = os.path.basename(out)
    stem = out
    if eng == "era" or eng == "stable":
        mode = 1 if eng == "era" else 0
        return ([engine_bin, inp, "--engine-mode", str(mode),
                 "--player-file", stem, "--no-limiter"], "f32wav", stem)
    fft = ["-threads", FFMPEG_THREADS] if FFMPEG_THREADS else []
    if eng == "ffmpeg":
        if FFMPEG_F32:
            return (["ffmpeg", "-y", "-loglevel", "error"] + fft +
                    ["-i", inp, "-map", "a:0", "-vn", "-c:a", "pcm_f32le",
                     "-f", "f32le", stem], "f32raw", stem)
        return (["ffmpeg", "-y", "-loglevel", "error"] + fft +
                ["-i", inp, "-map", "a:0", "-vn", "-c:a", "pcm_s16le",
                 "-f", "s16le", stem], "s16raw", stem)
    if eng.startswith("ffmpeg-lib"):
        dec = eng.split("-", 1)[1]
        return (["ffmpeg", "-y", "-loglevel", "error"] + fft +
                ["-c:a", dec, "-i", inp, "-map", "a:0", "-vn",
                 "-c:a", "pcm_s16le", "-f", "s16le", stem], "s16raw", stem)
    if eng == "ffmpeg-f32":  # 仅供 lossless 逐位比对的辅助路由（不进评分表）
        return (["ffmpeg", "-y", "-loglevel", "error"] + fft +
                ["-i", inp, "-map", "a:0", "-vn", "-c:a", "pcm_f32le",
                 "-f", "f32le", stem], "f32raw", stem)
    if eng == "flac-d":
        return (["flac", "-d", "--silent", "-f", "--force-raw-format",
                 "--endian=little", "--sign=signed", "-o", stem, inp], "s16raw", stem)
    if eng == "lame":
        return (["lame", "--silent", "--decode", inp, stem + ".wav"],
                "s16wav", stem + ".wav")
    if eng == "speexdec":
        return (["speexdec", inp, stem + ".wav"], "s16wav", stem + ".wav")
    raise ValueError(eng)
