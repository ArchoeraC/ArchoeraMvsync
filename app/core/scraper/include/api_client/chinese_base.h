// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_CHINESE_BASE_H
#define ARCHOERA_SCRAPER_API_CLIENT_CHINESE_BASE_H

#include "common.h"

namespace archoera::scraper {

// ============================================================================
// 中文音乐源客户端基类
// ============================================================================

/// 中文音乐源搜索结果（统一格式，便于多源合并）
struct ChineseSong {
    std::string id;          ///< 歌曲 ID（各平台自有 ID）
    std::string name;        ///< 歌曲名
    std::string artist;      ///< 艺术家（多人用逗号分隔）
    std::string album;       ///< 专辑名
    std::string albumImg;    ///< 封面 URL
    std::string year;        ///< 年份
    std::string resource;    ///< 来源标识：netease/qmusic/kugou/kuwo/migu
};

/// 中文音乐源抽象基类：提供公共 HTTP 工具与匹配评分
class ChineseMusicClientBase {
public:
    explicit ChineseMusicClientBase(const ScraperConfig& cfg) : cfg_(cfg) {
    }
    virtual ~ChineseMusicClientBase() = default;

    ChineseMusicClientBase(const ChineseMusicClientBase&) = delete;
    ChineseMusicClientBase& operator=(const ChineseMusicClientBase&) = delete;

    /// 搜索曲目：返回候选列表（按匹配度排序后取前 N）
    virtual std::vector<ChineseSong> searchTrack(const std::string& artist,
                                                  const std::string& title) = 0;

    /// 获取歌词（同步歌词优先）
    virtual std::string fetchLyrics(const std::string& songId) { (void)songId; return ""; }

    /// 下载封面图片（带防盗链 Referer）
    bool fetchCover(const std::string& coverUrl, ScrapeResult& result,
                    const std::string& referer = "") {
        if (coverUrl.empty()) return false;
        std::vector<uint8_t> data;
        long code = 0;
        // 构建请求头：部分中文源封面需要 Referer 防盗链
        std::vector<std::pair<std::string, std::string>> hdrs;
        if (!referer.empty()) {
            hdrs.push_back({"Referer", referer});
        }
        if (httpGetBinaryWithHeaders(coverUrl, data, &code, hdrs) && code == 200 && !data.empty()) {
            result.coverData = std::move(data);
            result.coverMime = ::archoera::scraper::detectImageMime(result.coverData);
            SCRAPER_LOGI(NULL, "[scraper]   chinese source cover download ok: %zu bytes, mime=%s",
                         result.coverData.size(), result.coverMime.c_str());
            return true;
        }
        SCRAPER_LOGE(NULL, "[scraper]   chinese source cover download failed: HTTP %ld, size=%zu bytes%s",
                     code, data.size(),
                     (referer.empty() ? std::string()
                                      : (", referer=" + referer)).c_str());
        return false;
    }

    /// 将 ChineseSong 转换为 ScrapeResult（用于合并到最终结果）
    static void toScrapeResult(const ChineseSong& song, ScrapeResult& result,
                                const std::string& resource) {
        if (!song.name.empty()) result.title = song.name;
        if (!song.artist.empty()) result.artist = song.artist;
        if (!song.album.empty()) result.album = song.album;
        if (!song.year.empty()) {
            try {
                // 取前 4 位作为年份
                if (song.year.length() >= 4) {
                    result.year = std::stoi(song.year.substr(0, 4));
                }
            } catch (...) {}
        }
        result.scrapedSources.push_back(resource);
    }

    const std::string& lastError() const { return lastError_; }

    /// 标题/艺术家匹配评分
    /// 返回 0/1/2：0=不匹配，1=包含，2=完全相同
    static int matchScore(const std::string& myValue, const std::string& uValue) {
        if (myValue.empty() || uValue.empty()) return 0;
        std::string a = toLower(myValue);
        std::string b = toLower(uValue);
        // 去空格
        a.erase(std::remove(a.begin(), a.end(), ' '), a.end());
        b.erase(std::remove(b.begin(), b.end(), ' '), b.end());
        if (a.empty() || b.empty()) return 0;
        if (a == b) return 2;
        if (a.find(b) != std::string::npos || b.find(a) != std::string::npos) return 1;
        return 0;
    }

    /// 多艺术家匹配（用逗号分隔时分别评分）
    static int matchArtist(const std::string& myValue, const std::string& uValue) {
        auto comma = uValue.find(',');
        if (comma != std::string::npos) {
            std::string first = uValue.substr(0, comma);
            std::string second = uValue.substr(comma + 1);
            // 去空格
            first.erase(std::remove(first.begin(), first.end(), ' '), first.end());
            second.erase(std::remove(second.begin(), second.end(), ' '), second.end());
            return matchScore(myValue, first) + matchScore(myValue, second);
        }
        return matchScore(myValue, uValue);
    }

    static std::string toLower(const std::string& s) {
        std::string out;
        out.reserve(s.size());
        for (unsigned char c : s) {
            // ASCII 字符 -> tolower; UTF-8 多字节字符直接保留
            out.push_back(c < 0x80 ? static_cast<char>(std::tolower(c)) : static_cast<char>(c));
        }
        return out;
    }

protected:
    bool httpGet(const std::string& url, std::string& body, long* code,
                 const std::vector<std::pair<std::string, std::string>>& headers = {}) {
        body.clear();
        return request("GET", url, headers, nullptr, body, code);
    }

    bool httpGetBinary(const std::string& url, std::vector<uint8_t>& data, long* code) {
        std::string text;
        const bool ok = request("GET", url, {}, nullptr, text, code);
        data.assign(text.begin(), text.end());
        return ok;
    }

    /// HTTP GET 二进制数据（支持自定义请求头，用于封面防盗链 Referer）
    bool httpGetBinaryWithHeaders(const std::string& url, std::vector<uint8_t>& data, long* code,
                                  const std::vector<std::pair<std::string, std::string>>& headers = {}) {
        std::string text;
        const bool ok = request("GET", url, headers, nullptr, text, code);
        data.assign(text.begin(), text.end());
        return ok;
    }

    /// HTTP POST 请求
    /// @param postData 请求体（application/x-www-form-urlencoded 或 JSON 字符串）
    bool httpPost(const std::string& url, const std::string& postData,
                  std::string& body, long* code,
                  const std::vector<std::pair<std::string, std::string>>& headers = {}) {
        body.clear();
        return request("POST", url, headers, &postData, body, code);
    }

    /// 统一请求入口（替代原 curl 的"复用句柄 + setopt 覆盖"模型）。
    bool request(const std::string& method, const std::string& url,
                 const std::vector<std::pair<std::string, std::string>>& headers,
                 const std::string* postBody, std::string& body, long* code) {
        std::string err;
        const bool ok = http_.perform(method, url, cfg_.userAgent, cfg_.requestTimeoutMs,
                                      headers, postBody, body, code, err);
        if (!ok) {
            lastError_ = method + " failed: " + err;
            SCRAPER_LOGW(NULL, "[scraper] %s failed: %s (%s)", method.c_str(),
                         err.c_str(), url.c_str());
        }
        return ok;
    }

    HttpClient http_;
    const ScraperConfig& cfg_;
    std::string lastError_;
};

} // namespace archoera::scraper

#endif // ARCHOERA_SCRAPER_API_CLIENT_CHINESE_BASE_H
