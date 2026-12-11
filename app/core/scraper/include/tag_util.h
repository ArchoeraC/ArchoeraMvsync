// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#pragma once

/// Archoera 刮削器 —— TagLib 通用小工具（header-only）。
///
/// tag_editor.h 与 tag_writer.h 共用的 TagLib 粘合代码：
/// - std::vector<uint8_t> ⇄ TagLib::ByteVector 转换；
/// - 把 tag_image::parseImageInfo 的结果写入 FLAC::Picture。
///
/// 只做无损转换与字段赋值，不改变调用方的写入条件。

#include <cstdint>
#include <string>
#include <vector>

#include <taglib/flacpicture.h>
#include <taglib/tbytevector.h>

#include "tag_image_probe.h"

namespace archoera::scraper::tag_util {

/// TagLib::ByteVector → std::vector<uint8_t>。
inline std::vector<uint8_t> toVector(const TagLib::ByteVector& bv) {
    const auto* p = reinterpret_cast<const uint8_t*>(bv.data());
    return std::vector<uint8_t>(p, p + bv.size());
}

/// std::vector<uint8_t> → TagLib::ByteVector。
inline TagLib::ByteVector toByteVector(const std::vector<uint8_t>& v) {
    return TagLib::ByteVector(reinterpret_cast<const char*>(v.data()), v.size());
}

/// 用图片字节流探测宽 / 高 / 色深 / 调色板色数并写入 FLAC Picture。
/// 探测失败时保持 Picture 原值（不写尺寸）。
inline void applyPictureMetadata(TagLib::FLAC::Picture* picture,
                                 const std::vector<uint8_t>& data,
                                 const std::string& mime) {
    if (!picture) return;
    const auto info = tag_image::parseImageInfo(data, mime);
    if (!info) return;
    picture->setWidth(info->width);
    picture->setHeight(info->height);
    picture->setColorDepth(info->depth);
    picture->setNumColors(info->colors);
}

} // namespace archoera::scraper::tag_util
