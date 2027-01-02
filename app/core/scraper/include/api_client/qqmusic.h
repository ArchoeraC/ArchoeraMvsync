// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_QQMUSIC_H
#define ARCHOERA_SCRAPER_API_CLIENT_QQMUSIC_H

#include "chinese_base.h"

namespace archoera::scraper {

/// QM 客户端
/// 使用 musicu.fcg 搜索接口
class QQMusicClient : public ChineseMusicClientBase {
public:
    explicit QQMusicClient(const ScraperConfig& cfg) : ChineseMusicClientBase(cfg) {}

    std::vector<ChineseSong> searchTrack(const std::string& artist,
                                          const std::string& title) override {
        (void)artist;
        std::vector<ChineseSong> songs;
        std::string url = "https://u.y.qq.com/cgi-bin/musicu.fcg";

        // 构造搜索请求体（匹配 QQMusic API 要求的完整字段）
        json payload = {
            {"comm", {
                {"wid", ""},
                {"tmeAppID", "qqmusic"},
                {"authst", ""},
                {"uid", ""},
                {"gray", "0"},
                {"OpenUDID", "2d484d3157d4ed482e406e6c5fdcf8c3d3275deb"},
                {"ct", "6"},
                {"patch", "2"},
                {"psrf_qqopenid", ""},
                {"sid", ""},
                {"psrf_access_token_expiresAt", ""},
                {"cv", "80600"},
                {"gzip", "0"},
                {"qq", ""},
                {"nettype", "2"},
                {"psrf_qqunionid", ""},
                {"psrf_qqaccess_token", ""},
                {"tmeLoginType", "2"}
            }},
            {"music.search.SearchCgiService.DoSearchForQQMusicDesktop", {
                {"module", "music.search.SearchCgiService"},
                {"method", "DoSearchForQQMusicDesktop"},
                {"param", {
                    {"num_per_page", 10},
                    {"page_num", 1},
                    {"remoteplace", "txt.mac.search"},
                    {"search_type", 0},
                    {"query", title},
                    {"grp", 1},
                    {"searchid", generateUUID()},
                    {"nqc_flag", 0}
                }}
            }}
        };

        std::string jsonBody = payload.dump();

        std::string body;
        long code = 0;
        std::vector<std::pair<std::string, std::string>> hdrs = {
            {"Referer", "https://y.qq.com/portal/profile.html"},
            {"Content-Type", "application/json; charset=UTF-8"},
            {"User-Agent", "QQ%E9%9F%B3%E4%B9%90/73222 CFNetwork/1406.0.3 Darwin/22.4.0"},
        };
        if (!httpPost(url, jsonBody, body, &code, hdrs) || code != 200) {
            SCRAPER_LOGE(NULL, "[scraper]   QQMusic POST failed: HTTP %ld", code);
            return songs;
        }

        try {
            auto j = json::parse(body);
            auto resp = j.value("music.search.SearchCgiService.DoSearchForQQMusicDesktop", json::object());
            auto data = resp.value("data", json::object());
            auto bodyObj = data.value("body", json::object());
            auto songObj = bodyObj.value("song", json::object());
            auto list = songObj.value("list", json::array());
            for (auto& entry : list) {
                ChineseSong cs;
                cs.id = entry.value("mid", "");
                cs.name = entry.value("title", "");
                auto singers = entry.value("singer", json::array());
                std::string artistStr;
                for (size_t i = 0; i < singers.size(); ++i) {
                    if (i > 0) artistStr += ",";
                    artistStr += singers[i].value("name", "");
                }
                cs.artist = artistStr;
                auto album = entry.value("album", json::object());
                cs.album = album.value("title", "");
                auto albumMid = album.value("mid", "");
                if (!albumMid.empty()) {
                    cs.albumImg = "http://y.qq.com/music/photo_new/T002R300x300M000" +
                                  albumMid + ".jpg";
                }
                cs.year = entry.value("time_public", "");
                cs.resource = "qmusic";
                songs.push_back(std::move(cs));
            }
            SCRAPER_LOGI(NULL, "[scraper]   QQMusic returned %zu results%s", songs.size(),
                         (songs.empty() ? std::string()
                                        : (", first albumImg=" + songs[0].albumImg)).c_str());
        } catch (const json::exception& e) {
            lastError_ = std::string("QQMusic JSON parse failed: ") + e.what();
        }
        return songs;
    }

    std::string fetchLyrics(const std::string& songMid) override {
        if (songMid.empty()) return "";
        std::string url = "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg"
                          "?songmid=" + songMid +
                          "&g_tk=5381&format=json"
                          "&inCharset=utf-8&outCharset=utf-8"
                          "&platform=h5&needNewCode=1";
        std::string body;
        long code = 0;
        std::vector<std::pair<std::string, std::string>> hdrs = {
            {"Referer", "https://y.qq.com"},
        };
        if (!httpGet(url, body, &code, hdrs) || code != 200) return "";
        try {
            auto j = json::parse(body);
            std::string lyricB64 = j.value("lyric", "");
            if (lyricB64.empty()) return "";
            return decodeBase64(lyricB64);
        } catch (const json::exception&) {
            return "";
        }
    }

private:
    /// 生成 UUID 格式的 searchid（QM 搜索请求需要）
    static std::string generateUUID() {
        unsigned char buf[16];
        if (era_crypto_random(buf, sizeof(buf)) != ERA_CRYPTO_OK) return "";
        // 格式: xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
        char hex[37];
        std::snprintf(hex, sizeof(hex),
            "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
            buf[0], buf[1], buf[2], buf[3],
            buf[4], buf[5], buf[6], buf[7],
            buf[8], buf[9], buf[10], buf[11],
            buf[12], buf[13], buf[14], buf[15]);
        return hex;
    }

    /// Base64 解码（QM 歌词为 Base64 编码）
    static std::string decodeBase64(const std::string& encoded) {
        static const std::string table =
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        std::vector<int> indexMap(256, -1);
        for (int i = 0; i < 64; ++i) indexMap[table[i]] = i;
        std::string out;
        int bits = 0, accum = -8;
        for (unsigned char c : encoded) {
            if (indexMap[c] == -1) break;
            bits = (bits << 6) + indexMap[c];
            accum += 6;
            if (accum >= 0) {
                out.push_back(static_cast<char>((bits >> accum) & 0xFF));
                accum -= 8;
            }
        }
        return out;
    }
};

} // namespace archoera::scraper

#endif // ARCHOERA_SCRAPER_API_CLIENT_QQMUSIC_H
