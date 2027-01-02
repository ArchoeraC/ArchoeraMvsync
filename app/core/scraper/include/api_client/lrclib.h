// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_LRCLIB_H
#define ARCHOERA_SCRAPER_API_CLIENT_LRCLIB_H

#include "common.h"

namespace archoera::scraper {

/// LRCLIB 歌词客户端
class LrclibClient {
public:
    explicit LrclibClient(const ScraperConfig& cfg)
        : cfg_(cfg)
    {
    }

    ~LrclibClient() = default;

    LrclibClient(const LrclibClient&) = delete;
    LrclibClient& operator=(const LrclibClient&) = delete;

    /// 获取歌词
    bool fetchLyrics(const std::string& artist, const std::string& title,
                     const std::string& album, int durationSec, ScrapeResult& result) {
        std::string url = "https://lrclib.net/api/get";
        url += "?artist_name=" + urlEncode(artist);
        url += "&track_name=" + urlEncode(title);
        if (!album.empty()) {
            url += "&album_name=" + urlEncode(album);
        }
        if (durationSec > 0) {
            url += "&duration=" + std::to_string(durationSec);
        }

        std::string body;
        long code = 0;
        if (httpGet(url, body, &code) && code == 200) {
            try {
                auto j = json::parse(body);
                // 优先使用同步歌词，否则使用纯文本歌词
                if (j.contains("syncedLyrics") && j["syncedLyrics"].is_string() &&
                    !j["syncedLyrics"].get<std::string>().empty()) {
                    result.lyrics = j["syncedLyrics"].get<std::string>();
                    return true;
                }
                if (j.contains("plainLyrics") && j["plainLyrics"].is_string() &&
                    !j["plainLyrics"].get<std::string>().empty()) {
                    result.lyrics = j["plainLyrics"].get<std::string>();
                    return true;
                }
            } catch (const json::exception& e) {
                lastError_ = std::string("lyrics JSON parse failed: ") + e.what();
            }
        }
        return false;
    }

    const std::string& lastError() const { return lastError_; }

private:
    bool httpGet(const std::string& url, std::string& body, long* code) {
        body.clear();

        std::string err;
        const bool ok = http_.perform("GET", url, cfg_.userAgent,
                                      cfg_.requestTimeoutMs, {}, nullptr, body, code, err);
        if (!ok) lastError_ = "GET failed: " + err;
        return ok;
    }

    HttpClient http_;
    const ScraperConfig& cfg_;
    std::string lastError_;
};

} // namespace archoera::scraper

#endif // ARCHOERA_SCRAPER_API_CLIENT_LRCLIB_H
