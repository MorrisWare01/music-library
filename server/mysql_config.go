package main

import (
	"fmt"
	"net"
	"strconv"
	"strings"
	"time"

	"github.com/go-sql-driver/mysql"
)

type mysqlSettings struct {
	Host     string
	Port     string
	User     string
	Password string
	Database string
	TLS      string
}

func mysqlSettingsFromEnv(lookup func(string) (string, bool)) (mysqlSettings, error) {
	host, ok := lookup("MYSQL_HOST")
	if !ok || strings.TrimSpace(host) == "" {
		return mysqlSettings{}, fmt.Errorf("mysql config: MYSQL_HOST is required")
	}
	host = strings.TrimSpace(host)
	if !validMySQLHost(host) {
		return mysqlSettings{}, fmt.Errorf("mysql config: MYSQL_HOST is invalid")
	}

	port := "3306"
	if raw, exists := lookup("MYSQL_PORT"); exists && strings.TrimSpace(raw) != "" {
		parsed, err := strconv.Atoi(strings.TrimSpace(raw))
		if err != nil || parsed < 1 || parsed > 65535 {
			return mysqlSettings{}, fmt.Errorf("mysql config: MYSQL_PORT is invalid")
		}
		port = strconv.Itoa(parsed)
	}

	user, ok := lookup("MYSQL_USER")
	if !ok || strings.TrimSpace(user) == "" || !validMySQLUser(strings.TrimSpace(user)) {
		return mysqlSettings{}, fmt.Errorf("mysql config: MYSQL_USER is required")
	}
	user = strings.TrimSpace(user)

	password, ok := lookup("MYSQL_PASSWORD")
	if !ok {
		return mysqlSettings{}, fmt.Errorf("mysql config: MYSQL_PASSWORD is required")
	}
	if strings.ContainsAny(password, "\r\n\x00") || len(password) > 256 {
		return mysqlSettings{}, fmt.Errorf("mysql config: MYSQL_PASSWORD is invalid")
	}

	database, ok := lookup("MYSQL_DATABASE")
	if !ok || !validMySQLDatabase(strings.TrimSpace(database)) {
		return mysqlSettings{}, fmt.Errorf("mysql config: MYSQL_DATABASE is required")
	}
	database = strings.TrimSpace(database)

	tlsMode := "false"
	if raw, exists := lookup("MYSQL_TLS"); exists && strings.TrimSpace(raw) != "" {
		tlsMode = strings.ToLower(strings.TrimSpace(raw))
	}
	switch tlsMode {
	case "false", "true", "skip-verify", "preferred":
	default:
		return mysqlSettings{}, fmt.Errorf("mysql config: MYSQL_TLS is invalid")
	}

	return mysqlSettings{
		Host:     host,
		Port:     port,
		User:     user,
		Password: password,
		Database: database,
		TLS:      tlsMode,
	}, nil
}

func (s mysqlSettings) addr() string {
	return net.JoinHostPort(s.Host, s.Port)
}

func (s mysqlSettings) dsn() string {
	cfg := mysql.Config{
		User:                 s.User,
		Passwd:               s.Password,
		Net:                  "tcp",
		Addr:                 s.addr(),
		DBName:               s.Database,
		ParseTime:            true,
		Collation:            "utf8mb4_unicode_ci",
		Loc:                  time.UTC,
		Timeout:              5 * time.Second,
		ReadTimeout:          10 * time.Second,
		WriteTimeout:         10 * time.Second,
		TLSConfig:            s.TLS,
		AllowNativePasswords: true,
		Params: map[string]string{
			"charset": "utf8mb4",
		},
	}
	return cfg.FormatDSN()
}

func validMySQLHost(host string) bool {
	if net.ParseIP(host) != nil {
		return true
	}
	if host == "" || len(host) > 253 {
		return false
	}
	for _, label := range strings.Split(host, ".") {
		if len(label) == 0 || len(label) > 63 {
			return false
		}
		for i := 0; i < len(label); i++ {
			c := label[i]
			switch {
			case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9':
			case c == '-' && i > 0 && i < len(label)-1:
			default:
				return false
			}
		}
	}
	return true
}

func validMySQLUser(user string) bool {
	if user == "" || len(user) > 80 {
		return false
	}
	for i := 0; i < len(user); i++ {
		c := user[i]
		switch {
		case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9':
		case c == '_' || c == '-' || c == '.' || c == '@':
		default:
			return false
		}
	}
	return true
}

func validMySQLDatabase(name string) bool {
	if name == "" || len(name) > 64 {
		return false
	}
	for i := 0; i < len(name); i++ {
		c := name[i]
		switch {
		case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9', c == '_':
		default:
			return false
		}
	}
	return true
}
