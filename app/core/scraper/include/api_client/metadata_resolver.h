// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_METADATA_RESOLVER_H
#define ARCHOERA_SCRAPER_API_CLIENT_METADATA_RESOLVER_H

#include "common.h"
#include "musicbrainz.h"
#include "cover_art.h"
#include "lrclib.h"
#include "deezer.h"
#include "itunes.h"
#include "chinese_base.h"
#include "netease.h"
#include "qqmusic.h"
#include "kugou.h"
#include "kuwo.h"
#include "migu.h"
#include "thread_pool.h"
#include "acoustid.h"

namespace archoera::scraper {

/// 多源元数据解析器
/// 整合 MusicBrainz + Deezer + iTunes + Cover Art Archive + LRCLIB
/// 以及中文音乐源（NT/QQ/KG/酷我/咪咕），多源并发查询
/// 支持 AcoustID 音频指纹回退（无标签文件识别）

class MetadataResolver {
public:
    explicit MetadataResolver(const ScraperConfig& cfg)
        : cfg_(cfg),
          pool_(static_cast<size_t>(std::max(1, cfg.concurrentWorkers))),
          mb_(cfg), dz_(cfg), it_(cfg), cover_(cfg), lyrics_(cfg),
          ne_(cfg), qq_(cfg), kg_(cfg), kw_(cfg), mg_(cfg),
          acoustid_(cfg) {

    }

    /// 解析单个曲目的完整元数据
    ///
    /// 多源并发策略：
    ///   1. 启动所有启用的数据源（MusicBrainz/Deezer/iTunes/NT/QQ/KG/酷我/咪咕）
    ///      并发查询，使用 std::async + std::future
    ///   2. 等待所有 future 完成（带超时保护），收集每个源的结果
    ///   3. 按优先级合并：MusicBrainz（最权威）→ 西方源 → 中文源
    ///   4. 封面获取：Cover Art Archive → 各源提供的封面 URL
    ///   5. 歌词获取：LRCLIB → 中文源歌词
    ScrapeResult resolve(const TrackInfo& track);

private:
    /// 核心身份字段：仅填补空值，不覆盖已有数据
    /// title / artist / album / albumArtist 决定整理路径，必须保守合并
    /// mbid / isrc 是唯一标识符，来自最权威源
    static void mergeIdentity(ScrapeResult& result, const ScrapeResult& src) {
        if (!result.title && src.title) result.title = src.title;
        if (!result.artist && src.artist) result.artist = src.artist;
        if (!result.album && src.album) result.album = src.album;
        if (!result.albumArtist && src.albumArtist) result.albumArtist = src.albumArtist;
        if (!result.mbid && src.mbid) result.mbid = src.mbid;
        if (!result.albumMbid && src.albumMbid) result.albumMbid = src.albumMbid;
        if (!result.artistMbid && src.artistMbid) result.artistMbid = src.artistMbid;
        if (!result.isrc && src.isrc) result.isrc = src.isrc;
        collectSources(result, src);
    }

    /// 辅助元数据字段：多源汇集，优质覆盖劣质
    /// 所有通过 artist+title 严格匹配的源均可贡献，不局限于先到先得
    static void mergeBetter(ScrapeResult& result, const ScrapeResult& src) {
        // 流派：拼接所有匹配源的不同流派（逗号分隔，自动去重）
        if (src.genre && !src.genre->empty()) {
            if (!result.genre || result.genre->empty()) {
                result.genre = src.genre;
            } else if (*result.genre != *src.genre &&
                       result.genre->find(*src.genre) == std::string::npos) {
                *result.genre += ", " + *src.genre;
            }
        }
        // 作曲家：优先取非空的
        if ((!result.composer || result.composer->empty()) &&
            src.composer && !src.composer->empty())
            result.composer = src.composer;
        // 唱片公司：同上
        if ((!result.label || result.label->empty()) &&
            src.label && !src.label->empty())
            result.label = src.label;
        // 年份：优先取非零值
        if ((!result.year || *result.year == 0) && src.year && *src.year > 0)
            result.year = src.year;
        // 曲目/碟片编号：取非空值
        if (!result.trackNumber && src.trackNumber) result.trackNumber = src.trackNumber;
        if (!result.trackTotal && src.trackTotal) result.trackTotal = src.trackTotal;
        if (!result.discNumber && src.discNumber) result.discNumber = src.discNumber;
        if (!result.discTotal && src.discTotal) result.discTotal = src.discTotal;
        collectSources(result, src);
    }

    /// 收敛 scrapedSources 去重
    static void collectSources(ScrapeResult& result, const ScrapeResult& src) {
        for (const auto& s : src.scrapedSources) {
            bool exists = false;
            for (const auto& existing : result.scrapedSources) {
                if (existing == s) { exists = true; break; }
            }
            if (!exists) result.scrapedSources.push_back(s);
        }
    }

    /// 统一评分：按文件名 artist+title 对任何 ScrapeResult 打分（0-100）
    /// artist 与 title 各自独立匹配，任一低于 0.5 视为不相关（返回 0）
    static int scoreResult(const ScrapeResult& r, const TrackInfo& track) {
        std::string rArtist = r.artist.value_or("");
        std::string rTitle = r.title.value_or("");
        if (rArtist.empty() || rTitle.empty()) return 0;
        double aSim = ::archoera::scraper::similarity(rArtist, track.artist);
        double tSim = ::archoera::scraper::similarity(rTitle, track.title);
        if (aSim < 0.5 || tSim < 0.5) return 0;  // 任一不匹配
        // artist 权重 40%，title 权重 60%（标题更能区分曲目）
        return static_cast<int>(aSim * 40 + tSim * 60);
    }

    /// 评分中文源候选
    ///
    /// 文件名优先匹配：artist 与 title 必须分别匹配（score >= 1），
    /// 任一不匹配则舍弃整个候选（返回 -1）。
    /// 通过双门槛后才计算加权总分用于同台竞技排序。
    ///
    /// @returns -1 表示舍弃，0-14 表示有效评分
    static int scoreChineseSong(const ChineseSong& song, const TrackInfo& track) {
        int titleScore = ChineseMusicClientBase::matchScore(song.name, track.title);
        // 当文件 artist 标签为空时，跳过 artist 匹配（常见于标签不完整的文件）
        int artistScore = track.artist.empty() ? 1 :
                          ChineseMusicClientBase::matchArtist(song.artist, track.artist);
        // 任一不匹配 → 舍弃（artist 空时仅要求 title 匹配）
        if (titleScore == 0 || artistScore == 0) return -1;
        int albumScore = track.album.empty() ? 0 :
                         ChineseMusicClientBase::matchScore(song.album, track.album);
        // 标题权重最高，艺术家次之，专辑最低
        return titleScore * 4 + artistScore * 2 + albumScore;
    }

    /// 根据源名称获取封面（带防盗链 Referer）
    bool fetchChineseCover(const std::string& source, const std::string& coverUrl,
                           ScrapeResult& result) {
        // 各中文源的 Referer 防盗链要求
        static const std::unordered_map<std::string, std::string> refererMap = {
            {"netease", "https://music.163.com"},
            {"qmusic", "https://y.qq.com"},
            {"kugou", "https://www.kugou.com"},
            {"kuwo", "http://www.kuwo.cn"},
            {"migu", "https://m.music.migu.cn"},
        };
        std::string referer;
        auto it = refererMap.find(source);
        if (it != refererMap.end()) referer = it->second;

        if (source == "netease") return ne_.fetchCover(coverUrl, result, referer);
        if (source == "qmusic") return qq_.fetchCover(coverUrl, result, referer);
        if (source == "kugou") return kg_.fetchCover(coverUrl, result, referer);
        if (source == "kuwo") return kw_.fetchCover(coverUrl, result, referer);
        if (source == "migu") return mg_.fetchCover(coverUrl, result, referer);
        return false;
    }

    /// 根据源名称获取歌词
    std::string fetchChineseLyrics(const std::string& source, const std::string& songId) {
        if (source == "netease") return ne_.fetchLyrics(songId);
        if (source == "qmusic") return qq_.fetchLyrics(songId);
        if (source == "kugou") return kg_.fetchLyrics(songId);
        if (source == "kuwo") return kw_.fetchLyrics(songId);
        if (source == "migu") return mg_.fetchLyrics(songId);
        return "";
    }

    /// 在指定源中重新搜索并返回最佳匹配的 songId（用于歌词获取）
    std::string findChineseSongId(const std::string& source, const TrackInfo& track) {
        std::vector<ChineseSong> songs;
        if (source == "netease") songs = ne_.searchTrack(track.artist, track.title);
        else if (source == "qmusic") songs = qq_.searchTrack(track.artist, track.title);
        else if (source == "kugou") songs = kg_.searchTrack(track.artist, track.title);
        else if (source == "kuwo") songs = kw_.searchTrack(track.artist, track.title);
        else if (source == "migu") songs = mg_.searchTrack(track.artist, track.title);

        const ChineseSong* best = nullptr;
        int bestScore = -1;
        for (const auto& s : songs) {
            int score = scoreChineseSong(s, track);
            if (score > bestScore) {
                bestScore = score;
                best = &s;
            }
        }
        return best ? best->id : "";
    }

    const ScraperConfig& cfg_;
    ThreadPool pool_;        ///< 限制多源查询并发数
    MusicBrainzClient mb_;
    DeezerClient dz_;
    ItunesClient it_;
    CoverArtArchiveClient cover_;
    LrclibClient lyrics_;
    NeteaseClient ne_;       ///< 网易云
    QQMusicClient qq_;       ///< QQ 音乐
    KugouClient kg_;         ///< 酷狗
    KuwoClient kw_;          ///< 酷我
    MiguClient mg_;          ///< 咪咕
    AcoustIDClient acoustid_; ///< 音频指纹识别
    std::string lastError_;
};

} // namespace archoera::scraper

#include "metadata_resolver_impl.h"

#endif // ARCHOERA_SCRAPER_API_CLIENT_METADATA_RESOLVER_H
