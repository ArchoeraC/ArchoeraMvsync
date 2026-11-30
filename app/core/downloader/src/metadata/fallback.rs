// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// 兜底源：MusicBrainz（权威元数据 + CAA 封面）/ LRCLIB（歌词）
// 多源思路，用于平台 API 命中差的场景
// （尤其西方音乐）。MusicBrainz API 要求 UA 且限速 1 req/s
// （CAA 同域同限），两处共用全局节流。
// ============================================================

use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use crate::models::EnqueueRequest;

use super::cover::download_cover;
use super::util::{get_json, urlencode};
use super::TrackMetadata;

const MB_UA: &str = "ArchoeraMvsyncDownloader/1.0 (https://github.com/ArchoeraMvsync)";
const MB_SEARCH: &str = "https://musicbrainz.org/ws/2/recording/";
const CAA_FRONT: &str = "https://coverartarchive.org/release/";
const LRCLIB_GET: &str = "https://lrclib.net/api/get";

/// MusicBrainz / CAA 请求间全局节流（≥1s），串行放行
static MB_LAST_REQ: OnceLock<Mutex<Instant>> = OnceLock::new();
pub(super) fn mb_throttle() {
    let mut last = MB_LAST_REQ
        .get_or_init(|| Mutex::new(Instant::now() - Duration::from_secs(2)))
        .lock()
        .unwrap();
    let elapsed = last.elapsed();
    if elapsed < Duration::from_secs(1) {
        std::thread::sleep(Duration::from_secs(1) - elapsed);
    }
    *last = Instant::now();
}

/// MusicBrainz recording 搜索命中（title/artist/album + release MBID 供 CAA 用）
pub(super) struct MusicBrainzHit {
    pub(super) title: String,
    pub(super) artist: String,
    pub(super) album: String,
    pub(super) release_mbid: Option<String>,
}

/// MusicBrainz recording 搜索（按 artist + title 精确查询）→ 权威元数据。
/// score < 70 视为不匹配（相似度校验阈值）。
pub(super) async fn fetch_musicbrainz(
    client: &reqwest::Client,
    request: &EnqueueRequest,
) -> Option<MusicBrainzHit> {
    if request.title.is_empty() || request.artist.is_empty() {
        return None;
    }
    mb_throttle();
    let query = format!(
        "recording:\"{}\" AND artist:\"{}\"",
        request.title, request.artist
    );
    let uri = format!("{MB_SEARCH}?query={}&fmt=json&limit=1", urlencode(&query));
    let json = get_json(client, &uri, &[("User-Agent", MB_UA)]).await?;
    let rec = json.get("recordings")?.as_array()?.first()?;
    let score = rec.get("score").and_then(|v| v.as_i64()).unwrap_or(0);
    if score < 70 {
        return None;
    }
    let title = rec
        .get("title")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let artist = rec
        .get("artist-credit")?
        .as_array()?
        .first()?
        .get("name")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let mut album = String::new();
    let mut release_mbid = None;
    if let Some(rel) = rec
        .get("releases")
        .and_then(|r| r.as_array())
        .and_then(|a| a.first())
    {
        release_mbid = rel
            .get("id")
            .and_then(|v| v.as_str())
            .map(|s| s.to_string());
        album = rel
            .get("title")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
    }
    Some(MusicBrainzHit {
        title,
        artist,
        album,
        release_mbid,
    })
}

/// LRCLIB 歌词（无鉴权 REST）：优先同步 LRC，无同步时退化为纯文本。
/// artist/track/album 用填充后的最终 meta（更准）。
pub(super) async fn fetch_lrclib_lyrics(
    client: &reqwest::Client,
    meta: &TrackMetadata,
) -> Option<String> {
    if meta.title.is_empty() || meta.artist.is_empty() {
        return None;
    }
    let mut uri = format!(
        "{LRCLIB_GET}?artist_name={}&track_name={}",
        urlencode(&meta.artist),
        urlencode(&meta.title)
    );
    if !meta.album.is_empty() {
        uri.push_str(&format!("&album_name={}", urlencode(&meta.album)));
    }
    let json = get_json(client, &uri, &[("User-Agent", MB_UA)]).await?;
    let synced = json
        .get("syncedLyrics")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    if !synced.is_empty() {
        return Some(synced.to_string());
    }
    let plain = json
        .get("plainLyrics")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    if plain.is_empty() {
        None
    } else {
        Some(plain.to_string())
    }
}

/// 按 MB release MBID 从 Cover Art Archive 取 500px 封面（302 → 图片流）
pub(super) async fn fetch_caa_cover(
    client: &reqwest::Client,
    release_mbid: &str,
) -> Option<(Vec<u8>, String)> {
    mb_throttle();
    download_cover(client, &format!("{CAA_FRONT}{release_mbid}/front-500")).await
}
