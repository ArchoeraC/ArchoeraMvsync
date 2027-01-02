// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_ACOUSTID_H
#define ARCHOERA_SCRAPER_API_CLIENT_ACOUSTID_H

#include "common.h"

namespace archoera::scraper {

// ============================================================================
// AcoustID 客户端 —— 音频指纹识别
// ============================================================================
// 参考 MusicBrainz Picard / Music Tag Web 的做法：
//   1. 使用 fpcalc (Chromaprint) 生成音频指纹
//   2. 通过 AcoustID API 查询指纹对应的 MusicBrainz Recording ID
//   3. 用 MBID 回退到 MusicBrainz 获取完整元数据
//
// 这解决了无标签或标签完全错误文件的识别问题：
// 即使文件名不包含任何有用信息，也可以通过音频内容识别歌曲。
// ============================================================================

/// 音频指纹结果
struct AcoustIDResult {
    std::string fingerprint;         ///< Chromaprint 指纹字符串
    int durationSec = 0;             ///< 音频时长（秒）
    std::string recordingId;         ///< 匹配的 MusicBrainz Recording ID
    std::string releaseGroupId;      ///< 匹配的 MusicBrainz Release Group ID
    double score = 0.0;              ///< 匹配得分（0~1）
    std::string title;               ///< AcoustID 返回的标题
    std::string artist;              ///< AcoustID 返回的艺术家
};

/// AcoustID 客户端
///
/// 音频指纹识别工作流：
///   1. 调用 fpcalc 子进程生成 Chromaprint 指纹和时长
///   2. POST 指纹到 AcoustID API 查询 Recording ID
///   3. 返回最佳匹配的 MBID
///
/// AcoustID API 限制：
///   - 免费 API key 每秒 1 次请求（与 MusicBrainz 共享限速）
///   - 指纹格式：Chromaprint compressed string
class AcoustIDClient {
public:
    explicit AcoustIDClient(const ScraperConfig& cfg) : cfg_(cfg) {
    }
    ~AcoustIDClient() = default;

    AcoustIDClient(const AcoustIDClient&) = delete;
    AcoustIDClient& operator=(const AcoustIDClient&) = delete;

    /// 生成音频指纹（调用 fpcalc）
    /// @returns 指纹字符串，失败时返回空
    static std::string generateFingerprint(const std::string& filePath, int& outDurationSec) {
        outDurationSec = 0;
        // fpcalc -json -length 120 <file>
        // -length 120 表示只分析前 120 秒（足够识别，节省时间）
        // 重定向空设备：POSIX /dev/null；Windows 用句柄指向 NUL。
        int rc = 0;
        std::string output;
#ifndef _WIN32
        // POSIX：路径即 UTF-8 字节，popen 原样传递，无需额外转换
        std::string cmd = "fpcalc -json -length 120 \"" + filePath + "\" 2>/dev/null";
        FILE* pipe = popen(cmd.c_str(), "r");
        if (!pipe) return "";
        char buf[4096];
        while (fgets(buf, sizeof(buf), pipe)) output += buf;
        rc = pclose(pipe);
#else
        // Windows：popen→cmd 会按系统 ANSI/OEM 代码页解析命令行，UTF-8 中文路径
        // 直接乱码（与 fs 边界同一根因）。改用 CreateProcessW（UTF-16 命令行，
        // 不经 cmd）+ 匿名管道捕获 stdout、stderr 丢弃——路径逐字符保真。
        {
            const std::string narrow = "fpcalc -json -length 120 \"" + filePath + "\"";
            std::wstring wcmd;
            const int wlen = ::MultiByteToWideChar(CP_UTF8, 0, narrow.data(),
                                                   static_cast<int>(narrow.size()),
                                                   nullptr, 0);
            if (wlen <= 0) return "";
            wcmd.resize(static_cast<size_t>(wlen));
            ::MultiByteToWideChar(CP_UTF8, 0, narrow.data(),
                                  static_cast<int>(narrow.size()), wcmd.data(), wlen);

            SECURITY_ATTRIBUTES sa{};
            sa.nLength = sizeof(sa);
            sa.bInheritHandle = TRUE;
            HANDLE hOutRead = nullptr, hOutWrite = nullptr;
            if (!::CreatePipe(&hOutRead, &hOutWrite, &sa, 0)) return "";
            // stderr 丢弃（等价旧 2>NUL）；打开失败时回退与 stdout 共用写端
            HANDLE hErrWrite = ::CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_WRITE,
                                             &sa, OPEN_EXISTING, 0, nullptr);
            HANDLE hErrUse = (hErrWrite != INVALID_HANDLE_VALUE) ? hErrWrite : hOutWrite;

            STARTUPINFOW si{};
            si.cb = sizeof(si);
            si.dwFlags = STARTF_USESTDHANDLES;
            si.hStdOutput = hOutWrite;
            si.hStdError = hErrUse;
            PROCESS_INFORMATION pi{};
            const BOOL created = ::CreateProcessW(nullptr, wcmd.data(), nullptr,
                                                  nullptr, TRUE, CREATE_NO_WINDOW,
                                                  nullptr, nullptr, &si, &pi);
            ::CloseHandle(hOutWrite);
            if (hErrWrite != INVALID_HANDLE_VALUE) ::CloseHandle(hErrWrite);
            if (!created) {
                ::CloseHandle(hOutRead);
                return "";
            }
            ::CloseHandle(pi.hThread);

            char buf[4096];
            DWORD n = 0;
            while (::ReadFile(hOutRead, buf, sizeof(buf), &n, nullptr) && n > 0) {
                output.append(buf, n);
            }
            ::CloseHandle(hOutRead);

            ::WaitForSingleObject(pi.hProcess, INFINITE);
            DWORD code = 0;
            ::GetExitCodeProcess(pi.hProcess, &code);
            ::CloseHandle(pi.hProcess);
            rc = static_cast<int>(code);
        }
#endif
        if (rc != 0 || output.empty()) return "";

        try {
            auto j = json::parse(output);
            if (j.contains("fingerprint") && j.contains("duration")) {
                outDurationSec = static_cast<int>(j["duration"].get<double>());
                return j["fingerprint"].get<std::string>();
            }
        } catch (const json::exception&) {}
        return "";
    }

    /// 通过 AcoustID API 查询指纹对应的 Recording
    ///
    /// API: POST https://api.acoustid.org/v2/lookup
    /// 参数：client, duration, fingerprint, meta=recordings+releasegroups
    ///
    /// @returns 匹配结果列表（按得分降序）
    std::vector<AcoustIDResult> lookup(const std::string& fingerprint, int durationSec) {
        std::vector<AcoustIDResult> results;
        if (fingerprint.empty() || durationSec <= 0) return results;

        rateLimit();

        std::string url = "https://api.acoustid.org/v2/lookup";
        std::string postData = "client=" + urlEncode(cfg_.acoustidApiKey) +
                               "&duration=" + std::to_string(durationSec) +
                               "&fingerprint=" + urlEncode(fingerprint) +
                               "&meta=recordings+releasegroups";

        std::string body;
        long code = 0;
        if (!httpPost(url, postData, "application/x-www-form-urlencoded", body, &code) || code != 200) {
            lastError_ = "AcoustID lookup failed: HTTP " + std::to_string(code);
            return results;
        }

        try {
            auto j = json::parse(body);
            if (j.contains("status") && j["status"].get<std::string>() != "ok") return results;
            if (!j.contains("results") || !j["results"].is_array()) return results;

            for (auto& r : j["results"]) {
                AcoustIDResult ar;
                ar.fingerprint = fingerprint;
                ar.durationSec = durationSec;
                ar.score = r.value("score", 0.0);

                if (r.contains("recordings") && !r["recordings"].empty()) {
                    auto& rec = r["recordings"][0];
                    if (rec.contains("id")) ar.recordingId = rec["id"].get<std::string>();
                    if (rec.contains("title")) ar.title = rec["title"].get<std::string>();
                    if (rec.contains("artists") && !rec["artists"].empty()) {
                        ar.artist = rec["artists"][0].value("name", "");
                    }
                    if (rec.contains("releasegroups") && !rec["releasegroups"].empty()) {
                        ar.releaseGroupId = rec["releasegroups"][0].value("id", "");
                    }
                }
                if (!ar.recordingId.empty()) results.push_back(std::move(ar));
            }

            // 按得分降序排列
            std::sort(results.begin(), results.end(),
                      [](const AcoustIDResult& a, const AcoustIDResult& b) {
                          return a.score > b.score;
                      });
        } catch (const json::exception& e) {
            lastError_ = std::string("AcoustID JSON parse failed: ") + e.what();
        }

        return results;
    }

    const std::string& lastError() const { return lastError_; }

private:
    void rateLimit() {
        auto now = std::chrono::steady_clock::now();
        auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(now - lastReq_);
        if (elapsed.count() < cfg_.rateLimitMs) {
            std::this_thread::sleep_for(
                std::chrono::milliseconds(cfg_.rateLimitMs - elapsed.count()));
        }
        lastReq_ = std::chrono::steady_clock::now();
    }

    bool httpPost(const std::string& url, const std::string& data,
                  const std::string& contentType, std::string& body, long* code) {
        body.clear();
        std::string err;
        const bool ok = http_.perform("POST", url, cfg_.userAgent, cfg_.requestTimeoutMs,
                                      {{"Content-Type", contentType}}, &data, body, code, err);
        if (!ok) lastError_ = "POST failed: " + err;
        return ok;
    }

    HttpClient http_;
    const ScraperConfig& cfg_;
    std::chrono::steady_clock::time_point lastReq_ = std::chrono::steady_clock::now();
    std::string lastError_;
};

} // namespace archoera::scraper

#endif // ARCHOERA_SCRAPER_API_CLIENT_ACOUSTID_H
