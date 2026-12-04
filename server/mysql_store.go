package main

import (
	"context"
	"database/sql"
	"fmt"
	"strings"
	"time"

	_ "github.com/go-sql-driver/mysql"
)

type mysqlStore struct {
	db *sql.DB
}

func openMySQL(settings mysqlSettings) (*mysqlStore, error) {
	db, err := sql.Open("mysql", settings.dsn())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(8)
	db.SetMaxIdleConns(2)
	db.SetConnMaxLifetime(5 * time.Minute)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := db.PingContext(ctx); err != nil {
		_ = db.Close()
		return nil, fmt.Errorf("mysql ping %s/%s: %w", settings.addr(), settings.Database, err)
	}
	if err := migrateMySQL(ctx, db); err != nil {
		_ = db.Close()
		return nil, err
	}
	return &mysqlStore{db: db}, nil
}

func (s *mysqlStore) Close() error {
	return s.db.Close()
}

func migrateMySQL(ctx context.Context, db *sql.DB) error {
	if err := createLibraryOrderTable(ctx, db); err != nil {
		return fmt.Errorf("mysql migrate library order: %w", err)
	}
	if err := createAccountTables(ctx, db); err != nil {
		return err
	}
	if err := promoteCatalogV2(ctx, db); err != nil {
		return err
	}
	missingOwner, err := likesMissingOwner(ctx, db)
	if err != nil {
		return err
	}
	if missingOwner {
		if err := importLegacyCatalog(ctx, db); err != nil {
			return fmt.Errorf("mysql migrate: %w", err)
		}
	}
	return createCatalogTables(ctx, db)
}

func createCatalogTables(ctx context.Context, db *sql.DB) error {
	for _, statement := range catalogTableDDL("likes", "playlists", "playlist_tracks", true) {
		if _, err := db.ExecContext(ctx, statement); err != nil {
			return fmt.Errorf("mysql migrate: %w", err)
		}
	}
	return nil
}

func catalogTableDDL(likes, playlists, tracks string, ifNotExists bool) []string {
	create := "CREATE TABLE"
	if ifNotExists {
		create = "CREATE TABLE IF NOT EXISTS"
	}
	return []string{
		fmt.Sprintf(`%s %s (
			owner VARCHAR(160) NOT NULL,
			path VARCHAR(512) NOT NULL,
			position INT NOT NULL,
			PRIMARY KEY (owner, path)
		) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci`, create, likes),
		fmt.Sprintf(`%s %s (
			owner VARCHAR(160) NOT NULL,
			id VARCHAR(64) NOT NULL,
			name VARCHAR(191) NOT NULL,
			position INT NOT NULL,
			PRIMARY KEY (owner, id),
			UNIQUE KEY %s_name (owner, name)
		) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci`, create, playlists, playlists),
		fmt.Sprintf(`%s %s (
			owner VARCHAR(160) NOT NULL,
			playlist_id VARCHAR(64) NOT NULL,
			path VARCHAR(512) NOT NULL,
			position INT NOT NULL,
			PRIMARY KEY (owner, playlist_id, path),
			CONSTRAINT %s_playlist FOREIGN KEY (owner, playlist_id) REFERENCES %s (owner, id) ON DELETE CASCADE
		) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci`, create, tracks, tracks, playlists),
	}
}

func promoteCatalogV2(ctx context.Context, db *sql.DB) error {
	likes, err := tableExists(ctx, db, "likes")
	if err != nil || likes {
		return err
	}
	v2, err := tableExists(ctx, db, "likes_v2")
	if err != nil || !v2 {
		return err
	}
	_, err = db.ExecContext(ctx, `RENAME TABLE likes_v2 TO likes, playlists_v2 TO playlists, playlist_tracks_v2 TO playlist_tracks`)
	if err != nil {
		return fmt.Errorf("mysql migrate: %w", err)
	}
	return nil
}

func likesMissingOwner(ctx context.Context, db *sql.DB) (bool, error) {
	exists, err := tableExists(ctx, db, "likes")
	if err != nil || !exists {
		return false, err
	}
	owner, err := columnExists(ctx, db, "likes", "owner")
	if err != nil {
		return false, err
	}
	return !owner, nil
}

func tableExists(ctx context.Context, db *sql.DB, name string) (bool, error) {
	var count int
	err := db.QueryRowContext(ctx, `
		SELECT COUNT(*) FROM information_schema.tables
		WHERE table_schema = DATABASE() AND table_name = ?`, name).Scan(&count)
	if err != nil {
		return false, fmt.Errorf("mysql migrate: %w", err)
	}
	return count > 0, nil
}

func columnExists(ctx context.Context, db *sql.DB, table, column string) (bool, error) {
	var count int
	err := db.QueryRowContext(ctx, `
		SELECT COUNT(*) FROM information_schema.columns
		WHERE table_schema = DATABASE() AND table_name = ? AND column_name = ?`, table, column).Scan(&count)
	if err != nil {
		return false, fmt.Errorf("mysql migrate: %w", err)
	}
	return count > 0, nil
}

func importLegacyCatalog(ctx context.Context, db *sql.DB) error {
	for _, table := range []string{"playlist_tracks_v2", "playlists_v2", "likes_v2"} {
		if _, err := db.ExecContext(ctx, "DROP TABLE IF EXISTS "+table); err != nil {
			return err
		}
	}
	for _, statement := range catalogTableDDL("likes_v2", "playlists_v2", "playlist_tracks_v2", false) {
		if _, err := db.ExecContext(ctx, statement); err != nil {
			return err
		}
	}
	copies := []string{
		`INSERT INTO likes_v2 (owner, path, position) SELECT 'legacy', path, position FROM likes`,
		`INSERT INTO playlists_v2 (owner, id, name, position) SELECT 'legacy', id, name, position FROM playlists`,
		`INSERT INTO playlist_tracks_v2 (owner, playlist_id, path, position) SELECT 'legacy', playlist_id, path, position FROM playlist_tracks`,
	}
	for _, statement := range copies {
		if _, err := db.ExecContext(ctx, statement); err != nil {
			return err
		}
	}
	for _, table := range []string{"playlist_tracks", "playlists", "likes"} {
		if _, err := db.ExecContext(ctx, "DROP TABLE "+table); err != nil {
			return err
		}
	}
	_, err := db.ExecContext(ctx, `RENAME TABLE likes_v2 TO likes, playlists_v2 TO playlists, playlist_tracks_v2 TO playlist_tracks`)
	return err
}

func (s *mysqlStore) Load(ctx context.Context, owner string) (catalog, error) {
	if !knownOwner(owner) {
		return catalog{}, fmt.Errorf("owner")
	}
	state, err := s.loadOwner(ctx, owner)
	if err != nil || !catalogEmpty(state) || !strings.HasPrefix(owner, "device:") {
		return state, err
	}
	if err := s.claimLegacy(ctx, owner); err != nil {
		return catalog{}, err
	}
	return s.loadOwner(ctx, owner)
}

func catalogEmpty(state catalog) bool {
	return len(state.Likes) == 0 && len(state.Playlists) == 0
}

func (s *mysqlStore) loadOwner(ctx context.Context, owner string) (catalog, error) {
	state := emptyCatalog()
	likeRows, err := s.db.QueryContext(ctx, `SELECT path FROM likes WHERE owner = ? ORDER BY position, path`, owner)
	if err != nil {
		return catalog{}, err
	}
	defer likeRows.Close()
	for likeRows.Next() {
		var path string
		if err := likeRows.Scan(&path); err != nil {
			return catalog{}, err
		}
		state.Likes = append(state.Likes, path)
	}
	if err := likeRows.Err(); err != nil {
		return catalog{}, err
	}

	playlistRows, err := s.db.QueryContext(ctx, `SELECT id, name FROM playlists WHERE owner = ? ORDER BY position, id`, owner)
	if err != nil {
		return catalog{}, err
	}
	defer playlistRows.Close()
	index := map[string]int{}
	for playlistRows.Next() {
		var item catalogPlaylist
		if err := playlistRows.Scan(&item.ID, &item.Name); err != nil {
			return catalog{}, err
		}
		item.Tracks = []string{}
		index[item.ID] = len(state.Playlists)
		state.Playlists = append(state.Playlists, item)
	}
	if err := playlistRows.Err(); err != nil {
		return catalog{}, err
	}

	trackRows, err := s.db.QueryContext(ctx, `SELECT playlist_id, path FROM playlist_tracks WHERE owner = ? ORDER BY playlist_id, position, path`, owner)
	if err != nil {
		return catalog{}, err
	}
	defer trackRows.Close()
	for trackRows.Next() {
		var playlistID, path string
		if err := trackRows.Scan(&playlistID, &path); err != nil {
			return catalog{}, err
		}
		at, ok := index[playlistID]
		if !ok {
			continue
		}
		state.Playlists[at].Tracks = append(state.Playlists[at].Tracks, path)
	}
	if err := trackRows.Err(); err != nil {
		return catalog{}, err
	}
	return state, nil
}

func (s *mysqlStore) claimLegacy(ctx context.Context, owner string) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	deviceHas, err := ownerHasRows(ctx, tx, owner)
	if err != nil {
		return err
	}
	if deviceHas {
		return tx.Commit()
	}
	legacyHas, err := ownerHasRows(ctx, tx, legacyOwner)
	if err != nil {
		return err
	}
	if !legacyHas {
		return tx.Commit()
	}
	if _, err := tx.ExecContext(ctx, `
		INSERT INTO playlists (owner, id, name, position)
		SELECT ?, id, name, position FROM playlists WHERE owner = ?`, owner, legacyOwner); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `
		INSERT INTO playlist_tracks (owner, playlist_id, path, position)
		SELECT ?, playlist_id, path, position FROM playlist_tracks WHERE owner = ?`, owner, legacyOwner); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx, `
		INSERT INTO likes (owner, path, position)
		SELECT ?, path, position FROM likes WHERE owner = ?`, owner, legacyOwner); err != nil {
		return err
	}
	for _, statement := range []string{
		`DELETE FROM playlist_tracks WHERE owner = ?`,
		`DELETE FROM playlists WHERE owner = ?`,
		`DELETE FROM likes WHERE owner = ?`,
	} {
		if _, err := tx.ExecContext(ctx, statement, legacyOwner); err != nil {
			return err
		}
	}
	return tx.Commit()
}

func ownerHasRows(ctx context.Context, tx *sql.Tx, owner string) (bool, error) {
	likes, err := lockOwnerRows(ctx, tx, `SELECT path FROM likes WHERE owner = ? FOR UPDATE`, owner)
	if err != nil {
		return false, err
	}
	playlists, err := lockOwnerRows(ctx, tx, `SELECT id FROM playlists WHERE owner = ? FOR UPDATE`, owner)
	if err != nil {
		return false, err
	}
	return likes || playlists, nil
}

func lockOwnerRows(ctx context.Context, tx *sql.Tx, query, owner string) (bool, error) {
	rows, err := tx.QueryContext(ctx, query, owner)
	if err != nil {
		return false, err
	}
	defer rows.Close()
	has := false
	for rows.Next() {
		has = true
		var discard string
		if err := rows.Scan(&discard); err != nil {
			return false, err
		}
	}
	if err := rows.Err(); err != nil {
		return false, err
	}
	return has, nil
}

func (s *mysqlStore) Save(ctx context.Context, owner string, state catalog) error {
	if !knownOwner(owner) || owner == legacyOwner {
		return fmt.Errorf("owner")
	}
	normalized, err := normalizeCatalog(state)
	if err != nil {
		return err
	}
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	for _, statement := range []string{
		`DELETE FROM playlist_tracks WHERE owner = ?`,
		`DELETE FROM playlists WHERE owner = ?`,
		`DELETE FROM likes WHERE owner = ?`,
	} {
		if _, err := tx.ExecContext(ctx, statement, owner); err != nil {
			return err
		}
	}
	for i, path := range normalized.Likes {
		if _, err := tx.ExecContext(ctx, `INSERT INTO likes (owner, path, position) VALUES (?, ?, ?)`, owner, path, i); err != nil {
			return err
		}
	}
	for i, playlist := range normalized.Playlists {
		if _, err := tx.ExecContext(ctx, `INSERT INTO playlists (owner, id, name, position) VALUES (?, ?, ?, ?)`, owner, playlist.ID, playlist.Name, i); err != nil {
			return err
		}
		for j, path := range playlist.Tracks {
			if _, err := tx.ExecContext(ctx, `INSERT INTO playlist_tracks (owner, playlist_id, path, position) VALUES (?, ?, ?, ?)`, owner, playlist.ID, path, j); err != nil {
				return err
			}
		}
	}
	return tx.Commit()
}
