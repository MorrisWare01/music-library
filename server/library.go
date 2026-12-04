package main

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
)

const (
	kindDir  = "dir"
	kindFile = "file"
)

var audioExt = map[string]struct{}{
	".flac": {},
	".mp3":  {},
	".wav":  {},
	".ogg":  {},
	".opus": {},
	".aac":  {},
	".m4a":  {},
	".wma":  {},
}

var (
	errBadPath = errors.New("bad path")
	errNotDir  = errors.New("not a directory")
	errMissing = errors.New("missing")
)

type libraryEntry struct {
	Name      string `json:"name"`
	Path      string `json:"path"`
	Kind      string `json:"kind"`
	SizeBytes *int64 `json:"sizeBytes,omitempty"`
}

type libraryList struct {
	Path    string         `json:"path"`
	Entries []libraryEntry `json:"entries"`
}

type libraryHandler struct {
	root       string
	store      libraryStore
	transcodes *transcodeCache
}

func newLibraryHandler(root string, store libraryStore) http.Handler {
	return &libraryHandler{root: root, store: store}
}

func (h *libraryHandler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	decoded, err := requestPath(r)
	if err != nil {
		http.Error(w, "bad path", http.StatusBadRequest)
		return
	}
	switch decoded {
	case "/v1/library-order":
		h.serveLibraryOrder(w, r)
		return
	case "/v1/state":
		h.serveState(w, r)
		return
	case "/v1/accounts":
		h.serveAccounts(w, r)
		return
	case "/v1/session":
		h.serveSession(w, r)
		return
	}
	if r.Method != http.MethodGet {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	switch {
	case decoded == "/v1/entries":
		h.serveEntries(w, r)
	case decoded == "/v1/search":
		h.serveSearch(w, r)
	case decoded == "/v1/audio" || strings.HasPrefix(decoded, "/v1/audio/"):
		rel := strings.TrimPrefix(decoded, "/v1/audio")
		rel = strings.TrimPrefix(rel, "/")
		h.serveAudio(w, r, rel)
	default:
		http.NotFound(w, r)
	}
}

func requestPath(r *http.Request) (string, error) {
	if r.URL.RawPath != "" {
		return url.PathUnescape(r.URL.RawPath)
	}
	return r.URL.Path, nil
}

func (h *libraryHandler) serveEntries(w http.ResponseWriter, r *http.Request) {
	rel, err := parseRel(r.URL.Query().Get("path"))
	if err != nil {
		http.Error(w, "bad path", http.StatusBadRequest)
		return
	}
	entries, err := listEntries(h.root, rel)
	if err != nil {
		writeLibraryErr(w, err)
		return
	}
	if entries == nil {
		entries = []libraryEntry{}
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(libraryList{Path: rel, Entries: entries}); err != nil {
		return
	}
}

func (h *libraryHandler) serveSearch(w http.ResponseWriter, r *http.Request) {
	query := r.URL.Query().Get("q")
	entries, err := searchEntries(h.root, query)
	if err != nil {
		writeLibraryErr(w, err)
		return
	}
	if entries == nil {
		entries = []libraryEntry{}
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(librarySearch{Query: strings.TrimSpace(query), Entries: entries})
}

type librarySearch struct {
	Query   string         `json:"query"`
	Entries []libraryEntry `json:"entries"`
}

func searchEntries(root, query string) ([]libraryEntry, error) {
	if strings.Contains(query, `\`) || strings.ContainsRune(query, 0) || len([]rune(query)) > 80 {
		return nil, errBadPath
	}
	needle := strings.ToLower(strings.TrimSpace(query))
	if needle == "" {
		return []libraryEntry{}, nil
	}
	var found []libraryEntry
	var walk func(string) error
	walk = func(rel string) error {
		entries, err := listEntries(root, rel)
		if err != nil {
			return err
		}
		for _, entry := range entries {
			if strings.Contains(strings.ToLower(entry.Name), needle) {
				found = append(found, entry)
			}
			if entry.Kind == kindDir {
				if err := walk(entry.Path); err != nil {
					return err
				}
			}
		}
		return nil
	}
	if err := walk(""); err != nil {
		return nil, err
	}
	sortEntries(found)
	return found, nil
}

func (h *libraryHandler) serveAudio(w http.ResponseWriter, r *http.Request, raw string) {
	quality := r.URL.Query().Get("quality")
	if quality != "" && quality != "original" && quality != "aac128" && quality != "aac256" {
		http.Error(w, "invalid quality", http.StatusBadRequest)
		return
	}
	rel, err := parseRel(raw)
	if err != nil {
		http.Error(w, "bad path", http.StatusBadRequest)
		return
	}
	if rel == "" || hidden(rel) || !isAudio(rel) {
		http.NotFound(w, r)
		return
	}
	full, err := cleanJoin(h.root, rel)
	if err != nil {
		writeLibraryErr(w, err)
		return
	}
	f, err := os.Open(full)
	if err != nil {
		if os.IsNotExist(err) {
			http.NotFound(w, r)
			return
		}
		http.Error(w, "open", http.StatusInternalServerError)
		return
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		http.Error(w, "stat", http.StatusInternalServerError)
		return
	}
	if !info.Mode().IsRegular() {
		http.NotFound(w, r)
		return
	}
	if quality == "aac128" || quality == "aac256" {
		h.serveTranscoded(w, r, full, quality, info)
		return
	}
	w.Header().Set("Accept-Ranges", "bytes")
	http.ServeContent(w, r, info.Name(), info.ModTime(), f)
}

func writeLibraryErr(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, errBadPath):
		http.Error(w, "bad path", http.StatusBadRequest)
	case errors.Is(err, errNotDir):
		http.Error(w, "not a directory", http.StatusBadRequest)
	case errors.Is(err, errMissing), os.IsNotExist(err):
		http.Error(w, "not found", http.StatusNotFound)
	default:
		http.Error(w, "list", http.StatusInternalServerError)
	}
}

func listEntries(root, rel string) ([]libraryEntry, error) {
	if hidden(rel) {
		return nil, errMissing
	}
	full, err := cleanJoin(root, rel)
	if err != nil {
		return nil, err
	}
	info, err := os.Stat(full)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, errMissing
		}
		return nil, err
	}
	if !info.IsDir() {
		return nil, errNotDir
	}
	children, err := os.ReadDir(full)
	if err != nil {
		return nil, err
	}
	entries := make([]libraryEntry, 0)
	for _, child := range children {
		name := child.Name()
		if hidden(name) {
			continue
		}
		childRel := name
		if rel != "" {
			childRel = rel + "/" + name
		}
		childFull, err := cleanJoin(root, childRel)
		if err != nil {
			if errors.Is(err, errBadPath) || os.IsNotExist(err) {
				continue
			}
			return nil, err
		}
		info, err := os.Stat(childFull)
		if err != nil {
			if os.IsNotExist(err) {
				continue
			}
			return nil, err
		}
		if info.IsDir() {
			entries = append(entries, libraryEntry{Name: name, Path: childRel, Kind: kindDir})
			continue
		}
		if !info.Mode().IsRegular() || !isAudio(name) {
			continue
		}
		size := info.Size()
		entries = append(entries, libraryEntry{
			Name:      name,
			Path:      childRel,
			Kind:      kindFile,
			SizeBytes: &size,
		})
	}
	sortEntries(entries)
	return entries, nil
}

func sortEntries(entries []libraryEntry) {
	sort.SliceStable(entries, func(i, j int) bool {
		iDir := entries[i].Kind == kindDir
		jDir := entries[j].Kind == kindDir
		if iDir != jDir {
			return iDir
		}
		in := strings.ToLower(entries[i].Name)
		jn := strings.ToLower(entries[j].Name)
		if in != jn {
			return in < jn
		}
		return entries[i].Name < entries[j].Name
	})
}

func isAudio(name string) bool {
	_, ok := audioExt[strings.ToLower(path.Ext(name))]
	return ok
}

func hidden(name string) bool {
	if name == "" {
		return false
	}
	for _, seg := range strings.Split(name, "/") {
		if strings.HasPrefix(seg, ".") {
			return true
		}
	}
	return false
}

// parseRel accepts a relative POSIX path. The root is an empty string.
// It rejects a leading slash, a backslash, a NUL, and any "." or ".." segment.
func parseRel(raw string) (string, error) {
	if strings.Contains(raw, `\`) || strings.ContainsRune(raw, 0) {
		return "", errBadPath
	}
	if raw == "" {
		return "", nil
	}
	if strings.HasPrefix(raw, "/") {
		return "", errBadPath
	}
	for _, seg := range strings.Split(raw, "/") {
		if seg == "" || seg == "." || seg == ".." {
			return "", errBadPath
		}
	}
	return raw, nil
}

func cleanJoin(root, rel string) (string, error) {
	if _, err := parseRel(rel); err != nil {
		return "", err
	}
	rootAbs, err := filepath.Abs(root)
	if err != nil {
		return "", err
	}
	rootAbs = filepath.Clean(rootAbs)
	rootResolved, err := filepath.EvalSymlinks(rootAbs)
	if err != nil {
		return "", err
	}
	rootResolved = filepath.Clean(rootResolved)
	full := rootResolved
	if rel != "" {
		full = filepath.Join(rootResolved, filepath.FromSlash(rel))
	}
	return resolveInside(rootResolved, filepath.Clean(full))
}

func resolveInside(root, full string) (string, error) {
	resolved, err := filepath.EvalSymlinks(full)
	if err != nil {
		if !os.IsNotExist(err) {
			return "", err
		}
		parent := filepath.Dir(full)
		if parent == full {
			return "", errBadPath
		}
		parentResolved, err := resolveInside(root, parent)
		if err != nil {
			return "", err
		}
		candidate := filepath.Join(parentResolved, filepath.Base(full))
		if !within(root, candidate) {
			return "", errBadPath
		}
		return candidate, nil
	}
	resolved = filepath.Clean(resolved)
	if !within(root, resolved) {
		return "", errBadPath
	}
	return resolved, nil
}

func within(root, full string) bool {
	return full == root || strings.HasPrefix(full, root+string(filepath.Separator))
}
