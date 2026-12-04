package main

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Only complete M4A files are published. This keeps ordinary byte ranges and
// seeking correct; a partially generated stream is never served as a file.
type transcodeCache struct {
	dir      string
	maxBytes int64
	gate     chan struct{}
	mu       sync.Mutex // atomic cache open/touch versus eviction
	encode   func(context.Context, string, string, string, int64) error
}

func newTranscodeCache(dir string, maxBytes int64) *transcodeCache {
	return &transcodeCache{dir: dir, maxBytes: maxBytes, gate: make(chan struct{}, 1), encode: encodeAAC}
}

func transcodeSettings() (*transcodeCache, error) {
	dir := os.Getenv("TRANSCODE_CACHE_DIR")
	if dir == "" {
		dir = filepath.Join(os.TempDir(), "music-library-transcode")
	}
	maxBytes := int64(10 * 1024 * 1024 * 1024)
	if raw := os.Getenv("TRANSCODE_CACHE_MAX_BYTES"); raw != "" {
		n, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || n <= 0 {
			return nil, errors.New("TRANSCODE_CACHE_MAX_BYTES must be a positive integer")
		}
		maxBytes = n
	}
	return newTranscodeCache(dir, maxBytes), nil
}

func encodeAAC(ctx context.Context, source, destination, quality string, maxBytes int64) error {
	// Explicit mapping strips cover art; AAC-LC stereo at <=48 kHz works across
	// the supported clients and avoids preserving unnecessary hi-res bandwidth.
	cmd := exec.CommandContext(ctx, "ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
		"-i", source, "-map", "0:a:0", "-vn", "-map_metadata", "-1",
		"-c:a", "aac", "-profile:a", "aac_low", "-b:a", strings.TrimPrefix(quality, "aac")+"k",
		"-ac", "2", "-ar", "48000", "-threads", "1", "-fs", strconv.FormatInt(maxBytes+1, 10),
		"-movflags", "+faststart", "-f", "mp4", destination)
	return cmd.Run()
}

func (c *transcodeCache) open(ctx context.Context, source, quality string, info fs.FileInfo) (*os.File, error) {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Minute)
	defer cancel()
	if err := os.MkdirAll(c.dir, 0700); err != nil {
		return nil, err
	}
	abs, err := filepath.Abs(source)
	if err != nil {
		return nil, err
	}
	key := fmt.Sprintf("%x.m4a", sha256.Sum256([]byte(fmt.Sprintf("aac-v1\x00%s\x00%d\x00%d\x00%s", abs, info.Size(), info.ModTime().UnixNano(), quality))))
	dest := filepath.Join(c.dir, key)
	if f := c.cached(dest); f != nil {
		return f, nil
	}
	// Only misses wait for the encoder; cached playback must not queue behind
	// another song's potentially slow conversion.
	select {
	case c.gate <- struct{}{}:
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	defer func() { <-c.gate }()
	if f := c.cached(dest); f != nil {
		return f, nil
	}
	// Clear stale partials left by an interrupted process and enforce the budget
	// before writing (reserve at most 512 MiB for a single encoded track).
	limit := min(c.maxBytes, int64(512*1024*1024))
	c.mu.Lock()
	err = c.prune(limit)
	c.mu.Unlock()
	if err != nil {
		return nil, err
	}
	temp, err := os.CreateTemp(c.dir, ".encoding-*.m4a")
	if err != nil {
		return nil, err
	}
	tempPath := temp.Name()
	if err := temp.Close(); err != nil {
		_ = os.Remove(tempPath)
		return nil, err
	}
	defer os.Remove(tempPath)
	if err := c.encode(ctx, abs, tempPath, quality, limit); err != nil {
		return nil, err
	}
	encoded, err := os.Stat(tempPath)
	if err != nil {
		return nil, err
	}
	if encoded.Size() == 0 || encoded.Size() >= limit {
		return nil, errors.New("transcoded file exceeds cache limit or is empty")
	}
	// A file edited while ffmpeg was reading it must not be published under the
	// old version's cache key.
	latest, err := os.Stat(source)
	if err != nil {
		return nil, err
	}
	if latest.Size() != info.Size() || !latest.ModTime().Equal(info.ModTime()) {
		return nil, errors.New("source changed during transcoding")
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if err := os.Rename(tempPath, dest); err != nil {
		return nil, err
	}
	return os.Open(dest)
}

func (c *transcodeCache) cached(dest string) *os.File {
	c.mu.Lock()
	defer c.mu.Unlock()
	f, err := os.Open(dest)
	if err != nil {
		return nil
	}
	now := time.Now()
	_ = os.Chtimes(dest, now, now)
	return f
}

func (c *transcodeCache) prune(reserve int64) error {
	entries, err := os.ReadDir(c.dir)
	if err != nil {
		return err
	}
	type cached struct {
		name     string
		size     int64
		modified time.Time
	}
	var files []cached
	var total int64
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		name := entry.Name()
		if strings.HasPrefix(name, ".encoding-") {
			if err := os.Remove(filepath.Join(c.dir, name)); err != nil {
				return err
			}
			continue
		}
		if filepath.Ext(name) != ".m4a" {
			continue
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		total += info.Size()
		files = append(files, cached{name, info.Size(), info.ModTime()})
	}
	sort.Slice(files, func(i, j int) bool { return files[i].modified.Before(files[j].modified) })
	for _, file := range files {
		if total+reserve <= c.maxBytes {
			break
		}
		if err := os.Remove(filepath.Join(c.dir, file.name)); err != nil {
			return err
		}
		total -= file.size
	}
	if total+reserve > c.maxBytes {
		return errors.New("transcode cache is full")
	}
	return nil
}

func (h *libraryHandler) serveTranscoded(w http.ResponseWriter, r *http.Request, full, quality string, info fs.FileInfo) {
	if h.transcodes == nil {
		http.Error(w, "transcoding unavailable", http.StatusServiceUnavailable)
		return
	}
	f, err := h.transcodes.open(r.Context(), full, quality, info)
	if err != nil {
		if r.Context().Err() == nil {
			log.Printf("transcoding %s failed: %v", quality, err)
		}
		http.Error(w, "transcoding failed; retry or select original quality", http.StatusServiceUnavailable)
		return
	}
	defer f.Close()
	w.Header().Set("Content-Type", "audio/mp4")
	w.Header().Set("Accept-Ranges", "bytes")
	// Variant-specific validators prevent a Range/If-Range from the original
	// representation being reused for an AAC response.
	w.Header().Set("ETag", `"`+filepath.Base(f.Name())+`"`)
	http.ServeContent(w, r, "audio.m4a", info.ModTime(), f)
}
