// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 刮削器标签 C ABI：单文件标签读取/写入、单曲在线刮削、返回串释放。

#include "scraper_lib_internal.h"
#include "tag_editor.h"
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

using json = nlohmann::json;
namespace scraper = archoera::scraper;

namespace archoera::scraper {

// ---------------------------------------------------------------------------
// 单文件标签读取 / 写入（标签编辑器，Dart 编辑界面用）
//
// 复用 header-only 的 archoera::scraper::TagEditor：读取原始标签（不套用
// 文件名优先启发式），写入时对受管字段做完整覆盖（空串/<=0 清除），
// 未列出的字段（MBID、自定义 TXXX 等）原样保留。封面经 base64 传输。
// 返回的 JSON 由 malloc 分配，调用方必须 archoera_scraper_free_string。
// ---------------------------------------------------------------------------

/// Base64 字母表（标准，含填充）。
static const char kTagB64Alphabet[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

/// 将 JSON 序列化为 malloc 分配的 NUL 结尾字符串；分配失败返回 NULL。
static const char* tagJsonDup(const json& j) {
    const std::string s = j.dump();
    char* buf = static_cast<char*>(std::malloc(s.size() + 1));
    if (!buf) return nullptr;
    std::memcpy(buf, s.data(), s.size() + 1);
    return buf;
}

/// 构造 {"ok":false,"error":...} 返回串。
static const char* tagJsonError(const std::string& message) {
    return tagJsonDup(json{{"ok", false}, {"error", message}});
}

/// 标准 Base64 编码（含 '=' 填充）。
static std::string tagB64Encode(const std::vector<uint8_t>& data) {
    std::string out;
    out.reserve(((data.size() + 2) / 3) * 4);
    size_t i = 0;
    for (; i + 3 <= data.size(); i += 3) {
        const uint32_t n = (static_cast<uint32_t>(data[i]) << 16) |
                           (static_cast<uint32_t>(data[i + 1]) << 8) |
                           static_cast<uint32_t>(data[i + 2]);
        out.push_back(kTagB64Alphabet[(n >> 18) & 0x3F]);
        out.push_back(kTagB64Alphabet[(n >> 12) & 0x3F]);
        out.push_back(kTagB64Alphabet[(n >> 6) & 0x3F]);
        out.push_back(kTagB64Alphabet[n & 0x3F]);
    }
    if (i < data.size()) {
        const bool two = (i + 1 < data.size());
        uint32_t n = static_cast<uint32_t>(data[i]) << 16;
        if (two) n |= static_cast<uint32_t>(data[i + 1]) << 8;
        out.push_back(kTagB64Alphabet[(n >> 18) & 0x3F]);
        out.push_back(kTagB64Alphabet[(n >> 12) & 0x3F]);
        out.push_back(two ? kTagB64Alphabet[(n >> 6) & 0x3F] : '=');
        out.push_back('=');
    }
    return out;
}

/// 单字符 Base64 值；非法返回 -1。
static int tagB64Value(char c) {
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
}

/// 标准 Base64 解码（容忍空白/换行；遇 '=' 终止）。非法字符返回 false。
static bool tagB64Decode(const std::string& in, std::vector<uint8_t>& out) {
    out.clear();
    out.reserve((in.size() / 4) * 3);
    uint32_t buf = 0;
    int bits = 0;
    for (char c : in) {
        if (c == '=') break;
        if (c == '\n' || c == '\r' || c == ' ' || c == '\t') continue;
        const int v = tagB64Value(c);
        if (v < 0) return false;
        buf = (buf << 6) | static_cast<uint32_t>(v);
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            out.push_back(static_cast<uint8_t>((buf >> bits) & 0xFF));
        }
    }
    return true;
}

} // namespace archoera::scraper

extern "C" {

/* 读取单文件标签 → JSON（malloc 分配；调用方必须 archoera_scraper_free_string）：
 * {"ok":true,"filePath":..,"title":..,"artist":..,"album":..,"albumArtist":..,
 *  "composer":..,"genre":..,"trackNumber":int,"discNumber":int,"year":int,
 *  "lyrics":..,"durationMs":int,"hasCover":bool,"coverMime":..,"coverBase64":..}
 * 失败：{"ok":false,"error":"..."} */
ARCHOERA_SCRAPER_API const char* archoera_scraper_read_tags(const char* filePath) {
    if (!filePath) return scraper::tagJsonError("filePath is empty");

    scraper::EditTags tags;
    int durationMs = 0;
    std::string err;
    if (!scraper::TagEditor::read(filePath, tags, durationMs, err)) {
        SCRAPER_LOGW(NULL, "[tag_editor] read tags failed %s: %s", filePath, err.c_str());
        return scraper::tagJsonError(err.empty() ? std::string("read tags failed") : err);
    }

    json j;
    j["ok"] = true;
    j["filePath"] = filePath;
    j["title"] = tags.title;
    j["artist"] = tags.artist;
    j["album"] = tags.album;
    j["albumArtist"] = tags.albumArtist;
    j["composer"] = tags.composer;
    j["genre"] = tags.genre;
    j["trackNumber"] = tags.trackNumber;
    j["discNumber"] = tags.discNumber;
    j["year"] = tags.year;
    j["lyrics"] = tags.lyrics;
    j["durationMs"] = durationMs;
    j["hasCover"] = !tags.coverData.empty();
    j["coverMime"] = tags.coverMime;
    j["coverBase64"] = tags.coverData.empty() ? std::string() : scraper::tagB64Encode(tags.coverData);
    return scraper::tagJsonDup(j);
}

/* 写入单文件标签。tagsJson 字段同读取（title/artist/album/albumArtist/composer/
 * genre/trackNumber/discNumber/year/lyrics）。"coverSet":true 时按
 * coverBase64/coverMime 覆盖封面（coverBase64 空 = 清除）。返回 {"ok":true}
 * 或 {"ok":false,"error":..}。字符串同样由 malloc 分配。 */
ARCHOERA_SCRAPER_API const char* archoera_scraper_write_tags(const char* filePath,
                                                             const char* tagsJson) {
    if (!filePath) return scraper::tagJsonError("filePath is empty");
    if (!tagsJson) return scraper::tagJsonError("tagsJson is empty");

    json j;
    try {
        j = json::parse(tagsJson);
    } catch (const json::exception& e) {
        return scraper::tagJsonError(std::string("tags JSON parse failed: ") + e.what());
    }
    if (!j.is_object()) return scraper::tagJsonError("tags JSON must be an object");

    scraper::EditTags tags;
    tags.title = scraper::parseStr(j, "title", "");
    tags.artist = scraper::parseStr(j, "artist", "");
    tags.album = scraper::parseStr(j, "album", "");
    tags.albumArtist = scraper::parseStr(j, "albumArtist", "");
    tags.composer = scraper::parseStr(j, "composer", "");
    tags.genre = scraper::parseStr(j, "genre", "");
    tags.trackNumber = scraper::parseInt(j, "trackNumber", 0);
    tags.discNumber = scraper::parseInt(j, "discNumber", 0);
    tags.year = scraper::parseInt(j, "year", 0);
    tags.lyrics = scraper::parseStr(j, "lyrics", "");
    tags.coverSet = scraper::parseBool(j, "coverSet", false);
    tags.coverMime = scraper::parseStr(j, "coverMime", "");

    if (tags.coverSet) {
        const std::string b64 = scraper::parseStr(j, "coverBase64", "");
        if (!b64.empty() && !scraper::tagB64Decode(b64, tags.coverData)) {
            return scraper::tagJsonError("coverBase64 decode failed");
        }
    }

    scraper::TagEditor editor;
    std::string err;
    if (!editor.write(filePath, tags, err)) {
        SCRAPER_LOGW(NULL, "[tag_editor] write tags failed %s: %s", filePath,
                     err.empty() ? editor.lastError().c_str() : err.c_str());
        return scraper::tagJsonError(err.empty() ? std::string("write tags failed") : err);
    }

    return scraper::tagJsonDup(json{{"ok", true}});
}

/* 单曲在线刮削（编辑元数据用）：多源查询并返回合并后的最佳结果。
 *
 * configJson：数据源 / 写入开关子集（与 archoera_scraper_create 的 config
 *   同构；仅读取 use*、embedCover、embedLyrics、concurrentWorkers、
 *   requestTimeoutMs、rateLimitMs、userAgent、acoustid* 等字段；不需要
 *   scraperDbPath / dirs）。embedCover / embedLyrics 决定是否抓封面 / 歌词。
 * trackJson：查询依据 {"id","title","artist","album","albumArtist",
 *   "durationMs","filePath","mbid","albumMbid","artistMbid","isrc"}。
 *
 * 返回 JSON（malloc 分配，调用方必须 archoera_scraper_free_string）：
 *   {"ok":true,"found":bool,"title":..,"artist":..,"album":..,"albumArtist":..,
 *    "composer":..,"genre":..,"trackNumber":int,"discNumber":int,"year":int,
 *    "lyrics":..,"coverMime":..,"coverBase64":..,"mbid":..,"isrc":..,
 *    "sources":[...]}
 *   {"ok":false,"error":..}
 *
 * 同步阻塞执行网络查询：不写音频文件、不依赖 scraper-state.db，宿主应在后台
 * isolate 调用以避免阻塞 UI 线程。 */
ARCHOERA_SCRAPER_API const char* archoera_scraper_scrape_track(
        const char* configJson, const char* trackJson) {
    if (!trackJson) return scraper::tagJsonError("trackJson is empty");

    json cfgJ = json::object();
    if (configJson) {
        try {
            cfgJ = json::parse(configJson);
        } catch (const json::exception& e) {
            return scraper::tagJsonError(std::string("config JSON parse failed: ") + e.what());
        }
    }
    json tJ;
    try {
        tJ = json::parse(trackJson);
    } catch (const json::exception& e) {
        return scraper::tagJsonError(std::string("track JSON parse failed: ") + e.what());
    }
    if (!tJ.is_object()) return scraper::tagJsonError("track JSON must be an object");

    scraper::ScraperConfig cfg;
    scraper::applyScraperConfigJson(cfgJ, cfg);

    scraper::TrackInfo track;
    track.id = scraper::parseStr(tJ, "id", "");
    track.title = scraper::parseStr(tJ, "title", "");
    track.artist = scraper::parseStr(tJ, "artist", "");
    track.album = scraper::parseStr(tJ, "album", "");
    track.albumArtist = scraper::parseStr(tJ, "albumArtist", "");
    track.durationMs = scraper::parseInt(tJ, "durationMs", 0);
    track.filePath = scraper::parseStr(tJ, "filePath", "");
    track.mbid = scraper::parseStr(tJ, "mbid", "");
    track.albumMbid = scraper::parseStr(tJ, "albumMbid", "");
    track.artistMbid = scraper::parseStr(tJ, "artistMbid", "");
    track.isrc = scraper::parseStr(tJ, "isrc", "");

    if (track.title.empty() && track.artist.empty()) {
        return scraper::tagJsonError("track title and artist are both empty, cannot query");
    }

    scraper::ScrapeResult r;
    try {
        scraper::MetadataResolver resolver(cfg);
        r = resolver.resolve(track);
    } catch (const std::exception& e) {
        return scraper::tagJsonError(std::string("scrape failed: ") + e.what());
    } catch (...) {
        return scraper::tagJsonError("scrape failed: unknown fatal error");
    }
    // 与批量刮削一致：写标签前统一删除站点推广字段 / 歌词行。
    scraper::sanitize::sanitizeResult(r);

    const bool found = r.title.has_value() || r.artist.has_value() ||
                       r.album.has_value() || r.mbid.has_value();

    json out;
    out["ok"] = true;
    out["found"] = found;
    out["title"] = r.title.value_or("");
    out["artist"] = r.artist.value_or("");
    out["album"] = r.album.value_or("");
    out["albumArtist"] = r.albumArtist.value_or("");
    out["composer"] = r.composer.value_or("");
    out["genre"] = r.genre.value_or("");
    out["trackNumber"] = r.trackNumber.value_or(0);
    out["discNumber"] = r.discNumber.value_or(0);
    out["year"] = r.year.value_or(0);
    out["lyrics"] = r.lyrics.value_or("");
    out["coverMime"] = r.coverMime;
    out["coverBase64"] =
        r.coverData.empty() ? std::string() : scraper::tagB64Encode(r.coverData);
    out["mbid"] = r.mbid.value_or("");
    out["isrc"] = r.isrc.value_or("");
    out["sources"] = r.scrapedSources;
    return scraper::tagJsonDup(out);
}

/* 释放上面各函数返回的 JSON 字符串。 */
ARCHOERA_SCRAPER_API void archoera_scraper_free_string(const char* s) {
    std::free(const_cast<char*>(s));
}

} // extern "C"
