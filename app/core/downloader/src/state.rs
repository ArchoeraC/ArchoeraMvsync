// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// 全局单例状态（自 lib.rs 拆出）
//
// 戒律 13.2：登录态以 Rust 内部为准，Dart 仅注入。
// 本模块承载 GlobalState / TaskEntry / KugouState / 设备指纹，
// 以及 resolvers、metadata、ffi 共用的状态访问器与行为节流。
// ============================================================

use std::collections::{HashMap, VecDeque};
use std::os::raw::c_char;
use std::path::PathBuf;
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use once_cell::sync::Lazy;
use tokio::runtime::Handle;

use crate::crypto::kugou as kg;
use crate::memsec::MlockSecret;
use crate::models::*;

// ============================================================
// 全局单例状态（戒律 13.2：登录态以 Rust 内部为准，Dart 仅注入）
// ============================================================

pub(crate) struct KugouState {
    /// 设备 mid（init 随机生成；`archoera_downloader_set_identity` 注入后优先用注入值）
    pub(crate) mid: Option<String>,
    /// 真实 dfid（register_dev 获取；status=2 时置 None 触发重注册）
    pub(crate) dfid: Option<String>,
    /// 登录凭据（mlock 防 swap + zeroize 防残留；重赋值/登出自动清零）
    pub(crate) userid: MlockSecret,
    pub(crate) token: MlockSecret,
}

/// 下载器设备指纹（Dart 首次启动生成、prefs 持久化、FFI 注入）。
///
/// 隔离「全用户共享同一指纹」的群体风控聚类：不同用户 → 不同指纹；
/// 同一用户 → 指纹跨会话稳定（首次生成后不变）。字段全可空：
/// 未注入时回落进程随机（对齐 downloader-identity-plan §3.1）。
#[derive(Default, Clone, Debug, serde::Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub(crate) struct DownloaderIdentity {
    /// KG guid（随机 16 位大写字母数字）
    pub(crate) kg_guid: Option<String>,
    /// KG mid（= kg_calc_mid(kg_guid)；缺省时由 kg_guid 推导）
    pub(crate) kg_mid: Option<String>,
    /// NT deviceId（26 位大写 hex）
    pub(crate) nm_device_id: Option<String>,
    /// NT _ntes_nuid（32 位小写 hex）
    pub(crate) nm_nuid: Option<String>,
    /// NT osver（真实系统版本，Dart 生成；缺省回落硬编码旧值）
    pub(crate) osver: Option<String>,
}

pub(crate) struct GlobalState {
    pub(crate) runtime: Option<tokio::runtime::Runtime>,
    pub(crate) client: Option<reqwest::Client>,
    pub(crate) event_cb: Option<unsafe extern "C" fn(*mut c_char)>,
    pub(crate) root_dir: Option<PathBuf>,
    pub(crate) subdir_strategy: i32,
    pub(crate) max_concurrent: usize,
    pub(crate) kugou: KugouState,
    pub(crate) netease_cookie: Option<MlockSecret>,
    /// B 站会话 Cookie（SESSDATA 等；Dart 注入，会员/登录可见音轨解析用）。
    pub(crate) bilibili_cookie: Option<MlockSecret>,
    /// 设备指纹（Dart 注入；见 [DownloaderIdentity]）
    pub(crate) identity: DownloaderIdentity,
    /// 连续失败计数（HTTP/网络层；成功清零）→ 指数退避（downloader-identity-plan §3.3）
    pub(crate) consecutive_failures: u32,
    /// 请求频率窗口（每分钟请求上限，pacing）
    pub(crate) request_window: VecDeque<Instant>,
    pub(crate) tasks: HashMap<String, TaskEntry>,
    /// 当前占用并发槽的任务数（queued 不占槽）
    pub(crate) running: usize,
    /// 下载历史文件路径（v2：重启恢复；None = 不持久化）
    pub(crate) history_path: Option<PathBuf>,
    /// 全局限速（bytes/sec；0 = 不限速）
    pub(crate) max_speed: u64,
    /// 文件名模板（v2 可配置；占位符 {artist}/{title}/{album}）
    pub(crate) filename_template: String,
    /// 下载记录上限：finished（failed/canceled）条目超过该值淘汰最旧（默认 100）
    pub(crate) history_limit: usize,
    /// 任务序号（入队递增；用于按创建顺序淘汰最旧的 finished 记录）
    pub(crate) task_seq: u64,
}

impl Default for GlobalState {
    fn default() -> Self {
        Self {
            runtime: None,
            client: None,
            event_cb: None,
            root_dir: None,
            subdir_strategy: 0,
            max_concurrent: 3,
            kugou: KugouState {
                mid: None,
                dfid: None,
                userid: MlockSecret::new(),
                token: MlockSecret::new(),
            },
            netease_cookie: None,
            bilibili_cookie: None,
            identity: DownloaderIdentity::default(),
            consecutive_failures: 0,
            request_window: VecDeque::new(),
            tasks: HashMap::new(),
            running: 0,
            history_path: None,
            max_speed: 0,
            filename_template: "{artist} - {title}".to_string(),
            history_limit: 100,
            task_seq: 0,
        }
    }
}

pub(crate) struct TaskEntry {
    pub(crate) request: EnqueueRequest,
    pub(crate) dest_path: PathBuf,
    pub(crate) tmp_path: PathBuf,
    pub(crate) cancel: Arc<AtomicBool>,
    /// 暂停标志（v2）：运行中置位后在下一个 await 点退出并**保留** .tmp 供续传
    pub(crate) paused: Arc<AtomicBool>,
    pub(crate) phase: TaskPhase,
    /// 创建序号（入队递增；finished 记录超限时淘汰最旧）
    pub(crate) seq: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum TaskPhase {
    Queued,
    Resolving,
    Downloading,
    Paused,
    Done,
    Failed,
    Canceled,
}

pub(crate) static GLOBAL: Lazy<Mutex<GlobalState>> =
    Lazy::new(|| Mutex::new(GlobalState::default()));

// ============================================================
// resolvers 使用的全局状态访问器
// ============================================================

pub(crate) fn http_client() -> reqwest::Client {
    GLOBAL
        .lock()
        .unwrap()
        .client
        .clone()
        .expect("archoera_downloader_init not called")
}

pub(crate) fn kugou_mid() -> String {
    // mid 为空（未注入指纹 / 被 clear_identity 清除）时惰性生成会话随机值并写回，
    // 保证本次会话内稳定（模拟旧版「init 随机一次」行为；动态指纹开关开启路径）。
    let mut g = GLOBAL.lock().unwrap();
    match &g.kugou.mid {
        Some(m) => m.clone(),
        None => {
            let m = kg::kg_calc_mid(&kg::kg_random_string(16));
            g.kugou.mid = Some(m.clone());
            m
        }
    }
}

pub(crate) fn kugou_dfid() -> Option<String> {
    GLOBAL.lock().unwrap().kugou.dfid.clone()
}

pub(crate) fn set_kugou_dfid(dfid: Option<String>) {
    GLOBAL.lock().unwrap().kugou.dfid = dfid;
}

pub(crate) fn kugou_session() -> (String, String) {
    let g = GLOBAL.lock().unwrap();
    (
        g.kugou.userid.as_str().to_string(),
        g.kugou.token.as_str().to_string(),
    )
}

pub(crate) fn netease_cookie() -> Option<String> {
    GLOBAL
        .lock()
        .unwrap()
        .netease_cookie
        .as_ref()
        .map(|s| s.as_str().to_string())
}

/// B 站会话 Cookie（无登录态返回 None）。
pub(crate) fn bilibili_cookie() -> Option<String> {
    GLOBAL
        .lock()
        .unwrap()
        .bilibili_cookie
        .as_ref()
        .map(|s| s.as_str().to_string())
}

/// 设备指纹（resolvers 生成NT cookie / KG mid 时优先取注入值）
pub(crate) fn downloader_identity() -> DownloaderIdentity {
    GLOBAL.lock().unwrap().identity.clone()
}

// ============================================================
// 行为节流（downloader-identity-plan §3.3）：连续失败指数退避 +
// 抖动、请求频率 pacing——降低触发平台风控的频率聚类。
// ============================================================

/// 连续失败退避基数（ms）：base 300ms，指数 x2，封顶 5s。
const FAILURE_BACKOFF_BASE_MS: u64 = 300;
const FAILURE_BACKOFF_CAP_MS: u64 = 5000;
/// 请求频率上限（次/分钟）：窗口内达到上限后等待最旧请求滑出（防突发雪崩）。
const REQUEST_RATE_PER_MIN: usize = 60;
/// 频率窗口（秒）
const REQUEST_WINDOW_SECS: u64 = 60;

/// 连续失败计数清零（单次请求成功即视为恢复）。
pub(crate) fn reset_failures() {
    GLOBAL.lock().unwrap().consecutive_failures = 0;
}

/// 连续失败指数退避 + 随机抖动（±50%），在 HTTP 层错误后、下一次请求前调用。
/// 人类化节奏：连续失败间隔 0.3s → 0.6s → 1.2s → 2.4s → 4.8s（封顶）→ …。
pub(crate) async fn failure_backoff() {
    let n = {
        let mut g = GLOBAL.lock().unwrap();
        g.consecutive_failures = g.consecutive_failures.saturating_add(1);
        g.consecutive_failures
    };
    let exp = n.saturating_sub(1).min(4);
    let base = FAILURE_BACKOFF_BASE_MS.saturating_mul(1u64 << exp);
    let delay = base.min(FAILURE_BACKOFF_CAP_MS);
    let jitter = {
        use rand::RngExt;
        let mut rng = rand::rng();
        rng.random_range(0..=delay / 2)
    };
    tokio::time::sleep(Duration::from_millis(delay + jitter)).await;
}

/// 请求频率门：每分钟 [REQUEST_RATE_PER_MIN] 次；窗口满时等待最旧请求
/// 滑出窗口再放行。每次对外 HTTP 请求发起前调用（幂等；正常频率无感知）。
pub(crate) async fn request_pacing() {
    loop {
        let now = Instant::now();
        let wait = {
            let mut g = GLOBAL.lock().unwrap();
            let w = &mut g.request_window;
            while w
                .front()
                .is_some_and(|t| now.duration_since(*t).as_secs() >= REQUEST_WINDOW_SECS)
            {
                w.pop_front();
            }
            if w.len() < REQUEST_RATE_PER_MIN {
                w.push_back(now);
                0
            } else {
                // 最旧请求滑出窗口还需的时间（+随机抖动，避免集体同拍）
                use rand::RngExt;
                let elapsed = now.duration_since(*w.front().unwrap()).as_millis() as u64;
                let base = REQUEST_WINDOW_SECS * 1000;
                let mut jr = rand::rng();
                let jitter = jr.random_range(0..1000u64);
                base.saturating_sub(elapsed).saturating_add(jitter) as u64
            }
        };
        if wait == 0 {
            return;
        }
        tokio::time::sleep(Duration::from_millis(wait)).await;
    }
}

pub(crate) fn runtime_handle() -> Option<Handle> {
    GLOBAL
        .lock()
        .unwrap()
        .runtime
        .as_ref()
        .map(|rt| rt.handle().clone())
}
