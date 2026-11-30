// List an author's works on Aozora Bunko with net/http and regexp
// (examples/network/aozora_goquery.go does the same with goquery).
package main

import (
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"regexp"
	"strings"
)

type Entry struct {
	AuthorID string
	Author   string
	TitleID  string
	Title    string
	SiteURL  string
	ZipURL   string
}

// <li><a href="../cards/000879/card4872.html">愛読書の印象</a>
var linkRE = regexp.MustCompile(`<li><a href="([^"]*cards/(\d+)/card(\d+)\.html)">([^<]+)</a>`)

func findEntries(siteURL string) ([]Entry, error) {
	res, err := http.Get(siteURL)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("%s: %s", siteURL, res.Status)
	}
	body, err := io.ReadAll(res.Body)
	if err != nil {
		return nil, err
	}
	base, _ := url.Parse(siteURL)

	var entries []Entry
	for _, m := range linkRE.FindAllStringSubmatch(string(body), -1) {
		ref, err := url.Parse(m[1])
		if err != nil {
			continue
		}
		entries = append(entries, Entry{
			AuthorID: m[2],
			TitleID:  m[3],
			Title:    strings.TrimSpace(m[4]),
			SiteURL:  base.ResolveReference(ref).String(),
		})
	}
	return entries, nil
}

func main() {
	listURL := "https://www.aozora.gr.jp/index_pages/person879.html"
	entries, err := findEntries(listURL)
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println(len(entries), "works")
	for _, entry := range entries[:min(5, len(entries))] {
		fmt.Println(entry.TitleID, entry.Title, entry.SiteURL)
	}
}
