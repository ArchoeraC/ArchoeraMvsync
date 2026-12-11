// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

package endpoints

import (
	"net/http"
	"strings"

	"github.com/betastudio2/archoera-subsonic/db"
	"github.com/betastudio2/archoera-subsonic/middleware"
	"github.com/betastudio2/archoera-subsonic/xmlutil"
)

// Ping /rest/ping.view
func Ping(w http.ResponseWriter, r *http.Request) {
	xmlutil.Send(w, r, map[string]any{}, nil)
}

// GetLicense /rest/getLicense.view
func GetLicense(w http.ResponseWriter, r *http.Request) {
	xmlutil.Send(w, r, map[string]any{
		"license": map[string]any{
			"valid":          true,
			"email":          "splayer@local",
			"licenseExpires": "2099-01-01",
		},
	}, nil)
}

// GetOpenSubsonicExtensions /rest/getOpenSubsonicExtensions.view
func GetOpenSubsonicExtensions(w http.ResponseWriter, r *http.Request) {
	xmlutil.Send(w, r, map[string]any{
		"openSubsonicExtensions": []any{
			map[string]any{"name": "formPost", "versions": []any{1}},
			map[string]any{"name": "songLyrics", "versions": []any{1, 2}},
		},
	}, nil)
}

// GetMusicFolders /rest/getMusicFolders.view
func GetMusicFolders(w http.ResponseWriter, r *http.Request) {
	respondList(w, r, "musicFolders", "musicFolder", []any{
		map[string]any{"id": 0, "name": "Music"},
	})
}

// GetGenres /rest/getGenres.view
// 从 tracks.genre 聚合，返回流派列表及歌曲/专辑数
func GetGenres(w http.ResponseWriter, r *http.Request) {
	genres, err := db.GetGenres()
	if err != nil {
		sendSubError(w, r, 0, err.Error())
		return
	}
	list := make([]any, 0, len(genres))
	for _, g := range genres {
		list = append(list, map[string]any{
			"#text":      g.Name,
			"songCount":  g.TrackCount,
			"albumCount": g.AlbumCount,
		})
	}
	respondList(w, r, "genres", "genre", list)
}

// GetNowPlaying /rest/getNowPlaying.view
func GetNowPlaying(w http.ResponseWriter, r *http.Request) {
	xmlutil.Send(w, r, map[string]any{"nowPlaying": map[string]any{}}, nil)
}

// GetTopSongs /rest/getTopSongs.view
func GetTopSongs(w http.ResponseWriter, r *http.Request) {
	respondList(w, r, "topSongs", "song", []any{})
}

// GetSimilarArtists /rest/getSimilarArtists.view + getSimilarArtists2
func GetSimilarArtists(w http.ResponseWriter, r *http.Request, endpoint string) {
	key := "similarArtists"
	if endpoint == "getsimilarartists2" {
		key = "similarArtists2"
	}
	respondList(w, r, key, "artist", []any{})
}

// GetSongsByGenre /rest/getSongsByGenre.view
func GetSongsByGenre(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	genre := strings.TrimSpace(q.Get("genre"))
	if genre == "" {
		sendSubError(w, r, 10, "Missing genre")
		return
	}
	count, offset := pageParams(q, "count", "offset", 10, 0)
	tracks, err := db.GetTracksByGenre(genre, count, offset)
	if err != nil {
		sendSubError(w, r, 0, err.Error())
		return
	}
	respondList(w, r, "songsByGenre", "song", trackChildren(tracks, middleware.GetUser(r).ID))
}

// Scrobble /rest/scrobble.view（简化：仅日志）
func Scrobble(w http.ResponseWriter, r *http.Request) {
	xmlutil.Send(w, r, map[string]any{}, nil)
}
