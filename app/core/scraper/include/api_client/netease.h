// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_NETEASE_H
#define ARCHOERA_SCRAPER_API_CLIENT_NETEASE_H

#include "chinese_base.h"

namespace archoera::scraper {

/// NT 客户端
/// 使用 weapi 加密接口搜索（更完整的结果），回退到公开 API
class NeteaseClient : public ChineseMusicClientBase {
public:
    explicit NeteaseClient(const ScraperConfig& cfg) : ChineseMusicClientBase(cfg) {}

    std::vector<ChineseSong> searchTrack(const std::string& artist,
                                          const std::string& title) override {
        (void)artist;
        std::vector<ChineseSong> songs;

        // 优先使用公开 API（不需要加密，更稳定）
        std::string url = "https://music.163.com/api/search/get/web?s=" +
                          urlEncode(title) + "&type=1&limit=10&offset=0";
        std::string body;
        long code = 0;
        std::vector<std::pair<std::string, std::string>> pubHdrs = {
            {"Referer", "https://music.163.com/"},
            {"User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"},
        };
        if (httpGet(url, body, &code, pubHdrs) && code == 200) {
            parsePublicSearch(body, songs);
            SCRAPER_LOGI(NULL, "[scraper]   Netease public API returned %zu results", songs.size());
        } else {
            SCRAPER_LOGW(NULL, "[scraper]   Netease public API failed: HTTP %ld, trying weapi...", code);
        }

        // 公开 API 无结果时回退到 weapi 加密搜索
        if (songs.empty() && encryptedSearch(title, songs)) {
            SCRAPER_LOGI(NULL, "[scraper]   Netease weapi search returned %zu results", songs.size());
        }
        // weapi 失败时回退到 linuxapi（AES-128-ECB，无需 RSA，更可靠）
        if (songs.empty()) {
            linuxapiSearch(title, songs);
        }

        // 公开 API 缺少 picUrl（只有 picId），用 linuxapi 获取正确封面 URL
        if (!songs.empty() && songs[0].albumImg.empty()) {
            std::vector<ChineseSong> lsongs;
            if (linuxapiSearch(title, lsongs) && !lsongs.empty()) {
                // 按 song id 匹配，覆盖 albumImg
                for (auto& song : songs) {
                    for (const auto& ls : lsongs) {
                        if (song.id == ls.id && !ls.albumImg.empty()) {
                            song.albumImg = ls.albumImg;
                            break;
                        }
                    }
                }
                SCRAPER_LOGI(NULL, "[scraper]   Netease linuxapi backfilled cover: %zu results",
                             lsongs.size());
            }
        }

        return songs;
    }

    std::string fetchLyrics(const std::string& songId) override {
        if (songId.empty()) return "";
        std::string lrc = encryptedLyrics(songId);
        if (!lrc.empty()) return lrc;

        // 回退到公开歌词 API
        std::string url = "https://music.163.com/api/song/lyric?lv=-1&kv=-1&tv=-1&id=" + songId;
        std::string body;
        long code = 0;
        std::vector<std::pair<std::string, std::string>> hdrs = {
            {"Referer", "https://music.163.com"},
        };
        if (!httpGet(url, body, &code, hdrs) || code != 200) return "";
        try {
            auto j = json::parse(body);
            return j.value("lrc", json::object()).value("lyric", "");
        } catch (const json::exception&) {
            return "";
        }
    }

private:
    // ====================================================================
    // NT weapi 加密算法
    //
    // 算法流程（基于对 NetEase Music 网页版客户端 JS 的逆向分析）：
    //   1. 用固定 nonce 做 AES-128-CBC 加密 → enc1
    //   2. 生成 16 字节随机 key，用此 key 对 enc1 做 AES-128-CBC 加密 → params
    //   3. RSA-OAEP 加密随机 key（文本反转 + 大数模幂） → encSecKey
    //   4. POST params + encSecKey
    //
    // 加密常量来自 NetEase Music 网页版客户端代码，为公开 API 规范
    // ====================================================================

    /// AES-128-ECB 加密 + PKCS7 填充 + 大写 Hex 输出（linuxapi 使用）
    static std::string aes128ecbHex(const std::string& input, const std::string& key) {
        if (key.size() != 16) return "";

        // PKCS7 填充由 Rust 后端完成；上限 = 输入 + 一个填充块。
        std::vector<unsigned char> cipher(input.size() + 16);
        std::size_t outLen = 0;
        if (era_crypto_aes128_ecb_pkcs7(
                reinterpret_cast<const unsigned char*>(key.data()),
                reinterpret_cast<const unsigned char*>(input.data()),
                input.size(), cipher.data(), cipher.size(), &outLen) != ERA_CRYPTO_OK) {
            return "";
        }

        std::string hex;
        hex.reserve(outLen * 2);
        for (std::size_t i = 0; i < outLen; i++) {
            char buf[4];
            std::snprintf(buf, sizeof(buf), "%02X", cipher[i]);
            hex += buf;
        }
        return hex;
    }

    /// linuxapi 搜索（AES-128-ECB，无需 RSA——weapi 失败时的可靠回退）
    bool linuxapiSearch(const std::string& keyword, std::vector<ChineseSong>& songs) {
        static const char* LINUX_API_KEY = "rFgB&h#%2?^eDg:Q";
        json payload = {
            {"method", "POST"},
            {"url", "https://music.163.com/api/cloudsearch/pc"},
            {"params", {{"s", keyword}, {"type", 1}, {"limit", 10}, {"offset", 0}}}
        };
        std::string encrypted = aes128ecbHex(payload.dump(), LINUX_API_KEY);
        if (encrypted.empty()) return false;

        std::string postData = "eparams=" + encrypted;
        std::string body;
        long code = 0;

        std::vector<std::pair<std::string, std::string>> hdrs = {
            {"Referer", "https://music.163.com"},
            {"Content-Type", "application/x-www-form-urlencoded"},
            {"User-Agent", "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"},
            {"Cookie", "os=linux; deviceId=NMUSIC"},
        };
        if (!httpPost("https://music.163.com/api/linux/forward",
                       postData, body, &code, hdrs) || code != 200) {
            SCRAPER_LOGE(NULL, "[scraper]   Netease linuxapi failed: HTTP %ld, body=%s",
                         code, body.substr(0, 200).c_str());
            return false;
        }

        try {
            auto j = json::parse(body);
            auto result = j.value("result", json::object());
            for (auto& entry : result.value("songs", json::array())) {
                ChineseSong cs;
                cs.id = std::to_string(entry.value("id", 0));
                cs.name = entry.value("name", "");
                std::string singers;
                for (auto& a : entry.value("ar", json::array())) {
                    if (!singers.empty()) singers += ",";
                    singers += a.value("name", "");
                }
                cs.artist = singers;
                auto al = entry.value("al", json::object());
                cs.album = al.value("name", "");
                cs.albumImg = al.value("picUrl", "");
                cs.resource = "netease";
                songs.push_back(std::move(cs));
            }
            SCRAPER_LOGI(NULL, "[scraper]   Netease linuxapi returned %zu results", songs.size());
            return !songs.empty();
        } catch (const json::exception& e) {
            SCRAPER_LOGE(NULL, "[scraper]   Netease linuxapi parse failed: %s", e.what());
            return false;
        }
    }

    /// 加密搜索请求（weapi），返回是否成功
    bool encryptedSearch(const std::string& keyword, std::vector<ChineseSong>& songs) {
        json params = {
            {"s", keyword}, {"type", 1},
            {"limit", 10}, {"offset", 0},
            {"csrf_token", ""}
        };
        auto formData = buildWeapiForm(params.dump());
        if (formData.empty()) return false;

        std::string body;
        long code = 0;
        std::vector<std::pair<std::string, std::string>> hdrs = {
            {"Referer", "https://music.163.com/"},
            {"Content-Type", "application/x-www-form-urlencoded"},
            {"User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"},
            {"Cookie", "__remember_me=true"},
        };
        if (!httpPost("https://music.163.com/weapi/cloudsearch/get/web",
                       formData, body, &code, hdrs) || code != 200) {
            SCRAPER_LOGE(NULL, "[scraper]   Netease weapi POST failed: HTTP %ld, body=%s",
                         code, body.substr(0, 200).c_str());
            return false;
        }
        parseWeapiSearch(body, songs);
        if (songs.empty()) {
            SCRAPER_LOGW(NULL, "[scraper]   Netease weapi returned 0 results, body=%s",
                         body.substr(0, 300).c_str());
        }
        return !songs.empty();
    }

    /// 加密歌词请求（linuxapi：AES-128-ECB，比 weapi 更可靠）
    std::string encryptedLyrics(const std::string& songId) {
        int64_t sid = 0;
        try { sid = std::stoll(songId); } catch (...) { return ""; }

        static const char* LINUX_API_KEY = "rFgB&h#%2?^eDg:Q";
        json payload = {
            {"method", "POST"},
            {"url", "https://music.163.com/api/song/lyric?id=" + std::to_string(sid) + "&lv=-1&kv=-1&tv=-1"},
            {"params", {{"id", std::to_string(sid)}}}
        };
        std::string encrypted = aes128ecbHex(payload.dump(), LINUX_API_KEY);
        if (encrypted.empty()) return "";

        std::string postData = "eparams=" + encrypted;
        std::string body;
        long code = 0;

        std::vector<std::pair<std::string, std::string>> hdrs = {
            {"Referer", "https://music.163.com"},
            {"Content-Type", "application/x-www-form-urlencoded"},
            {"User-Agent", "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/60.0.3112.90 Safari/537.36"},
            {"Cookie", "os=linux; deviceId=NMUSIC"},
        };
        if (!httpPost("https://music.163.com/api/linux/forward",
                       postData, body, &code, hdrs) || code != 200) {
            return "";
        }
        try {
            auto j = json::parse(body);
            return j.value("lrc", json::object()).value("lyric", "");
        } catch (const json::exception&) {
            return "";
        }
    }

    /// 构造 weapi 加密表单数据：params=base64(AES(...))&encSecKey=hex(RSA(...))
    static std::string buildWeapiForm(const std::string& plaintext) {
        // Step 1: 用固定 nonce 做第一层 AES
        std::string layer1 = aes128cbc(plaintext, WEB_NETESE_NONCE_KEY);
        if (layer1.empty()) return "";

        // Step 2: 生成临时随机密钥
        std::string tmpKey = generateRandomKey();

        // Step 3: 用随机密钥做第二层 AES
        std::string encParams = aes128cbc(layer1, tmpKey);
        if (encParams.empty()) return "";

        // Step 4: RSA 加密随机密钥
        std::string encKey = rsaEncrypt(tmpKey);

        // Step 5: 返回表单编码数据
        return "params=" + percentEncode(encParams) + "&encSecKey=" + encKey;
    }

    /// AES-128-CBC 加密 + PKCS7 填充 + Base64 输出
    static std::string aes128cbc(const std::string& input, const std::string& key) {
        if (key.size() != 16) return "";

        // 历史行为：旧实现先手动 PKCS7 补块，再交给 EVP（默认填充）补第二块，
        // 即实际输出是**双填充**。为与已发布版本逐字节一致（单填充是否需要
        // 改动需与NT 接口联调验证），这里保留手动补块，由 Rust 再补一次。
        std::string padded = input;
        unsigned char padVal = static_cast<unsigned char>(16 - input.size() % 16);
        padded.append(padVal, static_cast<char>(padVal));

        // IV = "0102030405060708"
        static const unsigned char iv[16] = {0x30,0x31,0x30,0x32,0x30,0x33,0x30,0x34,
                                             0x30,0x35,0x30,0x36,0x30,0x37,0x30,0x38};

        std::vector<unsigned char> cipher(padded.size() + 16);
        std::size_t outLen = 0;
        if (era_crypto_aes128_cbc_pkcs7(
                reinterpret_cast<const unsigned char*>(key.data()), iv,
                reinterpret_cast<const unsigned char*>(padded.data()), padded.size(),
                cipher.data(), cipher.size(), &outLen) != ERA_CRYPTO_OK) {
            return "";
        }

        // Base64 encode
        static const char b64[] =
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        const int total = static_cast<int>(outLen);
        std::string result;
        result.reserve((outLen + 2) / 3 * 4);
        for (int i = 0; i < total; i += 3) {
            unsigned int n = cipher[i] << 16;
            if (i + 1 < total) n |= cipher[i + 1] << 8;
            if (i + 2 < total) n |= cipher[i + 2];
            result.push_back(b64[(n >> 18) & 0x3F]);
            result.push_back(b64[(n >> 12) & 0x3F]);
            result.push_back((i + 1 < total) ? b64[(n >> 6) & 0x3F] : '=');
            result.push_back((i + 2 < total) ? b64[n & 0x3F] : '=');
        }
        return result;
    }

    /// RSA 加密（文本反转 + 大数模幂）
    static std::string rsaEncrypt(const std::string& input) {
        std::string rev(input.rbegin(), input.rend());

        // 转 hex
        std::string hexIn;
        for (unsigned char c : rev) {
            char buf[4];
            std::snprintf(buf, sizeof(buf), "%02x", c);
            hexIn += buf;
        }

        // RSA 裸模幂由 Rust 后端完成；输出为小写、无前导零的 hex。
        char hexOut[512] = {0};
        std::size_t hexLen = 0;
        if (era_crypto_rsa_modpow_hex(hexIn.c_str(), NETESE_PUB_EXPONENT,
                                      NETESE_MODULUS, hexOut, sizeof(hexOut),
                                      &hexLen) != ERA_CRYPTO_OK) {
            return "";
        }
        std::string result(hexOut, hexLen);
        // 旧实现走 BN_bn2hex（大写）；保持 encSecKey 逐字节一致。
        for (char& ch : result) {
            if (ch >= 'a' && ch <= 'f') ch = static_cast<char>(ch - 'a' + 'A');
        }

        // 补齐 256 位十六进制
        if (result.size() < 256) {
            result = std::string(256 - result.size(), '0') + result;
        }
        return result;
    }

    /// 生成 16 字节 hex 随机密钥
    static std::string generateRandomKey() {
        unsigned char buf[16];
        if (era_crypto_random(buf, sizeof(buf)) != ERA_CRYPTO_OK) return "";
        std::string hex;
        for (int i = 0; i < 16; ++i) {
            char h[4];
            std::snprintf(h, sizeof(h), "%02x", buf[i]);
            hex += h;
        }
        return hex.substr(0, 16);
    }

    /// URL 百分号编码（静态版本，不依赖 curl_）
    static std::string percentEncode(const std::string& s) {
        std::string out;
        for (unsigned char c : s) {
            if (std::isalnum(c) || c == '-' || c == '_' || c == '.' || c == '~') {
                out.push_back(c);
            } else {
                char buf[4];
                std::snprintf(buf, sizeof(buf), "%%%02X", c);
                out += buf;
            }
        }
        return out;
    }

    // ====================================================================
    // 搜索结果解析
    // ====================================================================

    /// 解析公开 API 搜索结果（字段：artists/album/picUrl）
    static void parsePublicSearch(const std::string& body,
                                   std::vector<ChineseSong>& songs) {
        try {
            auto j = json::parse(body);
            auto result = j.value("result", json::object());
            for (auto& entry : result.value("songs", json::array())) {
                ChineseSong cs;
                cs.id = std::to_string(entry.value("id", 0));
                cs.name = entry.value("name", "");
                std::string singers;
                for (auto& a : entry.value("artists", json::array())) {
                    if (!singers.empty()) singers += ",";
                    singers += a.value("name", "");
                }
                cs.artist = singers;
                cs.album = entry.value("album", json::object()).value("name", "");
                // Netease public API: 优先取 picUrl, 否则取 pic
                // 注意: picId 不是 CDN hash，不能用 picId 构造 URL
                auto album = entry.value("album", json::object());
                cs.albumImg = album.value("picUrl", "");
                if (cs.albumImg.empty()) {
                    cs.albumImg = album.value("pic", "");
                }
                // picId 无法构造有效封面 URL，albumImg 为空时由 linuxapi 回退填充
                // 首个结果输出调试信息
                if (songs.empty()) {
                    std::string albumKeys;
                    for (auto& [k, v] : album.items()) {
                        albumKeys += k;
                        albumKeys += ",";
                    }
                    SCRAPER_LOGD(NULL,
                        "[scraper]   Netease public API first result: name=%s, artist=%s, album=%s, albumImg=%s, album.keys=%s",
                        cs.name.c_str(), cs.artist.c_str(), cs.album.c_str(),
                        (cs.albumImg.empty() ? "(empty, needs linuxapi backfill)" : cs.albumImg.c_str()),
                        albumKeys.c_str());
                }
                cs.resource = "netease";
                songs.push_back(std::move(cs));
            }
        } catch (const json::exception&) {}
    }

    /// 解析 weapi 搜索结果（字段：ar/al/publishTime）
    static void parseWeapiSearch(const std::string& body,
                                  std::vector<ChineseSong>& songs) {
        try {
            auto j = json::parse(body);
            auto result = j.value("result", json::object());
            for (auto& entry : result.value("songs", json::array())) {
                ChineseSong cs;
                cs.id = std::to_string(entry.value("id", 0));
                cs.name = entry.value("name", "");
                // weapi 字段名不同：ar (artists), al (album)
                std::string singers;
                for (auto& a : entry.value("ar", json::array())) {
                    if (!singers.empty()) singers += ",";
                    singers += a.value("name", "");
                }
                cs.artist = singers;
                auto al = entry.value("al", json::object());
                cs.album = al.value("name", "");
                cs.albumImg = al.value("picUrl", "");
                // 首个结果输出调试信息
                if (songs.empty()) {
                    SCRAPER_LOGD(NULL,
                        "[scraper]   Netease weapi first result: name=%s, artist=%s, album=%s, albumImg=%s",
                        cs.name.c_str(), cs.artist.c_str(), cs.album.c_str(),
                        cs.albumImg.c_str());
                }
                // 从毫秒时间戳提取年份
                if (entry.contains("publishTime") && entry["publishTime"].is_number()) {
                    auto pts = entry["publishTime"].get<int64_t>();
                    if (pts > 0) {
                        auto t = static_cast<time_t>(pts / 1000);
                        struct tm gmt;
                        gmtime_r(&t, &gmt);
                        char yr[8];
                        int year = std::clamp(gmt.tm_year + 1900, 0, 9999);
                        std::snprintf(yr, sizeof(yr), "%04d", year);
                        cs.year = yr;
                    }
                }
                cs.resource = "netease";
                songs.push_back(std::move(cs));
            }
        } catch (const json::exception&) {}
    }

    // NT weapi 加密常量
    // 来源：对 NetEase Music 网页版客户端 JavaScript 的逆向分析
    // 这些常量是公开的 API 规范，多個开源项目独立分析得到相同值
    static constexpr const char* WEB_NETESE_NONCE_KEY = "0CoJUm6Qyw8W8jud";
    static constexpr const char* NETESE_PUB_EXPONENT = "010001";
    static constexpr const char* NETESE_MODULUS =
        "00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7"
        "b725152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280"
        "104e0312ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932"
        "575cce10b424d813cfe4875d3e82047b97ddef52741d546b8e289dc6935b"
        "3ece0462db0a22b8e7";
};

} // namespace archoera::scraper

#endif // ARCHOERA_SCRAPER_API_CLIENT_NETEASE_H
