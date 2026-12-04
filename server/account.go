package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"golang.org/x/crypto/bcrypt"
)

const (
	sessionLifetime = 30 * 24 * time.Hour
	legacyOwner     = "legacy"
	maxAccountBody  = 4 << 10
)

var (
	errBadAccount    = errors.New("bad account")
	errBadDevice     = errors.New("bad device")
	errAccountExists = errors.New("account exists")
	errUnauthorized  = errors.New("unauthorized")
	errNotFound      = errors.New("not found")

	deviceIDPattern  = regexp.MustCompile(`^[A-Za-z0-9-]{8,128}$`)
	accountIDPattern = regexp.MustCompile(`^[a-f0-9]{32}$`)
	tokenPattern     = regexp.MustCompile(`^[a-f0-9]{64}$`)
	dummyPassword    []byte
)

func init() {
	hash, err := bcrypt.GenerateFromPassword([]byte("missing-user-password"), bcrypt.DefaultCost)
	if err != nil {
		panic(err)
	}
	dummyPassword = hash
}

type accountRecord struct {
	ID           string
	Username     string
	PasswordHash string
}

type sessionRecord struct {
	TokenHash string
	AccountID string
	ExpiresAt time.Time
}

type account struct {
	ID       string `json:"id"`
	Username string `json:"username"`
}

type sessionResponse struct {
	Token   string  `json:"token"`
	Account account `json:"account"`
}

type credentials struct {
	Username string `json:"username"`
	Password string `json:"password"`
}

func deviceOwner(id string) (string, error) {
	if !deviceIDPattern.MatchString(id) {
		return "", errBadDevice
	}
	return "device:" + id, nil
}

func accountOwner(id string) string {
	return "account:" + id
}

func knownOwner(owner string) bool {
	if owner == legacyOwner {
		return true
	}
	if rest, ok := strings.CutPrefix(owner, "device:"); ok {
		return deviceIDPattern.MatchString(rest)
	}
	if rest, ok := strings.CutPrefix(owner, "account:"); ok {
		return accountIDPattern.MatchString(rest)
	}
	return false
}

func (h *libraryHandler) resolveOwner(r *http.Request) (string, int) {
	if r.Header.Get("Authorization") != "" {
		token, ok := bearerToken(r)
		if !ok {
			return "", http.StatusUnauthorized
		}
		found, err := h.accountForToken(r.Context(), token)
		if err != nil {
			return "", http.StatusUnauthorized
		}
		return accountOwner(found.ID), 0
	}
	owner, err := deviceOwner(strings.TrimSpace(r.Header.Get("X-Device-Id")))
	if err != nil {
		return "", http.StatusBadRequest
	}
	return owner, 0
}

func bearerToken(r *http.Request) (string, bool) {
	header := r.Header.Get("Authorization")
	const prefix = "Bearer "
	if len(header) <= len(prefix) || !strings.EqualFold(header[:len(prefix)], prefix) {
		return "", false
	}
	token := strings.TrimSpace(header[len(prefix):])
	if !tokenPattern.MatchString(token) {
		return "", false
	}
	return token, true
}

func tokenHash(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

func (h *libraryHandler) serveAccounts(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	creds, err := decodeCredentials(r.Body)
	if err != nil {
		http.Error(w, "bad account", http.StatusBadRequest)
		return
	}
	session, err := h.register(r.Context(), creds)
	if err != nil {
		writeAccountErr(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, session)
}

func (h *libraryHandler) serveSession(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodPost:
		creds, err := decodeCredentials(r.Body)
		if err != nil {
			http.Error(w, "bad account", http.StatusBadRequest)
			return
		}
		session, err := h.login(r.Context(), creds)
		if err != nil {
			writeAccountErr(w, err)
			return
		}
		writeJSON(w, http.StatusOK, session)
	case http.MethodDelete:
		token, ok := bearerToken(r)
		if !ok {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		if err := h.store.DeleteSession(r.Context(), tokenHash(token)); err != nil {
			log.Printf("session delete: %v", err)
			http.Error(w, "store", http.StatusInternalServerError)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	default:
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	}
}

func (h *libraryHandler) register(ctx context.Context, creds credentials) (sessionResponse, error) {
	username, password, err := normalizeCredentials(creds)
	if err != nil {
		return sessionResponse{}, err
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
	if err != nil {
		return sessionResponse{}, err
	}
	id, err := randomHex(16)
	if err != nil {
		return sessionResponse{}, err
	}
	record := accountRecord{ID: id, Username: username, PasswordHash: string(hash)}
	if err := h.store.InsertAccount(ctx, record); err != nil {
		return sessionResponse{}, err
	}
	return h.openSession(ctx, record)
}

func (h *libraryHandler) login(ctx context.Context, creds credentials) (sessionResponse, error) {
	username, password, err := normalizeCredentials(creds)
	if err != nil {
		return sessionResponse{}, err
	}
	record, err := h.store.FindAccountByUsername(ctx, username)
	if err != nil {
		if errors.Is(err, errNotFound) {
			_ = bcrypt.CompareHashAndPassword(dummyPassword, []byte(password))
			return sessionResponse{}, errUnauthorized
		}
		return sessionResponse{}, err
	}
	if bcrypt.CompareHashAndPassword([]byte(record.PasswordHash), []byte(password)) != nil {
		return sessionResponse{}, errUnauthorized
	}
	return h.openSession(ctx, record)
}

func (h *libraryHandler) openSession(ctx context.Context, record accountRecord) (sessionResponse, error) {
	token, err := randomHex(32)
	if err != nil {
		return sessionResponse{}, err
	}
	session := sessionRecord{
		TokenHash: tokenHash(token),
		AccountID: record.ID,
		ExpiresAt: time.Now().UTC().Add(sessionLifetime),
	}
	if err := h.store.InsertSession(ctx, session); err != nil {
		return sessionResponse{}, err
	}
	return sessionResponse{
		Token:   token,
		Account: account{ID: record.ID, Username: record.Username},
	}, nil
}

func (h *libraryHandler) accountForToken(ctx context.Context, token string) (account, error) {
	hash := tokenHash(token)
	session, record, err := h.store.FindSession(ctx, hash)
	if err != nil {
		if errors.Is(err, errNotFound) {
			return account{}, errUnauthorized
		}
		return account{}, err
	}
	if !time.Now().Before(session.ExpiresAt) {
		_ = h.store.DeleteSession(ctx, hash)
		return account{}, errUnauthorized
	}
	return account{ID: record.ID, Username: record.Username}, nil
}

func decodeCredentials(body io.Reader) (credentials, error) {
	dec := json.NewDecoder(io.LimitReader(body, maxAccountBody))
	dec.DisallowUnknownFields()
	var creds credentials
	if err := dec.Decode(&creds); err != nil {
		return credentials{}, errBadAccount
	}
	if dec.Decode(&struct{}{}) != io.EOF {
		return credentials{}, errBadAccount
	}
	return creds, nil
}

func normalizeCredentials(creds credentials) (string, string, error) {
	username, err := normalizeUsername(creds.Username)
	if err != nil {
		return "", "", err
	}
	password, err := normalizePassword(creds.Password)
	if err != nil {
		return "", "", err
	}
	return username, password, nil
}

func normalizeUsername(raw string) (string, error) {
	name := strings.TrimSpace(raw)
	length := utf8.RuneCountInString(name)
	if length < 2 || length > 32 {
		return "", errBadAccount
	}
	for _, r := range name {
		if unicode.IsSpace(r) || unicode.IsControl(r) {
			return "", errBadAccount
		}
	}
	return name, nil
}

func normalizePassword(raw string) (string, error) {
	if strings.ContainsRune(raw, 0) || len(raw) < 8 || len(raw) > 72 {
		return "", errBadAccount
	}
	return raw, nil
}

func randomHex(n int) (string, error) {
	buf := make([]byte, n)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	return hex.EncodeToString(buf), nil
}

func writeAccountErr(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, errBadAccount), errors.Is(err, errBadDevice):
		http.Error(w, "bad account", http.StatusBadRequest)
	case errors.Is(err, errAccountExists):
		http.Error(w, "exists", http.StatusConflict)
	case errors.Is(err, errUnauthorized):
		http.Error(w, "unauthorized", http.StatusUnauthorized)
	default:
		log.Printf("account: %v", err)
		http.Error(w, "store", http.StatusInternalServerError)
	}
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	enc := json.NewEncoder(w)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(body)
}
