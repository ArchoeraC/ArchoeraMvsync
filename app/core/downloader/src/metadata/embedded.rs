// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

// ============================================================
// 内嵌标签提取（ID3v2 / Vorbis Comment / MP4 ilst，经 lofty）
// ============================================================

use std::path::Path;

use lofty::prelude::*;
use lofty::probe::Probe;
use lofty::tag::Accessor;

use super::{EmbeddedMeta, TrackMetadata};

/// ① 提取下载文件内嵌标签（ID3v2 / Vorbis Comment / MP4 ilst）。
/// 读取失败视为无元数据（不阻断）。
pub fn extract_embedded(path: &Path) -> EmbeddedMeta {
    let mut meta = TrackMetadata::default();
    let mut has_cover = false;
    if let Ok(tagged) = Probe::open(path).and_then(|p| p.read()) {
        if let Some(tag) = tagged.primary_tag() {
            meta.title = tag.title().unwrap_or_default().to_string();
            meta.artist = tag.artist().unwrap_or_default().to_string();
            meta.album = tag.album().unwrap_or_default().to_string();
            has_cover = !tag.pictures().is_empty();
        }
    }
    // 带 ID3v2 前缀的 FLAC（Netease 残留）：写标签时会字节级剥离前缀，内嵌
    // 封面若只存在于前缀内则会被丢掉。此时不信任内嵌封面，强制走平台封面
    // 下载补充，避免剥离后文件变成无封面。
    if has_cover && crate::tag::flac_has_id3v2_prefix(path) {
        has_cover = false;
    }
    EmbeddedMeta { meta, has_cover }
}
