// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_COVER_ART_H
#define ARCHOERA_SCRAPER_API_CLIENT_COVER_ART_H

#include "common.h"

namespace archoera::scraper {

/// Cover Art Archive 客户端
class CoverArtArchiveClient {
public:
    explicit CoverArtArchiveClient(const ScraperConfig& cfg)
        : cfg_(cfg)
    {
    }

    ~CoverArtArchiveClient() = default;

    CoverArtArchiveClient(const CoverArtArchiveClient&) = delete;
    CoverArtArchiveClient& operator=(const CoverArtArchiveClient&) = delete;

    /// 获取专辑封面
    bool fetchCover(const std::string& albumMbid, ScrapeResult& result) {
        std::string url = "https://coverartarchive.org/release/" + albumMbid + "/front";

        std::vector<uint8_t> data;
        long code = 0;
        if (httpGetBinary(url, data, &code) && code == 200 && !data.empty()) {
            result.coverData = std::move(data);
            result.coverMime = detectImageMime(result.coverData);
            SCRAPER_LOGI(NULL, "[scraper]   Cover Art Archive cover download ok: %zu bytes, mime=%s",
                         result.coverData.size(), result.coverMime.c_str());
            return true;
        }
        SCRAPER_LOGE(NULL, "[scraper]   Cover Art Archive download failed: HTTP %ld, size=%zu bytes",
                     code, data.size());
        return false;
    }

    const std::string& lastError() const { return lastError_; }

private:
    bool httpGetBinary(const std::string& url, std::vector<uint8_t>& data, long* code) {
        data.clear();
        std::string text;
        std::string err;
        const bool ok = http_.perform("GET", url, cfg_.userAgent,
                                      cfg_.requestTimeoutMs, {}, nullptr, text, code, err);
        if (!ok) {
            lastError_ = "GET failed: " + err;
            return false;
        }
        data.assign(text.begin(), text.end());
        return true;
    }

    HttpClient http_;
    const ScraperConfig& cfg_;
    std::string lastError_;
};

} // namespace archoera::scraper

#endif // ARCHOERA_SCRAPER_API_CLIENT_COVER_ART_H
