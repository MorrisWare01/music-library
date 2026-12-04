package main

import (
	"strings"
	"testing"
)

func TestMySQLSettingsFromEnv(t *testing.T) {
	env := map[string]string{
		"MYSQL_HOST":     "db.example.com",
		"MYSQL_USER":     "music",
		"MYSQL_PASSWORD": "s3cret",
		"MYSQL_DATABASE": "music",
		"MYSQL_TLS":      "true",
	}
	got, err := mysqlSettingsFromEnv(func(key string) (string, bool) {
		value, ok := env[key]
		return value, ok
	})
	if err != nil {
		t.Fatal(err)
	}
	if got.Port != "3306" || got.TLS != "true" {
		t.Fatalf("settings %#v", got)
	}
	dsn := got.dsn()
	if strings.Contains(dsn, "127.0.0.1") || strings.Contains(dsn, "localhost") {
		t.Fatalf("dsn must use the configured host: %s", dsn)
	}
	if !strings.Contains(dsn, "db.example.com:3306") || !strings.Contains(dsn, "/music") {
		t.Fatalf("dsn %s", dsn)
	}
}

func TestMySQLSettingsRejectsMissingRemoteConfig(t *testing.T) {
	_, err := mysqlSettingsFromEnv(func(string) (string, bool) { return "", false })
	if err == nil || !strings.Contains(err.Error(), "MYSQL_HOST") {
		t.Fatalf("err %v", err)
	}
	env := map[string]string{
		"MYSQL_HOST":     "db.example.com",
		"MYSQL_USER":     "music",
		"MYSQL_DATABASE": "music",
	}
	_, err = mysqlSettingsFromEnv(func(key string) (string, bool) {
		value, ok := env[key]
		return value, ok
	})
	if err == nil || !strings.Contains(err.Error(), "MYSQL_PASSWORD") {
		t.Fatalf("err %v", err)
	}
}
