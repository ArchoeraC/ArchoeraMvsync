// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// Kugou：mobilecdn 搜索（无鉴权）+ lyrics 两步走
// ============================================================

use crate::models::EnqueueRequest;

use super::krc::{decrypt_krc, parse_krc};
use super::lyrics::merge_lrc_translation;
use super::util::{get_json, urlencode};
use super::TrackMetadata;

const KG_MOBILE_SEARCH: &str = "http://mobilecdn.kugou.com/api/v3/search/song";
const KG_LYRIC_SEARCH: &str = "http://lyrics.kugou.com/search";
const KG_LYRIC_DOWNLOAD: &str = "http://lyrics.kugou.com/download";

/// 歌词接口需要的伪装 headers（对齐 Dart kugou_request.dart kgLyricHeaders）
const KG_LYRIC_HEADERS: [(&str, &str); 3] = [
    ("KG-RC", "1"),
    ("KG-THash", "expand_search_manager.cpp:852736169:451"),
    ("User-Agent", "KuGou2012-9020-ExpandSearchManager"),
];

/// 登录态 query 片段（`&token=...&userid=...`）；KG 搜索/歌词接口本无鉴权，
/// 但带 token/userid 可尝试解锁 VIP 歌词等受限内容。best-effort：
/// 未登录（空 / "0"）不注入，保持匿名请求。
fn kg_auth_query() -> String {
    let (userid, token) = crate::kugou_session();
    let mut q = String::new();
    if !token.is_empty() {
        q.push_str(&format!("&token={}", urlencode(&token)));
    }
    if !userid.is_empty() && userid != "0" {
        q.push_str(&format!("&userid={}", urlencode(&userid)));
    }
    q
}

pub(super) async fn kugou_info(
    client: &reqwest::Client,
    request: &EnqueueRequest,
) -> TrackMetadata {
    let keyword = request.title.trim();
    if keyword.is_empty() {
        return TrackMetadata::default();
    }
    let uri = format!(
        "{KG_MOBILE_SEARCH}?keyword={}&page=1&pagesize=5&format=json&showtype=1{}",
        urlencode(keyword),
        kg_auth_query()
    );
    let body = get_json(client, &uri, &[]).await.unwrap_or_default();
    let Some(info) = body
        .get("data")
        .and_then(|d| d.get("info"))
        .and_then(|v| v.as_array())
    else {
        return TrackMetadata::default();
    };
    if info.is_empty() {
        return TrackMetadata::default();
    }

    // 优先精确匹配 hash（同名不同版本不抓错）；无匹配时取第一条
    let wanted: Vec<String> = request
        .extra
        .hashes
        .values()
        .map(|h| h.to_lowercase())
        .collect();
    let mut picked: Option<&serde_json::Value> = None;
    for item in info {
        let hit = ["hash", "320hash", "sqhash", "hires_hash", "reshash"]
            .iter()
            .any(|k| {
                item.get(*k)
                    .and_then(|v| v.as_str())
                    .map(|h| wanted.contains(&h.to_lowercase()))
                    .unwrap_or(false)
            });
        if hit {
            picked = Some(item);
            break;
        }
    }
    let item = picked.unwrap_or(&info[0]);

    TrackMetadata {
        title: decode_kg_name(
            item.get("songname")
                .and_then(|v| v.as_str())
                .unwrap_or_default(),
        ),
        artist: item
            .get("singername")
            .and_then(|v| v.as_str())
            .unwrap_or_default()
            .to_string(),
        album: decode_kg_name(
            item.get("album_name")
                .and_then(|v| v.as_str())
                .unwrap_or_default(),
        ),
        cover_url: item
            .get("trans_param")
            .and_then(|t| t.get("union_cover"))
            .and_then(|v| v.as_str())
            .map(|s| s.replace("{size}", "300"))
            .filter(|s| !s.is_empty()),
        lyrics: None,
    }
}

pub(super) async fn kugou_lyrics(
    client: &reqwest::Client,
    request: &EnqueueRequest,
) -> Option<String> {
    let name = request.title.trim();
    let hash = request
        .extra
        .hashes
        .get("128k")
        .map(String::as_str)
        .unwrap_or_default();
    if name.is_empty() || hash.is_empty() {
        return None;
    }
    let search_uri = format!(
        "{KG_LYRIC_SEARCH}?ver=1&man=yes&client=pc&lrctxt=1&keyword={}&hash={}&timelength=0{}",
        urlencode(name),
        hash,
        kg_auth_query()
    );
    let body = get_json(client, &search_uri, &KG_LYRIC_HEADERS).await?;
    let cand = body
        .get("candidates")
        .and_then(|c| c.as_array())
        .and_then(|a| a.first())?;
    let id = cand.get("id")?.as_str()?;
    let accesskey = cand.get("accesskey")?.as_str()?;
    if id.is_empty() || accesskey.is_empty() {
        return None;
    }
    // fmt 选择：krc 为逐字歌词（非完全加密，可解：base64 去头 4 字节 →
    // 16 字节定 key 循环 XOR → zlib inflate）；lrc 为行级纯文本。
    let krctype = cand.get("krctype").and_then(|v| v.as_i64()).unwrap_or(0);
    let contenttype = cand
        .get("contenttype")
        .and_then(|v| v.as_i64())
        .unwrap_or(0);
    let fmt = if krctype == 1 && contenttype != 1 {
        "krc"
    } else {
        "lrc"
    };
    let dl_uri = format!(
        "{KG_LYRIC_DOWNLOAD}?ver=1&client=pc&charset=utf8&id={id}&accesskey={accesskey}&fmt={fmt}{}",
        kg_auth_query()
    );
    let body = get_json(client, &dl_uri, &KG_LYRIC_HEADERS).await?;
    let content = body.get("content")?.as_str()?;
    if content.is_empty() {
        return None;
    }
    if fmt == "krc" {
        let text = decrypt_krc(content)?;
        let parsed = parse_krc(&text);
        // 主歌词 + 翻译交错合并（罗马音暂不写入标签）
        let merged = merge_lrc_translation(&parsed.lrc, &parsed.trans);
        return if merged.is_empty() {
            None
        } else {
            Some(merged)
        };
    }
    use base64::Engine;
    let bytes = base64::engine::general_purpose::STANDARD
        .decode(content)
        .ok()?;
    Some(String::from_utf8_lossy(&bytes).into_owned())
}

/// KG 搜索结果 HTML 实体反转义（对齐 Dart kgDecodeName）
fn decode_kg_name(s: &str) -> String {
    if s.is_empty() {
        return String::new();
    }
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    loop {
        match rest.find('&') {
            None => {
                out.push_str(rest);
                break;
            }
            Some(amp) => {
                out.push_str(&rest[..amp]);
                let after = &rest[amp..];
                match after.find(';') {
                    None => {
                        out.push_str(after);
                        break;
                    }
                    Some(semi) => {
                        let entity = &after[..semi + 1];
                        let decoded = match entity {
                            "&nbsp;" => " ",
                            "&amp;" => "&",
                            "&lt;" => "<",
                            "&gt;" => ">",
                            "&quot;" => "\"",
                            "&apos;" => "'",
                            "&#039;" => "'",
                            _ => entity,
                        };
                        out.push_str(decoded);
                        rest = &after[semi + 1..];
                    }
                }
            }
        }
    }
    out
}
