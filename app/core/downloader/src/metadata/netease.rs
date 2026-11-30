// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// Netease：weapi song/detail + song/lyric（复用现有加密与登录态）
// ============================================================

use crate::models::EnqueueRequest;

use super::lyrics::merge_lrc_translation;
use super::util::nm_weapi_post;
use super::TrackMetadata;

pub(super) async fn netease_info(
    client: &reqwest::Client,
    request: &EnqueueRequest,
) -> TrackMetadata {
    let id = request.platform_id.trim();
    if id.is_empty() || !id.chars().all(|c| c.is_ascii_digit()) {
        return TrackMetadata::default();
    }
    let data = serde_json::json!({ "c": format!("[{{\"id\":{id}}}]") });
    let Some(body) = nm_weapi_post(client, "/weapi/v3/song/detail", data).await else {
        return TrackMetadata::default();
    };
    let Some(song) = body
        .get("songs")
        .and_then(|s| s.as_array())
        .and_then(|a| a.first())
    else {
        return TrackMetadata::default();
    };
    let artist = song
        .get("ar")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|a| a.get("name").and_then(|n| n.as_str()))
                .collect::<Vec<_>>()
                .join(" / ")
        })
        .unwrap_or_default();
    TrackMetadata {
        title: song
            .get("name")
            .and_then(|v| v.as_str())
            .unwrap_or_default()
            .to_string(),
        artist,
        album: song
            .get("al")
            .and_then(|al| al.get("name"))
            .and_then(|v| v.as_str())
            .unwrap_or_default()
            .to_string(),
        cover_url: song
            .get("al")
            .and_then(|al| al.get("picUrl"))
            .and_then(|v| v.as_str())
            .map(str::to_string),
        lyrics: None,
    }
}

pub(super) async fn netease_lyrics(
    client: &reqwest::Client,
    request: &EnqueueRequest,
) -> Option<String> {
    let id = request.platform_id.trim();
    if id.is_empty() || !id.chars().all(|c| c.is_ascii_digit()) {
        return None;
    }
    let data = serde_json::json!({
        "id": id.parse::<i64>().unwrap_or(0),
        "tv": -1,
        "lv": -1,
        "rv": -1,
        "kv": -1,
        "_nmclfl": 1,
    });
    let body = nm_weapi_post(client, "/weapi/song/lyric", data).await?;
    let lrc = body
        .get("lrc")
        .and_then(|l| l.get("lyric"))
        .and_then(|v| v.as_str())
        .unwrap_or_default();
    if lrc.is_empty() {
        return None;
    }
    // 翻译（tlyric）合并：NT 翻译行与主歌词行序对应，交错写入
    let tlyric = body
        .get("tlyric")
        .and_then(|l| l.get("lyric"))
        .and_then(|v| v.as_str())
        .unwrap_or_default();
    Some(merge_lrc_translation(lrc, tlyric))
}
