// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_ITUNES_H
#define ARCHOERA_SCRAPER_API_CLIENT_ITUNES_H

#include "common.h"
#include "search_support.h"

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
        if (!search_support::httpGetText(http_, cfg_, url, body, &code, lastError_) || code != 200) {
            return false;
        }

        try {
            auto j = json::parse(body);
            if (!j.contains("results") || j["results"].empty()) return false;

            // 文件名优先匹配：artist 与 title 必须分别达标，任一不匹配则舍弃
            std::vector<const json*> candidates;
            std::vector<std::string> candidatesArtist;
            std::vector<std::string> candidatesTitle;
            candidates.reserve(j["results"].size());
            candidatesArtist.reserve(j["results"].size());
            candidatesTitle.reserve(j["results"].size());
            for (const auto& item : j["results"]) {
                candidates.push_back(&item);
                candidatesArtist.push_back(item.contains("artistName")
                                               ? item["artistName"].get<std::string>()
                                               : "");
                candidatesTitle.push_back(item.contains("trackName")
                                              ? item["trackName"].get<std::string>()
                                              : "");
            }
            const auto bestIndex = search_support::pickBestCandidate(
                candidatesArtist, candidatesTitle, artist, title);
            if (!bestIndex) return false;  // 无任何候选通过 artist+title 双门槛
            const json& best = *candidates[*bestIndex];

            if (best.contains("trackName")) result.title = best["trackName"].get<std::string>();
            if (best.contains("artistName")) result.artist = best["artistName"].get<std::string>();
            if (best.contains("collectionName")) result.album = best["collectionName"].get<std::string>();
            if (best.contains("primaryGenreName")) result.genre = best["primaryGenreName"].get<std::string>();
            if (best.contains("trackNumber")) result.trackNumber = best["trackNumber"].get<int>();
            if (best.contains("discNumber")) result.discNumber = best["discNumber"].get<int>();
            // 年份（releaseDate 格式："2020-01-15T08:00:00Z"）
            if (best.contains("releaseDate") && best["releaseDate"].is_string()) {
                if (auto year = search_support::yearFromDatePrefix(
                        best["releaseDate"].get<std::string>())) {
                    result.year = *year;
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
            lastError_ = std::string("iTunes JSON parse failed: ") + e.what();
        }
        return false;
    }

    bool fetchCover(const std::string& coverUrl, ScrapeResult& result) {
        return search_support::downloadCover(http_, cfg_, "iTunes", coverUrl, result, lastError_);
    }

    const std::string& lastError() const { return lastError_; }

private:
    HttpClient http_;
    const ScraperConfig& cfg_;
    std::string lastError_;
};

} // namespace archoera::scraper

#endif // ARCHOERA_SCRAPER_API_CLIENT_ITUNES_H
