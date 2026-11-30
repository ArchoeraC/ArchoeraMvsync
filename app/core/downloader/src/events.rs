// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// 事件推送 + 任务相位 + 统一日志器（自 lib.rs 拆出）
//
// 戒律 13.1：事件唯一机制是 init() 注册的 event_cb 直接调用（PUSH），
// 无任何事件队列/轮询。Dart `_handleEvent` 收到 ptr 后立即 free。
// ============================================================

use std::ffi::CString;
use std::os::raw::{c_char, c_int};
use std::sync::atomic::{AtomicUsize, Ordering};

use serde::Serialize;

use crate::state::{TaskPhase, GLOBAL};

// ============================================================
// 事件 JSON 协议（§12：Rust push → Dart pull-free）
// ============================================================

#[derive(Serialize)]
#[serde(
    tag = "type",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
pub(crate) enum DownloadEvent {
    Progress {
        task_id: String,
        received: u64,
        total: Option<u64>,
        speed: u64,
    },
    /// [title]/[artist]/[album] 为 v2.1 元数据增强后的结果（引擎自主寻找）
    Done {
        task_id: String,
        file_path: String,
        file_size: u64,
        actual_quality: String,
        title: String,
        artist: String,
        album: String,
    },
    Error {
        task_id: String,
        error: String,
        retryable: bool,
        stage: String,
    },
    Already {
        task_id: String,
        file_path: String,
    },
    State {
        task_id: String,
        from: String,
        to: String,
    },
}

// ============================================================
// 内部工具：推送事件回调（戒律 13.1：严禁事件队列，直接 call）
// ============================================================

pub(crate) fn push_event(event: &DownloadEvent) {
    let cb = GLOBAL.lock().unwrap().event_cb;
    let Some(cb) = cb else { return };
    let Ok(json) = serde_json::to_string(event) else {
        return;
    };
    let Ok(cstr) = CString::new(json) else { return };
    let ptr = cstr.into_raw();
    unsafe { cb(ptr) };
}

pub(crate) fn push_error(task_id: &str, msg: &str, retryable: bool, stage: &str) {
    push_event(&DownloadEvent::Error {
        task_id: task_id.to_string(),
        error: msg.to_string(),
        retryable,
        stage: stage.to_string(),
    });
}

pub(crate) fn set_phase(task_id: &str, to: TaskPhase) {
    let from = {
        let mut g = GLOBAL.lock().unwrap();
        let Some(t) = g.tasks.get_mut(task_id) else {
            return;
        };
        let from = t.phase;
        t.phase = to;
        from
    };
    push_event(&DownloadEvent::State {
        task_id: task_id.to_string(),
        from: phase_str(from).to_string(),
        to: phase_str(to).to_string(),
    });
}

pub(crate) fn phase_str(p: TaskPhase) -> &'static str {
    match p {
        TaskPhase::Queued => "queued",
        TaskPhase::Resolving => "resolving",
        TaskPhase::Downloading => "running",
        TaskPhase::Paused => "paused",
        TaskPhase::Done => "done",
        TaskPhase::Failed => "failed",
        TaskPhase::Canceled => "canceled",
    }
}

// ============================================================
// stderr 日志器：log::* 在未注册 logger 时是 no-op（此前 resolvers 的
// debug 日志全部不可见），注册后 `flutter run -d linux` 控制台即可看到
// Rust 下载引擎的日志（write_tags 失败、Kugou 档位降级原因等）。
//
// 统一日志：宿主（Dart）可经 archoera_downloader_set_log_sink 注入
// libarchoera_log 的 archoera_log_write 指针，Rust 日志即走统一格式/落盘；
// 未注入时回退 eprintln!。级别数值对齐 archoera_log.h：0..4。
// ============================================================

pub(crate) static LOGGER_ONCE: std::sync::Once = std::sync::Once::new();

/// 注入的日志 sink 函数指针（0 = 未注入）。参数：level, tag, message。
pub(crate) type LogSink = unsafe extern "C" fn(c_int, *const c_char, *const c_char);
pub(crate) static LOG_SINK: AtomicUsize = AtomicUsize::new(0);
/// 最小级别（低于此级别直接丢弃，避免无谓格式化）。
pub(crate) static LOG_MIN_LEVEL: AtomicUsize = AtomicUsize::new(1); // INFO

pub(crate) struct StderrLogger;

impl log::Log for StderrLogger {
    fn enabled(&self, _metadata: &log::Metadata<'_>) -> bool {
        true
    }
    fn log(&self, record: &log::Record<'_>) {
        let level: i32 = match record.level() {
            log::Level::Error => 3,
            log::Level::Warn => 2,
            log::Level::Info => 1,
            log::Level::Debug | log::Level::Trace => 0,
        };
        if (level as usize) < LOG_MIN_LEVEL.load(Ordering::Acquire) {
            return;
        }
        let raw = LOG_SINK.load(Ordering::Acquire);
        if raw != 0 {
            let sink: LogSink = unsafe { std::mem::transmute(raw) };
            let tag = CString::new(record.target());
            let msg = CString::new(format!("{}", record.args()));
            if let (Ok(t), Ok(m)) = (tag, msg) {
                unsafe { sink(level, t.as_ptr(), m.as_ptr()) };
                return;
            }
        }
        eprintln!("[downloader] {}: {}", record.level(), record.args());
    }
    fn flush(&self) {}
}
