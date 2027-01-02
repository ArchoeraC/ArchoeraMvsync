// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

#ifndef ARCHOERA_SCRAPER_API_CLIENT_METADATA_RESOLVER_IMPL_H
#define ARCHOERA_SCRAPER_API_CLIENT_METADATA_RESOLVER_IMPL_H

#include "metadata_resolver.h"

namespace archoera::scraper {

inline ScrapeResult MetadataResolver::resolve(const TrackInfo& track) {
        ScrapeResult result;
        result.trackId = track.id;

        // ====================================================================
        // 阶段 1：并发查询所有启用的数据源
        // ====================================================================
        // 西方源 future（返回 ScrapeResult + 封面 URL）
        std::future<std::pair<ScrapeResult, std::string>> mbFuture, dzFuture, itFuture;
        // 中文源 future（返回候选列表）
        std::future<std::vector<ChineseSong>> neFuture, qqFuture, kgFuture, kwFuture, mgFuture;

        if (cfg_.useMusicBrainz) {
            mbFuture = pool_.enqueue([this, &track]() {
                std::string coverUrl;
                ScrapeResult r = mb_.queryRecording(track);
                return std::make_pair(r, coverUrl);
            });
        }
        if (cfg_.useDeezer) {
            dzFuture = pool_.enqueue([this, &track]() {
                std::string coverUrl;
                ScrapeResult r;
                dz_.searchTrack(track.artist, track.title, r, coverUrl);
                return std::make_pair(r, coverUrl);
            });
        }
        if (cfg_.useItunes) {
            itFuture = pool_.enqueue([this, &track]() {
                std::string coverUrl;
                ScrapeResult r;
                it_.searchTrack(track.artist, track.title, r, coverUrl);
                return std::make_pair(r, coverUrl);
            });
        }
        if (cfg_.useNetease) {
            neFuture = pool_.enqueue([this, &track]() {
                return ne_.searchTrack(track.artist, track.title);
            });
        }
        if (cfg_.useQQMusic) {
            qqFuture = pool_.enqueue([this, &track]() {
                return qq_.searchTrack(track.artist, track.title);
            });
        }
        if (cfg_.useKugou) {
            kgFuture = pool_.enqueue([this, &track]() {
                return kg_.searchTrack(track.artist, track.title);
            });
        }
        if (cfg_.useKuwo) {
            kwFuture = pool_.enqueue([this, &track]() {
                return kw_.searchTrack(track.artist, track.title);
            });
        }
        if (cfg_.useMigu) {
            mgFuture = pool_.enqueue([this, &track]() {
                return mg_.searchTrack(track.artist, track.title);
            });
        }

        // ====================================================================
        // 阶段 2：收集所有通过严格匹配的源，统一评分排序后合并
        // ====================================================================
        // scoredSource = { 结果, 来源名称, 匹配评分 (0-100) }
        struct ScoredSource {
            ScrapeResult sr;
            std::string source;
            int score;
        };
        std::vector<ScoredSource> scoredSources;

        // 封面/歌词辅助 URL
          std::string dzCoverUrl, itCoverUrl;
          std::string bestChineseSource;
          // 所有中文源封面候选（按评分降序，下载时逐个回退）
          struct ChineseCoverCandidate {
              std::string source;
              std::string url;
              int score;
          };
          std::vector<ChineseCoverCandidate> chineseCoverCandidates;

        // 2.1 MusicBrainz（永久最高评分 100，直接作为基础）
        //     MusicBrainz 内部已校验 isSimilar 双向匹配，不匹配会清空元数据
        if (mbFuture.valid()) {
            try {
                auto pair = mbFuture.get();
                result = pair.first;  // MB 是唯一可直接赋值的源
                scoredSources.push_back({result, "musicbrainz", 100});
            } catch (const std::exception& e) {
                lastError_ = std::string("MusicBrainz failed: ") + e.what();
            }
        }

        // 2.1b AcoustID 音频指纹回退（MusicBrainz 未返回 MBID 时）
        // 参考 MusicBrainz Picard 的 Lookup 模式：
        // 当文本搜索无结果时，用音频指纹识别，再从 MBID 获取元数据
        if (cfg_.useAcoustID && !result.mbid && !track.filePath.empty()) {
            int durationSec = 0;
            std::string fp = AcoustIDClient::generateFingerprint(track.filePath, durationSec);
            if (!fp.empty()) {
                auto acoustResults = acoustid_.lookup(fp, durationSec);
                for (auto& ar : acoustResults) {
                    if (ar.score * 100.0 < cfg_.acoustidMinScore) continue;
                    // 用指纹返回的 MBID 回退 MusicBrainz 查询
                    result.mbid = ar.recordingId;
                    mb_.rateLimit();
                    std::string detailUrl = "https://musicbrainz.org/ws/2/recording/" +
                        *result.mbid + "?inc=genres+labels+artist-credits+releases+isrcs+artist-rels+recording-rels&fmt=json";
                    std::string detailBody;
                    long detailCode = 0;
                    if (mb_.httpGet(detailUrl, detailBody, &detailCode) && detailCode == 200) {
                        try {
                            auto j = json::parse(detailBody);
                            if (j.contains("title")) result.title = j["title"].get<std::string>();
                            if (j.contains("genres") && !j["genres"].empty())
                                result.genre = j["genres"][0]["name"].get<std::string>();
                            if (j.contains("releases") && !j["releases"].empty()) {
                                auto& rel = j["releases"][0];
                                if (rel.contains("date") && rel["date"].is_string()) {
                                    std::string ds = rel["date"].get<std::string>();
                                    if (ds.length() >= 4) {
                                        try { result.year = std::stoi(ds.substr(0, 4)); } catch (...) {}
                                    }
                                }
                                if (rel.contains("label-info") && !rel["label-info"].empty()) {
                                    if (rel["label-info"][0].contains("label") &&
                                        rel["label-info"][0]["label"].contains("name"))
                                        result.label = rel["label-info"][0]["label"]["name"].get<std::string>();
                                }
                                if (rel.contains("media") && rel["media"].is_array() && !rel["media"].empty()) {
                                    auto& m = rel["media"][0];
                                    if (m.contains("track-count")) result.trackTotal = m["track-count"].get<int>();
                                    if (m.contains("position")) result.discNumber = m["position"].get<int>();
                                    if (rel.contains("media") && rel["media"].is_array())
                                        result.discTotal = static_cast<int>(rel["media"].size());
                                }
                            }
                            if (j.contains("artist-credit") && !j["artist-credit"].empty()) {
                                if (j["artist-credit"][0].contains("name"))
                                    result.artist = j["artist-credit"][0]["name"].get<std::string>();
                                if (j["artist-credit"][0].contains("artist") &&
                                    j["artist-credit"][0]["artist"].contains("id"))
                                    result.artistMbid = j["artist-credit"][0]["artist"]["id"].get<std::string>();
                            }
                            result.scrapedSources.push_back("acoustid");
                            SCRAPER_LOGI(NULL,
                                "[scraper]   🔍 audio fingerprint match ok (score=%d%%): %s - %s",
                                static_cast<int>(ar.score * 100),
                                result.artist.value_or("?").c_str(),
                                result.title.value_or("?").c_str());
                            break;  // 找到第一个高分匹配即停止
                        } catch (const json::exception&) {}
                    }
                }
            }
        }

        // 2.2 Deezer
        if (dzFuture.valid()) {
            try {
                auto pair = dzFuture.get();
                if (pair.first.title || pair.first.artist) {
                    int s = scoreResult(pair.first, track);
                    scoredSources.push_back({pair.first, "deezer", s});
                }
                dzCoverUrl = pair.second;
            } catch (const std::exception& e) {
                lastError_ = std::string("Deezer failed: ") + e.what();
            }
        }

        // 2.3 iTunes
        if (itFuture.valid()) {
            try {
                auto pair = itFuture.get();
                if (pair.first.title || pair.first.artist) {
                    int s = scoreResult(pair.first, track);
                    scoredSources.push_back({pair.first, "itunes", s});
                }
                itCoverUrl = pair.second;
            } catch (const std::exception& e) {
                lastError_ = std::string("iTunes failed: ") + e.what();
            }
        }

        // 2.4-2.8 中文源：收集所有通过评分的候选，统一排序后合并
        // 源优先级仅用于同分 tie-break：NT > QM > KG > 酷我 > 咪咕
        struct ChineseResult {
            std::vector<ChineseSong> songs;
            std::string name;
            int priority;
        };
        std::vector<ChineseResult> chineseResults;

        if (neFuture.valid()) {
            try { chineseResults.push_back({neFuture.get(), "netease", 5}); }
            catch (const std::exception&) {}
        }
        if (qqFuture.valid()) {
            try { chineseResults.push_back({qqFuture.get(), "qmusic", 4}); }
            catch (const std::exception&) {}
        }
        if (kgFuture.valid()) {
            try { chineseResults.push_back({kgFuture.get(), "kugou", 3}); }
            catch (const std::exception&) {}
        }
        if (kwFuture.valid()) {
            try { chineseResults.push_back({kwFuture.get(), "kuwo", 2}); }
            catch (const std::exception&) {}
        }
        if (mgFuture.valid()) {
            try { chineseResults.push_back({mgFuture.get(), "migu", 1}); }
            catch (const std::exception&) {}
        }

        static constexpr int CHINESE_MIN_SCORE = 2;
        int bestChineseScore = -1;  // 记录最高评分，用于选择最佳封面源
        for (const auto& cr : chineseResults) {
            int srcPassed = 0;
            for (const auto& song : cr.songs) {
                int rawScore = scoreChineseSong(song, track);
                if (rawScore < CHINESE_MIN_SCORE) continue;
                ++srcPassed;
                // 归一化到 0-100：原始分 0-14，乘 7 = 0-98，加源优先级（0-5）
                int score = rawScore * 7 + cr.priority;
                ScrapeResult sr;
                ChineseMusicClientBase::toScrapeResult(song, sr, cr.name);
                scoredSources.push_back({sr, cr.name, score});
                // 收集所有有封面的中文源候选（按评分降序回退）
                if (!song.albumImg.empty()) {
                    chineseCoverCandidates.push_back({cr.name, song.albumImg, score});
                }
                // 记住评分最高的中文源（用于歌词回退等）
                if (score > bestChineseScore) {
                    bestChineseScore = score;
                    bestChineseSource = cr.name;
                }
            }
            SCRAPER_LOGD(NULL, "[scraper]   %s: %zu results, %d passed scoring",
                         cr.name.c_str(), cr.songs.size(), srcPassed);
        }

        // 按评分降序排序中文封面候选
        std::sort(chineseCoverCandidates.begin(), chineseCoverCandidates.end(),
            [](const ChineseCoverCandidate& a, const ChineseCoverCandidate& b) {
                return a.score > b.score;
            });

        if (!chineseCoverCandidates.empty()) {
            SCRAPER_LOGI(NULL, "[scraper]   chinese source cover candidates: %zu (best: %s score=%d)",
                         chineseCoverCandidates.size(),
                         chineseCoverCandidates[0].source.c_str(),
                         chineseCoverCandidates[0].score);
        } else {
            SCRAPER_LOGW(NULL, "[scraper]   chinese sources returned no valid cover url (%zu sources)",
                         chineseResults.size());
        }

        // ====================================================================
        // 阶段 2.9：按评分降序排序，统一合并
        // ====================================================================
        std::sort(scoredSources.begin(), scoredSources.end(),
            [](const ScoredSource& a, const ScoredSource& b) { return a.score > b.score; });

        // 合并核心身份字段（title/artist/album/albumArtist/mbid）
        // 按评分遍历，取首个有实际身份数据的源
        // 避免 MusicBrainz 对中文歌返回空结果时阻塞中文源的身份字段
        for (const auto& ss : scoredSources) {
            if (ss.sr.title || ss.sr.artist || ss.sr.mbid) {
                mergeIdentity(result, ss.sr);
                break;
            }
        }

        // 所有通过严格匹配的源合并辅助字段（按评分顺序：高分优先）
        for (const auto& ss : scoredSources) {
            mergeBetter(result, ss.sr);
        }

        // ====================================================================
        // 阶段 3：封面获取（按优先级：Cover Art Archive → Deezer → iTunes → 中文源）
        // ====================================================================
        if (cfg_.embedCover && result.coverData.empty()) {
            SCRAPER_LOGD(NULL,
                "[scraper]   cover source state: albumMbid=%s, dzCoverUrl=%s, itCoverUrl=%s, chineseCandidates=%zu",
                (result.albumMbid ? *result.albumMbid : std::string("(none)")).c_str(),
                (dzCoverUrl.empty() ? std::string("(empty)") : dzCoverUrl).c_str(),
                (itCoverUrl.empty() ? std::string("(empty)") : itCoverUrl).c_str(),
                chineseCoverCandidates.size());
            bool gotCover = false;
            if (result.albumMbid) {
                gotCover = cover_.fetchCover(*result.albumMbid, result);
                if (!gotCover) {
                    SCRAPER_LOGW(NULL, "[scraper]   ⚠ Cover Art Archive fetch failed (albumMbid=%s)",
                                 result.albumMbid->c_str());
                }
            }
            if (!gotCover && !dzCoverUrl.empty()) {
                SCRAPER_LOGD(NULL, "[scraper]   try Deezer cover: %s", dzCoverUrl.c_str());
                gotCover = dz_.fetchCover(dzCoverUrl, result);
                if (!gotCover) {
                    SCRAPER_LOGW(NULL, "[scraper]   ⚠ Deezer cover download failed");
                }
            }
            if (!gotCover && !itCoverUrl.empty()) {
                SCRAPER_LOGD(NULL, "[scraper]   try iTunes cover: %s", itCoverUrl.c_str());
                gotCover = it_.fetchCover(itCoverUrl, result);
                if (!gotCover) {
                    SCRAPER_LOGW(NULL, "[scraper]   ⚠ iTunes cover download failed");
                }
            }
            // 中文源：按评分降序逐个尝试，任一成功即停止
            for (const auto& cc : chineseCoverCandidates) {
                if (gotCover) break;
                SCRAPER_LOGD(NULL, "[scraper]   try %s cover (score=%d): %s%s",
                             cc.source.c_str(), cc.score,
                             cc.url.substr(0, 80).c_str(),
                             cc.url.size() > 80 ? "..." : "");
                gotCover = fetchChineseCover(cc.source, cc.url, result);
                if (!gotCover) {
                    SCRAPER_LOGW(NULL, "[scraper]   ⚠ %s cover download failed", cc.source.c_str());
                }
            }
            if (!gotCover) {
                SCRAPER_LOGW(NULL, "[scraper]   ⚠ no cover fetched (all sources failed or url empty)");
            }
        }

        // ====================================================================
        // 阶段 4：歌词获取（LRCLIB 优先，中文源补充）
        // ====================================================================
        if (cfg_.embedLyrics) {
            std::string artist = result.artist.value_or(track.artist);
            std::string title = result.title.value_or(track.title);
            std::string album = result.album.value_or(track.album);
            int durationSec = track.durationMs / 1000;
            bool gotLyrics = false;
            if (!artist.empty() && !title.empty()) {
                gotLyrics = lyrics_.fetchLyrics(artist, title, album, durationSec, result);
            }
            // LRCLIB 没拿到，尝试中文源歌词
            if (!gotLyrics && !bestChineseSource.empty() &&
                (!result.lyrics.has_value() || result.lyrics->empty())) {
                std::string songId = findChineseSongId(bestChineseSource, track);
                if (!songId.empty()) {
                    std::string lrc = fetchChineseLyrics(bestChineseSource, songId);
                    if (!lrc.empty()) {
                        result.lyrics = lrc;
                    }
                }
            }
        }

        return result;
    }

} // namespace archoera::scraper

#endif // ARCHOERA_SCRAPER_API_CLIENT_METADATA_RESOLVER_IMPL_H
