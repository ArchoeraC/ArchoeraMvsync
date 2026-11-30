// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_MUSICBRAINZ_H
#define ARCHOERA_SCRAPER_API_CLIENT_MUSICBRAINZ_H

#include "common.h"

namespace archoera::scraper {

/// MusicBrainz API 客户端
class MusicBrainzClient {
public:
    explicit MusicBrainzClient(const ScraperConfig& cfg)
        : cfg_(cfg), lastReq_(std::chrono::steady_clock::now() - std::chrono::hours(1))
    {
    }

    ~MusicBrainzClient() = default;

    MusicBrainzClient(const MusicBrainzClient&) = delete;
    MusicBrainzClient& operator=(const MusicBrainzClient&) = delete;

    /// 查询曲目元数据（按 artist + title）
    ScrapeResult queryRecording(const TrackInfo& track) {
        rateLimit();
        ScrapeResult result;
        result.trackId = track.id;

        std::string url = "https://musicbrainz.org/ws/2/recording/?query=recording:\"" +
            urlEncode(track.title) + "\"%20AND%20artist:\"" +
            urlEncode(track.artist) + "\"&fmt=json&limit=1";

        std::string body;
        long code = 0;
        if (httpGet(url, body, &code) && code == 200) {
            try {
                auto j = json::parse(body);
                if (j.contains("recordings") && !j["recordings"].empty()) {
                    auto& rec = j["recordings"][0];
                    if (rec.contains("id")) result.mbid = rec["id"].get<std::string>();
                    if (rec.contains("isrcs") && !rec["isrcs"].empty()) {
                        result.isrc = rec["isrcs"][0].get<std::string>();
                    }
                    if (rec.contains("releases") && !rec["releases"].empty()) {
                        auto& rel = rec["releases"][0];
                        if (rel.contains("release-group") && rel["release-group"].contains("id")) {
                            result.albumMbid = rel["release-group"]["id"].get<std::string>();
                        }
                    }
                    result.scrapedSources.push_back("musicbrainz");
                }
            } catch (const json::exception& e) {
                lastError_ = std::string("JSON 解析失败: ") + e.what();
            }
        } else {
            lastError_ = "MusicBrainz 查询失败: HTTP " + std::to_string(code);
        }

        // 如有 MBID，查询详细元数据
        if (result.mbid) {
            rateLimit();
            std::string detailUrl = "https://musicbrainz.org/ws/2/recording/" +
                *result.mbid + "?inc=genres+labels+artist-credits+releases+isrcs+artist-rels+recording-rels&fmt=json";
            std::string detailBody;
            long detailCode = 0;
            if (httpGet(detailUrl, detailBody, &detailCode) && detailCode == 200) {
                try {
                    auto j = json::parse(detailBody);
                    
                    // 流派
                    if (j.contains("genres") && !j["genres"].empty()) {
                        result.genre = j["genres"][0]["name"].get<std::string>();
                    }
                    
                    // 唱片公司
                    if (j.contains("releases") && !j["releases"].empty()) {
                        auto& rel = j["releases"][0];
                        if (rel.contains("label-info") && !rel["label-info"].empty()) {
                            if (rel["label-info"][0].contains("label") &&
                                rel["label-info"][0]["label"].contains("name")) {
                                result.label = rel["label-info"][0]["label"]["name"].get<std::string>();
                            }
                        }
                        
                        // 年份
                        if (rel.contains("date") && rel["date"].is_string()) {
                            std::string dateStr = rel["date"].get<std::string>();
                            if (dateStr.length() >= 4) {
                                try {
                                    result.year = std::stoi(dateStr.substr(0, 4));
                                } catch (...) {}
                            }
                        }
                        
                        // 曲目编号
                        if (rel.contains("media") && rel["media"].is_array() && !rel["media"].empty()) {
                            auto& media = rel["media"][0];
                            // 碟片总数
                            result.discTotal = static_cast<int>(rel["media"].size());
                            if (media.contains("position")) {
                                result.discNumber = media["position"].get<int>();
                            }
                            if (media.contains("track-count")) {
                                result.trackTotal = media["track-count"].get<int>();
                            }
                            if (media.contains("tracks") && media["tracks"].is_array()) {
                                for (auto& t : media["tracks"]) {
                                    if (t.contains("recording") && t["recording"].contains("id") &&
                                        t["recording"]["id"] == *result.mbid) {
                                        if (t.contains("position")) {
                                            result.trackNumber = t["position"].get<int>();
                                        }
                                        break;
                                    }
                                }
                            }
                        }
                    }
                    
                    // 艺术家 MBID
                    if (j.contains("artist-credit") && !j["artist-credit"].empty()) {
                        if (j["artist-credit"][0].contains("artist") &&
                            j["artist-credit"][0]["artist"].contains("id")) {
                            result.artistMbid = j["artist-credit"][0]["artist"]["id"].get<std::string>();
                        }
                        
                        // 艺术家名称（修正）
                        if (j["artist-credit"][0].contains("name")) {
                            result.artist = j["artist-credit"][0]["name"].get<std::string>();
                        }
                    }
                    
                    // 作曲家（从 artist-rels 中提取）
                    if (j.contains("relations") && j["relations"].is_array()) {
                        for (auto& rel : j["relations"]) {
                            if (rel.contains("type") && rel["type"] == "composer" &&
                                rel.contains("artist") && rel["artist"].contains("name")) {
                                result.composer = rel["artist"]["name"].get<std::string>();
                                break;
                            }
                        }
                    }
                    
                } catch (const json::exception& e) {
                    lastError_ = std::string("详细元数据解析失败: ") + e.what();
                }
            }
        }

        // 校验 MusicBrainz 返回结果是否与原始文件元数据匹配
        // 如果不匹配，保留 MBID/ISRC 等标识符，但清空可能被错误覆盖的元数据字段，
        // 避免将不相关音乐的封面/歌词/流派写入用户文件。
        if (result.mbid) {
            std::string mbArtist = result.artist.value_or("");
            std::string mbTitle = result.title.value_or("");
            // MB 未返回 artist/title 时，用文件名解析值回填，防止下游源
            // （Deezer/iTunes）通过 mergeIdentity 填入不相关结果（如机翻名）。
            bool artistOK;
            if (mbArtist.empty()) {
                result.artist = track.artist;
                artistOK = true;
            } else {
                artistOK = isSimilar(track.artist, mbArtist) ||
                           (!track.albumArtist.empty() && isSimilar(track.albumArtist, mbArtist));
            }
            bool titleOK;
            if (mbTitle.empty()) {
                result.title = track.title;
                titleOK = true;
            } else {
                titleOK = isSimilar(track.title, mbTitle);
            }
            if (!artistOK || !titleOK) {
                SCRAPER_LOGW(NULL,
                    "[scraper]   ⚠ MusicBrainz 匹配结果可疑，放弃覆盖元数据: 原始=%s - %s, MB=%s - %s",
                    track.artist.c_str(), track.title.c_str(),
                    mbArtist.c_str(), mbTitle.c_str());
                // 仅保留 MusicBrainz 标识符，其余元数据字段置空
                result.title.reset();
                result.artist.reset();
                result.album.reset();
                result.albumArtist.reset();
                result.composer.reset();
                result.genre.reset();
                result.label.reset();
                result.trackNumber.reset();
                result.discNumber.reset();
                result.year.reset();
                // 不获取封面和歌词，因为 release 可能不匹配
                result.albumMbid.reset();
            }
        }

        return result;
    }

    const std::string& lastError() const { return lastError_; }

    // rateLimit / httpGet 对外开放，供 MetadataResolver 指纹回退使用
    void rateLimit() {
        auto now = std::chrono::steady_clock::now();
        auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(now - lastReq_);
        if (elapsed.count() < cfg_.rateLimitMs) {
            std::this_thread::sleep_for(
                std::chrono::milliseconds(cfg_.rateLimitMs - elapsed.count()));
        }
        lastReq_ = std::chrono::steady_clock::now();
    }

    bool httpGet(const std::string& url, std::string& body, long* code) {
        body.clear();
        std::string err;
        const bool ok = http_.perform("GET", url, cfg_.userAgent,
                                      cfg_.requestTimeoutMs, {}, nullptr, body, code, err);
        if (!ok) lastError_ = "GET 失败: " + err;
        return ok;
    }

 private:

    /// 判断两个字符串是否相似（阈值 0.65）
    static bool isSimilar(const std::string& a, const std::string& b) {
        return similarity(a, b) >= 0.65;
    }

    HttpClient http_;
    const ScraperConfig& cfg_;
    std::chrono::steady_clock::time_point lastReq_;
    std::string lastError_;
};

} // namespace archoera::scraper

#endif // ARCHOERA_SCRAPER_API_CLIENT_MUSICBRAINZ_H
