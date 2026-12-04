package main

import (
	"bufio"
	"os"
	"strings"
)

// importMySQLEnv loads MYSQL_* keys from dotenv files into the process
// environment. Variables already set are left alone. Missing files are skipped.
func importMySQLEnv(paths ...string) {
	for _, path := range paths {
		values, err := parseDotEnv(path)
		if err != nil {
			continue
		}
		for key, value := range values {
			if !strings.HasPrefix(key, "MYSQL_") {
				continue
			}
			if _, exists := os.LookupEnv(key); exists {
				continue
			}
			_ = os.Setenv(key, value)
		}
	}
}

func parseDotEnv(path string) (map[string]string, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	values := make(map[string]string)
	scanner := bufio.NewScanner(f)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		eq := strings.IndexByte(line, '=')
		if eq <= 0 {
			continue
		}
		key := strings.TrimSpace(line[:eq])
		value := unquoteEnv(strings.TrimSpace(line[eq+1:]))
		values[key] = value
	}
	if err := scanner.Err(); err != nil {
		return nil, err
	}
	return values, nil
}

func unquoteEnv(value string) string {
	if len(value) >= 2 {
		quote := value[0]
		if (quote == '"' || quote == '\'') && value[len(value)-1] == quote {
			return value[1 : len(value)-1]
		}
	}
	return value
}
