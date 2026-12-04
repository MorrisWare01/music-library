package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

type orderMemStore struct {
	*memStore
	orders map[string]libraryOrder
}

func (m *orderMemStore) LoadLibraryOrder(_ context.Context, owner, dir string) (libraryOrder, error) {
	if order, ok := m.orders[owner+"/"+dir]; ok {
		return order, nil
	}
	return defaultLibraryOrder(), nil
}
func (m *orderMemStore) SaveLibraryOrder(_ context.Context, owner, dir string, order libraryOrder) error {
	m.orders[owner+"/"+dir] = order
	return nil
}

func TestLibraryOrderIsolation(t *testing.T) {
	store := &orderMemStore{memStore: newMemStore(), orders: map[string]libraryOrder{}}
	h := newLibraryHandler(t.TempDir(), store)
	request := func(method, dir, device, body string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "/v1/library-order?path="+dir, strings.NewReader(body))
		if device != "" {
			r.Header.Set("X-Device-Id", device)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	body := `{"mode":"manual","paths":["album/10.mp3","album/2.mp3","album/folder"]}`
	if w := request("PUT", "album", "device-0001", body); w.Code != http.StatusOK {
		t.Fatal(w.Code, w.Body.String())
	}
	for _, item := range []struct{ device, dir, mode string }{
		{"device-0001", "album", "manual"},
		{"device-0002", "album", "nameAsc"},
		{"device-0001", "other", "nameAsc"},
	} {
		w := request("GET", item.dir, item.device, "")
		var order libraryOrder
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &order) != nil || order.Mode != item.mode {
			t.Fatal(w.Code, w.Body.String())
		}
	}
	if w := request("GET", "album", "", ""); w.Code != 400 {
		t.Fatal(w.Code)
	}
	// Invalid authorization must never fall back to the supplied guest identity.
	r := httptest.NewRequest("GET", "/v1/library-order", nil)
	r.Header.Set("Authorization", "Bearer invalid")
	r.Header.Set("X-Device-Id", "device-0001")
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	if w.Code != 401 {
		t.Fatal(w.Code)
	}
}

func TestLibraryOrderAccountsAcrossDevices(t *testing.T) {
	store := &orderMemStore{memStore: newMemStore(), orders: map[string]libraryOrder{}}
	h := &libraryHandler{root: t.TempDir(), store: store}
	a, err := h.register(context.Background(), credentials{Username: "alice", Password: "password1"})
	if err != nil {
		t.Fatal(err)
	}
	b, err := h.register(context.Background(), credentials{Username: "bob", Password: "password2"})
	if err != nil {
		t.Fatal(err)
	}
	request := func(method, token, device, body string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "/v1/library-order", strings.NewReader(body))
		r.Header.Set("Authorization", "Bearer "+token)
		r.Header.Set("X-Device-Id", device)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	w := request("PUT", a.Token, "device-0001", `{"mode":"naturalDesc","paths":[]}`)
	if w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	for _, item := range []struct{ token, mode string }{{a.Token, "naturalDesc"}, {b.Token, "nameAsc"}} {
		w := request("GET", item.token, "device-0002", "")
		var order libraryOrder
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &order) != nil || order.Mode != item.mode {
			t.Fatal(w.Code, w.Body.String())
		}
	}
}

func TestLibraryOrderValidation(t *testing.T) {
	for _, body := range []string{
		`{"mode":"unknown","paths":[]}`,
		`{"mode":"manual","paths":null}`,
		`{"mode":"manual","paths":["../a.mp3"]}`,
		`{"mode":"manual","paths":["other/a.mp3"]}`,
		`{"mode":"manual","paths":["album/a.mp3","album/a.mp3"]}`,
		`{"mode":"manual","paths":["album/.hidden"]}`,
		`{"mode":"manual","paths":[],"extra":true}`,
		`{"mode":"manual","paths":[]} {}`,
	} {
		h := newLibraryHandler(t.TempDir(), &orderMemStore{memStore: newMemStore(), orders: map[string]libraryOrder{}})
		r := httptest.NewRequest("PUT", "/v1/library-order?path=album", strings.NewReader(body))
		r.Header.Set("X-Device-Id", "device-0001")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != 400 {
			t.Errorf("%s: %d", body, w.Code)
		}
	}
}
