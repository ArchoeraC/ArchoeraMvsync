// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_KUWO_H
#define ARCHOERA_SCRAPER_API_CLIENT_KUWO_H

#include "chinese_base.h"

namespace archoera::scraper {

/// 酷我音乐客户端
class KuwoClient : public ChineseMusicClientBase {
public:
    explicit KuwoClient(const ScraperConfig& cfg) : ChineseMusicClientBase(cfg) {}

    std::vector<ChineseSong> searchTrack(const std::string& artist,
                                          const std::string& title) override {
        (void)artist;
        std::vector<ChineseSong> songs;
        std::string url = "http://www.kuwo.cn/api/www/search/searchMusicBykeyWord?key=" +
                          urlEncode(title) + "&pn=1&rn=10&httpsStatus=1";
        std::string body;
        long code = 0;
        auto hdrs = buildHeaders();
        if (!httpGet(url, body, &code, hdrs) || code != 200) {
            SCRAPER_LOGE(NULL, "[scraper]   Kuwo API failed: HTTP %ld", code);
            return songs;
        }

        try {
            auto j = json::parse(body);
            auto data = j.value("data", json::object());
            for (auto& entry : data.value("list", json::array())) {
                ChineseSong cs;
                cs.id = std::to_string(entry.value("rid", 0));
                cs.name = entry.value("name", "");
                cs.artist = entry.value("artist", "");
                cs.album = entry.value("album", "");
                cs.albumImg = entry.value("albumpic", "");
                cs.year = "";
                cs.resource = "kuwo";
                songs.push_back(std::move(cs));
            }
            SCRAPER_LOGI(NULL, "[scraper]   Kuwo returned %zu results%s", songs.size(),
                         (songs.empty() ? std::string()
                                        : (", first albumImg=" + songs[0].albumImg)).c_str());
        } catch (const json::exception& e) {
            lastError_ = std::string("Kuwo JSON parse failed: ") + e.what();
        }
        return songs;
    }

    std::string fetchLyrics(const std::string& musicId) override {
        if (musicId.empty()) return "";
        // 酷我歌词接口：songinfoandlrc 返回 JSON 格式歌词
        std::string url = "http://kuwo.cn/newh5/singles/songinfoandlrc"
                          "?musicId=" + musicId +
                          "&httpsStatus=1";
        std::string body;
        long code = 0;
        auto hdrs = buildHeaders();
        if (!httpGet(url, body, &code, hdrs) || code != 200) return "";
        try {
            auto j = json::parse(body);
            auto data = j.value("data", json::object());
            auto lrclist = data.value("lrclist", json::array());
            std::string lyrics;
            for (auto& line : lrclist) {
                double time = std::stod(line.value("time", "0"));
                int totalSec = static_cast<int>(time);
                int hh = totalSec / 3600;
                int mm = (totalSec % 3600) / 60;
                int ss = totalSec % 60;
                char ts[16];
                std::snprintf(ts, sizeof(ts), "%02d:%02d:%02d", hh, mm, ss);
                lyrics += "[" + std::string(ts) + "]" + line.value("lineLyric", "") + "\n";
            }
            return lyrics;
        } catch (const std::exception&) {
            return "";
        }
    }

private:
    /// 构建请求头（含 Cross 签名和 Cookie）
    std::vector<std::pair<std::string, std::string>> buildHeaders() {
        if (token_.empty()) token_ = generateToken();
        if (cross_.empty()) cross_ = computeCross(token_);
        return {
            {"User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36"},
            {"Referer", "http://www.kuwo.cn/"},
            {"Cross", cross_},
            {"Cookie", "Hm_token=" + token_},
        };
    }

    /// 生成 32 位随机 token
    static std::string generateToken() {
        static const char chars[] =
            "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
        std::string tok;
        tok.reserve(32);
        for (int i = 0; i < 32; ++i) {
            tok.push_back(chars[std::rand() % (sizeof(chars) - 1)]);
        }
        return tok;
    }

    static std::string computeCross(const std::string& token);

    std::string token_;
    std::string cross_;
};

inline std::string KuwoClient::computeCross(const std::string& token) {
    // 酷我 Cross 头算法：
    //   1. SHA1(token) → 40 字符 hex 串
    //   2. MD5(hex串) → 32 字符 hex 串（即 Cross 值）
    unsigned char sha1Digest[20];
    if (era_crypto_sha1(reinterpret_cast<const unsigned char*>(token.data()),
                        token.size(), sha1Digest) != ERA_CRYPTO_OK) {
        return "";
    }

    // SHA1 结果转 hex
    std::string sha1Hex;
    sha1Hex.reserve(40);
    for (unsigned char byte : sha1Digest) {
        char buf[3];
        snprintf(buf, sizeof(buf), "%02x", byte);
        sha1Hex += buf;
    }

    // MD5(sha1Hex)
    unsigned char md5Digest[16];
    if (era_crypto_md5(reinterpret_cast<const unsigned char*>(sha1Hex.data()),
                       sha1Hex.size(), md5Digest) != ERA_CRYPTO_OK) {
        return "";
    }

    std::string cross;
    cross.reserve(32);
    for (unsigned char byte : md5Digest) {
        char buf[3];
        snprintf(buf, sizeof(buf), "%02x", byte);
        cross += buf;
    }
    return cross;
}

} // namespace archoera::scraper

#endif // ARCHOERA_SCRAPER_API_CLIENT_KUWO_H
