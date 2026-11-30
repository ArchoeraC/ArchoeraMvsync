// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// 下载历史持久化（自 lib.rs 拆出）
//
// v2：重启恢复。数据存储位置由 Dart 通过 set_history_path 注入
// （app 数据目录 `~/.local/share/ArchoeraMvsync/download_history.json`），
// Rust 内部原子写（tmp + rename）。只记录进行中任务（queued/resolving/
// running/paused）；done/failed/canceled 已从 tasks 移除，不落盘。
// ============================================================

use std::collections::HashSet;
use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use crate::models::EnqueueRequest;
use crate::state::{TaskPhase, GLOBAL};

/// 记录上限裁剪：finished（failed/canceled）条目超过 [GlobalState::history_limit]
/// 时，按创建序号淘汰最旧（active 不受影响）。任务进入终态后调用。
pub(crate) fn prune_finished() {
    let mut g = GLOBAL.lock().unwrap();
    let limit = g.history_limit;
    let mut finished: Vec<(u64, String)> = g
        .tasks
        .iter()
        .filter(|(_, t)| matches!(t.phase, TaskPhase::Failed | TaskPhase::Canceled))
        .map(|(id, t)| (t.seq, id.clone()))
        .collect();
    if finished.len() <= limit {
        return;
    }
    finished.sort_by_key(|(seq, _)| *seq);
    let drop_count = finished.len() - limit;
    for (_, id) in finished.into_iter().take(drop_count) {
        if let Some(t) = g.tasks.remove(&id) {
            let _ = std::fs::remove_file(&t.tmp_path);
        }
    }
}

// ============================================================
// 下载历史持久化（v2：重启恢复）
//
// 数据存储位置：由 Dart 通过 set_history_path 注入（app 数据目录
// `~/.local/share/ArchoeraMvsync/download_history.json`），Rust 内部
// 原子写（tmp + rename）。只记录进行中任务（queued/resolving/running/
// paused）；done/failed/canceled 已从 tasks 移除，不落盘。
// ============================================================

#[derive(Serialize, Deserialize)]
pub(crate) struct HistoryEntry {
    pub(crate) task_id: String,
    pub(crate) request: EnqueueRequest,
    pub(crate) tmp_path: String,
}

#[derive(Serialize, Deserialize)]
pub(crate) struct HistoryFile {
    pub(crate) version: u32,
    pub(crate) tasks: Vec<HistoryEntry>,
}

/// 把进行中任务序列化到 history_path（原子写）。任何任务状态变化后调用。
pub(crate) fn persist_history() {
    // 先按记录上限裁剪 finished 条目（在途任务不受影响）
    prune_finished();
    let (path, data) = {
        let g = GLOBAL.lock().unwrap();
        let Some(path) = g.history_path.clone() else { return };
        let tasks: Vec<HistoryEntry> = g
            .tasks
            .iter()
            .filter(|(_, t)| {
                matches!(
                    t.phase,
                    TaskPhase::Queued
                        | TaskPhase::Resolving
                        | TaskPhase::Downloading
                        | TaskPhase::Paused
                )
            })
            .map(|(id, t)| HistoryEntry {
                task_id: id.clone(),
                // 回退路径的预解析 URL 及其 headers（可能含 Cookie）不入盘
                request: t.request.clone().without_pre_resolved(),
                tmp_path: t.tmp_path.to_string_lossy().into_owned(),
            })
            .collect();
        (path, HistoryFile { version: 1, tasks })
    };
    let Ok(json) = serde_json::to_string(&data) else { return };
    // 锁外写盘（IO 不进锁）
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let tmp = PathBuf::from(format!("{}.tmp", path.to_string_lossy()));
    if std::fs::write(&tmp, json.as_bytes()).is_ok() {
        let _ = std::fs::rename(&tmp, &path);
    }
}

/// 递归删除 rootDir 下不属于恢复集合的孤儿 .tmp（崩溃遗留、取消/改名残留）
pub(crate) fn cleanup_orphan_tmps(root: &PathBuf, kept: &HashSet<PathBuf>) {
    fn walk(dir: &PathBuf, kept: &HashSet<PathBuf>) {
        let Ok(rd) = std::fs::read_dir(dir) else { return };
        for entry in rd.flatten() {
            let p = entry.path();
            if p.is_dir() {
                walk(&p, kept);
            } else if p.to_string_lossy().ends_with(".tmp") && !kept.contains(&p) {
                let _ = std::fs::remove_file(&p);
            }
        }
    }
    walk(root, kept);
}
