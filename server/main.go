package main

import (
	"log"
	"net/http"
	"os"
	"path/filepath"
)

func main() {
	importMySQLEnv(".env", filepath.Join("..", ".env"))
	root := os.Getenv("MUSIC_ROOT")
	if root == "" {
		root = "/music"
	}
	settings, err := mysqlSettingsFromEnv(os.LookupEnv)
	if err != nil {
		log.Fatal(err)
	}
	store, err := openMySQL(settings)
	if err != nil {
		log.Fatal(err)
	}
	defer store.Close()
	transcodes, err := transcodeSettings()
	if err != nil {
		log.Fatal(err)
	}
	handler := &libraryHandler{root: root, store: store, transcodes: transcodes}
	log.Printf("listening on :18473, music root %s, mysql %s/%s", root, settings.addr(), settings.Database)
	if err := http.ListenAndServe(":18473", handler); err != nil {
		log.Fatal(err)
	}
}
