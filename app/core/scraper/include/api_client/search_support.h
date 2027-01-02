// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_SEARCH_SUPPORT_H
#define ARCHOERA_SCRAPER_API_CLIENT_SEARCH_SUPPORT_H

/// Archoera 刮削器 —— 公开搜索源（Deezer / iTunes）共用逻辑（header-only）。
///
/// 两个西方补充源的结构一致：搜索 JSON → 按 artist+title 双门槛挑最佳候选
/// → 填充元数据 → 下载封面。这里只抽「与具体 API 字段无关」的部分，
/// 字段映射仍留在各自客户端，避免把两家的 JSON 形状耦合进共享层。

#include "common.h"

#include <algorithm>
#include <cstddef>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace archoera::scraper::search_support {

/// 在候选列表中挑出 artist / title 相似度均达标（各 ≥0.5）且总分最高的一项。
///
/// 权重评分仅用于同台竞技排序，不用于放行判断——任一维度不达标直接舍弃。
/// @return 命中下标；无候选通过双门槛时返回 std::nullopt。
inline std::optional<size_t> pickBestCandidate(const std::vector<std::string>& artists,
                                               const std::vector<std::string>& titles,
                                               const std::string& artist,
                                               const std::string& title) {
    double bestScore = -1.0;
    std::optional<size_t> best;
    const size_t count = std::min(artists.size(), titles.size());
    for (size_t i = 0; i < count; ++i) {
        const double artistSim = similarity(artist, artists[i]);
        const double titleSim = similarity(title, titles[i]);
        if (artistSim < 0.5 || titleSim < 0.5) continue;
        const double s = artistSim + titleSim;
        if (s > bestScore) {
            bestScore = s;
            best = i;
        }
    }
    return best;
}

/// 从 "YYYY-MM-DD…" 形式的发布日期取年份（前 4 字符）。
/// 长度不足或不是数字时返回 std::nullopt（调用方保持原值不动）。
inline std::optional<int> yearFromDatePrefix(const std::string& date) {
    if (date.length() < 4) return std::nullopt;
    try {
        return std::stoi(date.substr(0, 4));
    } catch (...) {
        return std::nullopt;
    }
}

/// 同步 GET 文本。失败时把 `GET 失败: …` 写入 @p lastError（与各客户端原语义一致）。
inline bool httpGetText(HttpClient& http, const ScraperConfig& cfg, const std::string& url,
                        std::string& body, long* code, std::string& lastError) {
    body.clear();
    std::string err;
    const bool ok = http.perform("GET", url, cfg.userAgent,
                                 cfg.requestTimeoutMs, {}, nullptr, body, code, err);
    if (!ok) lastError = "GET failed: " + err;
    return ok;
}

/// 同步 GET 二进制（按文本承载后逐字节拷贝，与各客户端原实现一致）。
inline bool httpGetBinary(HttpClient& http, const ScraperConfig& cfg, const std::string& url,
                          std::vector<uint8_t>& data, long* code, std::string& lastError) {
    data.clear();
    std::string text;
    std::string err;
    const bool ok = http.perform("GET", url, cfg.userAgent,
                                 cfg.requestTimeoutMs, {}, nullptr, text, code, err);
    if (!ok) {
        lastError = "GET failed: " + err;
        return false;
    }
    data.assign(text.begin(), text.end());
    return true;
}

/// 下载封面并识别 MIME（HTTP 200 且数据非空才算成功）。
/// @param source 日志里的数据源名称（"Deezer" / "iTunes"）。
inline bool downloadCover(HttpClient& http, const ScraperConfig& cfg, const char* source,
                          const std::string& coverUrl, ScrapeResult& result,
                          std::string& lastError) {
    if (coverUrl.empty()) return false;
    std::vector<uint8_t> data;
    long code = 0;
    if (httpGetBinary(http, cfg, coverUrl, data, &code, lastError) && code == 200 && !data.empty()) {
        result.coverData = std::move(data);
        result.coverMime = detectImageMime(result.coverData);
        SCRAPER_LOGI(NULL, "[scraper]   %s cover download ok: %zu bytes, mime=%s",
                     source, result.coverData.size(), result.coverMime.c_str());
        return true;
    }
    SCRAPER_LOGE(NULL, "[scraper]   %s cover download failed: HTTP %ld, size=%zu bytes",
                 source, code, data.size());
    return false;
}

} // namespace archoera::scraper::search_support

#endif // ARCHOERA_SCRAPER_API_CLIENT_SEARCH_SUPPORT_H
