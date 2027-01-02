// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

use std::collections::BTreeMap;
use std::future::Future;
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use anyhow::{anyhow, bail, Result};

use crate::crypto::kugou as kg;
use crate::models::*;

use super::{now_secs, SourceResolver};

// ============================================================
// 默认实现 A1：Kugou 自研签名（register_dev + v5/url）
// ============================================================

#[derive(Default, Clone, Debug)]
pub struct KugouResolver;

const KG_SONG_URL: &str = "https://gateway.kugou.com/v5/url";
const KG_REGISTER_URL: &str = "https://userservice.kugou.com/risk/v2/r_register_dev";
const KG_ANDROID_UA: &str = "Android15-1070-11083-46-0-DiscoveryDRADProtocol-wifi";

/// v5/url 基础参数（对齐 Dart kugou_request.dart kgSongUrlBase）
fn kg_song_url_base() -> BTreeMap<String, String> {
    [
        ("album_id", "0"),
        ("area_code", "1"),
        ("ssa_flag", "is_fromtrack"),
        ("version", "11430"),
        ("page_id", "967177915"),
        ("album_audio_id", "0"),
        ("behavior", "play"),
        ("pid", "411"),
        ("cmd", "26"),
        ("pidversion", "3001"),
        ("IsFreePart", "0"),
        ("ppage_id", "356753938,823673182,967485191"),
        ("cdnBackup", "1"),
        ("module", ""),
        ("clientver", "11440"),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_string(), v.to_string()))
    .collect()
}

/// register_dev 设备信息（对齐 Dart kugou_request.dart _kgDevice）
fn kg_device_json(guid: &str) -> serde_json::Value {
    let mut m = serde_json::Map::new();
    m.insert("availableRamSize".into(), 4983533568u64.into());
    m.insert("availableRomSize".into(), 48114719u64.into());
    m.insert("availableSDSize".into(), 48114717u64.into());
    m.insert("basebandVer".into(), "".into());
    m.insert("batteryLevel".into(), 100u64.into());
    m.insert("batteryStatus".into(), 3u64.into());
    m.insert("brand".into(), "Redmi".into());
    m.insert("buildSerial".into(), "unknown".into());
    m.insert("device".into(), "marble".into());
    m.insert("imei".into(), guid.into());
    m.insert("imsi".into(), "".into());
    m.insert("manufacturer".into(), "Xiaomi".into());
    m.insert("uuid".into(), guid.into());
    m.insert("accelerometer".into(), false.into());
    m.insert("accelerometerValue".into(), "".into());
    m.insert("gravity".into(), false.into());
    m.insert("gravityValue".into(), "".into());
    m.insert("gyroscope".into(), false.into());
    m.insert("gyroscopeValue".into(), "".into());
    m.insert("light".into(), false.into());
    m.insert("lightValue".into(), "".into());
    m.insert("magnetic".into(), false.into());
    m.insert("magneticValue".into(), "".into());
    m.insert("orientation".into(), false.into());
    m.insert("orientationValue".into(), "".into());
    m.insert("pressure".into(), false.into());
    m.insert("pressureValue".into(), "".into());
    m.insert("step_counter".into(), false.into());
    m.insert("step_counterValue".into(), "".into());
    m.insert("temperature".into(), false.into());
    m.insert("temperatureValue".into(), "".into());
    serde_json::Value::Object(m)
}

/// 按「签名原文」拼接 query：key=value，值不做 URL 编码
fn kg_query_string(params: &BTreeMap<String, String>) -> String {
    params
        .iter()
        .map(|(k, v)| format!("{k}={v}"))
        .collect::<Vec<_>>()
        .join("&")
}

/// kg-* 基础请求头（对齐 Dart kugou_request.dart _kgBaseHeaders）
fn kg_base_headers(mid: &str, ts: i64, x_router: Option<&str>) -> reqwest::header::HeaderMap {
    use reqwest::header::HeaderValue;
    let mut h = reqwest::header::HeaderMap::new();
    let mut set = |k: &str, v: String| {
        let Ok(name) = reqwest::header::HeaderName::from_bytes(k.as_bytes()) else {
            return;
        };
        if let Ok(val) = HeaderValue::from_str(&v) {
            h.insert(name, val);
        }
    };
    set("User-Agent", KG_ANDROID_UA.to_string());
    set("dfid", "-".to_string());
    set("clienttime", ts.to_string());
    set("mid", mid.to_string());
    set("kg-rc", "1".to_string());
    set("kg-thash", "5d816a0".to_string());
    set("kg-rec", "1".to_string());
    set("kg-rf", "B9EDA08A64250DEFFBCADDEE00F8F25F".to_string());
    if let Some(xr) = x_router {
        set("x-router", xr.to_string());
    }
    h
}

/// 注册设备 → 返回真实 dfid（v5/url 前置条件）
///
/// 对齐 Dart kugou_request.dart kgRegisterDevice：
/// AES-CBC 加密设备 JSON（密钥 6 位随机串）+ RSA-PKCS1 加密 {aes,uid,token}
/// （概念版 lite 公钥）+ android lite 签名，POST userservice.kugou.com
/// /risk/v2/r_register_dev，响应体为 AES 密文需解密取 data.dfid。
async fn kg_register_device(client: &reqwest::Client, mid: &str) -> Result<String> {
    let ts = now_secs();
    let guid = kg::kg_md5(&kg::kg_random_string(24));
    let device = kg_device_json(&guid);
    let secret_key = kg::kg_random_string(6).to_lowercase();
    let cipher = kg::kg_aes_encrypt_base64(&device.to_string(), &secret_key);
    let p = kg::kg_rsa_pkcs1_encrypt_hex(
        &format!(r#"{{"aes":"{secret_key}","uid":0,"token":""}}"#),
        kg::KG_LITE_PUBLIC_KEY_PEM,
    );

    let mut params = BTreeMap::new();
    params.insert("part".into(), "1".into());
    params.insert("platid".into(), "1".into());
    params.insert("p".into(), p);
    params.insert("dfid".into(), "-".into());
    params.insert("mid".into(), mid.to_string());
    params.insert("uuid".into(), "-".into());
    params.insert("appid".into(), kg::KG_LITE_APPID.to_string());
    params.insert("clientver".into(), kg::KG_LITE_CLIENTVER.to_string());
    params.insert("clienttime".into(), ts.to_string());
    let signature = kg::kg_signature(&params, &cipher, kg::KG_LITE_SIGN_SALT);
    params.insert("signature".into(), signature);

    let url = format!("{KG_REGISTER_URL}?{}", kg_query_string(&params));
    let mut headers = kg_base_headers(mid, ts, None);
    headers.insert(
        "Content-Type",
        reqwest::header::HeaderValue::from_static("text/plain;charset=utf-8"),
    );

    crate::request_pacing().await;
    let resp = match client.post(&url).headers(headers).body(cipher).send().await {
        Ok(r) => r,
        Err(e) => {
            crate::failure_backoff().await;
            return Err(anyhow!("register_dev HTTP failed: {e}"));
        }
    };
    let bytes = match resp.bytes().await {
        Ok(b) => b,
        Err(e) => {
            crate::failure_backoff().await;
            return Err(anyhow!("register_dev read response failed: {e}"));
        }
    };

    use base64::Engine;
    let b64 = base64::engine::general_purpose::STANDARD.encode(&bytes);
    let text = kg::kg_aes_decrypt_string(&b64, &secret_key)
        .map_err(|e| anyhow!("register_dev response decrypt failed: {e}"))?;
    let body: serde_json::Value =
        serde_json::from_str(&text).map_err(|e| anyhow!("register_dev response is not JSON: {e}"))?;

    let dfid = body
        .get("data")
        .and_then(|d| d.get("dfid"))
        .and_then(|v| v.as_str())
        .map(str::to_string);
    match dfid {
        Some(d) if !d.is_empty() => {
            crate::reset_failures();
            Ok(d)
        }
        _ => bail!("register_dev did not return dfid: {text}"),
    }
}

/// v5/url 单档请求。status=2（需验证）时返回 [KgUrlError::NeedsDfidRefresh]。
struct KgUrlError {
    needs_dfid_refresh: bool,
    /// true = 服务端返回付费墙（pay_block_tpl）：该档位需 VIP 权限，
    /// 换 dfid 无用，应立即降级下一档，不做无谓的 register_dev 重试。
    is_paywall: bool,
    msg: String,
}

impl std::fmt::Display for KgUrlError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.msg)
    }
}

async fn kg_song_url(
    client: &reqwest::Client,
    mid: &str,
    dfid: &str,
    hash: &str,
    quality_param: &str,
    userid: &str,
    token: &str,
) -> std::result::Result<ResolvedUrl, KgUrlError> {
    let ts = now_secs();
    let hash_lc = hash.to_lowercase();

    let mut params = kg_song_url_base();
    params.insert("dfid".into(), dfid.to_string());
    params.insert("mid".into(), mid.to_string());
    params.insert("uuid".into(), "-".into());
    params.insert("appid".into(), kg::KG_LITE_APPID.to_string());
    params.insert("clienttime".into(), ts.to_string());
    params.insert("hash".into(), hash_lc.clone());
    params.insert("quality".into(), quality_param.to_string());
    if !token.is_empty() {
        params.insert("token".into(), token.to_string());
    }
    if !userid.is_empty() && userid != "0" {
        params.insert("userid".into(), userid.to_string());
    }
    let key = kg::kg_sign_key(
        &hash_lc,
        mid,
        userid.parse::<i64>().unwrap_or(0),
        kg::KG_LITE_APPID,
        kg::KG_LITE_KEY_SALT,
    );
    params.insert("key".into(), key);
    let signature = kg::kg_signature(&params, "", kg::KG_LITE_SIGN_SALT);
    params.insert("signature".into(), signature);
    log::debug!(
        "kugou v5/url request: hash={hash_lc} quality={quality_param} dfid={dfid} session={}",
        if token.is_empty() && userid.is_empty() {
            "not injected"
        } else {
            "injected"
        }
    );

    let url = format!("{KG_SONG_URL}?{}", kg_query_string(&params));
    let mut headers = kg_base_headers(mid, ts, Some("trackercdn.kugou.com"));
    headers.insert(
        "dfid",
        reqwest::header::HeaderValue::from_str(dfid)
            .unwrap_or_else(|_| reqwest::header::HeaderValue::from_static("-")),
    );

    crate::request_pacing().await;
    let resp = match client.get(&url).headers(headers).send().await {
        Ok(r) => r,
        Err(e) => {
            crate::failure_backoff().await;
            return Err(KgUrlError {
                needs_dfid_refresh: false,
                is_paywall: false,
                msg: format!("v5/url HTTP failed: {e}"),
            });
        }
    };
    let status = resp.status();
    let text = match resp.text().await {
        Ok(t) => t,
        Err(e) => {
            crate::failure_backoff().await;
            return Err(KgUrlError {
                needs_dfid_refresh: false,
                is_paywall: false,
                msg: format!("v5/url read response failed: {e}"),
            });
        }
    };
    let body: serde_json::Value = match serde_json::from_str(&text) {
        Ok(v) => v,
        Err(e) => {
            crate::failure_backoff().await;
            return Err(KgUrlError {
                needs_dfid_refresh: false,
                is_paywall: false,
                msg: format!("v5/url response is not JSON (HTTP {status}): {e}"),
            });
        }
    };

    let code = body.get("status").and_then(|v| v.as_i64()).unwrap_or(0);
    match code {
        1 => {
            let first = body
                .get("url")
                .and_then(|v| v.as_array())
                .and_then(|a| a.first())
                .and_then(|v| v.as_str())
                .map(str::to_string)
                .unwrap_or_default();
            if first.is_empty() {
                return Err(KgUrlError {
                    needs_dfid_refresh: false,
                    is_paywall: false,
                    msg: "v5/url status=1 but no url".into(),
                });
            }
            log::debug!(
                "kugou v5/url status=1 hit: quality={quality_param} url={}...",
                first.chars().take(90).collect::<String>()
            );
            crate::reset_failures();
            Ok(ResolvedUrl {
                url: first,
                quality_key: quality_param_to_key(quality_param),
                file_ext: if quality_param == "flac" || quality_param == "high" {
                    "flac"
                } else {
                    "mp3"
                }
                .to_string(),
                file_size: None,
                extra_headers: vec![],
            })
        }
        2 => {
            // status=2 语义需区分（实测 2026-08：KG 对无权限档位返回
            // trans_param.pay_block_tpl=1 付费墙模板，换 dfid 无法解锁）：
            // 付费墙 → 立即降级下一档；否则保持旧行为（SSA「需要验证」→
            // 换新 dfid 重试一次）。
            let is_paywall = body
                .get("trans_param")
                .and_then(|t| t.get("pay_block_tpl"))
                .and_then(|v| v.as_i64())
                .map(|v| v != 0)
                .unwrap_or(false);
            log::debug!(
                "kugou v5/url status=2: quality={quality_param} reason={}",
                if is_paywall {
                    "paywall, downgrading"
                } else {
                    "dfid refresh required"
                }
            );
            Err(KgUrlError {
                needs_dfid_refresh: !is_paywall,
                is_paywall,
                msg: if is_paywall {
                    "v5/url status=2 tier requires VIP (paywall), downgrading".into()
                } else {
                    "v5/url status=2 dfid refresh required".into()
                },
            })
        }
        3 => Err(KgUrlError {
            needs_dfid_refresh: false,
            is_paywall: false,
            msg: format!("v5/url status=3 VIP restriction: {}", text),
        }),
        other => Err(KgUrlError {
            needs_dfid_refresh: false,
            is_paywall: false,
            msg: format!("v5/url status={other}: {text}"),
        }),
    }
}

/// quality 参数 → 品质 key（供 done 事件的 actualQuality 使用）
fn quality_param_to_key(qp: &str) -> String {
    match qp {
        "128" => "128k".to_string(),
        "320" => "320k".to_string(),
        "flac" => "flac".to_string(),
        "high" => "flac24bit".to_string(),
        _ => qp.to_string(),
    }
}

impl SourceResolver for KugouResolver {
    fn resolve_play_url<'a>(
        &'a self,
        request: &'a EnqueueRequest,
        cancel: &'a Arc<AtomicBool>,
    ) -> Pin<Box<dyn Future<Output = Result<ResolvedUrl>> + Send + 'a>> {
        Box::pin(async move {
            let client = crate::http_client();
            let mid = crate::kugou_mid();
            let (userid, token) = crate::kugou_session();

            for qk in request.quality.quality_chain() {
                if cancel.load(Ordering::Relaxed) {
                    bail!("canceled");
                }
                let Some(hash) = request.extra.hashes.get(*qk) else {
                    continue;
                };
                if hash.is_empty() {
                    continue;
                }
                let Some(qp) = kugou_quality_param(qk) else {
                    continue;
                };
                // status=2 → 清 dfid 重新 register 一次
                let mut tried_refresh = false;
                loop {
                    if cancel.load(Ordering::Relaxed) {
                        bail!("canceled");
                    }
                    let dfid = match crate::kugou_dfid() {
                        Some(d) => d,
                        None => match kg_register_device(&client, &mid).await {
                            Ok(d) => {
                                crate::set_kugou_dfid(Some(d.clone()));
                                d
                            }
                            Err(e) => {
                                // register 失败（风控频率限制等）→ 放弃本档位，走降级链
                                log::debug!("kugou register_dev failed: {e}");
                                break;
                            }
                        },
                    };
                    log::debug!("kugou trying tier {qk}: hash={hash}");
                    match kg_song_url(&client, &mid, &dfid, hash, qp, &userid, &token).await {
                        Ok(resolved) => return Ok(resolved),
                        Err(e) if e.needs_dfid_refresh && !tried_refresh => {
                            tried_refresh = true;
                            crate::set_kugou_dfid(None);
                            continue;
                        }
                        Err(e) => {
                            // 该档位失败 → 继续降级链
                            if e.is_paywall {
                                log::debug!("kugou tier {qk} requires VIP (paywall), downgrading");
                            } else {
                                log::debug!("kugou tier {} failed: {}", qk, e.msg);
                            }
                            break;
                        }
                    }
                }
            }
            bail!("kugou no quality tier could get a URL")
        })
    }
}

/// 品质 key → v5/url quality 参数（对齐 KugouTrackInfo.qualityParam）
fn kugou_quality_param(key: &str) -> Option<&'static str> {
    match key {
        "128k" => Some("128"),
        "320k" => Some("320"),
        "flac" => Some("flac"),
        "flac24bit" => Some("high"),
        _ => None,
    }
}
