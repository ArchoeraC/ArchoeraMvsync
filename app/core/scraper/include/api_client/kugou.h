// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_KUGOU_H
#define ARCHOERA_SCRAPER_API_CLIENT_KUGOU_H

#include "chinese_base.h"

namespace archoera::scraper {

/// KG 音乐客户端
/// 使用带 MD5 签名的搜索接口
class KugouClient : public ChineseMusicClientBase {
public:
    explicit KugouClient(const ScraperConfig& cfg) : ChineseMusicClientBase(cfg) {}

    std::vector<ChineseSong> searchTrack(const std::string& artist,
                                          const std::string& title) override {
        (void)artist;
        std::vector<ChineseSong> songs;

        if (searchSignedApi(title, songs)) return songs;

        // 签名接口失败时回退到移动端 API
        return searchMobile(title);
    }

    std::string fetchLyrics(const std::string& hash) override {
        if (hash.empty()) return "";
        std::string url = "http://m.kugou.com/app/i/krc.php?cmd=100&timelength=999999&hash=" + hash;
        std::string body;
        long code = 0;
        if (!httpGet(url, body, &code) || code != 200) return "";
        return body;
    }

private:
    /// 使用签名验证的搜索接口
    bool searchSignedApi(const std::string& keyword, std::vector<ChineseSong>& songs) {
        auto now = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::system_clock::now().time_since_epoch()).count();
        std::string ts = std::to_string(now);

        // 构造签名（API 要求的带盐值签名参数）
        const std::string kugouSalt = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt";
        std::string raw =
            kugouSalt + "bitrate=0clienttime=" + ts +
            "clientver=2000dfid=-inputtype=0iscorrection=1isfuzzy=0keyword=" + keyword +
            "mid=" + ts +
            "page=1pagesize=10platform=WebFilterprivilege_filter=0srcappid=2919tag=em"
            "userid=-1uuid=" + ts +
            kugouSalt;

        std::string sig;
        {
            unsigned char digest[16];
            if (era_crypto_md5(reinterpret_cast<const unsigned char*>(raw.data()),
                               raw.size(), digest) != ERA_CRYPTO_OK) {
                return false;
            }
            std::string hex;
            hex.reserve(32);
            for (unsigned char byte : digest) {
                char buf[3];
                std::snprintf(buf, sizeof(buf), "%02x", byte);
                hex += buf;
            }
            sig = hex;
        }

        std::string url =
            "https://complexsearch.kugou.com/v2/search/song"
            "?keyword=" + urlEncode(keyword) +
            "&page=1&pagesize=10&bitrate=0&isfuzzy=0&tag=em"
            "&inputtype=0&platform=WebFilter&userid=-1"
            "&clientver=2000&iscorrection=1&privilege_filter=0"
            "&srcappid=2919"
            "&clienttime=" + ts +
            "&mid=" + ts +
            "&uuid=" + ts +
            "&dfid=-&signature=" + sig;

        std::string body;
        long code = 0;
        std::vector<std::pair<std::string, std::string>> hdrs = {
            {"Referer", "https://www.kugou.com"},
            {"User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"},
        };
        if (!httpGet(url, body, &code, hdrs) || code != 200) {
            SCRAPER_LOGE(NULL, "[scraper]   Kugou signed API failed: HTTP %ld", code);
            return false;
        }

        try {
            auto j = json::parse(body);
            auto data = j.value("data", json::object());
            auto lists = data.value("lists", json::array());
            for (auto& entry : lists) {
                ChineseSong cs;
                cs.id = entry.value("FileHash", "");
                // 清理搜索结果中的高亮标签
                cs.name = sanitizeHighlight(entry.value("SongName", ""));
                cs.artist = normalizeArtists(entry.value("SingerName", ""));
                cs.album = entry.value("AlbumName", "");
                cs.albumImg = resolveCoverUrl(entry.value("Image", ""));
                cs.year = entry.value("PublishTime", "");
                cs.resource = "kugou";
                songs.push_back(std::move(cs));
            }
            SCRAPER_LOGI(NULL, "[scraper]   Kugou returned %zu results%s", songs.size(),
                         (songs.empty() ? std::string()
                                        : (", first albumImg=" + songs[0].albumImg)).c_str());
        } catch (const json::exception& e) {
            lastError_ = std::string("Kugou JSON parse failed: ") + e.what();
        }
        return !songs.empty();
    }

    /// 移动端搜索回退
    std::vector<ChineseSong> searchMobile(const std::string& keyword) {
        std::vector<ChineseSong> songs;
        std::string url = "https://msearchcdn.kugou.com/api/v3/search/song"
                          "?keyword=" + urlEncode(keyword) +
                          "&page=1&pagesize=10&version=9108";
        std::string body;
        long code = 0;
        std::vector<std::pair<std::string, std::string>> hdrs = {
            {"Referer", "https://m.kugou.com"},
            {"User-Agent", "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36"},
        };
        if (!httpGet(url, body, &code, hdrs) || code != 200) return songs;

        try {
            auto j = json::parse(body);
            auto data = j.value("data", json::object());
            auto info = data.value("info", json::array());
            for (auto& entry : info) {
                ChineseSong cs;
                cs.id = entry.value("hash", "");
                cs.name = entry.value("songname", "");
                cs.artist = entry.value("singername", "");
                cs.album = entry.value("albumname", "");
                cs.albumImg = entry.value("albumpic", "");
                cs.year = "";
                cs.resource = "kugou";
                songs.push_back(std::move(cs));
            }
        } catch (const json::exception&) {}
        return songs;
    }

    /// 去除搜索结果中的 HTML 高亮标签
    static std::string sanitizeHighlight(const std::string& input) {
        std::string out;
        for (size_t i = 0; i < input.size(); ++i) {
            if (input[i] == '<') {
                while (i < input.size() && input[i] != '>') ++i;
                continue;
            }
            out += input[i];
        }
        return out;
    }

    /// 规范化歌手字符串（将 、 分隔符替换为英文逗号）
    static std::string normalizeArtists(const std::string& raw) {
        std::string out = sanitizeHighlight(raw);
        // 替换全角顿号 、 (U+3001, UTF-8: \xE3\x80\x81) 为英文逗号
        // 注意：必须匹配完整 UTF-8 序列，逐字节替换会损坏其他中文字符
        std::string::size_type pos = 0;
        while ((pos = out.find("\xE3\x80\x81", pos)) != std::string::npos) {
            out.replace(pos, 3, ",");
            pos += 1;
        }
        // 清理多余逗号
        std::string cleaned;
        bool prevComma = false;
        for (unsigned char c : out) {
            if (c == ',') {
                if (!prevComma) { cleaned += ','; prevComma = true; }
            } else {
                cleaned += c;
                prevComma = false;
            }
        }
        // 去掉首尾逗号
        if (!cleaned.empty() && cleaned.front() == ',') cleaned.erase(cleaned.begin());
        if (!cleaned.empty() && cleaned.back() == ',') cleaned.pop_back();
        return cleaned;
    }

    /// 解析封面 URL（替换尺寸占位符）
    static std::string resolveCoverUrl(const std::string& url) {
        std::string out = url;
        std::string::size_type pos;
        while ((pos = out.find("{size}")) != std::string::npos) {
            out.replace(pos, 6, "150");
        }
        return out;
    }
};

} // namespace archoera::scraper

#endif // ARCHOERA_SCRAPER_API_CLIENT_KUGOU_H
