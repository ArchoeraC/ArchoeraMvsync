#!/usr/bin/env python3
# ArchoeraMvsync
# Copyright (C) 2026 Archoera && BetaStudio2
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# 本地曲库搜索索引器 P5 性能 harness —— 工作目录预检 / 语料与 library.db 准备。
#
# 语料由同目录的确定性生成器 gen_corpus 产出（固定 seed，同参数逐字节一致）。
# 生成物落 bench/.work（已 gitignore），不入库。

from __future__ import annotations

import json
import os
import shutil
import sqlite3
import sys
import time

from run_bench_config import HERE

sys.path.insert(0, HERE)
import gen_corpus  # noqa: E402  (同目录，标准库生成器)


def precheck_work_space(work: str, tracks: int) -> None:
    """空间预检：不足时先给**可操作**的提示，而不是半路 ENOSPC。

    索引体积 ≈ 13 KiB/曲（@30k 曲实测 382 MiB），全量构建还会写临时世代
    + WAL，峰值约为索引的 2–3 倍。
    """
    free_mb = shutil.disk_usage(work).free / 1048576
    need_mb = max(768, tracks * 13 * 3 / 1024)
    if free_mb < need_mb:
        raise SystemExit(
            f"insufficient free space in work dir: {free_mb:.0f} MB < estimated {need_mb:.0f} MB ({work}).\n"
            f"  · change location: BENCH_WORK=/path/to/dir bash run_bench.sh\n"
            f"  · or the light profile: PROFILE=quick bash run_bench.sh (3000 tracks, about 0.8 GB)")
    print(f"== work dir {work} ({free_mb/1024:.1f} GB free, {need_mb/1024:.1f} GB estimated)")


def prepare_corpus(corpus_dir: str, tracks: int, seed: int, vocab: int, reuse: bool) -> dict:
    """复用或重生成语料，返回 corpus_manifest。"""
    library = os.path.join(corpus_dir, "library.db")
    if reuse and os.path.exists(library):
        with open(os.path.join(corpus_dir, "corpus_manifest.json"), encoding="utf-8") as f:
            manifest = json.load(f)
        print(f"== reusing corpus: N={manifest['tracks']} seed={manifest['seed']}")
        return manifest

    if os.path.exists(corpus_dir):
        shutil.rmtree(corpus_dir)
    print(f"== generating corpus N={tracks} seed={seed} ...")
    t0 = time.monotonic()
    manifest = gen_corpus.generate(corpus_dir, tracks, seed, 2, 8, 0.5, 1,
                                    large_vocab=vocab)
    print(f"   done in {time.monotonic()-t0:.1f}s; lyrics {manifest['total_lyrics_bytes']/1048576:.1f} MiB, "
          f"sidecars {manifest['lrc_count']}, library.db {manifest['library_db_bytes']/1048576:.1f} MiB")
    return manifest


def library_db_path(corpus_dir: str) -> str:
    return os.path.join(corpus_dir, "library.db")


def bump_mtimes(library: str, offset: int, count: int) -> None:
    """把接下来的 `count` 首曲目的 file_mtime +1，制造「脏曲」以量增量耗时。"""
    conn = sqlite3.connect(library)
    try:
        ids = [r[0] for r in conn.execute(
            "SELECT id FROM tracks ORDER BY id LIMIT ? OFFSET ?", (count, offset)).fetchall()]
        conn.executemany("UPDATE tracks SET file_mtime = file_mtime + 1 WHERE id = ?",
                         [(i,) for i in ids])
        conn.commit()
    finally:
        conn.close()
