// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// 封面下载与图片类型识别
// ============================================================

use std::time::Duration;

use futures::StreamExt;

/// 封面大小安全阀（仅防异常响应拖慢任务，如 HTML 错误页/异常大文件）。
/// 正常高清封面远低于此：NT 原图为 2048×2048 PNG（约 10MB），不触顶。
const MAX_COVER_BYTES: u64 = 50 * 1024 * 1024;

/// ③ 封面下载：GET 封面 URL（限 50 MiB），返回 (字节, mime)
pub async fn download_cover(client: &reqwest::Client, url: &str) -> Option<(Vec<u8>, String)> {
    let resp = client
        .get(url)
        .timeout(Duration::from_secs(8))
        .send()
        .await
        .ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let mime = resp
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .map(|s| s.split(';').next().unwrap_or("").trim().to_string())
        .filter(|s| !s.is_empty());

    let mut bytes = Vec::new();
    let mut stream = resp.bytes_stream();
    while let Some(chunk) = stream.next().await {
        let Ok(c) = chunk else { return None };
        if bytes.len() as u64 + c.len() as u64 > MAX_COVER_BYTES {
            return None;
        }
        bytes.extend_from_slice(&c);
    }
    if bytes.len() < 8 {
        return None;
    }
    // 魔数识别的真实类型优先（NT CDN 会把 PNG 标成 image/jpg，头值不可信）；
    // 未知格式（webp 等）回退响应头，再无则兜底 jpeg。
    let mime = guess_image_mime(&bytes)
        .or(mime)
        .unwrap_or_else(|| "image/jpeg".to_string());
    Some((bytes, mime))
}

/// 魔数识别图片 mime（响应头缺失/不可信时兜底）。未知格式返回 None。
fn guess_image_mime(bytes: &[u8]) -> Option<String> {
    if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        Some("image/jpeg".to_string())
    } else if bytes.starts_with(&[0x89, 0x50, 0x4E, 0x47]) {
        Some("image/png".to_string())
    } else if bytes.starts_with(b"GIF8") {
        Some("image/gif".to_string())
    } else if bytes.starts_with(b"BM") {
        Some("image/bmp".to_string())
    } else if bytes.len() >= 12 && bytes.starts_with(b"RIFF") && &bytes[8..12] == b"WEBP" {
        Some("image/webp".to_string())
    } else {
        None
    }
}
