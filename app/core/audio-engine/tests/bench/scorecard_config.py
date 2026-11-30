#!/usr/bin/env python3
# ArchoeraMvsync Audio Framework
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
"""scorecard_config.py — 语料清单、引擎标签、权重与阈值常量。

从 scorecard.py 原样抽出，供各拆分模块共享；数值/文本保持不变。
"""

import os

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_ENGINE = os.path.join(HERE, "..", "..", "build", "archoera-audio-engine")

W_SPEED, W_MEM, W_CORR, W_COV = 40, 30, 20, 10

# 采样窗口控制：corr/rms 在源时长 1%..99% 带内至多采 N_FRAMES 帧/声道
CORR_N = 60000

# 语料清单（200s 自造、格式内核已接管；sr/ch 见 ffprobe）。
# engines 顺序即表格顺序；ref = 该格式「地面真值」参考引擎（用于正确性比对）。
# ffmpeg 行可选 forced 解码器（libopus/libvorbis/libspeex 等输入侧 -c:a）。
FORMATS = [
    dict(key="flac",  file="ind.flac",     codec="flac",      cls="lossless",
         ref="flac-d", engines=["era", "stable", "ffmpeg", "flac-d"]),
    dict(key="wav",   file="base200.wav",  codec="pcm_s16le", cls="lossless",
         ref="ffmpeg", engines=["era", "stable", "ffmpeg"]),
    dict(key="wv",    file="ind.wv",       codec="wavpack",   cls="lossless",
         ref="ffmpeg", engines=["era", "stable", "ffmpeg"]),
    dict(key="tta",   file="ind.tta",      codec="tta",       cls="lossless",
         ref="ffmpeg", engines=["era", "stable", "ffmpeg"]),
    dict(key="mka(flac轨)", file="ind.mka", codec="flac",     cls="lossless",
         ref="ffmpeg", engines=["era", "stable", "ffmpeg"]),
    dict(key="mp3",   file="ind.mp3",      codec="mp3",       cls="lossy",
         ref="lame", engines=["era", "stable", "ffmpeg", "lame"]),
    dict(key="opus",  file="ind.opus",     codec="opus",      cls="lossy",
         ref="ffmpeg-libopus", engines=["era", "stable", "ffmpeg", "ffmpeg-libopus"]),
    dict(key="vorbis", file="ind.ogg",     codec="vorbis",    cls="lossy",
         ref="ffmpeg-libvorbis", engines=["era", "stable", "ffmpeg", "ffmpeg-libvorbis"]),
    dict(key="aac(m4a)", file="ind.m4a",   codec="aac",       cls="lossy",
         ref="ffmpeg", engines=["era", "stable", "ffmpeg"]),
    dict(key="aac(adts)", file="ind.adts.aac", codec="aac",   cls="lossy",
         ref="ffmpeg", engines=["era", "stable", "ffmpeg"]),
    dict(key="ac3",   file="ind.ac3",      codec="ac3",       cls="lossy",
         ref="ffmpeg", engines=["era", "stable", "ffmpeg"]),
    dict(key="eac3",  file="ind.ec3",      codec="eac3",      cls="lossy",
         ref="ffmpeg", engines=["era", "stable", "ffmpeg"]),
    dict(key="dts",   file="ind.dts",      codec="dts",       cls="lossy",
         ref="ffmpeg", engines=["era", "stable", "ffmpeg"]),
    dict(key="mp2",   file="ind.mp2",      codec="mp2",       cls="lossy",
         ref="ffmpeg", engines=["era", "stable", "ffmpeg"]),
    dict(key="speex", file="ind.spx",      codec="speex",     cls="lossy",
         ref="ffmpeg-libspeex", engines=["era", "stable", "ffmpeg", "ffmpeg-libspeex", "speexdec"]),
]

# 无独立 CLI 的格式 → 以 ffmpeg 内嵌库为参考（诚实注明）。
# speex 特例：独立 speexdec 与 libspeex 族（含自研）在该高熵语料存在**输出极性相反**分歧
# （ffmpeg 编码侧极性；sine 验证 src↔speexdec 同号、src↔libspeex/era 反号），
# 故参考取 ffmpeg-libspeex 且按 |corr| 计分（纯反号不可闻，避免误伤）。

STANDALONE_NOTE = {
    "opus": "无独立 opusdec，以 ffmpeg 内嵌 libopus 为参考（与 engine-integration-bench §6 一致）",
    "vorbis": "无独立 oggdec，以 ffmpeg 内嵌 libvorbis 为参考",
    "wv": "无独立 wvunpack，以 ffmpeg 内嵌 wavpack 解码为参考",
    "tta": "无独立 CLI，以 ffmpeg 内嵌 tta 解码为参考",
    "aac(m4a)": "无独立 aac 参考（libaac 非解码器），以 ffmpeg native aac 为参考",
    "aac(adts)": "无独立 aac 参考，以 ffmpeg native aac 为参考",
    "ac3": "无独立 CLI，以 ffmpeg native ac3 为参考",
    "eac3": "无独立 CLI，以 ffmpeg native eac3 为参考",
    "dts": "无独立 CLI，以 ffmpeg native dca 为参考",
    "mp2": "无独立 CLI，以 ffmpeg native mp2 为参考",
    "speex": "speexdec 存在但与 libspeex 族极性相反分歧 → 以 ffmpeg libspeex 为参考、按 |corr| 计分",
}

ENGINE_LABEL = {
    "era": "EraAudio(mode1)",
    "stable": "Stable(mode0/FFmpeg)",
    "ffmpeg": "ffmpeg CLI",
    "ffmpeg-libopus": "ffmpeg(libopus)",
    "ffmpeg-libvorbis": "ffmpeg(libvorbis)",
    "ffmpeg-libspeex": "ffmpeg(libspeex)",
    "flac-d": "flac -d",
    "lame": "lame --decode",
    "speexdec": "speexdec",
}

# 全矩阵引擎出现顺序（表头/分列用）
ENGINES_ORDER = []
for _f in FORMATS:
    for _e in _f["engines"]:
        if _e not in ENGINES_ORDER:
            ENGINES_ORDER.append(_e)

GEN_SPECS = [
    ("base200.wav", None),
    ("base16k.wav", None),
    ("ind.flac", "flac"), ("ind.wv", "wavpack -compression_level 2"),
    ("ind.tta", "tta"), ("ind.mp3", "libmp3lame -b:a 192k"),
    ("ind.mp2", "mp2 -b:a 192k"), ("ind.opus", "libopus -b:a 128k"),
    ("ind.ogg", "libvorbis -q:a 4"), ("ind.m4a", "aac -b:a 192k"),
    ("ind.ac3", "ac3 -b:a 256k"), ("ind.ec3", "eac3 -b:a 256k"),
    ("ind.mka", "flac"), ("ind.spx", "libspeex"), ("ind.dts", "dca"),
    ("ind.adts.aac", "aac -f adts"),
]
GEN_ADTS = "ind.adts.aac"
