package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestImportMySQLEnv(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, ".env")
	body := "# comment\nMYSQL_HOST=db.example.com\nMYSQL_PASSWORD=\"secret\"\nOTHER=ignored\n"
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("MYSQL_HOST", "already.example.com")
	restore := unsetEnv(t, "MYSQL_PASSWORD")
	defer restore()
	restoreOther := unsetEnv(t, "OTHER")
	defer restoreOther()
	importMySQLEnv(path)
	if os.Getenv("MYSQL_HOST") != "already.example.com" {
		t.Fatalf("host overridden: %s", os.Getenv("MYSQL_HOST"))
	}
	if os.Getenv("MYSQL_PASSWORD") != "secret" {
		t.Fatalf("password %q", os.Getenv("MYSQL_PASSWORD"))
	}
	if os.Getenv("OTHER") != "" {
		t.Fatalf("imported non-mysql key %q", os.Getenv("OTHER"))
	}
}

func unsetEnv(t *testing.T, key string) func() {
	t.Helper()
	prev, had := os.LookupEnv(key)
	if err := os.Unsetenv(key); err != nil {
		t.Fatal(err)
	}
	return func() {
		if had {
			_ = os.Setenv(key, prev)
			return
		}
		_ = os.Unsetenv(key)
	}
}
