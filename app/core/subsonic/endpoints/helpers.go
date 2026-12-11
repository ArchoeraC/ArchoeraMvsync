// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

package endpoints

// Subsonic 端点共用的组装/参数 helper：把「取数据 → 拼 XML/JSON 载荷」的样板
// 收敛到一处，各端点只声明自己的数据结构（字段名与顺序依赖 map 键，保持不变）。

import (
	"net/http"
	"net/url"
	"sort"

	"github.com/betastudio2/archoera-subsonic/middleware"
	"github.com/betastudio2/archoera-subsonic/model"
	"github.com/betastudio2/archoera-subsonic/util"
	"github.com/betastudio2/archoera-subsonic/xmlutil"
)

// sendSubError 以 Subsonic 错误响应结束请求（无业务载荷）。
func sendSubError(w http.ResponseWriter, r *http.Request, code int, message string) {
	xmlutil.Send(w, r, map[string]any{}, &xmlutil.SubError{Code: code, Message: message})
}

// respondList 输出 {"<collection>": {"<item>": items}} 形态的列表响应，
// 如 respondList(w, r, "randomSongs", "song", songs)。
func respondList(w http.ResponseWriter, r *http.Request, collection, item string, items []any) {
	xmlutil.Send(w, r, map[string]any{
		collection: map[string]any{item: items},
	}, nil)
}

// trackChildren 把曲目批量转换为 Subsonic child（song）对象。
func trackChildren(tracks []model.Track, userID string) []any {
	list := make([]any, 0, len(tracks))
	for _, t := range tracks {
		list = append(list, util.TrackToChild(t, userID, true, isStarredHelper))
	}
	return list
}

// pageParams 解析分页参数：size 缺省 defSize、超过 maxSize 截断（maxSize<=0 不限）。
// offset 原样返回，是否归零由调用方按端点语义决定（见 clampOffset）。
func pageParams(q url.Values, sizeKey, offsetKey string, defSize, maxSize int) (size, offset int) {
	size = middleware.ParseIntOr(q.Get(sizeKey), defSize)
	if maxSize > 0 && size > maxSize {
		size = maxSize
	}
	offset = middleware.ParseIntOr(q.Get(offsetKey), 0)
	return size, offset
}

// albumEntry 组装 album 条目（getAlbum / getAlbumList* / getArtist 共用）。
func albumEntry(name, artistName, artistID, coverArt string, songCount int, duration int64, created string) map[string]any {
	return map[string]any{
		"id":        util.AlbumIDOf(name),
		"name":      name,
		"artist":    artistName,
		"artistId":  artistID,
		"coverArt":  coverArt,
		"songCount": songCount,
		"duration":  duration,
		"created":   created,
	}
}

// albumTrackStats 汇总专辑曲目的封面曲目 id 与总时长（秒）。
func albumTrackStats(tracks []model.Track) (coverID string, duration int64) {
	for _, t := range tracks {
		if coverID == "" && t.Cover.Valid && t.Cover.String != "" {
			coverID = t.ID
		}
		duration += t.Duration / 1000
	}
	return coverID, duration
}

// albumCreatedOf 取专辑首曲的文件创建时间（ISO 8601，缺失返回空串）。
func albumCreatedOf(tracks []model.Track) string {
	if len(tracks) > 0 && tracks[0].FileCtime.Valid {
		return util.TimestampISO(tracks[0].FileCtime.Int64)
	}
	return ""
}

// albumNamesOf 聚合曲目所属专辑名（去重）。
func albumNamesOf(tracks []model.Track) map[string]bool {
	names := make(map[string]bool)
	for _, t := range tracks {
		if t.AlbumJSON.Valid {
			if album := util.ParseAlbum(t.AlbumJSON.String); album != nil {
				names[album.Name] = true
			}
		}
	}
	return names
}

// sliceSorted 按 key 排序后取 [offset, offset+count) 区间的元素并逐个映射。
func sliceSorted[T any](m map[string]T, offset, count int, convert func(T) map[string]any) []any {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	result := make([]any, 0)
	if offset >= len(keys) {
		return result
	}
	end := offset + count
	if end > len(keys) {
		end = len(keys)
	}
	for _, k := range keys[offset:end] {
		result = append(result, convert(m[k]))
	}
	return result
}
