// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_DEEZER_H
#define ARCHOERA_SCRAPER_API_CLIENT_DEEZER_H

#include "common.h"

namespace archoera::scraper {

/// Deezer API 客户端（公开 API，无需 Key）
/// 用于：元数据补充、封面 fallback
class DeezerClient {
public:
    explicit DeezerClient(const ScraperConfig& cfg) : cfg_(cfg) {
    }
    ~DeezerClient() = default;

    DeezerClient(const DeezerClient&) = delete;
    DeezerClient& operator=(const DeezerClient&) = delete;

    /// 按 artist + title 搜索曲目，填充元数据和封面 URL
    /// 返回是否找到可接受的匹配
    bool searchTrack(const std::string& artist, const std::string& title,
                     ScrapeResult& result, std::string& outCoverUrl) {
        outCoverUrl.clear();
        if (artist.empty() && title.empty()) return false;

        std::string q;
        if (!artist.empty()) q += "artist:\"" + artist + "\"";
        if (!artist.empty() && !title.empty()) q += " ";
        if (!title.empty()) q += "track:\"" + title + "\"";

        std::string url = "https://api.deezer.com/search/track?q=" + urlEncode(q) + "&limit=5";
        std::string body;
        long code = 0;
        if (!httpGet(url, body, &code) || code != 200) return false;

        try {
            auto j = json::parse(body);
            if (!j.contains("data") || j["data"].empty()) return false;

            // 文件名优先匹配：artist 与 title 必须分别达标，任一不匹配则舍弃
            // 权重评分仅用于同台竞技排序，不用于放行判断
            double bestScore = -1.0;
            json best;
            for (auto& item : j["data"]) {
                std::string dzArtist = item.contains("artist") && item["artist"].contains("name")
                                           ? item["artist"]["name"].get<std::string>()
                                           : "";
                std::string dzTitle = item.contains("title") ? item["title"].get<std::string>() : "";
                double artistSim = similarity(artist, dzArtist);
                double titleSim = similarity(title, dzTitle);
                if (artistSim < 0.5 || titleSim < 0.5) continue;  // 任一不匹配 → 舍弃
                double s = artistSim + titleSim;
                if (s > bestScore) {
                    bestScore = s;
                    best = item;
                }
            }
            if (bestScore < 0.0) return false;  // 无任何候选通过 artist+title 双门槛

            // 填充元数据
            if (best.contains("title")) result.title = best["title"].get<std::string>();
            if (best.contains("artist") && best["artist"].contains("name")) {
                result.artist = best["artist"]["name"].get<std::string>();
            }
            if (best.contains("album") && best["album"].contains("title")) {
                result.album = best["album"]["title"].get<std::string>();
            }
            if (best.contains("album") && best["album"].contains("cover_big")) {
                outCoverUrl = best["album"]["cover_big"].get<std::string>();
            } else if (best.contains("album") && best["album"].contains("cover")) {
                outCoverUrl = best["album"]["cover"].get<std::string>();
            }
            if (best.contains("track_position")) {
                result.trackNumber = best["track_position"].get<int>();
            }
            if (best.contains("disk_number")) {
                result.discNumber = best["disk_number"].get<int>();
            }
            // 年份（release_date 格式："2020-03-15"）
            if (best.contains("release_date") && best["release_date"].is_string()) {
                std::string rd = best["release_date"].get<std::string>();
                if (rd.length() >= 4) {
                    try { result.year = std::stoi(rd.substr(0, 4)); } catch (...) {}
                }
            }
            result.scrapedSources.push_back("deezer");
            return true;
        } catch (const json::exception& e) {
            lastError_ = std::string("Deezer JSON 解析失败: ") + e.what();
        }
        return false;
    }

    /// 下载封面图片
    bool fetchCover(const std::string& coverUrl, ScrapeResult& result) {
        if (coverUrl.empty()) return false;
        std::vector<uint8_t> data;
        long code = 0;
        if (httpGetBinary(coverUrl, data, &code) && code == 200 && !data.empty()) {
            result.coverData = std::move(data);
            result.coverMime = detectImageMime(result.coverData);
            SCRAPER_LOGI(NULL, "[scraper]   Deezer 封面下载成功: %zu bytes, mime=%s",
                         result.coverData.size(), result.coverMime.c_str());
            return true;
        }
        SCRAPER_LOGE(NULL, "[scraper]   Deezer 封面下载失败: HTTP %ld, 数据大小=%zu",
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

#endif // ARCHOERA_SCRAPER_API_CLIENT_DEEZER_H
