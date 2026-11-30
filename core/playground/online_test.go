package playground

import (
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"testing"
	"time"
)

// TestExamplesWithRealModules downloads the modules used by
// examples/modules/*.go from the real Go module proxy, then runs each
// example from the local source, comparing with its "// Output:" comment.
// The module downloader's HTTP client is disabled while running, proving
// that running never fetches anything.
//
// It needs the internet, so it only runs with PLAYGROUND_ONLINE=1:
//
//	PLAYGROUND_ONLINE=1 go test -run Examples -v ./playground
//
// Set PLAYGROUND_MODULES_DIR to keep the downloaded modules between runs.
func TestExamplesWithRealModules(t *testing.T) {
	if os.Getenv("PLAYGROUND_ONLINE") != "1" {
		t.Skip("set PLAYGROUND_ONLINE=1 to download real modules")
	}
	dir := os.Getenv("PLAYGROUND_MODULES_DIR")
	if dir == "" {
		dir = t.TempDir()
	}
	SetModulesDir(dir)
	t.Cleanup(func() { SetModulesDir("") })

	files, _ := filepath.Glob("../../examples/modules/*.go")
	sort.Strings(files)
	if len(files) == 0 {
		t.Fatal("no examples")
	}

	// Phase 1: download (online).
	for _, f := range files {
		code, _ := os.ReadFile(f)
		start := time.Now()
		r := decodeFetch(t, FetchImports(string(code), nil))
		t.Logf("fetch %-10s %6v installed=%v warnings=%v err=%q",
			filepath.Base(f), time.Since(start).Round(time.Millisecond), r.Installed, r.Warnings, r.Error)
		if r.Error != "" {
			t.Errorf("%s: fetch failed: %s", f, r.Error)
		}
	}
	t.Logf("installed: %s", InstalledModules())

	// Phase 2: run from local source. Any use of the downloader fails the test.
	old := httpClient
	httpClient = &http.Client{Transport: failTransport{t}}
	t.Cleanup(func() { httpClient = old })

	for _, f := range files {
		code, _ := os.ReadFile(f)
		want, expectErr := expected(string(code))
		name := filepath.Base(f)
		t.Run(strings.TrimSuffix(name, ".go"), func(t *testing.T) {
			start := time.Now()
			r := Execute(string(code), nil)
			t.Logf("%-10s status=%-6s %6v", name, r.Status, time.Since(start).Round(time.Millisecond))
			if expectErr {
				if r.Status == "ok" {
					t.Errorf("expected failure, got ok: %q", r.Output)
				}
				t.Logf("expected failure: %s", firstLine(r.Output))
				return
			}
			if r.Status != "ok" || r.Output != want {
				t.Errorf("status %s\n--- got\n%s\n--- want\n%s", r.Status, r.Output, want)
			}
		})
	}
}

type failTransport struct{ t *testing.T }

func (f failTransport) RoundTrip(r *http.Request) (*http.Response, error) {
	f.t.Errorf("module download while running: %s", r.URL)
	return nil, errors.New("offline")
}

// expected extracts the text after "// Output:" (or "// Expect: error").
func expected(code string) (string, bool) {
	if strings.Contains(code, "// Expect: error\n") {
		return "", true
	}
	_, block, ok := strings.Cut(code, "// Output:\n")
	if !ok {
		return "", false
	}
	var b strings.Builder
	for _, line := range strings.Split(strings.TrimRight(block, "\n"), "\n") {
		line = strings.TrimPrefix(line, "//")
		line = strings.TrimPrefix(line, " ")
		b.WriteString(line + "\n")
	}
	return b.String(), false
}

func firstLine(s string) string {
	l, _, _ := strings.Cut(strings.TrimSpace(s), "\n")
	return l
}

// TestNetworkExamples runs examples/network/*.go, which fetch a web page
// from the program itself (programs may use the network).
func TestNetworkExamples(t *testing.T) {
	if os.Getenv("PLAYGROUND_ONLINE") != "1" {
		t.Skip("set PLAYGROUND_ONLINE=1 to use the network")
	}
	dir := os.Getenv("PLAYGROUND_MODULES_DIR")
	if dir == "" {
		dir = t.TempDir()
	}
	SetModulesDir(dir)
	t.Cleanup(func() { SetModulesDir("") })
	files, _ := filepath.Glob("../../examples/network/*.go")
	for _, f := range files {
		code, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		if r := decodeFetch(t, FetchImports(string(code), nil)); r.Error != "" {
			t.Fatalf("%s: fetch: %s", f, r.Error)
		}
		opts := NewRunOptions()
		opts.TimeLimitSeconds = 20
		start := time.Now()
		r := ExecuteWith(string(code), opts, nil)
		t.Logf("%s: %s in %v\n%s", filepath.Base(f), r.Status, time.Since(start).Round(time.Millisecond), r.Output)
		if r.Status != "ok" || !strings.HasPrefix(r.Output, "379 works\n") || !strings.Contains(r.Output, "4872 愛読書の印象 https://www.aozora.gr.jp/cards/000879/card4872.html") {
			t.Errorf("%s: unexpected result", f)
		}
	}
}
