// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_ITUNES_H
#define ARCHOERA_SCRAPER_API_CLIENT_ITUNES_H

#include "common.h"

namespace archoera::scraper {

/// iTunes Search API 客户端（公开 API，无需 Key）
/// 用于：元数据补充、封面 fallback
class ItunesClient {
public:
    explicit ItunesClient(const ScraperConfig& cfg) : cfg_(cfg) {
    }
    ~ItunesClient() = default;

    ItunesClient(const ItunesClient&) = delete;
    ItunesClient& operator=(const ItunesClient&) = delete;

    bool searchTrack(const std::string& artist, const std::string& title,
                     ScrapeResult& result, std::string& outCoverUrl) {
        outCoverUrl.clear();
        if (artist.empty() && title.empty()) return false;

        std::string term = artist + " " + title;
        std::string url = "https://itunes.apple.com/search?term=" + urlEncode(term)
                        + "&entity=song&limit=10";
        std::string body;
        long code = 0;
        if (!httpGet(url, body, &code) || code != 200) return false;

        try {
            auto j = json::parse(body);
            if (!j.contains("results") || j["results"].empty()) return false;

            // 文件名优先匹配：artist 与 title 必须分别达标，任一不匹配则舍弃
            double bestScore = -1.0;
            json best;
            for (auto& item : j["results"]) {
                std::string itArtist = item.contains("artistName") ? item["artistName"].get<std::string>() : "";
                std::string itTitle = item.contains("trackName") ? item["trackName"].get<std::string>() : "";
                double artistSim = similarity(artist, itArtist);
                double titleSim = similarity(title, itTitle);
                if (artistSim < 0.5 || titleSim < 0.5) continue;  // 任一不匹配 → 舍弃
                double s = artistSim + titleSim;
                if (s > bestScore) {
                    bestScore = s;
                    best = item;
                }
            }
            if (bestScore < 0.0) return false;  // 无任何候选通过 artist+title 双门槛

            if (best.contains("trackName")) result.title = best["trackName"].get<std::string>();
            if (best.contains("artistName")) result.artist = best["artistName"].get<std::string>();
            if (best.contains("collectionName")) result.album = best["collectionName"].get<std::string>();
            if (best.contains("primaryGenreName")) result.genre = best["primaryGenreName"].get<std::string>();
            if (best.contains("trackNumber")) result.trackNumber = best["trackNumber"].get<int>();
            if (best.contains("discNumber")) result.discNumber = best["discNumber"].get<int>();
            // 年份（releaseDate 格式："2020-01-15T08:00:00Z"）
            if (best.contains("releaseDate") && best["releaseDate"].is_string()) {
                std::string rd = best["releaseDate"].get<std::string>();
                if (rd.length() >= 4) {
                    try { result.year = std::stoi(rd.substr(0, 4)); } catch (...) {}
                }
            }
            if (best.contains("artworkUrl600")) {
                outCoverUrl = best["artworkUrl600"].get<std::string>();
            } else if (best.contains("artworkUrl100")) {
                outCoverUrl = best["artworkUrl100"].get<std::string>();
            }
            result.scrapedSources.push_back("itunes");
            return true;
        } catch (const json::exception& e) {
            lastError_ = std::string("iTunes JSON 解析失败: ") + e.what();
        }
        return false;
    }

    bool fetchCover(const std::string& coverUrl, ScrapeResult& result) {
        if (coverUrl.empty()) return false;
        std::vector<uint8_t> data;
        long code = 0;
        if (httpGetBinary(coverUrl, data, &code) && code == 200 && !data.empty()) {
            result.coverData = std::move(data);
            result.coverMime = detectImageMime(result.coverData);
            SCRAPER_LOGI(NULL, "[scraper]   iTunes 封面下载成功: %zu bytes, mime=%s",
                         result.coverData.size(), result.coverMime.c_str());
            return true;
        }
        SCRAPER_LOGE(NULL, "[scraper]   iTunes 封面下载失败: HTTP %ld, 数据大小=%zu",
                     code, data.size());
        return false;
    }

    const std::string& lastError() const { return lastError_; }

private:
    bool httpGet(const std::string& url, std::string& body, long* code) {
        body.clear();
        std::string err;
        const bool ok = http_.perform("GET", url, cfg_.userAgent,
                                      cfg_.requestTimeoutMs, {}, nullptr, body, code, err);
        if (!ok) lastError_ = "GET 失败: " + err;
        return ok;
    }

    bool httpGetBinary(const std::string& url, std::vector<uint8_t>& data, long* code) {
        data.clear();
        std::string text;
        std::string err;
        const bool ok = http_.perform("GET", url, cfg_.userAgent,
                                      cfg_.requestTimeoutMs, {}, nullptr, text, code, err);
        if (!ok) {
            lastError_ = "GET 失败: " + err;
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

#endif // ARCHOERA_SCRAPER_API_CLIENT_ITUNES_H
