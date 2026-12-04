package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"

	"github.com/go-sql-driver/mysql"
)

func createAccountTables(ctx context.Context, db *sql.DB) error {
	statements := []string{
		`CREATE TABLE IF NOT EXISTS accounts (
			id VARCHAR(32) NOT NULL,
			username VARCHAR(128) NOT NULL,
			password_hash VARCHAR(255) NOT NULL,
			PRIMARY KEY (id),
			UNIQUE KEY accounts_username (username)
		) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci`,
		`CREATE TABLE IF NOT EXISTS sessions (
			token_hash CHAR(64) NOT NULL,
			account_id VARCHAR(32) NOT NULL,
			expires_at DATETIME(6) NOT NULL,
			PRIMARY KEY (token_hash),
			KEY sessions_account (account_id),
			CONSTRAINT sessions_account FOREIGN KEY (account_id) REFERENCES accounts (id) ON DELETE CASCADE
		) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci`,
	}
	for _, statement := range statements {
		if _, err := db.ExecContext(ctx, statement); err != nil {
			return fmt.Errorf("mysql migrate: %w", err)
		}
	}
	return nil
}

func (s *mysqlStore) InsertAccount(ctx context.Context, record accountRecord) error {
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO accounts (id, username, password_hash) VALUES (?, ?, ?)`,
		record.ID, record.Username, record.PasswordHash)
	if err == nil {
		return nil
	}
	var mysqlErr *mysql.MySQLError
	if errors.As(err, &mysqlErr) && mysqlErr.Number == 1062 {
		return errAccountExists
	}
	return err
}

func (s *mysqlStore) FindAccountByUsername(ctx context.Context, username string) (accountRecord, error) {
	var record accountRecord
	err := s.db.QueryRowContext(ctx,
		`SELECT id, username, password_hash FROM accounts WHERE username = ?`, username).
		Scan(&record.ID, &record.Username, &record.PasswordHash)
	if errors.Is(err, sql.ErrNoRows) {
		return accountRecord{}, errNotFound
	}
	if err != nil {
		return accountRecord{}, err
	}
	return record, nil
}

func (s *mysqlStore) InsertSession(ctx context.Context, session sessionRecord) error {
	_, err := s.db.ExecContext(ctx,
		`INSERT INTO sessions (token_hash, account_id, expires_at) VALUES (?, ?, ?)`,
		session.TokenHash, session.AccountID, session.ExpiresAt.UTC())
	return err
}

func (s *mysqlStore) FindSession(ctx context.Context, hash string) (sessionRecord, accountRecord, error) {
	var session sessionRecord
	var record accountRecord
	err := s.db.QueryRowContext(ctx, `
		SELECT s.token_hash, s.account_id, s.expires_at, a.username
		FROM sessions s
		JOIN accounts a ON a.id = s.account_id
		WHERE s.token_hash = ?`, hash).
		Scan(&session.TokenHash, &session.AccountID, &session.ExpiresAt, &record.Username)
	if errors.Is(err, sql.ErrNoRows) {
		return sessionRecord{}, accountRecord{}, errNotFound
	}
	if err != nil {
		return sessionRecord{}, accountRecord{}, err
	}
	record.ID = session.AccountID
	return session, record, nil
}

func (s *mysqlStore) DeleteSession(ctx context.Context, hash string) error {
	_, err := s.db.ExecContext(ctx, `DELETE FROM sessions WHERE token_hash = ?`, hash)
	return err
}
