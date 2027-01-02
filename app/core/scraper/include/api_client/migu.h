// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_MIGU_H
#define ARCHOERA_SCRAPER_API_CLIENT_MIGU_H

#include "chinese_base.h"

namespace archoera::scraper {

/// 咪咕音乐客户端
class MiguClient : public ChineseMusicClientBase {
public:
    explicit MiguClient(const ScraperConfig& cfg) : ChineseMusicClientBase(cfg) {}

    std::vector<ChineseSong> searchTrack(const std::string& artist,
                                          const std::string& title) override {
        (void)artist;
        std::vector<ChineseSong> songs;
        std::string url = "https://m.music.migu.cn/migu/remoting/scr_search_tag"
                          "?rows=10&type=2&keyword=" +
                          urlEncode(title) + "&pgc=1";
        std::string body;
        long code = 0;
        std::vector<std::pair<std::string, std::string>> hdrs = {
            {"Referer", "https://m.music.migu.cn/"},
            {"User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0"},
        };
        if (!httpGet(url, body, &code, hdrs) || code != 200) {
            SCRAPER_LOGE(NULL, "[scraper]   Migu API failed: HTTP %ld", code);
            return songs;
        }

        try {
            auto j = json::parse(body);
            for (auto& entry : j.value("musics", json::array())) {
                ChineseSong cs;
                cs.id = entry.value("copyrightId", "");
                cs.name = entry.value("songName", "");
                cs.artist = entry.value("singerName", "");
                cs.album = entry.value("albumName", "");
                cs.albumImg = entry.value("cover", "");
                cs.resource = "migu";
                songs.push_back(std::move(cs));
            }
            SCRAPER_LOGI(NULL, "[scraper]   Migu returned %zu results%s", songs.size(),
                         (songs.empty() ? std::string()
                                        : (", first albumImg=" + songs[0].albumImg)).c_str());
        } catch (const json::exception& e) {
            lastError_ = std::string("Migu JSON parse failed: ") + e.what();
        }
        return songs;
    }

    /// 咪咕歌词获取
    std::string fetchLyrics(const std::string& copyrightId) override {
        if (copyrightId.empty()) return "";
        std::string url = "https://music.migu.cn/v3/api/music/audioPlayer/getLyric"
                          "?copyrightId=" + copyrightId;
        std::string body;
        long code = 0;
        std::vector<std::pair<std::string, std::string>> hdrs = {
            {"Referer", "https://m.music.migu.cn/"},
            {"User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:80.0) Gecko/20100101 Firefox/80.0"},
        };
        if (!httpGet(url, body, &code, hdrs) || code != 200) return "";
        try {
            auto j = json::parse(body);
            return j.value("lyric", "");
        } catch (const json::exception&) {
            return "";
        }
    }
};

} // namespace archoera::scraper

#endif // ARCHOERA_SCRAPER_API_CLIENT_MIGU_H
