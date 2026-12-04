package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"regexp"
	"strings"
	"unicode/utf8"
)

const (
	likedPlaylistID   = "liked"
	likedPlaylistName = "我喜欢的"
	maxTrackPath      = 512
	maxCatalogBody    = 1 << 20
)

var (
	errBadCatalog = errors.New("bad catalog")
	playlistIDPat = regexp.MustCompile(`^[A-Za-z0-9_-]{1,64}$`)
)

type libraryStore interface {
	Load(context.Context, string) (catalog, error)
	Save(context.Context, string, catalog) error
	InsertAccount(context.Context, accountRecord) error
	FindAccountByUsername(context.Context, string) (accountRecord, error)
	InsertSession(context.Context, sessionRecord) error
	FindSession(context.Context, string) (sessionRecord, accountRecord, error)
	DeleteSession(context.Context, string) error
}

type catalog struct {
	Likes     []string          `json:"likes"`
	Playlists []catalogPlaylist `json:"playlists"`
}

type catalogPlaylist struct {
	ID     string   `json:"id"`
	Name   string   `json:"name"`
	Tracks []string `json:"tracks"`
}

type catalogRequest struct {
	Likes     *[]string            `json:"likes"`
	Playlists *[]catalogPlaylistIn `json:"playlists"`
}

type catalogPlaylistIn struct {
	ID     string    `json:"id"`
	Name   string    `json:"name"`
	Tracks *[]string `json:"tracks"`
}

func emptyCatalog() catalog {
	return catalog{Likes: []string{}, Playlists: []catalogPlaylist{}}
}

func (h *libraryHandler) serveState(w http.ResponseWriter, r *http.Request) {
	owner, status := h.resolveOwner(r)
	if status != 0 {
		if status == http.StatusUnauthorized {
			http.Error(w, "unauthorized", status)
			return
		}
		http.Error(w, "bad device", status)
		return
	}
	ctx := r.Context()
	switch r.Method {
	case http.MethodGet:
		state, err := h.store.Load(ctx, owner)
		if err != nil {
			log.Printf("catalog load: %v", err)
			http.Error(w, "store", http.StatusInternalServerError)
			return
		}
		writeCatalog(w, state)
	case http.MethodPut:
		state, err := decodeCatalog(r.Body)
		if err != nil {
			http.Error(w, "bad catalog", http.StatusBadRequest)
			return
		}
		if err := h.store.Save(ctx, owner, state); err != nil {
			log.Printf("catalog save: %v", err)
			http.Error(w, "store", http.StatusInternalServerError)
			return
		}
		writeCatalog(w, state)
	default:
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	}
}

func writeCatalog(w http.ResponseWriter, state catalog) {
	if state.Likes == nil {
		state.Likes = []string{}
	}
	if state.Playlists == nil {
		state.Playlists = []catalogPlaylist{}
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(state)
}

func decodeCatalog(body io.Reader) (catalog, error) {
	dec := json.NewDecoder(io.LimitReader(body, maxCatalogBody))
	dec.DisallowUnknownFields()
	var raw catalogRequest
	if err := dec.Decode(&raw); err != nil {
		return catalog{}, errBadCatalog
	}
	if dec.Decode(&struct{}{}) != io.EOF {
		return catalog{}, errBadCatalog
	}
	if raw.Likes == nil || raw.Playlists == nil {
		return catalog{}, errBadCatalog
	}
	playlists := make([]catalogPlaylist, 0, len(*raw.Playlists))
	for _, item := range *raw.Playlists {
		var tracks []string
		if item.Tracks != nil {
			tracks = *item.Tracks
		}
		playlists = append(playlists, catalogPlaylist{ID: item.ID, Name: item.Name, Tracks: tracks})
	}
	return normalizeCatalog(catalog{Likes: *raw.Likes, Playlists: playlists})
}

func normalizeCatalog(in catalog) (catalog, error) {
	likes, err := normalizeTracks(in.Likes)
	if err != nil {
		return catalog{}, err
	}
	if in.Playlists == nil {
		return catalog{}, errBadCatalog
	}
	playlists := make([]catalogPlaylist, 0, len(in.Playlists))
	ids := make(map[string]struct{}, len(in.Playlists))
	names := make(map[string]struct{}, len(in.Playlists))
	for _, item := range in.Playlists {
		if item.Tracks == nil || item.ID == likedPlaylistID || !playlistIDPat.MatchString(item.ID) {
			return catalog{}, errBadCatalog
		}
		name, err := normalizePlaylistName(item.Name)
		if err != nil {
			return catalog{}, err
		}
		if _, ok := ids[item.ID]; ok {
			return catalog{}, errBadCatalog
		}
		if _, ok := names[name]; ok {
			return catalog{}, errBadCatalog
		}
		ids[item.ID] = struct{}{}
		names[name] = struct{}{}
		tracks, err := normalizeTracks(item.Tracks)
		if err != nil {
			return catalog{}, err
		}
		playlists = append(playlists, catalogPlaylist{ID: item.ID, Name: name, Tracks: tracks})
	}
	return catalog{Likes: likes, Playlists: playlists}, nil
}

func normalizePlaylistName(raw string) (string, error) {
	name := strings.TrimSpace(raw)
	length := utf8.RuneCountInString(name)
	if length == 0 || length > 40 || name == likedPlaylistName {
		return "", errBadCatalog
	}
	if stringsContainsControl(name) {
		return "", errBadCatalog
	}
	return name, nil
}

func normalizeTracks(raw []string) ([]string, error) {
	if raw == nil {
		return nil, errBadCatalog
	}
	out := make([]string, 0, len(raw))
	seen := make(map[string]struct{}, len(raw))
	for _, item := range raw {
		rel, err := parseRel(item)
		if err != nil || rel == "" || hidden(rel) || !isAudio(rel) || len(rel) > maxTrackPath {
			return nil, errBadCatalog
		}
		if _, ok := seen[rel]; ok {
			return nil, errBadCatalog
		}
		seen[rel] = struct{}{}
		out = append(out, rel)
	}
	return out, nil
}

func stringsContainsControl(name string) bool {
	for _, r := range name {
		if r == '\n' || r == '\r' || r == 0 {
			return true
		}
	}
	return false
}
