// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// 内部工具：HTTP / 编码 / 加密请求封装
// ============================================================

use std::time::Duration;

use crate::crypto::netease as nm;

/// 一次 GET + JSON 解析（可带 headers）；非 2xx / 解析失败返回 None
pub(super) async fn get_json(
    client: &reqwest::Client,
    url: &str,
    headers: &[(&str, &str)],
) -> Option<serde_json::Value> {
    let mut req = client.get(url).timeout(Duration::from_secs(8));
    for (k, v) in headers {
        req = req.header(*k, *v);
    }
    let resp = req.send().await.ok()?;
    if !resp.status().is_success() {
        return None;
    }
    resp.json().await.ok()
}

/// NT weapi POST（对齐 resolvers/netease.rs `nm_download_url` 的请求形态）
pub(super) async fn nm_weapi_post(
    client: &reqwest::Client,
    path: &str,
    data: serde_json::Value,
) -> Option<serde_json::Value> {
    let cookie_header = crate::resolvers::build_netease_cookie(crate::netease_cookie().as_deref());
    let (params, enc_sec_key) = nm::weapi_encrypt(&data);
    let resp = client
        .post(format!("{}{path}", crate::resolvers::NM_DOMAIN))
        .header("Referer", crate::resolvers::NM_DOMAIN)
        .header("User-Agent", crate::resolvers::NM_WEAPI_UA)
        .header("Cookie", cookie_header)
        .form(&[
            ("params", params.as_str()),
            ("encSecKey", enc_sec_key.as_str()),
        ])
        .timeout(Duration::from_secs(8))
        .send()
        .await
        .ok()?;
    if !resp.status().is_success() {
        return None;
    }
    resp.json().await.ok()
}

/// 简单 URL 编码（仅对非安全字符做 %XX，中文歌名等）
pub(super) fn urlencode(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 8);
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char)
            }
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}
