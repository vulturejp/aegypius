// List an author's works on Aozora Bunko with goquery
// (github.com/PuerkitoBio/goquery, built on golang.org/x/net/html).
package main

import (
	"fmt"
	"log"
	"net/url"
	"strings"

	"github.com/PuerkitoBio/goquery"
)

type Entry struct {
	TitleID string
	Title   string
	SiteURL string
}

func findEntries(siteURL string) ([]Entry, error) {
	doc, err := goquery.NewDocument(siteURL)
	if err != nil {
		return nil, err
	}
	base, _ := url.Parse(siteURL)
	var entries []Entry
	doc.Find("ol li a").Each(func(n int, elm *goquery.Selection) {
		href := elm.AttrOr("href", "")
		if !strings.Contains(href, "/cards/") {
			return // links to translators and other authors
		}
		ref, err := url.Parse(href)
		if err != nil {
			return
		}
		id := strings.TrimSuffix(strings.TrimPrefix(href[strings.LastIndex(href, "/")+1:], "card"), ".html")
		entries = append(entries, Entry{TitleID: id, Title: elm.Text(), SiteURL: base.ResolveReference(ref).String()})
	})
	return entries, nil
}

func main() {
	entries, err := findEntries("https://www.aozora.gr.jp/index_pages/person879.html")
	if err != nil {
		log.Fatal(err)
	}
	fmt.Println(len(entries), "works")
	for _, e := range entries[:min(5, len(entries))] {
		fmt.Println(e.TitleID, e.Title, e.SiteURL)
	}
}
