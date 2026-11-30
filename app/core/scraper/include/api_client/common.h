// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_COMMON_H
#define ARCHOERA_SCRAPER_API_CLIENT_COMMON_H

#include "scraper.h"
#include "scraper_crypto.h"
#include "scraper_log.h"
#include "scraper_http.h"
#include <nlohmann/json.hpp>
#include <stdexcept>
#include <thread>
#include <cstdio>
#include <chrono>
#include <iostream>
#include <algorithm>
#include <cctype>
#include <vector>
#include <future>
#include <mutex>
#include <queue>
#include <functional>
#include <condition_variable>
#include <type_traits>
#include <ctime>
#include <unordered_map>

#ifdef _WIN32
// MSVC 无 POSIX gmtime_r / popen / pclose，映射到 _s / _p 变体
#define gmtime_r(tp, tm) gmtime_s((tm), (tp))
#define popen _popen
#define pclose _pclose
#endif

namespace archoera::scraper {

using json = nlohmann::json;

inline static size_t writeCb(char* ptr, size_t size, size_t nmemb, void* userdata) {
    auto* buf = static_cast<std::string*>(userdata);
    buf->append(ptr, size * nmemb);
    return size * nmemb;
}

inline static size_t writeBinaryCb(char* ptr, size_t size, size_t nmemb, void* userdata) {
    auto* buf = static_cast<std::vector<uint8_t>*>(userdata);
    buf->insert(buf->end(), reinterpret_cast<uint8_t*>(ptr), 
                reinterpret_cast<uint8_t*>(ptr) + size * nmemb);
    return size * nmemb;
}

/// 从图片二进制数据头部检测 MIME 类型
inline static std::string detectImageMime(const std::vector<uint8_t>& data) {
    if (data.size() < 4) return "image/jpeg";
    if (data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF) return "image/jpeg";
    if (data[0] == 0x89 && data[1] == 0x50 && data[2] == 0x4E && data[3] == 0x47) return "image/png";
    if (data[0] == 0x47 && data[1] == 0x49 && data[2] == 0x46 && data[3] == 0x38) return "image/gif";
    if (data.size() >= 12 && data[0] == 0x52 && data[1] == 0x49 && data[2] == 0x46 && data[3] == 0x46 &&
        data[8] == 0x57 && data[9] == 0x45 && data[10] == 0x42 && data[11] == 0x50) return "image/webp";
    return "image/jpeg";
}

/// 归一化字符串：小写 + 移除非字母数字 ASCII 字符 + 保留 UTF-8 多字节字符
inline static std::string normalize(const std::string& s) {
    std::string out;
    out.reserve(s.size());
    for (size_t i = 0; i < s.size(); ) {
        unsigned char c = static_cast<unsigned char>(s[i]);
        if (c < 0x80) {
            if (std::isalnum(c)) {
                out.push_back(static_cast<char>(std::tolower(c)));
            }
            ++i;
        } else {
            size_t charLen = 1;
            if ((c & 0xE0) == 0xC0) charLen = 2;
            else if ((c & 0xF0) == 0xE0) charLen = 3;
            else if ((c & 0xF8) == 0xF0) charLen = 4;
            for (size_t k = 0; k < charLen && i < s.size(); ++k, ++i) {
                out.push_back(s[i]);
            }
        }
    }
    return out;
}

/// 计算编辑距离相似度（0~1）
inline static double similarity(const std::string& a, const std::string& b) {
    std::string na = normalize(a);
    std::string nb = normalize(b);
    if (na.empty() && nb.empty()) return 1.0;
    if (na.empty() || nb.empty()) return 0.0;
    if (na == nb) return 1.0;
    if (na.find(nb) != std::string::npos || nb.find(na) != std::string::npos) return 0.85;

    std::vector<int> prev(nb.size() + 1), curr(nb.size() + 1);
    for (size_t j = 0; j <= nb.size(); ++j) prev[j] = static_cast<int>(j);
    for (size_t i = 1; i <= na.size(); ++i) {
        curr[0] = static_cast<int>(i);
        for (size_t j = 1; j <= nb.size(); ++j) {
            int cost = (na[i - 1] == nb[j - 1]) ? 0 : 1;
            curr[j] = std::min({prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost});
        }
        std::swap(prev, curr);
    }
    int dist = prev[nb.size()];
    int maxLen = static_cast<int>(std::max(na.size(), nb.size()));
    return maxLen > 0 ? 1.0 - static_cast<double>(dist) / maxLen : 0.0;
}

} // namespace archoera::scraper

#endif // ARCHOERA_SCRAPER_API_CLIENT_COMMON_H
