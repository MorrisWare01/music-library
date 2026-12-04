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
	log.Printf("listening on :18473, music root %s, mysql %s/%s", root, settings.addr(), settings.Database)
	if err := http.ListenAndServe(":18473", newLibraryHandler(root, store)); err != nil {
		log.Fatal(err)
	}
}
