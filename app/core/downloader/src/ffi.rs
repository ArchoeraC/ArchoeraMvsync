// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// §8.1 C ABI 导出（自 lib.rs 拆出）
//
// 戒律 13.1：严禁 poll_* 拉式接口，事件只经 event_cb 推送。
// 全部 `#[no_mangle] pub extern "C"` 符号保持在此模块，签名与错误码不变。
// ============================================================

use std::collections::HashSet;
use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_int, c_void};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use zeroize::Zeroizing;

use crate::crypto::kugou as kg;
use crate::events::{
    phase_str, push_error, push_event, DownloadEvent, StderrLogger, LOGGER_ONCE, LOG_MIN_LEVEL,
    LOG_SINK,
};
use crate::history::{cleanup_orphan_tmps, persist_history, prune_finished, HistoryFile};
use crate::memsec::MlockSecret;
use crate::models::*;
use crate::paths::compute_paths;
use crate::state::{DownloaderIdentity, KugouState, TaskEntry, TaskPhase, GLOBAL};
use crate::tasks::{redirect_target_allowed, spawn_task, MAX_DOWNLOAD_REDIRECTS};

/// 注入统一日志 sink（宿主 Dart 传入 libarchoera_log 的 archoera_log_write）。
/// fn_ptr=NULL 注销并回退 eprintln!。幂等；可在 init 前后调用。
#[no_mangle]
pub extern "C" fn archoera_downloader_set_log_sink(fn_ptr: *const c_void, min_level: c_int) {
    let lvl = if min_level < 0 {
        0usize
    } else {
        min_level as usize
    };
    LOG_MIN_LEVEL.store(lvl.min(4), Ordering::Release);
    LOG_SINK.store(fn_ptr as usize, Ordering::Release);
}

// ============================================================
// §8.1 C ABI 导出函数
// ============================================================

#[no_mangle]
pub extern "C" fn archoera_downloader_init(
    root_dir: *const c_char,
    subdir_strategy: c_int,
    max_concurrent: c_int,
    event_cb: *mut c_void,
    free_fn: *mut c_void,
) -> c_int {
    let _ = free_fn; // 保持签名兼容：事件/任务 id 的 C 字符串一律用 CString::from_raw 释放
    if root_dir.is_null() || event_cb.is_null() {
        return -1;
    }

    // 注册 stderr 日志器（幂等，仅首次生效）
    LOGGER_ONCE.call_once(|| {
        log::set_boxed_logger(Box::new(StderrLogger)).ok();
        log::set_max_level(log::LevelFilter::Debug);
    });
    let root_dir_str = match unsafe { CStr::from_ptr(root_dir) }.to_str() {
        Ok(s) => s.to_string(),
        Err(_) => return -2,
    };

    let rt = match tokio::runtime::Runtime::new() {
        Ok(r) => r,
        Err(_) => return -3,
    };

    let client = match reqwest::Client::builder()
        // 对齐 Dart HttpClient：仅 HTTP/1.1（KG 风控对 HTTP/2 请求返回空 data）
        .http1_only()
        // 重定向封顶 + 拒绝被 3xx 引到本机/内网（公网 CDN 的正常跨主机跳转不受影响）
        .redirect(reqwest::redirect::Policy::custom(|attempt| {
            if attempt.previous().len() >= MAX_DOWNLOAD_REDIRECTS
                || !redirect_target_allowed(attempt.url())
            {
                attempt.stop()
            } else {
                attempt.follow()
            }
        }))
        .build()
    {
        Ok(c) => c,
        Err(_) => return -4,
    };

    let mid = kg::kg_calc_mid(&kg::kg_random_string(16));

    let mut guard = GLOBAL.lock().unwrap();
    guard.runtime = Some(rt);
    guard.client = Some(client);
    guard.root_dir = Some(PathBuf::from(root_dir_str));
    guard.subdir_strategy = subdir_strategy;
    guard.max_concurrent = (max_concurrent.max(1)) as usize;
    guard.event_cb = Some(unsafe {
        std::mem::transmute::<*mut c_void, unsafe extern "C" fn(*mut c_char)>(event_cb)
    });
    guard.kugou.mid = Some(mid);
    guard.tasks.clear();
    guard.running = 0;
    0
}

/// 入队下载任务（§3.2 流程：去重 → already → 路径 → 并发槽分配）
#[no_mangle]
pub extern "C" fn archoera_downloader_enqueue(
    request_json: *const c_char,
    out_task_id: *mut *mut c_char,
) -> c_int {
    if request_json.is_null() || out_task_id.is_null() {
        return -1;
    }
    let req_str = match unsafe { CStr::from_ptr(request_json) }.to_str() {
        Ok(s) => s,
        Err(_) => return -2,
    };
    let request: EnqueueRequest = match serde_json::from_str(req_str) {
        Ok(r) => r,
        Err(_) => return -10,
    };

    match internal_enqueue(request) {
        Ok(task_id) => {
            let ctask = match CString::new(task_id) {
                Ok(c) => c,
                Err(_) => return -3,
            };
            unsafe {
                *out_task_id = ctask.into_raw();
            }
            0
        }
        Err(code) => code,
    }
}

fn internal_enqueue(request: EnqueueRequest) -> std::result::Result<String, c_int> {
    let (root_dir, strategy, template) = {
        let g = GLOBAL.lock().unwrap();
        (
            g.root_dir.clone(),
            g.subdir_strategy,
            g.filename_template.clone(),
        )
    };
    let root = root_dir.ok_or(-11)?; // 未 init

    let (mut dest, mut tmp) = compute_paths(&root, strategy, &template, &request);

    // ① 去重检查：同 trackId + 同目标路径的任务仍在进行中 → 直接返回已有 taskId
    {
        let g = GLOBAL.lock().unwrap();
        if let Some((tid, _)) = g.tasks.iter().find(|(_, t)| {
            (t.phase == TaskPhase::Queued
                || t.phase == TaskPhase::Resolving
                || t.phase == TaskPhase::Downloading)
                && t.request.track_id == request.track_id
                && t.dest_path == dest
        }) {
            return Ok(tid.clone());
        }
    }

    // 期望大小（用声明 sizes 的最高档判断"已完成"）
    let expected_size = request
        .extra
        .sizes
        .get(request.quality.quality_chain()[0])
        .copied();

    // ② 已完成去重：destPath 存在且 fsize == expected_size → already 事件
    if let Some(sz) = expected_size {
        if std::fs::metadata(&dest)
            .map(|m| m.len() == sz)
            .unwrap_or(false)
        {
            let task_id = uuid::Uuid::new_v4().to_string();
            push_event(&DownloadEvent::Already {
                task_id: task_id.clone(),
                file_path: dest.to_string_lossy().into_owned(),
            });
            return Ok(task_id);
        }
    }
    // 同名文件不覆盖：base 名已存在（大小不符）→ 换序号名，直到 tmp 也不冲突
    while dest.exists() {
        let (d2, t2) = compute_paths(&root, strategy, &template, &request);
        dest = d2;
        tmp = t2;
        break;
    }

    let task_id = uuid::Uuid::new_v4().to_string();
    let cancel = Arc::new(AtomicBool::new(false));
    let paused = Arc::new(AtomicBool::new(false));
    let mut g = GLOBAL.lock().unwrap();
    g.task_seq += 1;
    let seq = g.task_seq;
    g.tasks.insert(
        task_id.clone(),
        TaskEntry {
            request,
            dest_path: dest,
            tmp_path: tmp,
            cancel,
            paused,
            phase: TaskPhase::Queued,
            seq,
        },
    );

    // ③ 并发槽分配
    let need_start = if g.running < g.max_concurrent {
        g.running += 1;
        true
    } else {
        false
    };
    drop(g);

    push_event(&DownloadEvent::State {
        task_id: task_id.clone(),
        from: String::new(),
        to: if need_start { "resolving" } else { "queued" }.to_string(),
    });
    if need_start {
        spawn_task(task_id.clone());
    }
    persist_history();
    Ok(task_id)
}

/// 取消任务：置 cancel 标志（运行中在下一个 await 点退出并删 tmp）；
/// queued / paused 直接移除（paused 任务的 .tmp 一并删除）。
#[no_mangle]
pub extern "C" fn archoera_downloader_cancel(task_id: *const c_char) -> c_int {
    if task_id.is_null() {
        return -1;
    }
    let tid = match unsafe { CStr::from_ptr(task_id) }.to_str() {
        Ok(s) => s.to_string(),
        Err(_) => return -2,
    };
    let was_idle = {
        let mut g = GLOBAL.lock().unwrap();
        let Some(t) = g.tasks.get_mut(&tid) else {
            return -20;
        };
        let was_idle = t.phase == TaskPhase::Queued || t.phase == TaskPhase::Paused;
        t.cancel.store(true, Ordering::Relaxed);
        was_idle
    };
    if was_idle {
        let tmp = {
            let mut g = GLOBAL.lock().unwrap();
            g.tasks.remove(&tid).map(|t| t.tmp_path)
        };
        if let Some(t) = tmp {
            let _ = std::fs::remove_file(&t);
        }
        push_error(&tid, "canceled", false, "queued");
        persist_history();
    }
    0
}

/// 重试失败/已取消/已暂停任务：**复用原 taskId**（UI 任务状态机依赖 taskId 稳定）——
/// 相位重置为 queued，重置取消/暂停标志，按并发槽分配走一遍 resolving → downloading。
/// 已暂停任务恢复时 .tmp 存在 → 下载阶段自动断点续传。
#[no_mangle]
pub extern "C" fn archoera_downloader_retry(task_id: *const c_char) -> c_int {
    if task_id.is_null() {
        return -1;
    }
    let tid = match unsafe { CStr::from_ptr(task_id) }.to_str() {
        Ok(s) => s.to_string(),
        Err(_) => return -2,
    };
    match retry_internal(&tid) {
        Ok(()) => {
            persist_history();
            0
        }
        Err(code) => code,
    }
}

/// 内部重试（[archoera_downloader_retry] 与「全部开始」共用）。
fn retry_internal(tid: &str) -> std::result::Result<(), c_int> {
    let (from, need_start) = {
        let mut g = GLOBAL.lock().unwrap();
        let Some(t) = g.tasks.get_mut(tid) else {
            return Err(-20); // 任务不存在（已完成已移除 / 从未入队）
        };
        if t.phase != TaskPhase::Failed
            && t.phase != TaskPhase::Canceled
            && t.phase != TaskPhase::Paused
        {
            return Err(-21); // 任务仍在进行中，不允许重试
        }
        let from = phase_str(t.phase).to_string();
        t.phase = TaskPhase::Queued;
        t.cancel = Arc::new(AtomicBool::new(false));
        t.paused = Arc::new(AtomicBool::new(false));
        let need_start = if g.running < g.max_concurrent {
            g.running += 1;
            true
        } else {
            false
        };
        (from, need_start)
    };
    push_event(&DownloadEvent::State {
        task_id: tid.to_string(),
        from,
        to: if need_start { "resolving" } else { "queued" }.to_string(),
    });
    if need_start {
        spawn_task(tid.to_string());
    }
    Ok(())
}

/// §12.1 下载回退：把 Dart 播放管线预解析的 URL 注入指定任务并重试。
///
/// 复用原 taskId（UI 任务状态机依赖稳定），仅允许对 Failed/Canceled/Paused
/// 任务调用（与 [archoera_downloader_retry] 一致）。[resolved_json] 为
/// [`PreResolvedUrl`] 的 JSON。成功返回 0。
#[no_mangle]
pub extern "C" fn archoera_downloader_retry_with_url(
    task_id: *const c_char,
    resolved_json: *const c_char,
) -> c_int {
    if task_id.is_null() || resolved_json.is_null() {
        return -1;
    }
    let tid = match unsafe { CStr::from_ptr(task_id) }.to_str() {
        Ok(s) => s.to_string(),
        Err(_) => return -2,
    };
    let rstr = match unsafe { CStr::from_ptr(resolved_json) }.to_str() {
        Ok(s) => s,
        Err(_) => return -2,
    };
    let pre: PreResolvedUrl = match serde_json::from_str(rstr) {
        Ok(p) => p,
        Err(_) => return -10,
    };
    if pre.url.trim().is_empty() {
        return -11;
    }
    {
        let mut g = GLOBAL.lock().unwrap();
        let Some(t) = g.tasks.get_mut(&tid) else {
            return -20;
        };
        if !matches!(
            t.phase,
            TaskPhase::Failed | TaskPhase::Canceled | TaskPhase::Paused
        ) {
            return -21;
        }
        t.request.pre_resolved_url = Some(pre.url);
        t.request.pre_resolved_quality_key = pre.quality_key;
        t.request.pre_resolved_ext = pre.file_ext;
        t.request.pre_resolved_size = pre.size;
        t.request.pre_resolved_headers = pre.headers;
    }
    match retry_internal(&tid) {
        Ok(()) => {
            persist_history();
            0
        }
        Err(code) => code,
    }
}

/// 移除下载任务：立即从任务表删除（running/resolving 同时置取消标志，
/// 下载循环在下一个检查点退出）；删除其 .tmp 缓存；[delete_file] 为 true 时
/// **精确**删除该任务记录的目标文件（仅 dest_path 本身，不做模糊匹配/目录扫描）。
#[no_mangle]
pub extern "C" fn archoera_downloader_remove(task_id: *const c_char, delete_file: bool) -> c_int {
    if task_id.is_null() {
        return -1;
    }
    let tid = match unsafe { CStr::from_ptr(task_id) }.to_str() {
        Ok(s) => s.to_string(),
        Err(_) => return -2,
    };
    {
        let mut g = GLOBAL.lock().unwrap();
        let Some(t) = g.tasks.remove(&tid) else {
            return -20; // 任务不存在
        };
        t.cancel.store(true, Ordering::Relaxed);
        let _ = std::fs::remove_file(&t.tmp_path);
        if delete_file {
            let _ = std::fs::remove_file(&t.dest_path);
        }
    }
    persist_history();
    0
}

/// 一键清空下载任务：所有任务从任务表删除并清理 .tmp 缓存；
/// [delete_files] 为 true 时**精确**删除各任务记录的目标文件。
#[no_mangle]
pub extern "C" fn archoera_downloader_clear(delete_files: bool) -> c_int {
    {
        let mut g = GLOBAL.lock().unwrap();
        for (_, t) in g.tasks.drain() {
            t.cancel.store(true, Ordering::Relaxed);
            let _ = std::fs::remove_file(&t.tmp_path);
            if delete_files {
                let _ = std::fs::remove_file(&t.dest_path);
            }
        }
        g.running = 0;
    }
    persist_history();
    0
}

/// 全部暂停：queued 立即转 Paused；resolving/downloading 置暂停标志
/// （下载循环在下一个检查点退出并**保留** .tmp 供续传）。
#[no_mangle]
pub extern "C" fn archoera_downloader_pause_all() -> c_int {
    let mut switched = Vec::new();
    {
        let mut g = GLOBAL.lock().unwrap();
        let ids: Vec<String> = g.tasks.iter().map(|(id, _)| id.clone()).collect();
        for id in ids {
            let Some(t) = g.tasks.get_mut(&id) else {
                continue;
            };
            match t.phase {
                TaskPhase::Queued => {
                    t.phase = TaskPhase::Paused;
                    switched.push(id);
                }
                TaskPhase::Resolving | TaskPhase::Downloading => {
                    t.paused.store(true, Ordering::Relaxed);
                }
                _ => {}
            }
        }
    }
    for id in switched {
        push_event(&DownloadEvent::State {
            task_id: id,
            from: "queued".to_string(),
            to: "paused".to_string(),
        });
    }
    persist_history();
    0
}

/// 全部开始：恢复所有暂停任务（续传）并重试所有失败任务。
#[no_mangle]
pub extern "C" fn archoera_downloader_resume_all() -> c_int {
    let ids: Vec<String> = {
        let g = GLOBAL.lock().unwrap();
        g.tasks
            .iter()
            .filter(|(_, t)| matches!(t.phase, TaskPhase::Paused | TaskPhase::Failed))
            .map(|(id, _)| id.clone())
            .collect()
    };
    for id in ids {
        let _ = retry_internal(&id);
    }
    persist_history();
    0
}

/// 设置下载记录上限（finished 条目超过该值淘汰最旧；<=0 恢复默认 100）。
#[no_mangle]
pub extern "C" fn archoera_downloader_set_history_limit(limit: c_int) -> c_int {
    {
        let mut g = GLOBAL.lock().unwrap();
        g.history_limit = if limit > 0 { limit as usize } else { 100 };
    }
    prune_finished(); // 立即生效
    persist_history();
    0
}

/// 暂停任务（v2）：运行中在下一个 await 点退出并**保留 .tmp** 供恢复续传；
/// queued 直接置 Paused（不占并发槽）；resolving 置暂停标志。
#[no_mangle]
pub extern "C" fn archoera_downloader_pause(task_id: *const c_char) -> c_int {
    if task_id.is_null() {
        return -1;
    }
    let tid = match unsafe { CStr::from_ptr(task_id) }.to_str() {
        Ok(s) => s.to_string(),
        Err(_) => return -2,
    };
    {
        let mut g = GLOBAL.lock().unwrap();
        let Some(t) = g.tasks.get_mut(&tid) else {
            return -20;
        };
        match t.phase {
            TaskPhase::Queued => {
                t.phase = TaskPhase::Paused;
            }
            TaskPhase::Resolving | TaskPhase::Downloading => {
                // 置暂停标志；run_task 在下一个检查点置 Paused 相位
                t.paused.store(true, Ordering::Relaxed);
            }
            _ => return -21, // 非进行中（已完成/失败/已取消/已暂停）
        }
    }
    // queued → paused 是即时相位切换，同步推 state；running 由 run_task 推
    persist_history();
    0
}

/// 设置下载历史文件路径（重启恢复用；None 不持久化）。可多次调，覆盖上一次。
#[no_mangle]
pub extern "C" fn archoera_downloader_set_history_path(path: *const c_char) -> c_int {
    if path.is_null() {
        return -1;
    }
    let p = match unsafe { CStr::from_ptr(path) }.to_str() {
        Ok(s) => s.to_string(),
        Err(_) => return -2,
    };
    GLOBAL.lock().unwrap().history_path = Some(PathBuf::from(p));
    0
}

/// 设置全局限速（bytes/sec；0 = 不限速）。可多次调，立即生效。
#[no_mangle]
pub extern "C" fn archoera_downloader_set_max_speed(bytes_per_sec: i64) -> c_int {
    GLOBAL.lock().unwrap().max_speed = if bytes_per_sec > 0 {
        bytes_per_sec as u64
    } else {
        0
    };
    0
}

/// 设置文件名模板（占位符 {artist}/{title}/{album}；空串恢复默认）。
/// 只影响之后入队的任务，不回溯已有任务。
#[no_mangle]
pub extern "C" fn archoera_downloader_set_filename_template(template: *const c_char) -> c_int {
    if template.is_null() {
        return -1;
    }
    let t = match unsafe { CStr::from_ptr(template) }.to_str() {
        Ok(s) => s.to_string(),
        Err(_) => return -2,
    };
    let mut g = GLOBAL.lock().unwrap();
    g.filename_template = if t.trim().is_empty() {
        "{artist} - {title}".to_string()
    } else {
        t
    };
    0
}

/// 重启恢复：读 history_path 中的进行中任务，重建任务并续传；同时清理孤儿 .tmp。
/// 返回恢复的任务数；错误返回负错误码。
#[no_mangle]
pub extern "C" fn archoera_downloader_resume_from_history() -> c_int {
    let path = {
        let g = GLOBAL.lock().unwrap();
        match &g.history_path {
            Some(p) => p.clone(),
            None => return -30, // 未设置 history 路径
        }
    };
    let Ok(text) = std::fs::read_to_string(&path) else {
        return 0; // 无历史文件
    };
    let parsed: HistoryFile = match serde_json::from_str(&text) {
        Ok(h) => h,
        Err(_) => {
            let _ = std::fs::remove_file(&path);
            return 0;
        }
    };
    // 恢复后清空历史，避免重复恢复
    let _ = std::fs::write(&path, r#"{"version":1,"tasks":[]}"#);
    if parsed.tasks.is_empty() {
        return 0;
    }

    let mut recovered = 0i32;
    let mut kept_tmp: HashSet<PathBuf> = HashSet::new();

    for entry in parsed.tasks {
        let tmp = PathBuf::from(&entry.tmp_path);
        // dest = tmp 去掉 `.tmp` 后缀
        let mut dest = tmp.clone();
        dest.set_extension("");
        if dest.exists() {
            push_event(&DownloadEvent::Already {
                task_id: entry.task_id.clone(),
                file_path: dest.to_string_lossy().into_owned(),
            });
            continue;
        }
        kept_tmp.insert(tmp.clone());

        let mut g = GLOBAL.lock().unwrap();
        if g.tasks.contains_key(&entry.task_id) {
            continue;
        }
        g.task_seq += 1;
        let seq = g.task_seq;
        g.tasks.insert(
            entry.task_id.clone(),
            TaskEntry {
                // 历史里的 request 已剥离预解析字段（防御性再剥一次）
                request: entry.request.without_pre_resolved(),
                dest_path: dest,
                tmp_path: tmp,
                cancel: Arc::new(AtomicBool::new(false)),
                paused: Arc::new(AtomicBool::new(false)),
                phase: TaskPhase::Queued,
                seq,
            },
        );
        let need_start = g.running < g.max_concurrent;
        if need_start {
            g.running += 1;
        }
        drop(g);

        push_event(&DownloadEvent::State {
            task_id: entry.task_id.clone(),
            from: String::new(),
            to: if need_start { "resolving" } else { "queued" }.to_string(),
        });
        if need_start {
            spawn_task(entry.task_id.clone());
        }
        recovered += 1;
    }

    // 孤儿 .tmp 清理：rootDir 下不属于恢复集合的 .tmp 一律删除
    let root = GLOBAL.lock().unwrap().root_dir.clone();
    if let Some(root) = root {
        cleanup_orphan_tmps(&root, &kept_tmp);
    }
    persist_history();
    recovered
}

#[no_mangle]
pub extern "C" fn archoera_downloader_set_kugou_session(
    userid: *const c_char,
    token: *const c_char,
) -> c_int {
    if userid.is_null() || token.is_null() {
        return -1;
    }
    let uid = match unsafe { CStr::from_ptr(userid) }.to_str() {
        Ok(s) => Zeroizing::new(s.to_string()),
        Err(_) => return -2,
    };
    let tok = match unsafe { CStr::from_ptr(token) }.to_str() {
        Ok(s) => Zeroizing::new(s.to_string()),
        Err(_) => return -3,
    };
    let mut g = GLOBAL.lock().unwrap();
    g.kugou.userid.set(&uid);
    g.kugou.token.set(&tok);
    0
}

#[no_mangle]
pub extern "C" fn archoera_downloader_set_netease_cookie(cookie_header: *const c_char) -> c_int {
    if cookie_header.is_null() {
        return -1;
    }
    let ck = match unsafe { CStr::from_ptr(cookie_header) }.to_str() {
        Ok(s) => Zeroizing::new(s.to_string()),
        Err(_) => return -2,
    };
    let mut sec = MlockSecret::new();
    sec.set(&ck);
    let mut g = GLOBAL.lock().unwrap();
    g.netease_cookie = Some(sec);
    0
}

/// 注入 B 站会话 Cookie（`SESSDATA=...; bili_jct=...`）；空串 = 清除。
#[no_mangle]
pub extern "C" fn archoera_downloader_set_bilibili_cookie(cookie_header: *const c_char) -> c_int {
    if cookie_header.is_null() {
        return -1;
    }
    let ck = match unsafe { CStr::from_ptr(cookie_header) }.to_str() {
        Ok(s) => Zeroizing::new(s.to_string()),
        Err(_) => return -2,
    };
    let mut g = GLOBAL.lock().unwrap();
    if ck.trim().is_empty() {
        g.bilibili_cookie = None;
        return 0;
    }
    let mut sec = MlockSecret::new();
    sec.set(&ck);
    g.bilibili_cookie = Some(sec);
    0
}

/// 注入设备指纹（Dart 持久化的 downloaderIdentity JSON，见 [DownloaderIdentity]）。
///
/// 优先用注入值：KG mid 显式给 `kgMid` 直接用，否则由 `kgGuid` 推导；
/// NT deviceId/_ntes_nuid 由 resolvers 消费。未注入字段回落 init 随机值。
/// 幂等：可在 init 后随时调用，重复注入以最后一次为准。
#[no_mangle]
pub extern "C" fn archoera_downloader_set_identity(json: *const c_char) -> c_int {
    if json.is_null() {
        return -1;
    }
    let js = match unsafe { CStr::from_ptr(json) }.to_str() {
        Ok(s) => s,
        Err(_) => return -2,
    };
    let ident: DownloaderIdentity = match serde_json::from_str(js) {
        Ok(i) => i,
        Err(_) => return -3,
    };
    let mut g = GLOBAL.lock().unwrap();
    if let Some(mid) = &ident.kg_mid {
        g.kugou.mid = Some(mid.clone());
    } else if let Some(guid) = &ident.kg_guid {
        g.kugou.mid = Some(kg::kg_calc_mid(guid));
    }
    g.identity = ident;
    0
}

/// 清除已注入的设备指纹，回退旧版「每次启动随机」动态值行为（动态指纹开关）。
///
/// 与 [archoera_downloader_set_identity] 互补：清空 identity（NT cookie 各字段
/// 回落进程随机，见 resolvers::build_netease_cookie 的 unwrap_or_else 分支）并置
/// 空KG mid——下一次 [crate::state::kugou_mid] 惰性生成新的会话随机 mid（本会话内稳定）。
/// 幂等：重复调用无副作用；随后再次注入指纹（set_identity）立即恢复持久化行为。
#[no_mangle]
pub extern "C" fn archoera_downloader_clear_identity() -> c_int {
    let mut g = GLOBAL.lock().unwrap();
    g.identity = DownloaderIdentity::default();
    g.kugou.mid = None;
    0
}

/// 释放 Rust 分配的 C 字符串（task_id、回调事件 ptr 都要调）
#[no_mangle]
pub extern "C" fn archoera_downloader_free(ptr: *mut c_void) {
    if ptr.is_null() {
        return;
    }
    unsafe {
        let _ = CString::from_raw(ptr as *mut c_char);
    }
}

/// 销毁（App 退出）：abort 全部任务、Drop tokio Runtime、释放全局单例
#[no_mangle]
pub extern "C" fn archoera_downloader_destroy() {
    let mut g = GLOBAL.lock().unwrap();
    g.event_cb = None;
    g.kugou = KugouState {
        mid: None,
        dfid: None,
        userid: MlockSecret::new(),
        token: MlockSecret::new(),
    };
    g.netease_cookie = None;
    g.bilibili_cookie = None;
    g.tasks.clear();
    g.running = 0;
    g.root_dir = None;
    g.client = None;
    g.runtime = None; // Drop Runtime：取消所有在途任务
}

#[cfg(test)]
mod identity_tests {
    use super::*;
    use once_cell::sync::Lazy;
    use std::ffi::CString;
    use std::sync::Mutex;

    use crate::resolvers;
    use crate::state::kugou_mid;

    /// 三个用例共享全局 GLOBAL（并行会互相覆盖 identity）→ 串行执行。
    static IDENTITY_TEST_LOCK: Lazy<Mutex<()>> = Lazy::new(|| Mutex::new(()));

    fn set_identity_json(json: &str) -> i32 {
        let c = CString::new(json).unwrap();
        archoera_downloader_set_identity(c.as_ptr())
    }

    /// 注入值优先：KG mid / NT deviceId / _ntes_nuid 全部用注入值
    #[test]
    fn identity_injection_overrides_random() {
        let _g = IDENTITY_TEST_LOCK.lock().unwrap();
        set_identity_json(
            r#"{"kgGuid":"ABCDEFGHIJKLMNOP","kgMid":"1234567890","nmDeviceId":"ABCDEF0123456789ABCDEF0123","nmNuid":"aabbccddeeff00112233445566778899","osver":"Microsoft-Windows-10-Professional-build-22631-64bit"}"#,
        );
        assert_eq!(kugou_mid(), "1234567890");
        let cookie = resolvers::build_netease_cookie(None);
        assert!(
            cookie.contains("deviceId=ABCDEF0123456789ABCDEF0123"),
            "{cookie}"
        );
        assert!(
            cookie.contains("_ntes_nuid=aabbccddeeff00112233445566778899"),
            "{cookie}"
        );
        assert!(
            cookie.contains("osver=Microsoft-Windows-10-Professional-build-22631-64bit"),
            "{cookie}"
        );
    }

    /// kgMid 缺省时由 kgGuid 推导（kg_calc_mid）
    #[test]
    fn identity_mid_derived_from_guid() {
        let _g = IDENTITY_TEST_LOCK.lock().unwrap();
        set_identity_json(r#"{"kgGuid":"ABCDEFGHIJKLMNOP"}"#);
        assert_eq!(kugou_mid(), kg::kg_calc_mid("ABCDEFGHIJKLMNOP"));
    }

    /// 非法 JSON 拒绝（返回 -3），不破坏既有状态
    #[test]
    fn identity_invalid_json_rejected() {
        let _g = IDENTITY_TEST_LOCK.lock().unwrap();
        assert_eq!(set_identity_json("not-json"), -3);
        set_identity_json(r#"{"kgMid":"9876543210"}"#);
        assert_eq!(set_identity_json(""), -3);
        assert_eq!(kugou_mid(), "9876543210");
    }

    /// 动态指纹开关：clear 后回落会话随机（KG mid 惰性生成且会话内稳定；
    /// NT cookie 各字段回落进程随机），再注入恢复持久化指纹
    #[test]
    fn identity_clear_falls_back_to_random() {
        let _g = IDENTITY_TEST_LOCK.lock().unwrap();
        set_identity_json(
            r#"{"kgMid":"1234567890","nmDeviceId":"ABCDEF0123456789ABCDEF0123","nmNuid":"aabbccddeeff00112233445566778899","osver":"Microsoft-Windows-10-Professional-build-22631-64bit"}"#,
        );
        assert_eq!(kugou_mid(), "1234567890");

        // 清除 → 注入值不再生效
        archoera_downloader_clear_identity();
        let mid1 = kugou_mid();
        assert_ne!(mid1, "1234567890");
        // 会话内稳定：连续两次取 mid 相同（惰性生成只写回一次）
        assert_eq!(kugou_mid(), mid1);
        let cookie = resolvers::build_netease_cookie(None);
        assert!(
            !cookie.contains("deviceId=ABCDEF0123456789ABCDEF0123"),
            "{cookie}"
        );
        assert!(
            !cookie.contains("_ntes_nuid=aabbccddeeff00112233445566778899"),
            "{cookie}"
        );

        // 再次注入 → 立即恢复持久化指纹（开关关闭路径）
        set_identity_json(r#"{"kgMid":"1234567890"}"#);
        assert_eq!(kugou_mid(), "1234567890");
    }
}
