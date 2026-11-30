// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#pragma once

/// Archoera 刮削器 —— 多源 API 客户端（header-only）
///
/// 包含：
/// - MusicBrainzClient: 查询元数据（MBID / ISRC / genre / composer 等）
/// - CoverArtArchiveClient: 获取专辑封面
/// - LrclibClient: 获取歌词
/// - DeezerClient / ItunesClient: 西方音乐补充源
/// - NeteaseClient / QQMusicClient / KugouClient / KuwoClient / MiguClient:
///   中文音乐源（多源并发 + 评分匹配），对中文音乐匹配率更高
///
/// 实现按数据源拆分在 api_client/ 下，本文件仅作聚合头，保持原有 include
/// 路径与 API。

#include "api_client/common.h"
#include "api_client/musicbrainz.h"
#include "api_client/cover_art.h"
#include "api_client/lrclib.h"
#include "api_client/deezer.h"
#include "api_client/itunes.h"
#include "api_client/chinese_base.h"
#include "api_client/netease.h"
#include "api_client/qqmusic.h"
#include "api_client/kugou.h"
#include "api_client/kuwo.h"
#include "api_client/migu.h"
#include "api_client/thread_pool.h"
#include "api_client/acoustid.h"
#include "api_client/metadata_resolver.h"
