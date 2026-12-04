package main

import (
	"bufio"
	"encoding/binary"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestListOrderFilterAndHidden(t *testing.T) {
	root := t.TempDir()
	mustMkdir(t, filepath.Join(root, "adir"))
	mustMkdir(t, filepath.Join(root, "Bdir"))
	mustMkdir(t, filepath.Join(root, "sub"))
	mustMkdir(t, filepath.Join(root, ".secret"))
	mustWrite(t, filepath.Join(root, "Apple.wav"), wavBytes(8))
	mustWrite(t, filepath.Join(root, "song.OGG"), []byte("ogg"))
	mustWrite(t, filepath.Join(root, "Track.FLAC"), []byte("flac"))
	mustWrite(t, filepath.Join(root, "zebra.mp3"), []byte("mp3"))
	mustWrite(t, filepath.Join(root, "notes.txt"), []byte("nope"))
	mustWrite(t, filepath.Join(root, "cover.jpg"), []byte("jpg"))
	mustWrite(t, filepath.Join(root, ".hidden.mp3"), []byte("hide"))
	mustWrite(t, filepath.Join(root, ".secret", "inside.mp3"), []byte("hide"))
	mustWrite(t, filepath.Join(root, "sub", "nested.flac"), []byte("nest"))

	srv := httptest.NewServer(newLibraryHandler(root, newMemStore()))
	t.Cleanup(srv.Close)

	res := getJSON(t, srv.URL+"/v1/entries")
	if res.Path != "" {
		t.Fatalf("path %q", res.Path)
	}
	want := []libraryEntry{
		{Name: "adir", Path: "adir", Kind: kindDir},
		{Name: "Bdir", Path: "Bdir", Kind: kindDir},
		{Name: "sub", Path: "sub", Kind: kindDir},
		fileEntry("Apple.wav", "Apple.wav", int64(len(wavBytes(8)))),
		fileEntry("song.OGG", "song.OGG", 3),
		fileEntry("Track.FLAC", "Track.FLAC", 4),
		fileEntry("zebra.mp3", "zebra.mp3", 3),
	}
	if len(res.Entries) != len(want) {
		t.Fatalf("entries %#v", res.Entries)
	}
	for i := range want {
		got := res.Entries[i]
		if got.Name != want[i].Name || got.Path != want[i].Path || got.Kind != want[i].Kind {
			t.Fatalf("entry %d got %#v want %#v", i, got, want[i])
		}
		if want[i].Kind == kindDir {
			if got.SizeBytes != nil {
				t.Fatalf("dir size %#v", got)
			}
			continue
		}
		if got.SizeBytes == nil || *got.SizeBytes != *want[i].SizeBytes {
			t.Fatalf("file size %#v want %d", got, *want[i].SizeBytes)
		}
	}

	empty := getJSON(t, srv.URL+"/v1/entries?path=Bdir")
	if empty.Path != "Bdir" || len(empty.Entries) != 0 {
		t.Fatalf("empty dir %#v", empty)
	}

	sub := getJSON(t, srv.URL+"/v1/entries?path=sub")
	if len(sub.Entries) != 1 || sub.Entries[0].Path != "sub/nested.flac" || sub.Entries[0].Kind != kindFile {
		t.Fatalf("sub %#v", sub.Entries)
	}

	fileRes, err := http.Get(srv.URL + "/v1/entries?path=Apple.wav")
	if err != nil {
		t.Fatal(err)
	}
	fileRes.Body.Close()
	if fileRes.StatusCode != http.StatusBadRequest {
		t.Fatalf("file path status %d", fileRes.StatusCode)
	}

	missing, err := http.Get(srv.URL + "/v1/entries?path=missing")
	if err != nil {
		t.Fatal(err)
	}
	missing.Body.Close()
	if missing.StatusCode != http.StatusNotFound {
		t.Fatalf("missing status %d", missing.StatusCode)
	}

	hiddenDir, err := http.Get(srv.URL + "/v1/entries?path=.secret")
	if err != nil {
		t.Fatal(err)
	}
	hiddenDir.Body.Close()
	if hiddenDir.StatusCode != http.StatusNotFound {
		t.Fatalf("hidden dir status %d", hiddenDir.StatusCode)
	}

	hiddenFile, err := http.Get(srv.URL + "/v1/audio/.hidden.mp3")
	if err != nil {
		t.Fatal(err)
	}
	hiddenFile.Body.Close()
	if hiddenFile.StatusCode != http.StatusNotFound {
		t.Fatalf("hidden file status %d", hiddenFile.StatusCode)
	}

	found := getJSON(t, srv.URL+"/v1/search?q=est")
	if found.Path != "" || len(found.Entries) != 1 || found.Entries[0].Path != "sub/nested.flac" {
		t.Fatalf("search %#v", found)
	}
	dirs := getJSON(t, srv.URL+"/v1/search?q=dir")
	if len(dirs.Entries) != 2 || dirs.Entries[0].Name != "adir" || dirs.Entries[1].Name != "Bdir" {
		t.Fatalf("dir search %#v", dirs.Entries)
	}
	caseFold := getJSON(t, srv.URL+"/v1/search?q=ogg")
	if len(caseFold.Entries) != 1 || caseFold.Entries[0].Name != "song.OGG" {
		t.Fatalf("case search %#v", caseFold.Entries)
	}
	none := getJSON(t, srv.URL+"/v1/search?q=%20%20")
	if len(none.Entries) != 0 {
		t.Fatalf("blank search %#v", none.Entries)
	}
	skipped := getJSON(t, srv.URL+"/v1/search?q=inside")
	if len(skipped.Entries) != 0 {
		t.Fatalf("hidden search %#v", skipped.Entries)
	}
	notes := getJSON(t, srv.URL+"/v1/search?q=notes")
	if len(notes.Entries) != 0 {
		t.Fatalf("non-audio search %#v", notes.Entries)
	}
}

func TestTraversal(t *testing.T) {
	root := t.TempDir()
	mustWrite(t, filepath.Join(root, "ok.wav"), wavBytes(4))
	outside := t.TempDir()
	mustWrite(t, filepath.Join(outside, "secret.wav"), wavBytes(4))

	srv := httptest.NewServer(newLibraryHandler(root, newMemStore()))
	t.Cleanup(srv.Close)

	cases := []string{
		"GET /v1/entries?path=../secret HTTP/1.1",
		"GET /v1/entries?path=%2e%2e%2fsecret HTTP/1.1",
		"GET /v1/entries?path=/etc/passwd HTTP/1.1",
		"GET /v1/entries?path=%2Fetc%2Fpasswd HTTP/1.1",
		"GET /v1/entries?path=foo%5Cbar HTTP/1.1",
		"GET /v1/entries?path=foo/./bar HTTP/1.1",
		"GET /v1/audio/%2e%2e/%2e%2e/etc/passwd HTTP/1.1",
		"GET /v1/audio/%2Fetc%2Fpasswd HTTP/1.1",
		"GET /v1/audio/..%2f..%2fetc/passwd HTTP/1.1",
		"GET /v1/audio/" + outside + "/secret.wav HTTP/1.1",
	}
	for _, line := range cases {
		status := rawStatus(t, srv, line)
		if status != http.StatusBadRequest {
			t.Fatalf("%s status %d", line, status)
		}
	}

	missing := rawStatus(t, srv, "GET /v1/audio/nope.wav HTTP/1.1")
	if missing != http.StatusNotFound {
		t.Fatalf("missing audio %d", missing)
	}
	text := rawStatus(t, srv, "GET /v1/audio/notes.txt HTTP/1.1")
	if text != http.StatusNotFound {
		t.Fatalf("text audio %d", text)
	}
}

func TestSymlinkCannotLeaveRoot(t *testing.T) {
	root := t.TempDir()
	inside := wavBytes(4)
	mustWrite(t, filepath.Join(root, "real.wav"), inside)
	if err := os.Symlink("real.wav", filepath.Join(root, "alias.wav")); err != nil {
		t.Fatal(err)
	}
	mustMkdir(t, filepath.Join(root, "album"))
	mustWrite(t, filepath.Join(root, "album", "track.wav"), inside)
	if err := os.Symlink("album", filepath.Join(root, "linked")); err != nil {
		t.Fatal(err)
	}

	outside := t.TempDir()
	mustWrite(t, filepath.Join(outside, "secret.wav"), wavBytes(8))
	if err := os.Symlink(filepath.Join(outside, "secret.wav"), filepath.Join(root, "leak.wav")); err != nil {
		t.Fatal(err)
	}

	srv := httptest.NewServer(newLibraryHandler(root, newMemStore()))
	t.Cleanup(srv.Close)

	page := getJSON(t, srv.URL+"/v1/entries")
	names := map[string]string{}
	for _, entry := range page.Entries {
		names[entry.Name] = entry.Kind
	}
	if names["alias.wav"] != kindFile || names["linked"] != kindDir || names["real.wav"] != kindFile {
		t.Fatalf("entries %#v", page.Entries)
	}
	if _, ok := names["leak.wav"]; ok {
		t.Fatalf("listed escaping symlink %#v", page.Entries)
	}

	alias, err := http.Get(srv.URL + "/v1/audio/alias.wav")
	if err != nil {
		t.Fatal(err)
	}
	aliasBody, err := io.ReadAll(alias.Body)
	alias.Body.Close()
	if err != nil {
		t.Fatal(err)
	}
	if alias.StatusCode != http.StatusOK || string(aliasBody) != string(inside) {
		t.Fatalf("alias status %d len %d", alias.StatusCode, len(aliasBody))
	}

	leak := rawStatus(t, srv, "GET /v1/audio/leak.wav HTTP/1.1")
	if leak != http.StatusBadRequest {
		t.Fatalf("leak status %d", leak)
	}

	linked := getJSON(t, srv.URL+"/v1/entries?path=linked")
	if len(linked.Entries) != 1 || linked.Entries[0].Path != "linked/track.wav" {
		t.Fatalf("linked dir %#v", linked.Entries)
	}
}

func TestAudioRange(t *testing.T) {
	root := t.TempDir()
	wav := wavBytes(16)
	mustWrite(t, filepath.Join(root, "a.wav"), wav)
	srv := httptest.NewServer(newLibraryHandler(root, newMemStore()))
	t.Cleanup(srv.Close)

	full, err := http.Get(srv.URL + "/v1/audio/a.wav")
	if err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(full.Body)
	full.Body.Close()
	if err != nil {
		t.Fatal(err)
	}
	if full.StatusCode != http.StatusOK {
		t.Fatalf("status %d", full.StatusCode)
	}
	if full.Header.Get("Accept-Ranges") != "bytes" {
		t.Fatalf("accept-ranges %q", full.Header.Get("Accept-Ranges"))
	}
	if string(body) != string(wav) {
		t.Fatalf("body len %d want %d", len(body), len(wav))
	}

	req, err := http.NewRequest(http.MethodGet, srv.URL+"/v1/audio/a.wav", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Range", "bytes=0-3")
	ranged, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	part, err := io.ReadAll(ranged.Body)
	ranged.Body.Close()
	if err != nil {
		t.Fatal(err)
	}
	if ranged.StatusCode != http.StatusPartialContent {
		t.Fatalf("range status %d", ranged.StatusCode)
	}
	if ranged.Header.Get("Accept-Ranges") != "bytes" {
		t.Fatalf("range accept %q", ranged.Header.Get("Accept-Ranges"))
	}
	wantRange := "bytes 0-3/" + itoa(len(wav))
	if ranged.Header.Get("Content-Range") != wantRange {
		t.Fatalf("content-range %q want %q", ranged.Header.Get("Content-Range"), wantRange)
	}
	if string(part) != string(wav[:4]) {
		t.Fatalf("range body %q", part)
	}
}

func fileEntry(name, path string, size int64) libraryEntry {
	return libraryEntry{Name: name, Path: path, Kind: kindFile, SizeBytes: &size}
}

func getJSON(t *testing.T, url string) libraryList {
	t.Helper()
	res, err := http.Get(url)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		t.Fatalf("%s status %d", url, res.StatusCode)
	}
	var body libraryList
	if err := json.NewDecoder(res.Body).Decode(&body); err != nil {
		t.Fatal(err)
	}
	return body
}

func rawStatus(t *testing.T, srv *httptest.Server, reqLine string) int {
	t.Helper()
	conn, err := net.Dial("tcp", srv.Listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := io.WriteString(conn, reqLine+"\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"); err != nil {
		t.Fatal(err)
	}
	res, err := http.ReadResponse(bufio.NewReader(conn), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	_, _ = io.Copy(io.Discard, res.Body)
	return res.StatusCode
}

func mustMkdir(t *testing.T, path string) {
	t.Helper()
	if err := os.MkdirAll(path, 0o755); err != nil {
		t.Fatal(err)
	}
}

func mustWrite(t *testing.T, path string, body []byte) {
	t.Helper()
	if err := os.WriteFile(path, body, 0o644); err != nil {
		t.Fatal(err)
	}
}

func wavBytes(samples int) []byte {
	dataLen := samples * 2
	buf := make([]byte, 44+dataLen)
	copy(buf[0:], "RIFF")
	binary.LittleEndian.PutUint32(buf[4:], uint32(36+dataLen))
	copy(buf[8:], "WAVE")
	copy(buf[12:], "fmt ")
	binary.LittleEndian.PutUint32(buf[16:], 16)
	binary.LittleEndian.PutUint16(buf[20:], 1)
	binary.LittleEndian.PutUint16(buf[22:], 1)
	binary.LittleEndian.PutUint32(buf[24:], 8000)
	binary.LittleEndian.PutUint32(buf[28:], 16000)
	binary.LittleEndian.PutUint16(buf[32:], 2)
	binary.LittleEndian.PutUint16(buf[34:], 16)
	copy(buf[36:], "data")
	binary.LittleEndian.PutUint32(buf[40:], uint32(dataLen))
	return buf
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	var digits [20]byte
	i := len(digits)
	for n > 0 {
		i--
		digits[i] = byte('0' + n%10)
		n /= 10
	}
	return string(digits[i:])
}
