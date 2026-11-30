// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 刮削器 FFI 库内部共享声明（非公开安装头；仅 src/scraper_lib_*.cpp 使用）。
///
/// 由原单文件实现拆分而来：C ABI 导出分居 scraper_lib.cpp（生命周期/事件）
/// 与 scraper_lib_tags.cpp（标签/单曲），共享状态与辅助函数集中于此。

#pragma once

#include "scraper_engine.h"
#include "scraper_log.h"
#include <nlohmann/json.hpp>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstddef>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>

#ifdef _WIN32
#define ARCHOERA_SCRAPER_API __declspec(dllexport)
#else
#define ARCHOERA_SCRAPER_API
#endif

// 跨 TU 内部助手：只允许在本 .so/.dylib 内链接，不进动态符号表。
// Windows 侧本就只有显式 __declspec(dllexport) 才导出，宏为空即可。
#if defined(__GNUC__) && !defined(_WIN32)
#define ARCHOERA_SCRAPER_INTERNAL __attribute__((visibility("hidden")))
#else
#define ARCHOERA_SCRAPER_INTERNAL
#endif

namespace archoera::scraper {

/// 事件队列：固定容量环形缓冲（互斥保护）+ 阻塞等待（wait_event 语义）。
///
/// 同步模型对齐音频引擎 mediaengine_lib.c 的 wait_event/condvar/destroy：
///   - push：事件入队后 signal——唤醒阻塞在 wait 的接收线程；**队列满时丢最旧
///     保留最新**（进度事件是幂等的「最新状态」语义，终态 done/empty/error
///     必在队尾，绝不能因满被丢弃——否则宿主永远等不到终态）；
///   - wait：有事件立即 pop；无事件在条件变量上睡眠（事件低频，空闲零唤醒）；
///     支持限时（timeout_ms>=0，超时返 0）与永久（<0）等待；
///   - destroyed_：destroy 置位并 broadcast——唤醒全部 wait 立即返 -1，
///     此后 push 不再入队、wait 不再交付事件（stop 后的残留事件被丢弃）；
///   - waiters_ / drainCv_：destroy 等在 wait 内的调用方退出（waiters_ 归零）
///     后才释放句柄内存——wait_event 与 destroy 可在不同线程并发调用，无 UAF。
class EventQueue {
public:
    explicit EventQueue(size_t cap) : cap_(cap) {}

    bool push(std::string&& ev) {
        std::lock_guard<std::mutex> lk(mu_);
        if (destroyed_) return false;          // 销毁后不再入队
        if (q_.size() >= cap_) q_.pop_front(); // 满 → 丢最旧（进度帧），保最新
        q_.push_back(std::move(ev));
        cv_.notify_one();  // 唤醒阻塞中的 wait
        return true;
    }

    /// 非阻塞取一条（poll_event 回退）；空返回 false
    bool pop(std::string& out) {
        std::lock_guard<std::mutex> lk(mu_);
        if (q_.empty()) return false;
        out = std::move(q_.front());
        q_.pop_front();
        return true;
    }

    /// 阻塞取一条。返回：>0 事件已写入 out；0 超时无事件；-1 销毁已开始。
    /// timeout_ms < 0 永久等待；>= 0 最多等该毫秒（超时返 0）。
    int wait(std::string& out, int timeout_ms) {
        std::unique_lock<std::mutex> lk(mu_);
        ++waiters_;
        const bool timed = (timeout_ms >= 0);
        std::chrono::steady_clock::time_point deadline;
        if (timed) {
            deadline = std::chrono::steady_clock::now()
                       + std::chrono::milliseconds(timeout_ms);
        }
        int r = 0;
        for (;;) {
            if (destroyed_) { r = -1; break; }  // destroy 已开始：不再交付事件
            if (!q_.empty()) {
                out = std::move(q_.front());
                q_.pop_front();
                r = 1;
                break;
            }
            if (timed) {
                if (std::chrono::steady_clock::now() >= deadline) {
                    r = 0;
                    break;
                }
                cv_.wait_until(lk, deadline);
            } else {
                cv_.wait(lk);
            }
        }
        if (--waiters_ == 0) drainCv_.notify_one();  // 通知 destroy 的 drain 等待
        return r;
    }

    /// destroy 启动：置销毁标志并唤醒全部阻塞中的 wait（立即返 -1）。
    void beginDestroy() {
        std::lock_guard<std::mutex> lk(mu_);
        destroyed_ = true;
        cv_.notify_all();
    }

    /// destroy 收尾：等仍在 wait 内的调用方退出（看到 destroyed → -1 后自行
    /// 归还）。有界等待作防御兜底——正常 wait 见 destroyed_ 即返回，只差调度。
    void drainWaiters() {
        std::unique_lock<std::mutex> lk(mu_);
        if (waiters_ == 0) return;
        auto deadline = std::chrono::steady_clock::now()
                        + std::chrono::seconds(2);
        while (waiters_ > 0) {
            if (drainCv_.wait_until(lk, deadline) == std::cv_status::timeout) {
                break;  // 异常调用方不归还也不永久挂 destroy
            }
        }
    }

private:
    size_t cap_;
    std::deque<std::string> q_;
    std::mutex mu_;
    std::condition_variable cv_;
    std::condition_variable drainCv_;
    bool destroyed_ = false;
    int waiters_ = 0;
};

struct ScraperHandle {
    ScraperConfig cfg;
    std::unique_ptr<ScraperEngine> engine;   // 在 run 线程内构造
    std::thread worker;
    std::atomic<bool> done{false};
    std::atomic<bool> running{false};
    bool daemonMode = false;
    bool organizeMode = false;       // 仅目录整理（不联网、不写标签，按模板移动文件）
    std::string organizeTargetDir;   // 整理目标目录（空 → error）
    std::string organizePattern;     // 整理模板（见 runOrganize 默认值）
    int interval = 60;
    std::unordered_map<std::string, nlohmann::json> tracks;  // 队列模式内存曲目表
    EventQueue events{512};
    std::string errbuf;
    std::mutex tracksMu;
};

/// config JSON 字段读取辅助（定义见 scraper_lib_config.cpp）。
ARCHOERA_SCRAPER_INTERNAL std::string parseStr(const nlohmann::json& j, const char* key, const std::string& dflt);
ARCHOERA_SCRAPER_INTERNAL bool parseBool(const nlohmann::json& j, const char* key, bool dflt);
ARCHOERA_SCRAPER_INTERNAL int parseInt(const nlohmann::json& j, const char* key, int dflt);

/// 解析 config JSON 的通用字段（目录 / 数据源 / 写入 / 高级参数）到 ScraperConfig。
/// 供批量刮削句柄与单曲刮削共用；mode/organize 等句柄专用字段不在此处理。
ARCHOERA_SCRAPER_INTERNAL void applyScraperConfigJson(const nlohmann::json& j, ScraperConfig& c);

/// 解析 config JSON → ScraperConfig；失败返回 false 并写 err
ARCHOERA_SCRAPER_INTERNAL bool parseConfig(const char* configJson, ScraperHandle* h);

/// 执行仅目录整理；事件（progress/done/empty/error）写入 handle 事件队列。
ARCHOERA_SCRAPER_INTERNAL void runOrganize(ScraperHandle* h);

} // namespace archoera::scraper
