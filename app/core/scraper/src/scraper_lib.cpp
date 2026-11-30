// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Archoera 刮削器 FFI 库（C ABI）
///
/// 复用 Archoera 刮削引擎（header-only ScraperEngine），通过事件队列与宿主通信，
/// 避免进程 spawn 与本地端口：
///   - 状态/进度经事件队列上报：阻塞等待（archoera_scraper_wait_event，默认）或
///     轮询（archoera_scraper_poll_event，调试/回退）——wait 语义对齐音频引擎
///     archoera_mediaengine_wait_event（事件驱动推送，空闲零唤醒）
///   - 队列模式取曲目走内存表注入（archoera_scraper_enqueue），无 HTTP
///   - 引擎在独立 pthread 中执行（Dart VM 不向其发送中断信号，网络 IO 安全）
///
/// 生命周期（单实例语义；cancelFlag 为全局共享，勿并发多 handle）：
///   handle = archoera_scraper_create(configJson)
///   archoera_scraper_enqueue(handle, trackJson) × N   （队列模式可选）
///   archoera_scraper_run(handle)                      （后台线程执行）
///   阻塞 archoera_scraper_wait_event(handle,buf,cap,timeout) → >0/0/-1
///      （或轮询 archoera_scraper_poll_event(handle) → JSON | NULL）
///   archoera_scraper_cancel(handle)                   （可选，文件边界安全退出）
///   archoera_scraper_is_done(handle) → 1/0
///   archoera_scraper_destroy(handle)
///
/// configJson 字段（对齐 ScraperConfig）：
///   dirs: string[]           刮削目录（空 → DB 队列模式）
///   scraperDbPath: string    scraper-state.db 路径（必需）
///   coverCacheDir: string    封面缓存目录（可选）
///   apiUrl / proxyKey        本地 HTTP 兜底（默认空 → 纯 provider，无端口）
///   batchSize / maxRetries / requestTimeoutMs / rateLimitMs / userAgent
///   embedMetadata / embedCover / embedLyrics / skipScraped
///   useMusicBrainz / useDeezer / useItunes / useNetease / useQQMusic
///   useKugou / useKuwo / useMigu / useAcoustID / acoustidApiKey / acoustidMinScore
///   concurrentWorkers / maxScanFiles / maxFileSizeMb / maxScanErrors
///   mode: "once" | "daemon"  （默认 once）
///   interval: int            daemon 间隔秒（默认 60）

#include "scraper_lib_internal.h"
#include <cerrno>
#include <cstring>
#include <exception>
#include <string>

using json = nlohmann::json;
namespace scraper = archoera::scraper;

namespace archoera::scraper {

/// 队列取曲目：查内存表，未命中返回空串
static std::string trackProviderCb(const std::unordered_map<std::string, json>& tracks,
                                   const std::mutex& tracksMu,
                                   const std::string& trackId) {
    std::lock_guard<std::mutex> lk(const_cast<std::mutex&>(tracksMu));
    auto it = tracks.find(trackId);
    if (it == tracks.end()) return "";
    return it->second.dump();
}

} // namespace archoera::scraper

// ---------------------------------------------------------------------------
// C ABI
// ---------------------------------------------------------------------------

extern "C" {

/* ── 统一日志 sink（宿主注入；见 scraper_log.h）─────────────────────
 * 宿主 Dart 载入 libarchoera_log 后，把其 archoera_log_write 指针注入本
 * 刮削器，内部日志即走统一格式/落盘；fn=NULL 注销并回退 stderr。
 * level 取值同 archoera_log.h（0=DEBUG 1=INFO 2=WARN 3=ERROR 4=FATAL）；
 * 低于 min_level 的日志在刮削器侧即丢弃（避免无谓格式化）。 */
ARCHOERA_SCRAPER_API void archoera_scraper_set_log_sink(::archoera::scraper::ScraperLogFn fn, int min_level) {
    scraper::scraper_log_set_sink(fn, min_level);
}

/// 创建刮削器句柄。仅解析 config（无网络 IO），立即返回。
/// 失败返回 NULL，错误信息见 archoera_scraper_errbuf。
ARCHOERA_SCRAPER_API void* archoera_scraper_create(const char* configJson) {
    if (!configJson) return nullptr;
    auto* h = new scraper::ScraperHandle();
    if (!scraper::parseConfig(configJson, h)) {
        std::string err = h->errbuf;
        delete h;
        errno = 0;  // 不依赖 errno
        // 将错误留在静态缓冲不可行；改为抛给调用方：返回 NULL 前记统一日志
        SCRAPER_LOGE(NULL, "[archoera_scraper] %s", err.c_str());
        return nullptr;
    }
    return h;
}

/// 获取上次错误信息（仅 create 失败时可靠；运行期错误走 error 事件）
ARCHOERA_SCRAPER_API const char* archoera_scraper_errbuf(void* handle) {
    auto* h = static_cast<scraper::ScraperHandle*>(handle);
    return h ? h->errbuf.c_str() : "invalid handle";
}

/// 注入一条曲目（队列模式）。trackJson 与 /api/db/tracks/:id 响应同构。
/// 返回 1 成功 / 0 失败（格式非法或已在运行）。
ARCHOERA_SCRAPER_API int archoera_scraper_enqueue(void* handle, const char* trackJson) {
    auto* h = static_cast<scraper::ScraperHandle*>(handle);
    if (!h || !trackJson || h->running.load()) return 0;
    json j;
    try {
        j = json::parse(trackJson);
    } catch (...) {
        return 0;
    }
    std::string id = j.value("id", "");
    if (id.empty()) return 0;
    {
        std::lock_guard<std::mutex> lk(h->tracksMu);
        h->tracks[id] = std::move(j);
    }
    return 1;
}

/// 启动刮削（后台线程）。引擎构造 + 网络 IO 全部在 pthread 内执行。
/// 返回 1 已启动 / 0 已在运行或句柄无效。
ARCHOERA_SCRAPER_API int archoera_scraper_run(void* handle) {
    auto* h = static_cast<scraper::ScraperHandle*>(handle);
    if (!h) return 0;
    bool expected = false;
    if (!h->running.compare_exchange_strong(expected, true)) return 0;
    h->done.store(false);

    h->worker = std::thread([h]() {
        // 上一轮取消可能残留全局取消标志 → 新一轮开始时复位（engine/organize 均依赖）
        scraper::cancelFlag().store(false, std::memory_order_relaxed);

        if (h->organizeMode) {
            // 仅目录整理：独立路径，无需构造 ScraperEngine（不需要 scraper-state.db / 网络）
            scraper::runOrganize(h);
            h->running.store(false);
            h->done.store(true);
            return;
        }

        try {
            h->engine.reset(new scraper::ScraperEngine(h->cfg));

            // 状态事件 → 事件队列
            h->engine->setStatusCallback([h](const json& ev) {
                h->events.push(ev.dump());
            });

            // 队列取曲目 → 内存表（非端口化）
            h->engine->setTrackProvider(
                [h](const std::string& trackId) -> std::string {
                    return scraper::trackProviderCb(h->tracks, h->tracksMu, trackId);
                });

            if (h->daemonMode) {
                h->engine->runDaemon(h->interval > 0 ? h->interval : 60);
            } else {
                h->engine->runOnce();
            }
        } catch (const std::exception& e) {
            json err = {{"type", "error"}, {"message", e.what()}};
            h->events.push(err.dump());
        } catch (...) {
            json err = {{"type", "error"}, {"message", "unknown fatal error"}};
            h->events.push(err.dump());
        }

        // 清空内存曲目表，释放占用
        {
            std::lock_guard<std::mutex> lk(h->tracksMu);
            h->tracks.clear();
        }
        h->engine.reset();
        h->running.store(false);
        h->done.store(true);
    });

    return 1;
}

/// 是否已结束本轮（线程退出）
ARCHOERA_SCRAPER_API int archoera_scraper_is_done(void* handle) {
    auto* h = static_cast<scraper::ScraperHandle*>(handle);
    return (h && h->done.load()) ? 1 : 0;
}

/// 是否正在运行
ARCHOERA_SCRAPER_API int archoera_scraper_is_running(void* handle) {
    auto* h = static_cast<scraper::ScraperHandle*>(handle);
    return (h && h->running.load()) ? 1 : 0;
}

/// 取消：设置全局取消标志，引擎在下一个文件边界安全退出
ARCHOERA_SCRAPER_API void archoera_scraper_cancel(void* handle) {
    auto* h = static_cast<scraper::ScraperHandle*>(handle);
    if (!h) return;
    scraper::cancelFlag().store(true, std::memory_order_relaxed);
}

/// 取一条事件 JSON（progress / done / empty / error）；无则返回 NULL。
/// 返回值指向内部缓冲，下一次 poll 或 destroy 前有效。
ARCHOERA_SCRAPER_API const char* archoera_scraper_poll_event(void* handle) {
    auto* h = static_cast<scraper::ScraperHandle*>(handle);
    if (!h) return nullptr;
    thread_local std::string out;  // Dart FFI 立即拷贝
    if (h->events.pop(out)) return out.c_str();
    return nullptr;
}

/// 阻塞取一条事件 JSON（事件驱动推送；Dart 事件泵在独立接收 isolate 中调用，
/// 替代「Dart 定时 poll_event 轮询」——事件低频，空闲零唤醒、零轮询开销）。
///
/// @param handle     刮削器句柄
/// @param buf        事件缓冲（调用方分配）
/// @param cap        缓冲容量
/// @param timeout_ms 等待上限（毫秒）：<0 永久等待；>=0 最多等该毫秒，超时返 0。
///
/// @return >0 事件字节长度（写入 buf，'\0' 结尾；每行一条 JSON 事件）；
///         0 超时无事件；-1 已销毁（destroy 已开始，唤醒等待者并告知——调用方
///         应退出取事件循环，勿再对本句柄调用任何函数）。
///
/// 并发/生命周期契约（对齐 audio-engine 的 archoera_mediaengine_wait_event）：
///   - 有事件立即返回（事件入队即唤醒，非轮询）；
///   - destroy 会唤醒所有阻塞中的 wait_event（返回 -1），并在释放句柄前等
///     wait_event 内的调用方退出（waiters drain）——wait_event 与 destroy 可在
///     不同线程并发调用；同一句柄建议单线程阻塞取事件（Dart 事件泵即单接收
///     isolate）；
///   - 销毁开始后 wait_event 不再交付事件（残留事件被丢弃）；
///   - 保留 archoera_scraper_poll_event 兼容（轮询调试回退用）。
ARCHOERA_SCRAPER_API int archoera_scraper_wait_event(void* handle, char* buf,
                                                     int cap, int timeout_ms) {
    auto* h = static_cast<scraper::ScraperHandle*>(handle);
    if (!h || !buf || cap <= 0) return 0;
    std::string ev;
    int r = h->events.wait(ev, timeout_ms);
    if (r <= 0) return r;  // 0 超时 / -1 已销毁
    size_t n = ev.size();
    if (n > static_cast<size_t>(cap) - 1) n = static_cast<size_t>(cap) - 1;
    memcpy(buf, ev.data(), n);
    buf[n] = '\0';
    return static_cast<int>(n);
}

/// 销毁句柄：置销毁标志 + 唤醒阻塞中的 wait_event → 取消 + 等待工作线程结束
/// → 等 wait_event 内调用方退出（drain）→ 释放资源。
ARCHOERA_SCRAPER_API void archoera_scraper_destroy(void* handle) {
    auto* h = static_cast<scraper::ScraperHandle*>(handle);
    if (!h) return;
    if (h->running.load()) {
        scraper::cancelFlag().store(true, std::memory_order_relaxed);
    }
    // 1) 置销毁标志并唤醒全部阻塞中的 wait_event（立即返 -1）。先于 join：
    //    阻塞的接收线程尽快退场，不被慢 join（网络 IO 中断）拖住。
    h->events.beginDestroy();
    // 2) join worker 线程（无论是否 running，joinable 未 join 会 std::terminate）
    if (h->worker.joinable()) h->worker.join();
    h->engine.reset();
    // 3) drain：等仍在 wait_event 内的调用方退出（看到 destroyed → -1 后自行
    //    归还，wait_event 已不触碰本句柄）才允许释放内存。
    h->events.drainWaiters();
    delete h;
}

} // extern "C"
