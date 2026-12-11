// ArchoeraMvsync
// Copyright (C) 2026 Archoera && BetaStudio2
// SPDX-License-Identifier: AGPL-3.0-or-later

package endpoints

import (
	"net/http"

	"github.com/betastudio2/archoera-subsonic/db"
	"github.com/betastudio2/archoera-subsonic/middleware"
	"github.com/betastudio2/archoera-subsonic/model"
	"github.com/betastudio2/archoera-subsonic/xmlutil"
)

// Star /rest/star.view
func Star(w http.ResponseWriter, r *http.Request) {
	setStarred(w, r, db.Star)
}

// Unstar /rest/unstar.view
func Unstar(w http.ResponseWriter, r *http.Request) {
	setStarred(w, r, db.Unstar)
}

// setStarred 对 id / albumId / artistId 批量打星或取消（Star / Unstar 共用）。
func setStarred(w http.ResponseWriter, r *http.Request, apply func(userID, targetID string, kind model.StarTargetType) error) {
	user := middleware.GetUser(r)

	for _, id := range middleware.CollectIds(r, "id") {
		_ = apply(user.ID, id, model.StarTrack)
	}
	for _, id := range middleware.CollectIds(r, "albumId") {
		_ = apply(user.ID, id, model.StarAlbum)
	}
	for _, id := range middleware.CollectIds(r, "artistId") {
		_ = apply(user.ID, id, model.StarArtist)
	}
	xmlutil.Send(w, r, map[string]any{}, nil)
}

// GetStarred /rest/getStarred.view + getStarred2
func GetStarred(w http.ResponseWriter, r *http.Request, endpoint string) {
	user := middleware.GetUser(r)
	starred, err := db.GetStarredIDs(user.ID)
	if err != nil {
		sendSubError(w, r, 0, err.Error())
		return
	}

	// songs
	songTracks, _ := db.GetTracksByIDs(starred.Tracks)
	songs := trackChildren(songTracks, user.ID)

	// albums
	albums := make([]any, 0)
	for _, id := range starred.Albums {
		name := findAlbumNameByID(id)
		if name == "" {
			continue
		}
		all, _ := db.GetAlbumList()
		for _, a := range all {
			if a.Name == name {
				albums = append(albums, albumSummaryToAlbum(a))
				break
			}
		}
	}

	// artists
	artists := make([]any, 0)
	for _, id := range starred.Artists {
		name := findArtistNameByID(id)
		if name == "" {
			continue
		}
		all, _ := db.GetArtistList()
		for _, a := range all {
			if a.Name == name {
				artists = append(artists, artistSummaryToArtist(a))
				break
			}
		}
	}

	key := "starred"
	if endpoint == "getstarred2" {
		key = "starred2"
	}
	xmlutil.Send(w, r, map[string]any{
		key: map[string]any{
			"song":   songs,
			"album":  albums,
			"artist": artists,
		},
	}, nil)
}
