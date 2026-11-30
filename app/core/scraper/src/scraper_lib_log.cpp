// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 刮削器统一日志收口实现（声明见 include/scraper_log.h）。

#include "scraper_log.h"
#include <cstdarg>
#include <cstdio>
#include <cstring>

namespace archoera::scraper {

#define SCRAPER_LOG_BODY_MAX 2048

static ScraperLogFn volatile g_scraper_sink = nullptr;
static int volatile g_scraper_min_level = SCRAPER_LOG_INFO;

void scraper_log_set_sink(ScraperLogFn fn, int min_level)
{
    g_scraper_min_level = min_level;
    g_scraper_sink = fn;
}

ScraperLogFn scraper_log_sink()
{
    ScraperLogFn fn = g_scraper_sink;
    return fn;
}

void scraper_log_emit(int level, const char *tag, const char *fmt, ...)
{
    char body[SCRAPER_LOG_BODY_MAX];
    va_list ap;
    ScraperLogFn sink;

    if (level < g_scraper_min_level) return;
    if (fmt == nullptr) return;

    va_start(ap, fmt);
    vsnprintf(body, sizeof(body), fmt, ap);
    va_end(ap);

    // 去掉末尾换行（统一日志核心自行补 '\n'），避免产生空行。
    {
        size_t n = strlen(body);
        while (n > 0 && (body[n - 1] == '\n' || body[n - 1] == '\r')) {
            body[--n] = '\0';
        }
    }

    sink = g_scraper_sink;
    if (sink != nullptr) {
        sink(level, tag, body);
        return;
    }
    // 未注入：stderr 兜底（纯文本，避免刮削器完全静默）。
    fprintf(stderr, "[%s] %s\n", tag != nullptr ? tag : "scraper", body);
}

} // namespace archoera::scraper
