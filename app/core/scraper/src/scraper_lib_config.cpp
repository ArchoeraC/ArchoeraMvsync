// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 刮削器配置 JSON 解析（ScraperConfig / 句柄专用字段）。

#include "scraper_lib_internal.h"
#include <string>

using json = nlohmann::json;
namespace scraper = archoera::scraper;

namespace archoera::scraper {

std::string parseStr(const json& j, const char* key, const std::string& dflt) {
    auto it = j.find(key);
    return (it != j.end() && it->is_string()) ? it->get<std::string>() : dflt;
}

bool parseBool(const json& j, const char* key, bool dflt) {
    auto it = j.find(key);
    return (it != j.end() && it->is_boolean()) ? it->get<bool>() : dflt;
}

int parseInt(const json& j, const char* key, int dflt) {
    auto it = j.find(key);
    return (it != j.end() && it->is_number_integer()) ? it->get<int>() : dflt;
}

/// 解析 config JSON 的通用字段（目录 / 数据源 / 写入 / 高级参数）到 ScraperConfig。
/// 供批量刮削句柄与单曲刮削共用；mode/organize 等句柄专用字段不在此处理。
void applyScraperConfigJson(const json& j, ScraperConfig& c) {
    // 目录
    if (j.contains("dirs") && j["dirs"].is_array()) {
        for (const auto& d : j["dirs"]) {
            if (d.is_string()) c.scrapeDirs.push_back(d.get<std::string>());
        }
    }
    c.scraperDbPath = parseStr(j, "scraperDbPath", "");
    c.coverCacheDir = parseStr(j, "coverCacheDir", "");
    c.apiUrl = parseStr(j, "apiUrl", "");
    c.proxyKey = parseStr(j, "proxyKey", "dev-proxy-key");

    c.batchSize = parseInt(j, "batchSize", c.batchSize);
    c.maxRetries = parseInt(j, "maxRetries", c.maxRetries);
    c.requestTimeoutMs = parseInt(j, "requestTimeoutMs", c.requestTimeoutMs);
    c.rateLimitMs = parseInt(j, "rateLimitMs", c.rateLimitMs);
    c.userAgent = parseStr(j, "userAgent", c.userAgent);

    c.embedMetadata = parseBool(j, "embedMetadata", c.embedMetadata);
    c.embedCover = parseBool(j, "embedCover", c.embedCover);
    c.embedLyrics = parseBool(j, "embedLyrics", c.embedLyrics);
    c.skipScraped = parseBool(j, "skipScraped", c.skipScraped);

    c.useMusicBrainz = parseBool(j, "useMusicBrainz", c.useMusicBrainz);
    c.useDeezer = parseBool(j, "useDeezer", c.useDeezer);
    c.useItunes = parseBool(j, "useItunes", c.useItunes);
    c.useNetease = parseBool(j, "useNetease", c.useNetease);
    c.useQQMusic = parseBool(j, "useQQMusic", c.useQQMusic);
    c.useKugou = parseBool(j, "useKugou", c.useKugou);
    c.useKuwo = parseBool(j, "useKuwo", c.useKuwo);
    c.useMigu = parseBool(j, "useMigu", c.useMigu);
    c.useAcoustID = parseBool(j, "useAcoustID", c.useAcoustID);
    c.acoustidApiKey = parseStr(j, "acoustidApiKey", c.acoustidApiKey);
    c.acoustidMinScore = parseInt(j, "acoustidMinScore", c.acoustidMinScore);

    c.concurrentWorkers = parseInt(j, "concurrentWorkers", c.concurrentWorkers);
    c.maxScanFiles = parseInt(j, "maxScanFiles", c.maxScanFiles);
    c.maxFileSizeMb = parseInt(j, "maxFileSizeMb", c.maxFileSizeMb);
    c.maxScanErrors = parseInt(j, "maxScanErrors", c.maxScanErrors);
}

/// 解析 config JSON → ScraperConfig；失败返回 false 并写 err
bool parseConfig(const char* configJson, ScraperHandle* h) {
    json j;
    try {
        j = json::parse(configJson);
    } catch (const json::exception& e) {
        h->errbuf = std::string("config JSON parse failed: ") + e.what();
        return false;
    }

    ScraperConfig& c = h->cfg;
    applyScraperConfigJson(j, c);

    std::string mode = parseStr(j, "mode", "once");
    h->daemonMode = (mode == "daemon");
    h->organizeMode = (mode == "organize");
    h->interval = parseInt(j, "interval", 60);
    h->organizeTargetDir = parseStr(j, "organizeTargetDir", "");
    h->organizePattern = parseStr(j, "organizePattern", "");

    return true;
}

} // namespace archoera::scraper
