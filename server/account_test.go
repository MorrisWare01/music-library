package main

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestGuestCatalogsStayOnDeviceUntilLogin(t *testing.T) {
	store := newMemStore()
	srv := httptest.NewServer(newLibraryHandler(t.TempDir(), store))
	t.Cleanup(srv.Close)

	guest := map[string]string{"X-Device-Id": guestDevice}
	other := map[string]string{"X-Device-Id": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"}
	guestBody := `{"likes":["guest.mp3"],"playlists":[]}`
	if status := putCatalog(t, srv.URL+"/v1/state", guestBody, guest); status != http.StatusOK {
		t.Fatalf("guest put %d", status)
	}
	if status := putCatalog(t, srv.URL+"/v1/state", `{"likes":["other.mp3"],"playlists":[]}`, other); status != http.StatusOK {
		t.Fatalf("other put %d", status)
	}
	if got := getCatalog(t, srv.URL+"/v1/state", guest); len(got.Likes) != 1 || got.Likes[0] != "guest.mp3" {
		t.Fatalf("guest catalog %#v", got.Likes)
	}

	status, session := postSession(t, srv.URL+"/v1/accounts", "ada", "password1")
	if status != http.StatusCreated || session.Token == "" || session.Account.Username != "ada" || session.Account.ID == "" {
		t.Fatalf("register %d %#v", status, session)
	}
	account := map[string]string{
		"Authorization": "Bearer " + session.Token,
		"X-Device-Id":   guestDevice,
	}
	if got := getCatalog(t, srv.URL+"/v1/state", account); len(got.Likes) != 0 || len(got.Playlists) != 0 {
		t.Fatalf("new account catalog %#v", got)
	}
	if status := putCatalog(t, srv.URL+"/v1/state", `{"likes":["account.flac"],"playlists":[{"id":"night","name":"晚间","tracks":["account.flac"]}]}`, account); status != http.StatusOK {
		t.Fatalf("account put %d", status)
	}
	if got := getCatalog(t, srv.URL+"/v1/state", guest); len(got.Likes) != 1 || got.Likes[0] != "guest.mp3" {
		t.Fatalf("guest catalog after login %#v", got.Likes)
	}
	got := getCatalog(t, srv.URL+"/v1/state", account)
	if len(got.Likes) != 1 || got.Likes[0] != "account.flac" || len(got.Playlists) != 1 || got.Playlists[0].Name != "晚间" {
		t.Fatalf("account catalog %#v", got)
	}

	status, again := postSession(t, srv.URL+"/v1/session", "ada", "password1")
	if status != http.StatusOK || again.Account.ID != session.Account.ID {
		t.Fatalf("login %d %#v", status, again)
	}
	loggedIn := map[string]string{"Authorization": "Bearer " + again.Token}
	if got := getCatalog(t, srv.URL+"/v1/state", loggedIn); len(got.Likes) != 1 || got.Likes[0] != "account.flac" {
		t.Fatalf("login catalog %#v", got.Likes)
	}

	res, _ := doJSON(t, http.MethodDelete, srv.URL+"/v1/session", "", loggedIn)
	if res.StatusCode != http.StatusNoContent {
		t.Fatalf("logout %d", res.StatusCode)
	}
	res, _ = doJSON(t, http.MethodGet, srv.URL+"/v1/state", "", loggedIn)
	if res.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expired token %d", res.StatusCode)
	}
	if got := getCatalog(t, srv.URL+"/v1/state", guest); len(got.Likes) != 1 || got.Likes[0] != "guest.mp3" {
		t.Fatalf("guest catalog after logout %#v", got.Likes)
	}

	if status, _ := postSession(t, srv.URL+"/v1/accounts", "ada", "password1"); status != http.StatusConflict {
		t.Fatalf("duplicate %d", status)
	}
	if status, _ := postSession(t, srv.URL+"/v1/session", "ada", "nope1234"); status != http.StatusUnauthorized {
		t.Fatalf("bad password %d", status)
	}
	if status, _ := postSession(t, srv.URL+"/v1/session", "ab", "short"); status != http.StatusBadRequest {
		t.Fatalf("short password %d", status)
	}
	bad := map[string]string{"Authorization": "Bearer nope", "X-Device-Id": guestDevice}
	res, _ = doJSON(t, http.MethodGet, srv.URL+"/v1/state", "", bad)
	if res.StatusCode != http.StatusUnauthorized {
		t.Fatalf("bad bearer fell through %d", res.StatusCode)
	}
}

func postSession(t *testing.T, url, username, password string) (int, sessionResponse) {
	t.Helper()
	res, payload := doJSON(t, http.MethodPost, url, fmt.Sprintf(`{"username":%q,"password":%q}`, username, password), nil)
	if res.StatusCode != http.StatusCreated && res.StatusCode != http.StatusOK {
		return res.StatusCode, sessionResponse{}
	}
	var session sessionResponse
	if err := json.Unmarshal(payload, &session); err != nil {
		t.Fatal(err)
	}
	return res.StatusCode, session
}
