// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// §8 C ABI 导出 + 任务状态机 + 事件推送（戒律 13.1：严禁 poll_* 拉式接口）
//
// 事件推送唯一机制：init() 注册的 event_cb 函数指针直接调用（PUSH），
// 无任何事件队列/轮询。Dart `_handleEvent` 收到 ptr 后立即 free。
//
// 下载核心：reqwest bytes_stream chunk loop + tmp 文件 + fsync + 原子 rename
// （代码为本仓库自行编写）。
// ============================================================

pub mod crypto;
pub mod decrypt;
pub mod memsec;
pub mod metadata;
pub mod models;
pub mod qmc;
pub mod resolvers;
pub mod sanitize;
pub mod tag;

mod events;
mod ffi;
mod history;
mod paths;
mod state;
mod tasks;

pub use ffi::*;

pub(crate) use state::{
    bilibili_cookie, downloader_identity, failure_backoff, http_client, kugou_dfid, kugou_mid,
    kugou_session, netease_cookie, request_pacing, reset_failures, set_kugou_dfid,
};
