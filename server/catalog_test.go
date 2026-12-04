package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
)

type memStore struct {
	mu       sync.Mutex
	catalogs map[string]catalog
	accounts []accountRecord
	sessions []sessionRecord
	err      error
}

func newMemStore() *memStore {
	return &memStore{catalogs: map[string]catalog{}}
}

func (m *memStore) Load(_ context.Context, owner string) (catalog, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.err != nil {
		return catalog{}, m.err
	}
	state, ok := m.catalogs[owner]
	if !ok {
		return emptyCatalog(), nil
	}
	return state, nil
}

func (m *memStore) Save(_ context.Context, owner string, state catalog) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.err != nil {
		return m.err
	}
	m.catalogs[owner] = state
	return nil
}

func (m *memStore) InsertAccount(_ context.Context, record accountRecord) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.err != nil {
		return m.err
	}
	for _, item := range m.accounts {
		if item.Username == record.Username {
			return errAccountExists
		}
	}
	m.accounts = append(m.accounts, record)
	return nil
}

func (m *memStore) FindAccountByUsername(_ context.Context, username string) (accountRecord, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.err != nil {
		return accountRecord{}, m.err
	}
	for _, item := range m.accounts {
		if item.Username == username {
			return item, nil
		}
	}
	return accountRecord{}, errNotFound
}

func (m *memStore) InsertSession(_ context.Context, session sessionRecord) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.err != nil {
		return m.err
	}
	m.sessions = append(m.sessions, session)
	return nil
}

func (m *memStore) FindSession(_ context.Context, hash string) (sessionRecord, accountRecord, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.err != nil {
		return sessionRecord{}, accountRecord{}, m.err
	}
	for _, session := range m.sessions {
		if session.TokenHash != hash {
			continue
		}
		for _, item := range m.accounts {
			if item.ID == session.AccountID {
				return session, item, nil
			}
		}
		return sessionRecord{}, accountRecord{}, errNotFound
	}
	return sessionRecord{}, accountRecord{}, errNotFound
}

func (m *memStore) DeleteSession(_ context.Context, hash string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.err != nil {
		return m.err
	}
	next := m.sessions[:0]
	for _, session := range m.sessions {
		if session.TokenHash != hash {
			next = append(next, session)
		}
	}
	m.sessions = next
	return nil
}

func TestCatalogRoundTrip(t *testing.T) {
	store := newMemStore()
	srv := httptest.NewServer(newLibraryHandler(t.TempDir(), store))
	t.Cleanup(srv.Close)

	device := map[string]string{"X-Device-Id": guestDevice}
	body := `{"likes":["a.mp3","dir/b.flac"],"playlists":[{"id":"night","name":"晚间","tracks":["dir/b.flac"]}]}`
	if status := putCatalog(t, srv.URL+"/v1/state", body, device); status != http.StatusOK {
		t.Fatalf("put %d", status)
	}
	got := getCatalog(t, srv.URL+"/v1/state", device)
	if len(got.Likes) != 2 || got.Likes[0] != "a.mp3" || got.Likes[1] != "dir/b.flac" {
		t.Fatalf("likes %#v", got.Likes)
	}
	if len(got.Playlists) != 1 || got.Playlists[0].ID != "night" || got.Playlists[0].Name != "晚间" {
		t.Fatalf("playlists %#v", got.Playlists)
	}
	if len(got.Playlists[0].Tracks) != 1 || got.Playlists[0].Tracks[0] != "dir/b.flac" {
		t.Fatalf("tracks %#v", got.Playlists[0].Tracks)
	}

	if status := putCatalog(t, srv.URL+"/v1/state", `{"likes":["../x.mp3"],"playlists":[]}`, device); status != http.StatusBadRequest {
		t.Fatalf("bad path %d", status)
	}
	if status := putCatalog(t, srv.URL+"/v1/state", `{"likes":[],"playlists":[{"id":"liked","name":"其他","tracks":[]}]}`, device); status != http.StatusBadRequest {
		t.Fatalf("reserved %d", status)
	}
	if status := putCatalog(t, srv.URL+"/v1/state", body, nil); status != http.StatusBadRequest {
		t.Fatalf("missing device %d", status)
	}
	saved := store.catalogs["device:"+guestDevice]
	if len(saved.Likes) != 2 {
		t.Fatalf("rejected write changed store %#v", saved)
	}
}

const guestDevice = "11111111-2222-3333-4444-555555555555"

func putCatalog(t *testing.T, url, body string, header map[string]string) int {
	t.Helper()
	res, _ := doJSON(t, http.MethodPut, url, body, header)
	return res.StatusCode
}

func getCatalog(t *testing.T, url string, header map[string]string) catalog {
	t.Helper()
	res, payload := doJSON(t, http.MethodGet, url, "", header)
	if res.StatusCode != http.StatusOK {
		t.Fatalf("get %d %s", res.StatusCode, payload)
	}
	var got catalog
	if err := json.Unmarshal(payload, &got); err != nil {
		t.Fatal(err)
	}
	return got
}

func doJSON(t *testing.T, method, url, body string, header map[string]string) (*http.Response, []byte) {
	t.Helper()
	var reader io.Reader
	if body != "" {
		reader = strings.NewReader(body)
	}
	req, err := http.NewRequest(method, url, reader)
	if err != nil {
		t.Fatal(err)
	}
	if body != "" {
		req.Header.Set("Content-Type", "application/json")
	}
	for key, value := range header {
		req.Header.Set(key, value)
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	payload, err := io.ReadAll(res.Body)
	if err != nil {
		t.Fatal(err)
	}
	return res, payload
}
