// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use anyhow::{anyhow, bail, Result};

use crate::crypto::netease as nm;
use crate::models::*;

use super::{now_secs, SourceResolver};

// ============================================================
// 默认实现 A2：Netease 自研 weapi（song_download_url v1）
// ============================================================

#[derive(Default, Clone, Debug)]
pub struct NeteaseResolver;

const NM_WEAPI_URL: &str = "https://music.163.com/weapi/song/enhance/download/url/v1";
const NM_PLAYER_URL: &str = "https://music.163.com/weapi/song/enhance/player/url/v1";
pub(crate) const NM_DOMAIN: &str = "https://music.163.com";
pub(crate) const NM_WEAPI_UA: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 Edg/124.0.0.0";

/// 品质 key → weapi level 参数（对齐 neteaseLevels）
fn netease_level_for_key(key: &str, quality: Quality) -> &'static str {
    match key {
        "128k" => "standard",
        "320k" => {
            if quality == Quality::Sq {
                "higher"
            } else {
                "exhigh"
            }
        }
        "flac" => "lossless",
        "flac24bit" => "hires",
        _ => "exhigh",
    }
}

/// 随机小写字母（WNMCID 前缀）
fn rand_letters(n: usize) -> String {
    use rand::RngExt;
    let mut rng = rand::rng();
    (0..n)
        .map(|_| (b'a' + rng.random_range(0..26)) as char)
        .collect()
}

/// 随机 hex 字节串（_ntes_nuid 等）
fn rand_hex_bytes(n: usize) -> String {
    use rand::RngExt;
    let mut rng = rand::rng();
    (0..n)
        .map(|_| format!("{:02x}", rng.random_range(0..=255u8)))
        .collect()
}

/// 对齐 Dart _processCookieObject：补齐 cookie 必备字段（跳过需网络注册的
/// MUSIC_A；匿名下载 URL 无需登录态）。metadata.rs（元数据拉取）复用。
pub(crate) fn build_netease_cookie(user_cookie: Option<&str>) -> String {
    use std::collections::HashMap;
    let mut c: HashMap<String, String> = HashMap::new();
    if let Some(uc) = user_cookie {
        for pair in uc.split(';') {
            if let Some((k, v)) = pair.trim().split_once('=') {
                c.insert(k.trim().to_string(), v.trim().to_string());
            }
        }
    }
    let now = now_secs() * 1000;
    // 设备指纹（Dart 注入）：优先注入值，其次用户 cookie，最后进程随机。
    // 对齐 downloader-identity-plan §3.1：同一用户指纹跨会话稳定。
    let ident = crate::downloader_identity();
    let ntes_nuid = c
        .get("_ntes_nuid")
        .cloned()
        .or(ident.nm_nuid)
        .unwrap_or_else(|| rand_hex_bytes(16));
    let ntes_nnid = c
        .get("_ntes_nnid")
        .cloned()
        .unwrap_or_else(|| format!("{ntes_nuid},{now}"));
    let wnmcid = c
        .get("WNMCID")
        .cloned()
        .unwrap_or_else(|| format!("{}.{now}.01.0", rand_letters(6)));
    let device_id = c
        .get("deviceId")
        .cloned()
        .or(ident.nm_device_id)
        .unwrap_or_else(|| {
            use rand::RngExt;
            let mut rng = rand::rng();
            (0..26)
                .map(|_| format!("{:X}", rng.random_range(0..16)))
                .collect::<String>()
        });

    let mut out: Vec<(String, String)> = vec![
        ("__remember_me".into(), "true".into()),
        ("ntes_kaola_ad".into(), "1".into()),
        ("_ntes_nuid".into(), ntes_nuid),
        ("_ntes_nnid".into(), ntes_nnid),
        ("WNMCID".into(), wnmcid),
        ("WEVNSM".into(), "1.0.0".into()),
        // osver 优先用注入的真实系统版本（消除全用户共享「Win10 19045」群体指纹）
        (
            "osver".into(),
            ident.osver.unwrap_or_else(|| {
                "Microsoft-Windows-10-Professional-build-19045-64bit".to_string()
            }),
        ),
        ("deviceId".into(), device_id),
        ("os".into(), "pc".into()),
        ("channel".into(), "netease".into()),
        ("appver".into(), "3.1.17.204416".into()),
        ("NMTID".into(), rand_hex_bytes(8)),
    ];
    // 用户注入的 cookie 里已有的键（如 MUSIC_U）追加在末尾
    for (k, v) in c.iter() {
        if !out.iter().any(|(ok, _)| ok == k) {
            out.push((k.clone(), v.clone()));
        }
    }
    out.iter()
        .map(|(k, v)| format!("{k}={v}"))
        .collect::<Vec<_>>()
        .join("; ")
}

/// 单档 weapi 下载 URL 请求。服务端业务失败（code != 200 / 无 url）返回 Ok(None)
/// 由上层继续降级；网络/加密错误返回 Err。
async fn nm_download_url(
    client: &reqwest::Client,
    platform_id: &str,
    level: &str,
    cookie_header: &str,
) -> Result<Option<ResolvedUrl>> {
    let data = serde_json::json!({
        "id": platform_id,
        "level": level,
        "csrf_token": "",
        "e_r": false,
    });
    log::debug!(
        "netease download/url request: id={platform_id} level={level} cookie_chars={}",
        cookie_header.len()
    );
    let (params, enc_sec_key) = nm::weapi_encrypt(&data);

    crate::request_pacing().await;
    let resp = match client
        .post(NM_WEAPI_URL)
        .header("Referer", NM_DOMAIN)
        .header("User-Agent", NM_WEAPI_UA)
        .header("Cookie", cookie_header)
        .form(&[
            ("params", params.as_str()),
            ("encSecKey", enc_sec_key.as_str()),
        ])
        .send()
        .await
    {
        Ok(r) => r,
        Err(e) => {
            crate::failure_backoff().await;
            return Err(anyhow!("netease weapi HTTP failed: {e}"));
        }
    };
    let status = resp.status();
    let body: serde_json::Value = match resp.json().await {
        Ok(v) => v,
        Err(e) => {
            crate::failure_backoff().await;
            return Err(anyhow!("netease weapi response parse failed (HTTP {status}): {e}"));
        }
    };

    let code = body.get("code").and_then(|v| v.as_i64()).unwrap_or(-1);
    if code != 200 {
        return Ok(None);
    }
    let data = body.get("data");
    let Some(data) = data else { return Ok(None) };
    let url = data
        .get("url")
        .and_then(|v| v.as_str())
        .map(str::to_string)
        .unwrap_or_default();
    if url.is_empty() {
        return Ok(None);
    }
    let ext = data
        .get("type")
        .and_then(|v| v.as_str())
        .map(str::to_string)
        .unwrap_or_else(|| "mp3".to_string());
    let size = data.get("size").and_then(|v| v.as_u64());

    log::debug!(
        "netease download/url hit: level={level} ext={ext} size={:?} url={}...",
        size,
        url.chars().take(80).collect::<String>()
    );
    crate::reset_failures();
    Ok(Some(ResolvedUrl {
        url,
        quality_key: level_to_key(level),
        file_ext: ext,
        file_size: size,
        extra_headers: vec![
            ("Referer".to_string(), NM_DOMAIN.to_string()),
            ("User-Agent".to_string(), NM_WEAPI_UA.to_string()),
            ("Cookie".to_string(), cookie_header.to_string()),
        ],
    }))
}

/// level → 品质 key（供 done 事件的 actualQuality 使用）
fn level_to_key(level: &str) -> String {
    match level {
        "standard" => "128k".to_string(),
        "higher" | "exhigh" => "320k".to_string(),
        "lossless" => "flac".to_string(),
        "hires" => "flac24bit".to_string(),
        _ => level.to_string(),
    }
}

/// 单档播放 URL 请求（下载接口的回落，对齐原版 fetchNeteasePlaySource）。
///
/// NT `download/url`（客户端下载接口）对未登录 / 无下载权限的歌曲经常
/// 返回 url=null（尤其无损档），而 `player/url`（播放接口）对免费曲仍能返回
/// 完整无损 URL。顺序为 download → 失败回落 player，
/// 本函数即该回落：data 为数组取首项，**freeTrialInfo（试听片段）视为不可用**。
async fn nm_player_url(
    client: &reqwest::Client,
    platform_id: &str,
    level: &str,
    cookie_header: &str,
) -> Result<Option<ResolvedUrl>> {
    let data = serde_json::json!({
        "ids": format!("[{}]", platform_id),
        "level": level,
        "encodeType": "flac",
        "e_r": true,
    });
    log::debug!(
        "netease player/url request: id={platform_id} level={level} cookie_chars={}",
        cookie_header.len()
    );
    let (params, enc_sec_key) = nm::weapi_encrypt(&data);

    crate::request_pacing().await;
    let resp = match client
        .post(NM_PLAYER_URL)
        .header("Referer", NM_DOMAIN)
        .header("User-Agent", NM_WEAPI_UA)
        .header("Cookie", cookie_header)
        .form(&[
            ("params", params.as_str()),
            ("encSecKey", enc_sec_key.as_str()),
        ])
        .send()
        .await
    {
        Ok(r) => r,
        Err(e) => {
            crate::failure_backoff().await;
            return Err(anyhow!("netease weapi playback URL HTTP failed: {e}"));
        }
    };
    let status = resp.status();
    let body: serde_json::Value = match resp.json().await {
        Ok(v) => v,
        Err(e) => {
            crate::failure_backoff().await;
            return Err(anyhow!(
                "netease weapi playback URL response parse failed (HTTP {status}): {e}"
            ));
        }
    };

    let code = body.get("code").and_then(|v| v.as_i64()).unwrap_or(-1);
    if code != 200 {
        return Ok(None);
    }
    // data 一般为数组（取首项）；个别接口返回单对象时也兼容
    let item = body.get("data").and_then(|d| match d {
        serde_json::Value::Array(a) => a.first(),
        serde_json::Value::Object(_) => Some(d),
        _ => None,
    });
    let Some(item) = item else { return Ok(None) };
    let url = item
        .get("url")
        .and_then(|v| v.as_str())
        .map(str::to_string)
        .unwrap_or_default();
    if url.is_empty() {
        return Ok(None);
    }
    // 试听片段（仅 30s）不能作为下载源
    if item.get("freeTrialInfo").is_some_and(|v| !v.is_null()) {
        return Ok(None);
    }
    let ext = item
        .get("type")
        .and_then(|v| v.as_str())
        .map(str::to_string)
        .unwrap_or_else(|| "mp3".to_string());
    let size = item.get("size").and_then(|v| v.as_u64());

    log::debug!(
        "netease player/url hit: level={level} ext={ext} size={:?} url={}...",
        size,
        url.chars().take(80).collect::<String>()
    );
    crate::reset_failures();
    Ok(Some(ResolvedUrl {
        url,
        quality_key: level_to_key(level),
        file_ext: ext,
        file_size: size,
        extra_headers: vec![
            ("Referer".to_string(), NM_DOMAIN.to_string()),
            ("User-Agent".to_string(), NM_WEAPI_UA.to_string()),
            ("Cookie".to_string(), cookie_header.to_string()),
        ],
    }))
}

impl SourceResolver for NeteaseResolver {
    fn resolve_play_url<'a>(
        &'a self,
        request: &'a EnqueueRequest,
        cancel: &'a Arc<AtomicBool>,
    ) -> Pin<Box<dyn Future<Output = Result<ResolvedUrl>> + Send + 'a>> {
        Box::pin(async move {
            let client = crate::http_client();
            let cookie_header = build_netease_cookie(crate::netease_cookie().as_deref());

            for qk in request.quality.quality_chain() {
                if cancel.load(Ordering::Relaxed) {
                    bail!("canceled");
                }
                let level = netease_level_for_key(qk, request.quality);
                // 官方下载接口优先；无权限/失败时回落播放接口（对齐原版
                // resolveNeteaseDownloadUrl：download → player），免费曲仍能
                // 拿到完整无损 URL，避免高音质被无条件降级。
                match nm_download_url(&client, &request.platform_id, level, &cookie_header).await {
                    Ok(Some(resolved)) => return Ok(resolved),
                    _ => {}
                }
                match nm_player_url(&client, &request.platform_id, level, &cookie_header).await {
                    Ok(Some(resolved)) => return Ok(resolved),
                    _ => {
                        // 服务端该档位不可用（无 url / 试听片段）→ 继续降级链
                    }
                }
            }
            bail!("netease no quality tier could get a URL")
        })
    }
}
