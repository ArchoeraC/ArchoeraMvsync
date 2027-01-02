#!/usr/bin/env python3
# ArchoeraMvsync Audio Framework
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
"""scorecard_io.py — 语料生成、WAV/raw 载入与哈希、ffprobe 元数据读取。

从 scorecard.py 原样抽出（数据加载/清洗层）。
"""

import hashlib
import json
import os
import subprocess
import wave

from scorecard_config import GEN_ADTS, GEN_SPECS


# ---------------------------------------------------------------- IO helpers

def parse_wav(path):
    """手动解析（含 float32 format 3）WAV：返回 dict(rate,ch,bits,off,nbytes)。"""
    with open(path, "rb") as fh:
        head = fh.read(12)
        assert head[:4] == b"RIFF" and head[8:12] == b"WAVE", "not RIFF/WAVE"
        info = {"rate": 0, "ch": 0, "bits": 0, "off": -1, "nbytes": 0}
        while True:
            h = fh.read(8)
            if len(h) < 8:
                break
            cid, size = h[:4], int.from_bytes(h[4:8], "little")
            if cid == b"fmt ":
                fmt = fh.read(size)
                info["ch"] = int.from_bytes(fmt[2:4], "little")
                info["rate"] = int.from_bytes(fmt[4:8], "little")
                info["bits"] = int.from_bytes(fmt[14:16], "little")
            elif cid == b"data":
                info["off"] = fh.tell()
                info["nbytes"] = size
                break
            else:
                fh.seek(size, os.SEEK_CUR)
    return info


def md5_file(path, skip=0, count=-1):
    h = hashlib.md5()
    have = 0
    with open(path, "rb") as fh:
        fh.seek(skip)
        while count < 0 or have < count:
            want = 1 << 20
            if count >= 0:
                want = min(want, count - have)
            b = fh.read(want)
            if not b:
                break
            h.update(b)
            have += len(b)
    return h.hexdigest()


def load_f32_data(path):
    """f32 WAV → array('f')（data 段，交错）。

    注意：批量模式的引擎 `--player-file` 仅写 44B 头 + raw data，RIFF/data chunk
    size 字段为占位符未回填 → data 段长度一律取 (filesize − data_off)，不信任字段值。"""
    import array
    info = parse_wav(path)
    total = os.path.getsize(path) - info["off"]
    a = array.array("f")
    with open(path, "rb") as fh:
        fh.seek(info["off"])
        a.fromfile(fh, total // 4)
    return a, info


def load_f32_raw(path):
    """raw f32le（ffmpeg -f f32le）→ array('f')（交错）。"""
    import array
    a = array.array("f")
    with open(path, "rb") as fh:
        a.fromfile(fh, os.path.getsize(path) // 4)
    return a


def load_s16_raw(path):
    import array
    a = array.array("h")
    with open(path, "rb") as fh:
        a.fromfile(fh, os.path.getsize(path) // 2)
    return a


def load_s16_wav(path):
    import array
    w = wave.open(path, "rb")
    n = w.getnframes()
    data = w.readframes(n)
    w.close()
    a = array.array("h")
    a.frombytes(data)
    return a


def file_frames(kind, path, ch):
    if kind == "f32wav":
        info = parse_wav(path)
        return (os.path.getsize(path) - info["off"]) // 4 // info["ch"]
    if kind == "f32raw":
        return os.path.getsize(path) // 4 // ch
    if kind == "s16raw":
        return os.path.getsize(path) // 2 // ch
    if kind == "s16wav":
        w = wave.open(path, "rb")
        n = w.getnframes()
        w.close()
        return n
    raise ValueError(kind)


# ---------------------------------------------------------------- generation

def gen_noise_wav(corpus, path, sr, dur=200.0):
    """生成 200s 宽带噪声+低频正弦 混合立体声参考源（高熵，接近真实音乐解码负载；
    种子固定可复现）。"""
    a1 = f"anoisesrc=colour=pink:amplitude=0.28:sample_rate={sr}:duration={dur}:seed=20240905"
    a2 = f"anoisesrc=colour=pink:amplitude=0.28:sample_rate={sr}:duration={dur}:seed=777"
    a3 = f"sine=frequency=331:sample_rate={sr}:duration={dur}"
    fc = ("[0:a][1:a]join=inputs=2:channel_layout=stereo[ns];"
          f"[2:a]volume=0.22,lowpass=f=4000[m];"
          "[ns][m]amix=inputs=2:normalize=0[mix]")
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error",
                    "-f", "lavfi", "-i", a1, "-f", "lavfi", "-i", a2,
                    "-f", "lavfi", "-i", a3,
                    "-filter_complex", fc, "-map", "[mix]",
                    "-c:a", "pcm_s16le", path], check=True)


def ensure_corpus(corpus):
    """幂等补齐 200s 自造基准语料（宽带噪声源）；缺失才生成。"""
    os.makedirs(corpus, exist_ok=True)
    base = os.path.join(corpus, "base200.wav")
    base16 = os.path.join(corpus, "base16k.wav")
    if not os.path.isfile(base):
        gen_noise_wav(corpus, base, 44100)
    if not os.path.isfile(base16):
        gen_noise_wav(corpus, base16, 16000)
    for fname, enc in GEN_SPECS:
        dst = os.path.join(corpus, fname)
        if os.path.isfile(dst):
            continue
        if enc is None:
            continue
        if fname == "ind.spx":
            subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", base16,
                            "-c:a", "libspeex", "-ar", "16000", "-compression", "8", dst],
                           check=True)
        elif fname == "ind.dts":
            subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", base,
                            "-strict", "experimental", "-c:a", "dca", "-b:a", "768k",
                            "-f", "dts", dst], check=True)
        elif fname == GEN_ADTS:
            subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", base,
                            "-c:a", "aac", "-b:a", "192k", "-f", "adts", dst], check=True)
        else:
            c = enc.split()
            subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", base,
                            "-c:a"] + c + [dst], check=True)


def probe(path):
    r = subprocess.run(["ffprobe", "-v", "error", "-print_format", "json",
                        "-show_format", "-show_streams", path],
                       capture_output=True, text=True, timeout=60)
    try:
        j = json.loads(r.stdout)
    except Exception:
        return {}
    s = None
    for st in j.get("streams", []):
        if st.get("codec_type") == "audio":
            s = st
            break
    s = s or (j.get("streams") or [{}])[0]
    out = {"codec": s.get("codec_name", ""), "sr": s.get("sample_rate", ""),
           "ch": s.get("channels", ""), "dur": None,
           "bits": s.get("bits_per_raw_sample") or s.get("bits_per_sample") or ""}
    try:
        out["dur"] = float(j["format"]["duration"])
    except Exception:
        try:
            out["dur"] = float(s["duration"])
        except Exception:
            out["dur"] = None
    return out
