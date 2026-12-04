package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"io"
	"net/http"
	"path"
)

// Separate from the catalog so older clients saving playlists cannot erase order.
type libraryOrder struct {
	Mode  string   `json:"mode"`
	Paths []string `json:"paths"`
}

type libraryOrderStore interface {
	LoadLibraryOrder(context.Context, string, string) (libraryOrder, error)
	SaveLibraryOrder(context.Context, string, string, libraryOrder) error
}

func defaultLibraryOrder() libraryOrder {
	return libraryOrder{Mode: "nameAsc", Paths: []string{}}
}

func validLibraryOrder(dir string, order libraryOrder) bool {
	switch order.Mode {
	case "nameAsc", "nameDesc", "naturalAsc", "naturalDesc", "manual":
	default:
		return false
	}
	if order.Paths == nil || len(order.Paths) > 10000 {
		return false
	}
	seen := map[string]bool{}
	for _, item := range order.Paths {
		rel, err := parseRel(item)
		parent := path.Dir(rel)
		if parent == "." {
			parent = ""
		}
		if err != nil || rel == "" || rel != item || len(rel) > maxTrackPath || hidden(rel) || parent != dir || seen[rel] {
			return false
		}
		seen[rel] = true
	}
	return true
}

func (h *libraryHandler) serveLibraryOrder(w http.ResponseWriter, r *http.Request) {
	owner, status := h.resolveOwner(r)
	if status != 0 {
		http.Error(w, "unauthorized or bad device", status)
		return
	}
	dir, err := parseRel(r.URL.Query().Get("path"))
	if err != nil || len(dir) > maxTrackPath || hidden(dir) {
		http.Error(w, "bad path", 400)
		return
	}
	store, ok := h.store.(libraryOrderStore)
	if !ok {
		http.Error(w, "store", 500)
		return
	}
	switch r.Method {
	case http.MethodGet:
		order, err := store.LoadLibraryOrder(r.Context(), owner, dir)
		if err != nil {
			http.Error(w, "store", 500)
			return
		}
		writeJSON(w, 200, order)
	case http.MethodPut:
		dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxCatalogBody))
		dec.DisallowUnknownFields()
		var order libraryOrder
		if dec.Decode(&order) != nil || dec.Decode(&struct{}{}) != io.EOF || !validLibraryOrder(dir, order) {
			http.Error(w, "bad order", 400)
			return
		}
		if err := store.SaveLibraryOrder(r.Context(), owner, dir, order); err != nil {
			http.Error(w, "store", 500)
			return
		}
		writeJSON(w, 200, order)
	default:
		http.Error(w, "method not allowed", 405)
	}
}

func createLibraryOrderTable(ctx context.Context, db *sql.DB) error {
	_, err := db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS library_orders (
  owner VARCHAR(160) CHARACTER SET ascii COLLATE ascii_bin NOT NULL,
  directory VARBINARY(2048) NOT NULL,
  preference MEDIUMTEXT NOT NULL,
  PRIMARY KEY (owner, directory)
 ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4`)
	return err
}

func (s *mysqlStore) LoadLibraryOrder(ctx context.Context, owner, dir string) (libraryOrder, error) {
	var raw string
	err := s.db.QueryRowContext(ctx, `SELECT preference FROM library_orders WHERE owner = ? AND directory = ?`, owner, dir).Scan(&raw)
	if err == sql.ErrNoRows {
		return defaultLibraryOrder(), nil
	}
	if err != nil {
		return libraryOrder{}, err
	}
	var order libraryOrder
	err = json.Unmarshal([]byte(raw), &order)
	return order, err
}

func (s *mysqlStore) SaveLibraryOrder(ctx context.Context, owner, dir string, order libraryOrder) error {
	raw, err := json.Marshal(order)
	if err != nil {
		return err
	}
	_, err = s.db.ExecContext(ctx, `INSERT INTO library_orders (owner, directory, preference) VALUES (?, ?, ?)
 ON DUPLICATE KEY UPDATE preference = VALUES(preference)`, owner, dir, string(raw))
	return err
}
