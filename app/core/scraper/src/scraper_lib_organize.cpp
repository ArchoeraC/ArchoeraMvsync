// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

/// 仅目录整理（organize）实现：不联网、不写标签，按模板移动文件。

#include "scraper_lib_internal.h"
#include <algorithm>
#include <cctype>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <stdexcept>
#include <string>
#include <system_error>
#include <vector>

using json = nlohmann::json;
namespace scraper = archoera::scraper;

// ---------------------------------------------------------------------------
// 仅目录整理（organize：不联网、不写标签，按模板把文件移动到目标目录树）
// 语义：
//   - 模板只决定「目录层级」，文件始终保留原始 basename（不改名）；
//   - 模板末段若形如文件名（含扩展）则视为文件名模板丢弃，仅取目录段；
//   - 目标已存在冲突追加 " (2)" " (3)"…，极端情况加时间戳；
//   - 移动失败（跨设备等）回退复制+删除源；不清理源目录。
// ---------------------------------------------------------------------------

namespace fs = std::filesystem;

/// 整理默认模板。
static const char* kOrganizeDefaultPattern = "{artist}/{album}/{track}. {title}.{ext}";

namespace archoera::scraper {

/// 清理路径段：去控制字符/非法字符、压缩空白、去首尾空白与点、限长。
static std::string orgSanitize(std::string s) {
    s.erase(std::remove_if(s.begin(), s.end(), [](unsigned char c) { return c < 0x20; }),
            s.end());
    for (char& c : s) {
        if (c == '/' || c == '\\' || c == ':' || c == '*' || c == '?' ||
            c == '"' || c == '<' || c == '>' || c == '|') {
            c = '_';
        }
    }
    std::string out;
    bool lastSpace = false;
    for (char c : s) {
        if (std::isspace(static_cast<unsigned char>(c))) {
            if (!lastSpace && !out.empty()) out += ' ';
            lastSpace = true;
        } else {
            out += c;
            lastSpace = false;
        }
    }
    while (!out.empty() && out.front() == '.') out.erase(out.begin());
    while (!out.empty() && out.back() == '.') out.pop_back();
    if (out.size() > 200) out = out.substr(0, 200);
    if (out.empty()) out = "Unknown";
    return out;
}

/// 编号两位补零（<=0 → 空串，模板中该段被过滤）。
static std::string orgPad(int n) {
    if (n <= 0) return "";
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%02d", n);
    return buf;
}

/// 由模板 + 标签渲染目标「目录」段列表（末段若像文件名则剥离）。
static std::vector<std::string> orgBuildDirSegments(const std::string& pattern,
                                                     const TrackInfo& t,
                                                     const std::string& ext) {
    const std::string artist =
        orgSanitize(t.albumArtist.empty() ? (t.artist.empty() ? "Unknown Artist" : t.artist)
                                          : t.albumArtist);
    const std::string album = orgSanitize(t.album.empty() ? "Unknown Album" : t.album);
    const std::string genre = orgSanitize(t.genre.empty() ? "Unknown Genre" : t.genre);
    const std::string year = t.year > 0 ? std::to_string(t.year) : "";
    const std::string disc = orgPad(t.discNumber);
    const std::string track = orgPad(t.trackNumber);
    const std::string title = orgSanitize(t.title.empty() ? "Unknown Title" : t.title);

    std::string result = pattern;
    const char* kTokens[][2] = {
        {"{albumArtist}", artist.c_str()}, {"{artist}", artist.c_str()},
        {"{album}", album.c_str()},        {"{genre}", genre.c_str()},
        {"{year}", year.c_str()},          {"{disc}", disc.c_str()},
        {"{track}", track.c_str()},        {"{title}", title.c_str()},
        {"{ext}", ext.c_str()},
    };
    // 先替换长 token（albumArtist）再替换 artist，避免部分匹配。
    for (const auto& kv : kTokens) {
        size_t pos = 0;
        while ((pos = result.find(kv[0], pos)) != std::string::npos) {
            result.replace(pos, std::strlen(kv[0]), kv[1]);
            pos += std::strlen(kv[1]);
        }
    }

    std::vector<std::string> segments;
    std::string cur;
    for (char c : result) {
        if (c == '/' || c == '\\') {
            if (!cur.empty()) segments.push_back(cur);
            cur.clear();
        } else {
            cur += c;
        }
    }
    if (!cur.empty()) segments.push_back(cur);

    if (segments.empty()) return segments;
    // 末段形如文件（含扩展点且扩展部分为字母数字）→ 视为文件名模板段，丢弃。
    const std::string last = segments.back();
    const size_t dot = last.find_last_of('.');
    if (dot != std::string::npos && dot + 1 < last.size()) {
        bool alnum = true;
        for (size_t i = dot + 1; i < last.size(); ++i) {
            if (!std::isalnum(static_cast<unsigned char>(last[i]))) { alnum = false; break; }
        }
        if (alnum) segments.pop_back();
    }
    return segments;
}

/// 扩展名（小写、无点；识别不到返回空串）。
static std::string orgFileExt(const std::string& path) {
    const size_t dot = path.find_last_of('.');
    if (dot == std::string::npos || dot + 1 >= path.size()) return "";
    std::string ext = path.substr(dot + 1);
    std::transform(ext.begin(), ext.end(), ext.begin(), ::tolower);
    return ext;
}

/// 目标存在冲突则追加序号；返回最终 dest（含目录创建）。
static std::filesystem::path orgResolveDest(const std::filesystem::path& dest) {
    std::error_code ec;
    if (!fs::exists(dest, ec)) return dest;
    ec.clear();
    const std::string base = pathToUtf8(dest.stem());
    const std::string ext = pathToUtf8(dest.extension());
    for (int i = 2; i <= 999; ++i) {
        fs::path cand = dest.parent_path() /
                        utf8ToPath(base + " (" + std::to_string(i) + ")" + ext);
        if (!fs::exists(cand, ec)) return cand;
        ec.clear();
    }
    // 极端情况：附加时间戳
    return dest.parent_path() /
           utf8ToPath(
               base + "_" + std::to_string(
                                std::chrono::duration_cast<std::chrono::milliseconds>(
                                    std::chrono::system_clock::now().time_since_epoch())
                                    .count()) +
               ext);
}

/// 执行仅目录整理；事件（progress/done/empty/error）写入 handle 事件队列。
void runOrganize(ScraperHandle* h) {
    const auto& dirs = h->cfg.scrapeDirs;
    const std::string target = h->organizeTargetDir;
    std::string pattern = h->organizePattern.empty() ? kOrganizeDefaultPattern
                                                     : h->organizePattern;

    auto pushEvent = [h](json ev) { h->events.push(ev.dump()); };

    try {
        if (dirs.empty() || target.empty()) {
            pushEvent({{"type", "error"},
                       {"message", "organize directory and target directory must not be empty (config.dirs / organizeTargetDir)"}});
            return;
        }
        std::error_code ec;
        const fs::path targetRoot = fs::absolute(utf8ToPath(target), ec);
        if (ec || !fs::is_directory(targetRoot, ec)) {
            pushEvent({{"type", "error"},
                       {"message", "organize target directory not found or not accessible: " + target}});
            return;
        }
        fs::create_directories(targetRoot, ec);  // 幂等，确保可写

        // 扫描源目录读取标签（含文件名优先回退，忽略 readTags 失败的文件）
        FileScanner scanner(h->cfg);
        auto tracks = scanner.scanDirs(dirs);
        const int total = static_cast<int>(tracks.size());
        if (tracks.empty()) {
            pushEvent({{"type", "empty"}, {"message", "no audio files in directory"}});
            pushEvent({{"type", "done"},
                       {"total", 0}, {"scraped", 0}, {"success", 0}, {"failed", 0},
                       {"skipped", 0}, {"notFound", 0}, {"canceled", false}});
            return;
        }

        pushEvent({{"type", "progress"},
                   {"total", total}, {"scraped", 0}, {"success", 0}, {"failed", 0},
                   {"skipped", 0}, {"notFound", 0},
                   {"current", "preparing to organize " + std::to_string(total) + " files"}});

        int moved = 0, skipped = 0, failed = 0;
        bool canceled = false;
        json failures = json::array();

        for (int i = 0; i < total; ++i) {
            if (cancelFlag().load(std::memory_order_relaxed)) {
                canceled = true;
                break;
            }
            const TrackInfo& t = tracks[i];
            const std::string from = t.filePath;
            if (from.empty()) { failed++; continue; }

            const std::string ext = orgFileExt(from);
            auto segs = orgBuildDirSegments(pattern, t, ext);
            const fs::path fromPath = utf8ToPath(from);
            fs::path destDir = targetRoot;
            for (const auto& seg : segs) destDir /= utf8ToPath(seg);
            fs::path dest = destDir / fromPath.filename();
            std::error_code ec2;
            // 规范化比较：已在目标位置则跳过
            fs::path canonFrom = fs::absolute(fromPath, ec2);
            fs::path canonTo = fs::absolute(dest, ec2);
            if (ec2) { failed++; continue; }
            if (canonFrom == canonTo) { skipped++; }
            else {
                dest = orgResolveDest(dest);
                fs::create_directories(dest.parent_path(), ec2);
                if (ec2) {
                    failed++;
                    failures.push_back({{"file", from},
                                        {"reason", "create directory failed: " + ec2.message()}});
                } else {
                    std::error_code ec3;
                    fs::rename(canonFrom, dest, ec3);
                    if (ec3) {
                        // 跨设备（EXDEV）等 → 复制 + 删除源
                        std::error_code ecCopy, ecDel;
                        fs::copy_file(canonFrom, dest,
                                      fs::copy_options::overwrite_existing, ecCopy);
                        if (!ecCopy) {
                            fs::remove(canonFrom, ecDel);
                            if (ecDel) {
                                failed++;
                                failures.push_back(
                                    {{"file", from},
                                     {"reason", "remove source after copy failed: " + ecDel.message()}});
                            } else {
                                moved++;
                            }
                        } else {
                            failed++;
                            failures.push_back({{"file", from},
                                                {"reason", "move failed: " + ecCopy.message()}});
                        }
                    } else {
                        moved++;
                    }
                }
            }

            pushEvent({{"type", "progress"},
                       {"total", total}, {"scraped", i + 1}, {"success", moved},
                       {"failed", failed}, {"skipped", skipped}, {"notFound", 0},
                       {"current", pathToUtf8(fromPath.filename())}});
        }

        // 终态 done 事件的 failures 只保留前 100 条，防止整批全失败时事件 JSON
        // 过大（宿主事件缓冲固定容量，超长终态 JSON 被截断 → 解析失败 = 会话悬挂）。
        if (failures.size() > 100) {
            json capped = json::array();
            for (int k = 0; k < 100; ++k) capped.push_back(failures[k]);
            failures = std::move(capped);
        }

        pushEvent({{"type", "done"},
                   {"total", total}, {"scraped", moved + skipped + failed},
                   {"success", moved},
                   {"failed", failed}, {"skipped", skipped}, {"notFound", 0},
                   {"canceled", canceled}, {"failures", failures}});
    } catch (const std::exception& e) {
        pushEvent({{"type", "error"}, {"message", std::string("organize only failed: ") + e.what()}});
    } catch (...) {
        pushEvent({{"type", "error"}, {"message", "organize only failed: unknown fatal error"}});
    }
}

} // namespace archoera::scraper
