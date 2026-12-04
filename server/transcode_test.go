package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestTranscodedAudioRangeAndVariants(t *testing.T) {
	root := t.TempDir()
	source := filepath.Join(root, "song.flac")
	mustWrite(t, source, []byte("original"))
	cache := newTranscodeCache(t.TempDir(), 1024)
	var calls atomic.Int32
	cache.encode = func(ctx context.Context, in, out, quality string, limit int64) error {
		calls.Add(1)
		return os.WriteFile(out, []byte("encoded-"+quality), 0600)
	}
	handler := &libraryHandler{root: root, transcodes: cache}
	request := func(url, byteRange string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(http.MethodGet, url, nil)
		if byteRange != "" {
			r.Header.Set("Range", byteRange)
		}
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		return w
	}
	original := request("/v1/audio/song.flac", "")
	if original.Code != 200 || original.Body.String() != "original" {
		t.Fatal(original)
	}
	first := request("/v1/audio/song.flac?quality=aac256", "")
	if first.Code != 200 || first.Body.String() != "encoded-aac256" || first.Header().Get("Content-Type") != "audio/mp4" {
		t.Fatal(first)
	}
	ranged := request("/v1/audio/song.flac?quality=aac256", "bytes=0-3")
	if ranged.Code != 206 || ranged.Body.String() != "enco" || ranged.Header().Get("Content-Range") != "bytes 0-3/14" {
		t.Fatal(ranged)
	}
	second := request("/v1/audio/song.flac?quality=aac128", "")
	if second.Code != 200 || second.Header().Get("ETag") == first.Header().Get("ETag") {
		t.Fatal(second)
	}
	if calls.Load() != 2 {
		t.Fatalf("encode calls %d", calls.Load())
	}
	mustWrite(t, source, []byte("changed original"))
	changed := request("/v1/audio/song.flac?quality=aac256", "")
	if changed.Code != 200 || changed.Header().Get("ETag") == first.Header().Get("ETag") || calls.Load() != 3 {
		t.Fatal(changed)
	}
	for _, url := range []string{"/v1/audio/song.flac?quality=bad", "/v1/audio/song.flac?quality=aac256%3Bbad"} {
		if w := request(url, ""); w.Code != 400 {
			t.Fatal(w)
		}
	}
	if w := request("/v1/audio/missing.flac?quality=aac128", ""); w.Code != 404 {
		t.Fatal(w)
	}
	if w := request("/v1/audio/%2e%2e/secret.flac?quality=aac128", ""); w.Code != 400 {
		t.Fatal(w)
	}
}

func TestTranscodeConcurrentRequestsReuseCompleteFile(t *testing.T) {
	source := filepath.Join(t.TempDir(), "song.wav")
	mustWrite(t, source, []byte("input"))
	info, _ := os.Stat(source)
	cache := newTranscodeCache(t.TempDir(), 1024)
	var calls atomic.Int32
	cache.encode = func(ctx context.Context, in, out, quality string, limit int64) error {
		calls.Add(1)
		time.Sleep(10 * time.Millisecond)
		return os.WriteFile(out, []byte("complete"), 0600)
	}
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			f, err := cache.open(context.Background(), source, "aac256", info)
			if err != nil {
				t.Error(err)
				return
			}
			defer f.Close()
			data, err := io.ReadAll(f)
			if err != nil || string(data) != "complete" {
				t.Errorf("%q %v", data, err)
			}
		}()
	}
	wg.Wait()
	if calls.Load() != 1 {
		t.Fatalf("encode calls %d", calls.Load())
	}
}

func TestTranscodeFailureCancellationAndCapacity(t *testing.T) {
	source := filepath.Join(t.TempDir(), "song.wav")
	mustWrite(t, source, []byte("input"))
	info, _ := os.Stat(source)
	cache := newTranscodeCache(t.TempDir(), 32)
	cache.encode = func(ctx context.Context, in, out, quality string, limit int64) error {
		_ = os.WriteFile(out, []byte("partial"), 0600)
		return errors.New("encoder failed")
	}
	if _, err := cache.open(context.Background(), source, "aac256", info); err == nil {
		t.Fatal("expected failure")
	}
	entries, _ := os.ReadDir(cache.dir)
	if len(entries) != 0 {
		t.Fatal("partial file was published or left behind")
	}
	cache.gate <- struct{}{}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := cache.open(ctx, source, "aac256", info); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	<-cache.gate
	cache.encode = func(ctx context.Context, in, out, quality string, limit int64) error {
		return os.WriteFile(out, bytes.Repeat([]byte("a"), int(limit)), 0600)
	}
	if _, err := cache.open(context.Background(), source, "aac256", info); err == nil {
		t.Fatal("oversize output accepted")
	}
	mustWrite(t, filepath.Join(cache.dir, "old.m4a"), bytes.Repeat([]byte("a"), 25))
	cache.encode = func(ctx context.Context, in, out, quality string, limit int64) error {
		return os.WriteFile(out, []byte("ok"), 0600)
	}
	f, err := cache.open(context.Background(), source, "aac128", info)
	if err != nil {
		t.Fatal(err)
	}
	f.Close()
	if _, err := os.Stat(filepath.Join(cache.dir, "old.m4a")); !os.IsNotExist(err) {
		t.Fatal("old cache not evicted")
	}
}

func TestTranscodeCachedPlaybackDoesNotWaitForEncoder(t *testing.T) {
	source := filepath.Join(t.TempDir(), "song.wav")
	mustWrite(t, source, []byte("input"))
	info, _ := os.Stat(source)
	cache := newTranscodeCache(t.TempDir(), 1024)
	cache.encode = func(ctx context.Context, in, out, quality string, limit int64) error {
		return os.WriteFile(out, []byte("complete"), 0600)
	}
	f, err := cache.open(context.Background(), source, "aac128", info)
	if err != nil {
		t.Fatal(err)
	}
	f.Close()
	cache.gate <- struct{}{} // A different song is currently encoding.
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	f, err = cache.open(ctx, source, "aac128", info)
	<-cache.gate
	if err != nil {
		t.Fatal(err)
	}
	f.Close()
}

func TestTranscodeRejectsChangingSourceAndCancelledEncoder(t *testing.T) {
	for _, changeSource := range []bool{true, false} {
		source := filepath.Join(t.TempDir(), "song.wav")
		mustWrite(t, source, []byte("input"))
		info, _ := os.Stat(source)
		cache := newTranscodeCache(t.TempDir(), 1024)
		ctx, cancel := context.WithCancel(context.Background())
		cache.encode = func(ctx context.Context, in, out, quality string, limit int64) error {
			if err := os.WriteFile(out, []byte("encoded"), 0600); err != nil {
				return err
			}
			if changeSource {
				return os.WriteFile(source, []byte("changed input"), 0600)
			}
			cancel()
			<-ctx.Done()
			return ctx.Err()
		}
		if _, err := cache.open(ctx, source, "aac128", info); err == nil {
			t.Fatal("invalid result published")
		}
		cancel()
		entries, _ := os.ReadDir(cache.dir)
		if len(entries) != 0 {
			t.Fatal("failed output left in cache")
		}
	}
}

func TestTranscodePrunesLeastRecentlyUsedAndStalePartials(t *testing.T) {
	cache := newTranscodeCache(t.TempDir(), 32)
	old := filepath.Join(cache.dir, "old.m4a")
	recent := filepath.Join(cache.dir, "recent.m4a")
	mustWrite(t, old, bytes.Repeat([]byte("a"), 15))
	mustWrite(t, recent, bytes.Repeat([]byte("b"), 15))
	mustWrite(t, filepath.Join(cache.dir, ".encoding-stale.m4a"), []byte("partial"))
	past := time.Now().Add(-time.Hour)
	if err := os.Chtimes(old, past, past); err != nil {
		t.Fatal(err)
	}
	if err := cache.prune(10); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(old); !os.IsNotExist(err) {
		t.Fatal("old file was not evicted")
	}
	if _, err := os.Stat(recent); err != nil {
		t.Fatal("recent file was evicted")
	}
	entries, _ := os.ReadDir(cache.dir)
	if len(entries) != 1 {
		t.Fatal("stale partial was not removed")
	}
}

func TestTranscodeFFmpeg(t *testing.T) {
	if _, err := exec.LookPath("ffmpeg"); err != nil {
		t.Skip("ffmpeg not installed")
	}
	root := t.TempDir()
	source := filepath.Join(root, "source.wav")
	// Existing WAV fixture is deliberately short, but exercises the real muxer.
	mustWrite(t, source, wavBytes(44100))
	for _, quality := range []string{"aac128", "aac256"} {
		out := filepath.Join(root, quality+".m4a")
		if err := encodeAAC(context.Background(), source, out, quality, 1024*1024); err != nil {
			t.Fatal(err)
		}
		data, err := os.ReadFile(out)
		if err != nil || !bytes.Contains(data, []byte("ftyp")) || !bytes.Contains(data, []byte("moov")) {
			t.Fatalf("invalid m4a: %v", err)
		}
	}
}

func TestTranscodeSettings(t *testing.T) {
	t.Setenv("TRANSCODE_CACHE_DIR", t.TempDir())
	for _, raw := range []string{"-1", "0", "bad"} {
		t.Setenv("TRANSCODE_CACHE_MAX_BYTES", raw)
		if _, err := transcodeSettings(); err == nil {
			t.Fatalf("accepted %s", raw)
		}
	}
	t.Setenv("TRANSCODE_CACHE_MAX_BYTES", "1024")
	cache, err := transcodeSettings()
	if err != nil || cache.maxBytes != 1024 || !strings.Contains(cache.dir, os.Getenv("TRANSCODE_CACHE_DIR")) {
		t.Fatal(cache, err)
	}
}
