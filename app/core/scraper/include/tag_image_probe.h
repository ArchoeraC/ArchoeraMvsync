// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#pragma once

/// Archoera 刮削器 —— 封面图片尺寸探测（header-only）。
///
/// 从图片字节流头部读出宽 / 高 / 色深 / 调色板色数，供 TagLib 的
/// FLAC Picture 元数据填充使用（tag_editor.h 与 tag_writer.h 共用）。
///
/// 支持 PNG / GIF / WebP（VP8X、VP8、VP8L）/ JPEG（SOF0-3、SOF5-7、
/// SOF9-11、SOF13-15）。所有分支先做长度与签名边界检查，不信任输入；
/// 无法识别时返回 std::nullopt，由调用方决定「不写尺寸」。
///
/// 这是本项目自有实现，纯字节解析，无第三方解码依赖。

#include <algorithm>
#include <cctype>
#include <cstddef>
#include <cstdint>
#include <iterator>
#include <optional>
#include <string>
#include <vector>

namespace archoera::scraper::tag_image {

/// 图片尺寸元数据（0 表示未知 / 不适用）。
struct ImageInfo {
    int width = 0;
    int height = 0;
    int depth = 0;
    int colors = 0;
};

/// 大端 16 位读取。
inline uint16_t readBe16(const uint8_t* p) {
    return static_cast<uint16_t>((static_cast<uint16_t>(p[0]) << 8) | p[1]);
}

/// 大端 32 位读取。
inline uint32_t readBe32(const uint8_t* p) {
    return (static_cast<uint32_t>(p[0]) << 24) |
           (static_cast<uint32_t>(p[1]) << 16) |
           (static_cast<uint32_t>(p[2]) << 8) |
           static_cast<uint32_t>(p[3]);
}

/// 小端 16 位读取（结果提升为 32 位，与既有调用点一致）。
inline uint32_t readLe16(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8);
}

/// 小端 24 位读取。
inline uint32_t readLe24(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) |
           (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16);
}

/// 小端 32 位读取。
inline uint32_t readLe32(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) |
           (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) |
           (static_cast<uint32_t>(p[3]) << 24);
}

/// MIME 归一化：image/jpg → image/jpeg，其余转小写。
inline std::string normalizedMime(const std::string& mime) {
    std::string n = mime;
    std::transform(n.begin(), n.end(), n.begin(),
                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    if (n == "image/jpg") return "image/jpeg";
    return n;
}

/// 解析图片尺寸元数据；格式不支持 / 数据截断 / 签名不符时返回 std::nullopt。
inline std::optional<ImageInfo> parseImageInfo(const std::vector<uint8_t>& data,
                                               const std::string& mime) {
    const auto normalized = normalizedMime(mime);
    if (normalized == "image/png") {
        if (data.size() < 29) return std::nullopt;
        static constexpr uint8_t kPngSig[8] = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'};
        if (!std::equal(std::begin(kPngSig), std::end(kPngSig), data.begin())) return std::nullopt;
        if (!(data[12] == 'I' && data[13] == 'H' && data[14] == 'D' && data[15] == 'R')) return std::nullopt;
        ImageInfo info;
        info.width = static_cast<int>(readBe32(data.data() + 16));
        info.height = static_cast<int>(readBe32(data.data() + 20));
        info.depth = static_cast<int>(data[24]);
        if (data[25] == 2) info.depth *= 3;
        else if (data[25] == 4) info.depth *= 2;
        else if (data[25] == 6) info.depth *= 4;
        return info;
    }

    if (normalized == "image/gif") {
        if (data.size() < 11) return std::nullopt;
        if (!(data[0] == 'G' && data[1] == 'I' && data[2] == 'F' && data[3] == '8' &&
              (data[4] == '7' || data[4] == '9') && data[5] == 'a')) {
            return std::nullopt;
        }
        ImageInfo info;
        info.width = static_cast<int>(readLe16(data.data() + 6));
        info.height = static_cast<int>(readLe16(data.data() + 8));
        const uint8_t packed = data[10];
        info.depth = (packed & 0x07) + 1;
        info.colors = (packed & 0x80) ? (1 << info.depth) : 0;
        return info;
    }

    if (normalized == "image/webp") {
        if (data.size() < 30) return std::nullopt;
        if (!(data[0] == 'R' && data[1] == 'I' && data[2] == 'F' && data[3] == 'F' &&
              data[8] == 'W' && data[9] == 'E' && data[10] == 'B' && data[11] == 'P')) {
            return std::nullopt;
        }
        ImageInfo info;
        if (data[12] == 'V' && data[13] == 'P' && data[14] == '8' && data[15] == 'X' && data.size() >= 30) {
            info.width = static_cast<int>(1 + readLe24(data.data() + 24));
            info.height = static_cast<int>(1 + readLe24(data.data() + 27));
            return info;
        }
        if (data[12] == 'V' && data[13] == 'P' && data[14] == '8' && data[15] == ' ' && data.size() >= 30) {
            info.width = static_cast<int>(readLe16(data.data() + 26) & 0x3FFF);
            info.height = static_cast<int>(readLe16(data.data() + 28) & 0x3FFF);
            return info;
        }
        if (data[12] == 'V' && data[13] == 'P' && data[14] == '8' && data[15] == 'L' && data.size() >= 25) {
            const uint32_t bits = readLe32(data.data() + 21);
            info.width = static_cast<int>((bits & 0x3FFF) + 1);
            info.height = static_cast<int>(((bits >> 14) & 0x3FFF) + 1);
            return info;
        }
        return std::nullopt;
    }

    if (normalized == "image/jpeg") {
        if (data.size() < 4 || data[0] != 0xFF || data[1] != 0xD8) return std::nullopt;
        size_t i = 2;
        while (i + 8 < data.size()) {
            if (data[i] != 0xFF) {
                ++i;
                continue;
            }
            while (i < data.size() && data[i] == 0xFF) ++i;
            if (i >= data.size()) break;
            const uint8_t marker = data[i++];
            if (marker == 0xD8 || marker == 0xD9) continue;
            if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) continue;
            if (i + 2 > data.size()) break;
            const auto segmentLength = readBe16(data.data() + i);
            if (segmentLength < 2 || i + segmentLength > data.size()) break;
            if ((marker >= 0xC0 && marker <= 0xC3) ||
                (marker >= 0xC5 && marker <= 0xC7) ||
                (marker >= 0xC9 && marker <= 0xCB) ||
                (marker >= 0xCD && marker <= 0xCF)) {
                ImageInfo info;
                info.depth = static_cast<int>(data[i + 2]);
                info.height = static_cast<int>(readBe16(data.data() + i + 3));
                info.width = static_cast<int>(readBe16(data.data() + i + 5));
                const int channels = static_cast<int>(data[i + 7]);
                if (channels > 0) info.depth *= channels;
                return info;
            }
            i += segmentLength;
        }
    }

    return std::nullopt;
}

} // namespace archoera::scraper::tag_image
