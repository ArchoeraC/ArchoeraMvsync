// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// 任务调度与下载执行（自 lib.rs 拆出）
//
// 下载核心：reqwest bytes_stream chunk loop + tmp 文件 + fsync + 原子 rename
// （代码为本仓库自行编写）。并发槽、单任务执行、断点续传、限速、暂停、
// 完整性判定与安全落盘都在本模块。
// ============================================================

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use futures::StreamExt;
use tokio::io::AsyncWriteExt;

use crate::decrypt;
use crate::events::{push_error, push_event, set_phase, DownloadEvent};
use crate::history::persist_history;
use crate::metadata;
use crate::models::*;
use crate::paths::compute_unique_dest;
use crate::resolvers::resolver_for;
use crate::state::{http_client, runtime_handle, TaskPhase, GLOBAL};
use crate::tag;

// ============================================================
// 并发槽 & 调度
// ============================================================

pub(crate) fn spawn_task(task_id: String) {
    let Some(handle) = runtime_handle() else {
        return;
    };
    let (request, cancel, paused, dest, tmp) = {
        let g = GLOBAL.lock().unwrap();
        let Some(t) = g.tasks.get(&task_id) else {
            return;
        };
        (
            t.request.clone(),
            t.cancel.clone(),
            t.paused.clone(),
            t.dest_path.clone(),
            t.tmp_path.clone(),
        )
    };
    let run = async move {
        run_task(&task_id, request, cancel, paused, dest, tmp).await;
        let _ = {
            let mut g = GLOBAL.lock().unwrap();
            g.running = g.running.saturating_sub(1);
        };
        pick_next();
    };
    handle.spawn(run);
}

/// 拉 queued 下一条进入 resolving（任何释放并发槽的路径都必须调用）
fn pick_next() {
    if runtime_handle().is_none() {
        return;
    }
    loop {
        let id = {
            let mut g = GLOBAL.lock().unwrap();
            if g.running >= g.max_concurrent {
                return;
            }
            let Some(id) = g
                .tasks
                .iter()
                .find(|(_, t)| t.phase == TaskPhase::Queued)
                .map(|(id, _)| id.clone())
            else {
                return;
            };
            g.tasks.get_mut(&id).unwrap().phase = TaskPhase::Resolving;
            g.running += 1;
            id
        };
        push_event(&DownloadEvent::State {
            task_id: id.clone(),
            from: "queued".to_string(),
            to: "resolving".to_string(),
        });
        spawn_task(id);
    }
}

// ============================================================
// 单任务执行：resolving → downloading → done/error（所有路径释放并发槽）
// ============================================================

async fn run_task(
    task_id: &str,
    request: EnqueueRequest,
    cancel: Arc<AtomicBool>,
    paused: Arc<AtomicBool>,
    dest: PathBuf,
    tmp: PathBuf,
) {
    set_phase(task_id, TaskPhase::Resolving);

    let client = http_client();

    // §12.1 下载回退：Dart 播放管线已预解析 URL（Rust 解析失败的兜底）时直接使用，
    // 跳过平台解析器；否则走 Rust 内部自研解析（正常路径，戒律 13.2）。
    let resolved = if let Some(url) = request
        .pre_resolved_url
        .as_deref()
        .map(str::trim)
        .filter(|u| !u.is_empty())
    {
        log::debug!(
            "fallback: use pre-resolved URL from playback pipeline quality_key={:?} ext={:?} url={}...",
            request.pre_resolved_quality_key,
            request.pre_resolved_ext,
            url.chars().take(90).collect::<String>()
        );
        ResolvedUrl {
            url: url.to_string(),
            quality_key: request
                .pre_resolved_quality_key
                .clone()
                .filter(|k| !k.is_empty())
                .unwrap_or_else(|| request.quality.quality_chain()[0].to_string()),
            file_ext: request
                .pre_resolved_ext
                .clone()
                .filter(|e| !e.is_empty())
                .unwrap_or_else(|| request.quality.guess_ext().to_string()),
            file_size: request.pre_resolved_size,
            extra_headers: request.pre_resolved_headers.clone(),
        }
    } else {
        let resolved_result = match resolver_for(request.source.as_str()) {
            Some(resolver) => resolver.resolve_play_url(&request, &cancel).await,
            // QM / Streaming / 未知音源：Rust 无自研解析 → 直接失败，
            // 交由 Dart 播放管线回退（§12.1）。
            None => Err(anyhow::anyhow!("error occurred while performing part of the operation")),
        };
        match resolved_result {
            Ok(r) => r,
            Err(e) => {
                set_phase(task_id, TaskPhase::Failed);
                if cancel.load(Ordering::Relaxed) {
                    push_error(task_id, "canceled", false, "resolving");
                } else {
                    push_error(task_id, &e.to_string(), true, "resolving");
                }
                persist_history();
                return;
            }
        }
    };
    if cancel.load(Ordering::Relaxed) {
        set_phase(task_id, TaskPhase::Failed);
        push_error(task_id, "canceled", false, "resolving");
        persist_history();
        return;
    }
    // resolving 期间被暂停 → 置 Paused（保留 .tmp 供恢复续传）
    if paused.load(Ordering::Relaxed) {
        set_phase(task_id, TaskPhase::Paused);
        persist_history();
        return;
    }

    set_phase(task_id, TaskPhase::Downloading);

    // 实际命中档位与请求档位不同（音质降级）时，扩展名跟随实际内容，
    // 避免「无损」降级后 .flac 文件里是 mp3（原版由 declaredFormat 保证一致）。
    let (mut dest, tmp) = if resolved.file_ext.eq_ignore_ascii_case(
        &dest
            .extension()
            .map(|e| e.to_string_lossy().into_owned())
            .unwrap_or_default(),
    ) {
        (dest, tmp)
    } else {
        let new_dest = compute_unique_dest(&dest, &resolved.file_ext);
        let new_tmp = PathBuf::from(format!("{}.tmp", new_dest.to_string_lossy()));
        // 同步 TaskEntry（persist_history / 取消清理依赖 dest/tmp 一致性）
        if let Some(t) = GLOBAL.lock().unwrap().tasks.get_mut(task_id) {
            t.dest_path = new_dest.clone();
            t.tmp_path = new_tmp.clone();
        }
        (new_dest, new_tmp)
    };
    log::debug!(
        "resolve done: quality_key={} file_ext={} -> dest={}",
        resolved.quality_key,
        resolved.file_ext,
        dest.display()
    );

    match download_to_file(&client, &resolved, &dest, &tmp, &cancel, &paused, task_id).await {
        Ok(size) => {
            let ext_hint = dest.extension().and_then(|e| e.to_str()).map(str::to_owned);
            match decrypt_container_file(&dest, ext_hint.as_deref()) {
                Ok(Some(new_path)) => dest = new_path,
                Ok(None) => {}
                Err(e) => log::warn!("process failed: {} err={e}", dest.display()),
            }
            // v2.1：下载完成后自主寻找元数据（内嵌标签 + 平台 API）并写完整标签
            // （标签/封面/歌词），best-effort 不阻断下载。enrich 在 rename 落盘后
            // 执行，保证读到的即最终文件。
            let enriched = metadata::enrich_file(&client, &request, &dest).await;
            if let Err(e) = tag::write_tags(
                &dest,
                &tag::TagContent {
                    title: &enriched.title,
                    artist: &enriched.artist,
                    album: &enriched.album,
                    lyrics: enriched.lyrics.as_deref(),
                    cover: enriched
                        .cover
                        .as_ref()
                        .map(|(data, mime)| (data.as_slice(), mime.as_str())),
                },
            ) {
                log::warn!(
                    "write tags failed (download continues): {} title={} artist={} album={} has_lyrics={} has_artwork={} err={e}",
                    dest.display(),
                    enriched.title,
                    enriched.artist,
                    enriched.album,
                    enriched.lyrics.is_some(),
                    enriched.cover.is_some(),
                );
            } else {
                log::debug!("tags written: {}", dest.display());
            }
            set_phase(task_id, TaskPhase::Done);
            let _ = {
                let mut g = GLOBAL.lock().unwrap();
                g.tasks.remove(task_id)
            };
            push_event(&DownloadEvent::Done {
                task_id: task_id.to_string(),
                file_path: dest.to_string_lossy().into_owned(),
                file_size: size,
                actual_quality: resolved.quality_key,
                title: enriched.title,
                artist: enriched.artist,
                album: enriched.album,
            });
        }
        Err(e) => {
            if e.paused {
                // 暂停：保留 .tmp 供恢复续传，相位落 Paused（不发 error）
                set_phase(task_id, TaskPhase::Paused);
                persist_history();
                return;
            }
            // 失败相位必须先落（retry 依赖 phase == Failed/Canceled/Paused 判断）
            set_phase(task_id, TaskPhase::Failed);
            if e.cancel {
                push_error(task_id, "canceled", false, "downloading");
            } else {
                push_error(task_id, &e.msg, true, "downloading");
            }
        }
    }
    persist_history();
}

struct DownloadError {
    msg: String,
    cancel: bool,
    /// true = 暂停退出（保留 .tmp 供续传；不会推送 error，由调用方置 Paused 相位）
    paused: bool,
}

fn max_speed_bytes() -> Option<u64> {
    let v = GLOBAL.lock().unwrap().max_speed;
    if v == 0 {
        None
    } else {
        Some(v)
    }
}

/// 下载请求最大重定向跳数：超过即停（避免被无休止 3xx 拖住）。
pub(crate) const MAX_DOWNLOAD_REDIRECTS: usize = 5;

/// 重定向目标是否允许（客户端侧防御纵深）：仅 http(s)、必须有主机，且
/// - 主机是 IP 字面量时必须是公网地址（拒绝回环 / 私网 / 链路本地 / 未指定 / 组播 /
///   IPv6 唯一本地）；
/// - 主机名不得是本机或常见内网名（localhost / .localhost / .local / .internal / .lan）。
///
/// 只拦字面量与常见内网名，**不做 DNS 解析**（重定向判定在同步回调里，域名解析到私网
/// 无法在此同步获知）；足以挡掉「3xx 直接指向本机端口 / 内网字面量」这类最直白的引渡，
/// 且不会误伤公网 CDN 的正常跨主机跳转。
pub(crate) fn redirect_target_allowed(url: &reqwest::Url) -> bool {
    let scheme = url.scheme();
    if scheme != "https" && scheme != "http" {
        return false;
    }
    let Some(raw_host) = url.host_str() else {
        return false;
    };
    let host = raw_host
        .trim_matches(|c| c == '[' || c == ']')
        .to_ascii_lowercase();
    if host.is_empty() {
        return false;
    }
    if let Ok(ip) = host.parse::<std::net::IpAddr>() {
        return is_public_ip(ip);
    }
    if host == "localhost" {
        return false;
    }
    !HOST_SUFFIX_BLOCKLIST.iter().any(|s| host.ends_with(s))
}

/// 主机名黑名单后缀（对齐服务端 OutboundUrlGuard 的内网名口径）。
const HOST_SUFFIX_BLOCKLIST: [&str; 5] = [".localhost", ".local", ".internal", ".lan", ".home"];

/// 地址是否为公网可访问（回环 / 私网 / 链路本地 / 未指定 / 组播 / 保留段一律 false）。
fn is_public_ip(ip: std::net::IpAddr) -> bool {
    match ip {
        std::net::IpAddr::V4(v4) => {
            let o = v4.octets();
            !(v4.is_loopback()
                || v4.is_private()
                || v4.is_link_local()
                || v4.is_unspecified()
                || v4.is_broadcast()
                || v4.is_multicast()
                || o[0] == 0
                || (o[0] == 100 && (64..=127).contains(&o[1])))
        }
        std::net::IpAddr::V6(v6) => {
            !(v6.is_loopback()
                || v6.is_unspecified()
                || v6.is_multicast()
                // IPv6 唯一本地地址 fc00::/7
                || (v6.segments()[0] & 0xfe00) == 0xfc00)
        }
    }
}

/// 流式下载：HTTP GET → tmpPath → fsync → 原子 rename（参考 download-engine）
///
/// v2 增强：
/// - **断点续传**：tmpPath 已存在 → 带 `Range: bytes=<len>-` 请求；服务器返回 206
///   则以追加模式续写，received 从已有字节起算；服务器忽略 Range（200）则从头重写。
/// - **限速**：读入全局限速值，按窗口累计字节数 sleep 到目标耗时。
/// - **暂停**：paused 标志置位后在下一个 await 点退出，**保留 .tmp**（供恢复续传）。
async fn download_to_file(
    client: &reqwest::Client,
    resolved: &ResolvedUrl,
    dest: &PathBuf,
    tmp: &PathBuf,
    cancel: &AtomicBool,
    paused: &AtomicBool,
    task_id: &str,
) -> std::result::Result<u64, DownloadError> {
    // 已存在的 .tmp → 尝试断点续传。
    // SEC-33：用 symlink_metadata 不跟随链接；仅「普通文件」可续传。若为符号链接 /
    // 目录 / 其它非普通文件（下载目录可能被预置同名链接），删除后按全新下载处理，
    // 宁可丢一次续传也不顺着链接写到目录外。
    let existing = match tokio::fs::symlink_metadata(tmp).await {
        Ok(m) if m.file_type().is_file() => m.len(),
        Ok(_) => {
            let _ = tokio::fs::remove_file(tmp).await;
            0
        }
        Err(_) => 0,
    };

    let mut req = client.get(&resolved.url).timeout(Duration::from_secs(30));
    if existing > 0 {
        req = req.header(reqwest::header::RANGE, format!("bytes={existing}-"));
    }
    for (k, v) in &resolved.extra_headers {
        req = req.header(k, v);
    }
    let resp = match req.send().await {
        Ok(r) => r,
        Err(e) => {
            return Err(DownloadError {
                msg: format!("download request failed: {e}"),
                cancel: false,
                paused: false,
            })
        }
    };
    let status = resp.status();
    if !status.is_success() {
        return Err(DownloadError {
            msg: format!("download HTTP {status}"),
            cancel: false,
            paused: false,
        });
    }
    // resume 判定：206 Partial Content（服务器接受 Range）
    let resume = existing > 0 && status == reqwest::StatusCode::PARTIAL_CONTENT;
    // http_len：HTTP 头声明的本次响应体长度。必须在 `resp.bytes_stream()` 按值消费
    // resp 之前取出——既用于进度 total，也用于落盘前的完整性判定（Bug B）。
    let http_len = resp.content_length();
    // total：206 时 content-length 是剩余量，需加上已有字节；缺失时回落声明大小仅用于进度展示。
    let total = match http_len {
        Some(cl) if resume => Some(existing + cl),
        Some(cl) => Some(cl),
        None => resolved.file_size,
    };

    if let Some(parent) = dest.parent() {
        let _ = tokio::fs::create_dir_all(parent).await;
    }
    let mut file = if resume {
        match open_tmp_file(tmp, true).await {
            Ok(f) => f,
            Err(e) => {
                return Err(DownloadError {
                    msg: format!("open temp file failed: {e}"),
                    cancel: false,
                    paused: false,
                })
            }
        }
    } else {
        // 非续传：清掉可能残留的 .tmp 后以 create_new 重建（清残留链接/文件，避免 EEXIST）
        match open_tmp_file_fresh(tmp).await {
            Ok(f) => f,
            Err(e) => {
                return Err(DownloadError {
                    msg: format!("create temp file failed: {e}"),
                    cancel: false,
                    paused: false,
                })
            }
        }
    };

    let mut stream = resp.bytes_stream();
    let mut received: u64 = if resume { existing } else { 0 };
    let mut last_push = Instant::now();
    let mut last_received = received;
    let mut pushed_any = false;
    // 限速窗口：窗口内累计字节 / 窗口耗时 = 实际速度，超限则 sleep 补齐
    let mut window_start = Instant::now();
    let mut window_bytes: u64 = 0;

    loop {
        if paused.load(Ordering::Relaxed) {
            drop(file);
            // 保留 .tmp，返回 paused 退出（run_task 置 Paused 相位，不推 error）
            return Err(DownloadError {
                msg: "paused".to_string(),
                cancel: false,
                paused: true,
            });
        }
        if cancel.load(Ordering::Relaxed) {
            drop(file);
            let _ = tokio::fs::remove_file(tmp).await;
            return Err(DownloadError {
                msg: "canceled".to_string(),
                cancel: true,
                paused: false,
            });
        }
        let chunk = match tokio::time::timeout(Duration::from_secs(30), stream.next()).await {
            Err(_) => {
                drop(file);
                return Err(DownloadError {
                    msg: "read timeout".to_string(),
                    cancel: false,
                    paused: false,
                });
            }
            Ok(None) => break,
            Ok(Some(Err(e))) => {
                drop(file);
                return Err(DownloadError {
                    msg: format!("stream read error: {e}"),
                    cancel: false,
                    paused: false,
                });
            }
            Ok(Some(Ok(c))) => c,
        };
        if let Err(e) = file.write_all(&chunk).await {
            drop(file);
            return Err(DownloadError {
                msg: format!("write file failed: {e}"),
                cancel: false,
                paused: false,
            });
        }
        received += chunk.len() as u64;
        // 限速（bytes/sec；0 = 不限速）：目标耗时 = 窗口累计字节 / 限速值
        window_bytes += chunk.len() as u64;
        if let Some(limit) = max_speed_bytes() {
            let elapsed = window_start.elapsed();
            let target = Duration::from_secs_f64(window_bytes as f64 / limit as f64);
            if elapsed < target {
                tokio::time::sleep(target - elapsed).await;
            } else if elapsed > target.saturating_mul(2) {
                // 速度远低于限速（网络慢/上游受限）→ 重置窗口，避免长时间 sleep 补偿
                window_start = Instant::now();
                window_bytes = 0;
            }
        }
        // 进度节流 ≥500ms（Rust 侧，戒律 13.1：非轮询）；附带实时速度
        if !pushed_any || last_push.elapsed() >= Duration::from_millis(500) {
            pushed_any = true;
            let dt = last_push.elapsed().as_secs_f64().max(0.1);
            let speed = ((received - last_received) as f64 / dt) as u64;
            last_push = Instant::now();
            last_received = received;
            push_event(&DownloadEvent::Progress {
                task_id: task_id.to_string(),
                received,
                total,
                speed,
            });
        }
    }

    // 落盘前完整性判定（Bug B）：服务器声明了长度时必须「实收 == 期望」，否则删除 .tmp
    // 并报错，绝不把截断文件 fsync + rename 落盘。http_len 缺失（分块传输/未声明长度）
    // 时无法判定，跳过。期望值续传时为 existing + cl（已含续传前字节），否则为 cl。
    let expected = http_len.map(|cl| if resume { existing + cl } else { cl });
    if let Err(msg) = check_completed(received, expected) {
        drop(file);
        let _ = tokio::fs::remove_file(tmp).await;
        return Err(DownloadError {
            msg,
            cancel: false,
            paused: false,
        });
    }

    // fsync + 原子落盘（戒律 13.3：不留下半写文件）
    if let Err(e) = file.sync_all().await {
        drop(file);
        let _ = tokio::fs::remove_file(tmp).await;
        return Err(DownloadError {
            msg: format!("fsync failed: {e}"),
            cancel: false,
            paused: false,
        });
    }
    drop(file);
    // 优先 rename（同盘原子）；跨盘（EXDEV）失败时 copy + fsync + remove 兜底
    if let Err(e) = finalize_file(tmp, dest).await {
        let _ = tokio::fs::remove_file(tmp).await;
        return Err(DownloadError {
            msg: format!("persist failed (rename/copy fallback): {e}"),
            cancel: false,
            paused: false,
        });
    }
    Ok(received)
}

/// 打开下载临时文件（SEC-33 安全语义）：
/// - 新建：`create_new`（`O_CREAT|O_EXCL`）——已存在同名（含符号链接、竞态新建）直接失败，绝不跟随；
/// - 续传：`append` + `O_NOFOLLOW`——链接路径打开即失败（`ELOOP`）。
/// `O_NOFOLLOW` 仅 Unix 生效；Windows 创建符号链接默认需特权，风险面较小。
async fn open_tmp_file(tmp: &PathBuf, append: bool) -> std::io::Result<tokio::fs::File> {
    let mut opts = tokio::fs::OpenOptions::new();
    opts.write(true);
    if append {
        opts.append(true);
    } else {
        opts.create_new(true);
    }
    set_nofollow(&mut opts);
    opts.open(tmp).await
}

/// 打开一个全新的下载临时文件（SEC-33 安全语义 + Bug A 自愈）：
/// 先 `remove_file` 清掉可能残留的 `.tmp`，再以 `create_new` 新建。
///
/// 为什么必须先 remove：`open_tmp_file(tmp, false)` 用 `O_CREAT|O_EXCL`，对**已存在**路径
/// 直接返回 `EEXIST`。残留来源有二——`resume=false` 但 `.tmp` 是普通文件（服务器忽略
/// Range 返回 200）、或残留 0 字节 `.tmp`；此时若不自愈，任务会一直报「创建临时文件失败」。
/// `remove_file`（unlink）只删除链接本身、**不跟随**符号链接，随后 `create_new` 仍保持
/// 「绝不打开已存在路径」的语义（Windows 无 `O_NOFOLLOW` 也安全）。
async fn open_tmp_file_fresh(tmp: &PathBuf) -> std::io::Result<tokio::fs::File> {
    match tokio::fs::remove_file(tmp).await {
        Ok(()) => {}
        // 本就不存在 → 正常路径，无需自愈
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(e),
    }
    open_tmp_file(tmp, false).await
}

/// 下载完整性判定（纯函数，Bug B）：服务器声明了期望长度时，实收字节必须与之相等；
/// `expected` 为 `None`（未声明长度，无法判定）时直接通过。
/// 返回 `Err` 时携带「下载不完整: 实收/期望 字节」文案，供上层删除 .tmp 并报错。
fn check_completed(received: u64, expected: Option<u64>) -> std::result::Result<(), String> {
    match expected {
        Some(exp) if received != exp => Err(format!("incomplete download: {received}/{exp} bytes")),
        _ => Ok(()),
    }
}

/// 跳过符号链接（Unix `O_NOFOLLOW`；其它平台 no-op）。
fn set_nofollow(opts: &mut tokio::fs::OpenOptions) {
    #[cfg(unix)]
    opts.custom_flags(libc::O_NOFOLLOW);
    #[cfg(not(unix))]
    let _ = opts;
}

/// 临时文件 → 目标文件：先尝试原子 rename；跨盘失败则 copy → fsync → remove 兜底。
///
/// SEC-33：rename 前拒绝「目标为目录 / 符号链接」——rename 本身替换链接是安全的，
/// 但 copy 兜底用 `File::create` 会**跟随**已存在的符号链接写到链接指向处；因此统一在
/// 入口拒绝，copy 时再叠加 `O_NOFOLLOW` 覆盖竞态。
async fn finalize_file(tmp: &PathBuf, dest: &PathBuf) -> std::io::Result<()> {
    if let Ok(m) = tokio::fs::symlink_metadata(dest).await {
        let ft = m.file_type();
        if ft.is_dir() || ft.is_symlink() {
            return Err(std::io::Error::new(
                std::io::ErrorKind::AlreadyExists,
                "dest path is a directory or symlink, refusing to write",
            ));
        }
    }
    match tokio::fs::rename(tmp, dest).await {
        Ok(()) => Ok(()),
        Err(_) => {
            let mut src = tokio::fs::File::open(tmp).await?;
            let mut opts = tokio::fs::OpenOptions::new();
            opts.write(true).create(true).truncate(true);
            set_nofollow(&mut opts);
            let mut out = opts.open(dest).await?;
            tokio::io::copy(&mut src, &mut out).await?;
            out.sync_all().await?;
            drop(out);
            tokio::fs::remove_file(tmp).await?;
            Ok(())
        }
    }
}

fn decrypt_container_file(
    path: &std::path::Path,
    ext_hint: Option<&str>,
) -> anyhow::Result<Option<PathBuf>> {
    let data = std::fs::read(path)?;
    let looks_encrypted =
        decrypt::is_ncm(&data) || ext_hint.map(decrypt::is_qmc_ext).unwrap_or(false);
    if !looks_encrypted {
        return Ok(None);
    }
    let (plain, ext) = decrypt::decrypt_container(&data, ext_hint)?;
    let final_path = if ext.is_empty() || path.extension().and_then(|e| e.to_str()) == Some(&ext) {
        std::fs::write(path, &plain)?;
        path.to_path_buf()
    } else {
        let new_path = path.with_extension(&ext);
        std::fs::write(&new_path, &plain)?;
        let _ = std::fs::remove_file(path);
        new_path
    };
    log::info!(
        "process done: {} -> {} ({} -> {} bytes)",
        path.display(),
        final_path.display(),
        data.len(),
        plain.len()
    );
    Ok(Some(final_path))
}

#[cfg(test)]
mod finalize_tests {
    use super::finalize_file;
    use std::path::PathBuf;

    fn unique_dir(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!(
            "archoera-dl-test-{tag}-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    /// 普通场景：tmp 原子 rename 到不存在的 dest。
    #[tokio::test]
    async fn finalize_renames_normal_file() {
        let d = unique_dir("rename");
        let tmp = d.join("a.tmp");
        let dest = d.join("a.mp3");
        std::fs::write(&tmp, b"hello").unwrap();
        finalize_file(&tmp, &dest).await.unwrap();
        assert_eq!(std::fs::read(&dest).unwrap(), b"hello");
        assert!(!tmp.exists());
        let _ = std::fs::remove_dir_all(&d);
    }

    /// SEC-33：dest 为符号链接时必须拒绝，绝不跟随链接覆盖链接指向的文件。
    #[cfg(unix)]
    #[tokio::test]
    async fn finalize_rejects_symlink_dest() {
        let d = unique_dir("symlink");
        let tmp = d.join("a.tmp");
        let victim = d.join("victim.txt");
        let dest = d.join("a.mp3");
        std::fs::write(&tmp, b"new").unwrap();
        std::fs::write(&victim, b"sacred").unwrap();
        std::os::unix::fs::symlink(&victim, &dest).unwrap();

        let err = finalize_file(&tmp, &dest).await.unwrap_err();
        assert_eq!(err.kind(), std::io::ErrorKind::AlreadyExists);
        // 链接指向的文件未被改写，tmp 保留
        assert_eq!(std::fs::read(&victim).unwrap(), b"sacred");
        assert!(tmp.exists());
        let _ = std::fs::remove_dir_all(&d);
    }

    /// SEC-33：dest 为目录时拒绝。
    #[tokio::test]
    async fn finalize_rejects_dir_dest() {
        let d = unique_dir("dir");
        let tmp = d.join("a.tmp");
        let dest = d.join("subdir");
        std::fs::write(&tmp, b"new").unwrap();
        std::fs::create_dir(&dest).unwrap();
        assert!(finalize_file(&tmp, &dest).await.is_err());
        let _ = std::fs::remove_dir_all(&d);
    }

    /// SEC-33：预置的符号链接 .tmp 不得被跟随写入。
    #[cfg(unix)]
    #[tokio::test]
    async fn open_tmp_file_rejects_symlink() {
        let d = unique_dir("tmpsymlink");
        let victim = d.join("victim.txt");
        let tmp = d.join("a.tmp");
        std::fs::write(&victim, b"sacred").unwrap();
        std::os::unix::fs::symlink(&victim, &tmp).unwrap();

        // 新建（非续传）：create_new 命中已存在链接 → 失败，且不跟随
        assert!(super::open_tmp_file(&tmp, false).await.is_err());
        // 续传：O_NOFOLLOW 命中链接 → 失败
        assert!(super::open_tmp_file(&tmp, true).await.is_err());
        assert_eq!(std::fs::read(&victim).unwrap(), b"sacred");
        let _ = std::fs::remove_dir_all(&d);
    }
}

#[cfg(test)]
mod download_integrity_tests {
    use super::{check_completed, open_tmp_file_fresh, redirect_target_allowed};
    use std::path::PathBuf;

    fn unique_dir(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!(
            "archoera-dl-integ-{tag}-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    /// Bug A：残留的普通 `.tmp` 必须被清理后重建（返回 Ok 且长度为 0），
    /// 不能因 `create_new` 命中已存在路径而 `EEXIST`。
    #[tokio::test]
    async fn open_tmp_file_fresh_truncates_existing() {
        let d = unique_dir("fresh");
        let tmp = d.join("a.tmp");
        std::fs::write(&tmp, b"stale-bytes").unwrap();

        let f = open_tmp_file_fresh(&tmp).await.unwrap();
        drop(f);
        // 路径仍存在，但已被清空（以 create_new 重建的普通文件）
        assert_eq!(std::fs::metadata(&tmp).unwrap().len(), 0);
        assert!(std::fs::symlink_metadata(&tmp)
            .unwrap()
            .file_type()
            .is_file());
        let _ = std::fs::remove_dir_all(&d);
    }

    /// Bug A + SEC-33：`tmp` 是指向 victim 的符号链接时，fresh 只 unlink 链接本身，
    /// victim 内容不被改写，且重建后的 tmp 是普通文件（非链接）。
    #[cfg(unix)]
    #[tokio::test]
    async fn open_tmp_file_fresh_replaces_symlink_without_following() {
        let d = unique_dir("freshlink");
        let victim = d.join("victim.txt");
        let tmp = d.join("a.tmp");
        std::fs::write(&victim, b"sacred").unwrap();
        std::os::unix::fs::symlink(&victim, &tmp).unwrap();

        let f = open_tmp_file_fresh(&tmp).await.unwrap();
        drop(f);
        assert_eq!(std::fs::read(&victim).unwrap(), b"sacred");
        let m = std::fs::symlink_metadata(&tmp).unwrap();
        assert!(m.file_type().is_file());
        assert!(!m.file_type().is_symlink());
        let _ = std::fs::remove_dir_all(&d);
    }

    /// Bug B：完整性判定纯函数的两种情况——声明长度须严格一致，缺失长度则无法判定放行。
    #[test]
    fn check_completed_matches_length_or_skips() {
        // 声明长度且实收一致 → 通过
        assert!(check_completed(100, Some(100)).is_ok());
        // 声明长度但截断 → 报「下载不完整」
        let err = check_completed(60, Some(100)).unwrap_err();
        assert!(err.contains("incomplete download"), "{err}");
        assert!(err.contains("60/100"), "{err}");
        // 多收（理论上不该发生）同样视为不一致
        assert!(check_completed(101, Some(100)).is_err());
        // 未声明长度 → 无法判定，放行
        assert!(check_completed(60, None).is_ok());
    }

    /// 重定向目标只放行公网 http(s)，挡掉回环 / 私网 / 链路本地 / 内网名。
    #[test]
    fn redirect_target_blocks_local_and_private() {
        let ok = |s: &str| redirect_target_allowed(&reqwest::Url::parse(s).unwrap());

        // 公网（域名 + 公网 IP）放行
        assert!(ok("https://cdn.example.com/song.flac"));
        assert!(ok("http://aqqmusic.tc.qq.com/M500.mp3"));
        assert!(ok("https://8.8.8.8/x"));
        assert!(ok("https://[2001:4860:4860::8888]/x"));

        // 回环 / 私网 / 链路本地 / 未指定（IPv4）
        assert!(!ok("http://127.0.0.1:8080/x"));
        assert!(!ok("http://10.0.0.5/x"));
        assert!(!ok("http://192.168.1.1/x"));
        assert!(!ok("http://172.16.0.1/x"));
        assert!(!ok("http://169.254.1.1/x"));
        assert!(!ok("http://0.0.0.0/x"));
        assert!(!ok("http://100.64.0.1/x"));

        // 回环 / 唯一本地（IPv6）
        assert!(!ok("http://[::1]/x"));
        assert!(!ok("http://[fc00::1]/x"));

        // 内网主机名
        assert!(!ok("http://localhost/x"));
        assert!(!ok("http://foo.localhost/x"));
        assert!(!ok("http://db.internal/x"));
        assert!(!ok("http://nas.lan/x"));

        // 非 http(s)
        assert!(!ok("ftp://example.com/x"));
    }
}
