// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// v2.1 增强：下载引擎自主寻找音乐元数据（标签 / 封面 / 歌词）
//
// 戒律 13.4（硬约束）：元数据一律引擎自取，**不依赖**外部 scraper 进程。
// 路径（全部 best-effort，任何一步失败都静默降级为缺省字段，不阻断下载）：
//   ① 内嵌标签提取：下载流自带 ID3v2 / Vorbis Comment（含封面）直接读；
//   ② 平台 API：Kugou → mobilecdn 搜索（按 hash 精确匹配，注入登录态
//      token/userid 尝试解锁 VIP 歌词）+ lyrics 两步走（fmt=lrc 直接解码，
//      fmt=krc 逐字歌词按非完全加密态解密：XOR + zlib inflate）；Netease →
//      weapi song/detail + song/lyric（复用现有加密与登录 cookie）；
//   ③ 兜底源（多源思路）：平台/内嵌均缺标题或歌手
//      （西方歌曲平台常匹配失败）→ MusicBrainz recording 搜索取权威元数据；
//      平台歌词失败 → LRCLIB；平台封面缺失 → Cover Art Archive（按 MB
//      release MBID）。MusicBrainz / CAA 共享 1 req/s 限速，全局节流。
//   ④ 封面下载：文件无内嵌封面时，依次平台封面 URL / CAA（限 50 MiB）。
//
// 登录态传递（下载是登录功能，元数据同样带登录态尝试）：Kugou 走
// crate::kugou_session()（setKugouSession 注入的 token/userid），Netease 走
// crate::netease_cookie()（setNeteaseCookie 注入）。无登录态时退化为匿名请求。
// ============================================================

use std::future::Future;
use std::path::Path;
use std::pin::Pin;

use crate::models::{EnqueueRequest, SourcePlatform};

mod cover;
mod embedded;
mod fallback;
mod krc;
mod kugou;
mod lyrics;
mod netease;
mod util;

#[cfg(test)]
mod tests;

pub use self::cover::download_cover;
pub use self::embedded::extract_embedded;

use self::fallback::{fetch_caa_cover, fetch_lrclib_lyrics, fetch_musicbrainz};
use self::kugou::{kugou_info, kugou_lyrics};
use self::netease::{netease_info, netease_lyrics};

/// 歌曲元数据（引擎自主寻找的结果；缺失字段为空串 / None）
#[derive(Debug, Clone, Default)]
pub struct TrackMetadata {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub cover_url: Option<String>,
    pub lyrics: Option<String>,
}

impl TrackMetadata {
    /// 用 [other] 填充自身空字段（自身已有值优先）
    pub fn fill_from(&mut self, other: &TrackMetadata) {
        if self.title.is_empty() {
            self.title = other.title.clone();
        }
        if self.artist.is_empty() {
            self.artist = other.artist.clone();
        }
        if self.album.is_empty() {
            self.album = other.album.clone();
        }
        if self.cover_url.is_none() {
            self.cover_url = other.cover_url.clone();
        }
        if self.lyrics.is_none() {
            self.lyrics = other.lyrics.clone();
        }
    }
}

/// 内嵌标签提取结果：元数据 + 是否已带封面（有内嵌封面则跳过平台封面下载）
pub struct EmbeddedMeta {
    pub meta: TrackMetadata,
    pub has_cover: bool,
}

/// 引擎丰富后的最终标签内容（供 [crate::tag::write_tags] 消费）
pub struct EnrichedMetadata {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub lyrics: Option<String>,
    /// (图片字节, mime)
    pub cover: Option<(Vec<u8>, String)>,
}

/// 下载完成后的元数据增强入口（tasks.rs `run_task` 调用）。
///
/// 合并优先级：enqueue 传入 > 平台 API > 文件内嵌（封面/歌词 enqueue 没有，
/// 自然落到平台）。平台/内嵌都缺时走兜底源：MusicBrainz 元数据 + CAA 封面 +
/// LRCLIB 歌词。封面仅在内嵌缺失时下载（平台 URL → CAA）。
pub async fn enrich_file(
    client: &reqwest::Client,
    request: &EnqueueRequest,
    path: &Path,
) -> EnrichedMetadata {
    let embedded = extract_embedded(path);

    // 平台信息（标题/歌手/专辑/封面 URL）与歌词并行拉取
    let (platform, lyrics) = tokio::join!(
        fetch_platform_info(client, request),
        fetch_platform_lyrics(client, request),
    );

    let mut meta = TrackMetadata {
        title: request.title.clone(),
        artist: request.artist.clone(),
        album: request.album.clone().unwrap_or_default(),
        cover_url: request.cover_url.clone(),
        // 强制重写歌词：enqueue 传入的标准 LRC 视为权威（Dart 侧已从标准源取回）。
        lyrics: request.lyrics.clone().filter(|s| !s.trim().is_empty()),
    };
    meta.fill_from(&platform);
    meta.fill_from(&embedded.meta);
    // 不可信歌词源（直传源：内嵌/平台歌词常为站点广告或非标准格式）——
    // 强制丢弃内嵌歌词，仅保留 enqueue 传入的标准 LRC；为空则留给下方
    // LRCLIB 兜底（绝不再回落到广告词）。可信度来自能力注册表。
    if !metadata_capability_for(request.source).trusted_lyrics {
        meta.lyrics = request.lyrics.clone().filter(|s| !s.trim().is_empty());
    }
    if meta.lyrics.is_none() {
        meta.lyrics = lyrics;
    }

    // 兜底源（尤其西方歌曲，平台搜索常匹配失败）：title/artist 均缺 → MusicBrainz
    let mb_hit = if meta.title.is_empty() || meta.artist.is_empty() {
        fetch_musicbrainz(client, request).await
    } else {
        None
    };
    if let Some(hit) = &mb_hit {
        meta.fill_from(&TrackMetadata {
            title: hit.title.clone(),
            artist: hit.artist.clone(),
            album: hit.album.clone(),
            cover_url: None,
            lyrics: None,
        });
    }

    // 歌词：平台失败 → LRCLIB（用填充后的 title/artist 匹配）
    if meta.lyrics.is_none() {
        if let Some(l) = fetch_lrclib_lyrics(client, &meta).await {
            meta.lyrics = Some(l);
        }
    }

    let cover = if embedded.has_cover {
        None
    } else if let Some(url) = &meta.cover_url {
        download_cover(client, url).await
    } else if let Some(hit) = &mb_hit {
        match &hit.release_mbid {
            Some(rid) => fetch_caa_cover(client, rid).await,
            None => None,
        }
    } else {
        None
    };

    // 内置广告清洗（全音源、全端一致）：字段值整体为广告则删除，歌词逐行删除
    // 广告行（如「资源来自 XX 云音乐」「获取更多无损音乐 https://…」）。
    EnrichedMetadata {
        title: crate::sanitize::sanitize_field(&meta.title).unwrap_or_default(),
        artist: crate::sanitize::sanitize_field(&meta.artist).unwrap_or_default(),
        album: crate::sanitize::sanitize_field(&meta.album).unwrap_or_default(),
        lyrics: meta
            .lyrics
            .as_deref()
            .and_then(crate::sanitize::sanitize_lyrics),
        cover,
    }
}

/// 平台元数据能力契约（能力表注册点，与 URL 解析注册表 [crate::resolvers::resolver_for] 解耦）。
///
/// 每个音源可按需实现；未实现（注册表中 `provider = None`）的音源返回默认
/// 元数据 / 无平台歌词，交由 enqueue 传入字段 + 兜底源（MusicBrainz / LRCLIB）补全。
pub trait PlatformMetadataProvider: Send + Sync {
    /// 平台元数据（标题 / 歌手 / 专辑 / 封面 URL）。
    fn fetch_info<'a>(
        &'a self,
        client: &'a reqwest::Client,
        request: &'a EnqueueRequest,
    ) -> Pin<Box<dyn Future<Output = TrackMetadata> + Send + 'a>>;

    /// 平台歌词（标准 LRC）。
    fn fetch_lyrics<'a>(
        &'a self,
        client: &'a reqwest::Client,
        request: &'a EnqueueRequest,
    ) -> Pin<Box<dyn Future<Output = Option<String>> + Send + 'a>>;
}

/// Kugou 平台元数据实现（mobilecdn 搜索 + lyrics 两步走）。
struct KugouMetadataProvider;
/// Netease 平台元数据实现（weapi song/detail + song/lyric）。
struct NeteaseMetadataProvider;

impl PlatformMetadataProvider for KugouMetadataProvider {
    fn fetch_info<'a>(
        &'a self,
        client: &'a reqwest::Client,
        request: &'a EnqueueRequest,
    ) -> Pin<Box<dyn Future<Output = TrackMetadata> + Send + 'a>> {
        Box::pin(kugou_info(client, request))
    }

    fn fetch_lyrics<'a>(
        &'a self,
        client: &'a reqwest::Client,
        request: &'a EnqueueRequest,
    ) -> Pin<Box<dyn Future<Output = Option<String>> + Send + 'a>> {
        Box::pin(kugou_lyrics(client, request))
    }
}

impl PlatformMetadataProvider for NeteaseMetadataProvider {
    fn fetch_info<'a>(
        &'a self,
        client: &'a reqwest::Client,
        request: &'a EnqueueRequest,
    ) -> Pin<Box<dyn Future<Output = TrackMetadata> + Send + 'a>> {
        Box::pin(netease_info(client, request))
    }

    fn fetch_lyrics<'a>(
        &'a self,
        client: &'a reqwest::Client,
        request: &'a EnqueueRequest,
    ) -> Pin<Box<dyn Future<Output = Option<String>> + Send + 'a>> {
        Box::pin(netease_lyrics(client, request))
    }
}

/// 单音源元数据能力项。
pub struct SourceMetadataCapability {
    /// 平台实现；`None` = 无平台接口（元数据/歌词返回默认）。
    pub provider: Option<&'static dyn PlatformMetadataProvider>,
    /// 平台 / 内嵌歌词是否可信。直传源的歌词常为站点广告，置 `false`：
    /// 仅保留 enqueue 传入的标准 LRC，其余留给 LRCLIB 兜底。
    pub trusted_lyrics: bool,
}

static KUGOU_META_IMPL: KugouMetadataProvider = KugouMetadataProvider;
static NETEASE_META_IMPL: NeteaseMetadataProvider = NeteaseMetadataProvider;

static KUGOU_META: SourceMetadataCapability = SourceMetadataCapability {
    provider: Some(&KUGOU_META_IMPL),
    trusted_lyrics: true,
};
static NETEASE_META: SourceMetadataCapability = SourceMetadataCapability {
    provider: Some(&NETEASE_META_IMPL),
    trusted_lyrics: true,
};
/// QM / Streaming 及未来未知音源：无平台接口，歌词沿用内嵌/平台默认（可信）。
static DEFAULT_META: SourceMetadataCapability = SourceMetadataCapability {
    provider: None,
    trusted_lyrics: true,
};

/// 音源元数据能力注册表：新增音源只需在此追加一项（或复用 [DEFAULT_META]）。
///
/// - Kugou / Netease → 各自平台实现
/// - Qqmusic / Streaming / Bilibili / 未知 → [DEFAULT_META]
pub fn metadata_capability_for(source: SourcePlatform) -> &'static SourceMetadataCapability {
    match source {
        SourcePlatform::Kugou => &KUGOU_META,
        SourcePlatform::Netease => &NETEASE_META,
        SourcePlatform::Qqmusic
        | SourcePlatform::Streaming
        | SourcePlatform::Bilibili
        | SourcePlatform::Unknown => &DEFAULT_META,
    }
}

/// ② 平台信息拉取（按能力注册表分发）
pub async fn fetch_platform_info(
    client: &reqwest::Client,
    request: &EnqueueRequest,
) -> TrackMetadata {
    match metadata_capability_for(request.source).provider {
        Some(provider) => provider.fetch_info(client, request).await,
        // QM / Streaming / 未知：无 Rust 侧平台接口，用 enqueue 传入元数据
        // + 兜底源（MusicBrainz / CAA）补全。
        None => TrackMetadata::default(),
    }
}

/// ② 平台歌词拉取（按能力注册表分发）
pub async fn fetch_platform_lyrics(
    client: &reqwest::Client,
    request: &EnqueueRequest,
) -> Option<String> {
    match metadata_capability_for(request.source).provider {
        Some(provider) => provider.fetch_lyrics(client, request).await,
        // 歌词兜底：enqueue 未带歌词时走 LRCLIB（见 enrich_file）。
        None => None,
    }
}
