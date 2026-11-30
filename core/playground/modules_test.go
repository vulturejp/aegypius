package playground

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/mod/module"
	"golang.org/x/mod/sumdb/dirhash"
	modzip "golang.org/x/mod/zip"
)

// fakeModule is one module version served by the fake proxy.
type fakeModule struct {
	path, version string
	files         map[string]string // relative path -> content (go.mod included)
}

type zipFile struct {
	path string
	data []byte
}

func (z zipFile) Path() string                 { return z.path }
func (z zipFile) Lstat() (os.FileInfo, error)  { return fakeInfo{z}, nil }
func (z zipFile) Open() (io.ReadCloser, error) { return io.NopCloser(bytes.NewReader(z.data)), nil }

type fakeInfo struct{ z zipFile }

func (f fakeInfo) Name() string       { return filepath.Base(f.z.path) }
func (f fakeInfo) Size() int64        { return int64(len(f.z.data)) }
func (f fakeInfo) Mode() os.FileMode  { return 0o644 }
func (f fakeInfo) ModTime() time.Time { return time.Time{} }
func (f fakeInfo) IsDir() bool        { return false }
func (f fakeInfo) Sys() any           { return nil }

// startFakeProxy serves the given modules as a GOPROXY and a sumdb lookup
// endpoint, and points the fetcher at it. corrupt names a module whose zip
// is altered after hashing (to test checksum verification).
func startFakeProxy(t *testing.T, mods []fakeModule, corrupt string) *int {
	t.Helper()
	type entry struct{ zip, mod []byte }
	served := map[string]entry{}
	latest := map[string]string{}
	sums := map[string]string{}
	for _, m := range mods {
		var files []modzip.File
		for name, content := range m.files {
			files = append(files, zipFile{name, []byte(content)})
		}
		var buf bytes.Buffer
		mv := module.Version{Path: m.path, Version: m.version}
		if err := modzip.Create(&buf, mv, files); err != nil {
			t.Fatal(err)
		}
		tmp := filepath.Join(t.TempDir(), "m.zip")
		os.WriteFile(tmp, buf.Bytes(), 0o644)
		h, err := dirhash.HashZip(tmp, dirhash.Hash1)
		if err != nil {
			t.Fatal(err)
		}
		gomod := []byte(m.files["go.mod"])
		hm, _ := dirhash.Hash1([]string{"go.mod"}, func(string) (io.ReadCloser, error) {
			return io.NopCloser(bytes.NewReader(gomod)), nil
		})
		zipData := buf.Bytes()
		if m.path == corrupt {
			var b2 bytes.Buffer
			files = append(files, zipFile{"evil.go", []byte("package x\n")})
			modzip.Create(&b2, mv, files)
			zipData = b2.Bytes()
		}
		served[m.path+"@"+m.version] = entry{zipData, gomod}
		sums[m.path+"@"+m.version] = fmt.Sprintf("1\n%s %s %s\n%s %s/go.mod %s\n\ntree\n", m.path, m.version, h, m.path, m.version, hm)
		latest[m.path] = maxVersion(latest[m.path], m.version)
	}
	requests := new(int)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		*requests++
		p := r.URL.Path
		if rest, ok := strings.CutPrefix(p, "/lookup/"); ok {
			if s, ok := sums[rest]; ok {
				io.WriteString(w, s)
				return
			}
			http.NotFound(w, r)
			return
		}
		p = strings.TrimPrefix(p, "/")
		if mod, ok := strings.CutSuffix(p, "/@latest"); ok {
			if v, ok := latest[mod]; ok {
				fmt.Fprintf(w, `{"Version":%q}`, v)
				return
			}
			http.Error(w, "not found", http.StatusGone)
			return
		}
		mod, file, ok := strings.Cut(p, "/@v/")
		if !ok {
			http.NotFound(w, r)
			return
		}
		for _, ext := range []string{".zip", ".mod"} {
			if v, ok := strings.CutSuffix(file, ext); ok {
				e, found := served[mod+"@"+v]
				if !found {
					http.NotFound(w, r)
					return
				}
				if ext == ".zip" {
					w.Write(e.zip)
				} else {
					w.Write(e.mod)
				}
				return
			}
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(srv.Close)
	oldP, oldS := proxyURL, sumURL
	proxyURL, sumURL = srv.URL, srv.URL
	t.Cleanup(func() { proxyURL, sumURL = oldP, oldS })
	return requests
}

func useModulesDir(t *testing.T) string {
	dir := t.TempDir()
	SetModulesDir(dir)
	t.Cleanup(func() { SetModulesDir("") })
	return dir
}

func decodeFetch(t *testing.T, s string) fetchResult {
	t.Helper()
	var r fetchResult
	if err := json.Unmarshal([]byte(s), &r); err != nil {
		t.Fatalf("bad json %q: %v", s, err)
	}
	return r
}

var testModules = []fakeModule{
	{"example.com/greet", "v1.0.0", map[string]string{
		"go.mod":   "module example.com/greet\n\ngo 1.21\n\nrequire example.com/util v1.1.0\n",
		"greet.go": "package greet\n\nimport \"example.com/util\"\n\nfunc Hello(n string) string { return \"Hello, \" + util.Upper(n) + util.Mark() }\n",
		// Must be ignored: tests and other OSes.
		"greet_test.go":    "package greet\n\nimport \"example.com/never\"\n",
		"greet_windows.go": "package greet\n\nimport \"example.com/never\"\n",
	}},
	{"example.com/util", "v1.0.0", map[string]string{
		"go.mod":  "module example.com/util\n",
		"util.go": "package util\n\nimport \"strings\"\n\nfunc Upper(s string) string { return strings.ToUpper(s) }\nfunc Mark() string { return \"!\" }\n",
	}},
	{"example.com/util", "v1.1.0", map[string]string{
		"go.mod":  "module example.com/util\n",
		"util.go": "package util\n\nimport \"strings\"\n\nfunc Upper(s string) string { return strings.ToUpper(s) }\nfunc Mark() string { return \"!!\" }\n",
	}},
	{"example.com/util", "v1.2.0", map[string]string{
		"go.mod":  "module example.com/util\n",
		"util.go": "package util\n\nimport \"strings\"\n\nfunc Upper(s string) string { return strings.ToUpper(s) }\nfunc Mark() string { return \"!!!\" }\n",
	}},
	{"example.com/other", "v1.0.0", map[string]string{
		"go.mod":   "module example.com/other\n\nrequire example.com/util v1.2.0\n",
		"other.go": "package other\n\nimport \"example.com/util\"\n\nfunc Name() string { return util.Upper(\"other\") }\n",
		// A goroutine in library code that panics: must not crash the host.
		"sub/boom/boom.go": "package boom\n\nimport \"time\"\n\nfunc Go() { go func() { var m map[int]int; m[1] = 1 }(); time.Sleep(time.Second) }\n",
	}},
	{"example.com/netty", "v1.0.0", map[string]string{
		"go.mod":   "module example.com/netty\n",
		"netty.go": "package netty\n\nimport \"os/exec\"\n\nvar C = exec.Command\n",
	}},
}

func TestFetchResolvesTransitiveWithMVS(t *testing.T) {
	startFakeProxy(t, testModules, "")
	dir := useModulesDir(t)
	code := "package main\n\nimport (\n\t\"fmt\"\n\t\"example.com/greet\"\n)\n\nfunc main() { fmt.Println(greet.Hello(\"go\")) }\n"

	var missing []string
	json.Unmarshal([]byte(MissingImports(code)), &missing)
	if len(missing) != 1 || missing[0] != "example.com/greet" {
		t.Fatalf("missing = %v", missing)
	}

	var msgs []string
	r := decodeFetch(t, FetchImports(code, progressFunc(func(s string) { msgs = append(msgs, s) })))
	if r.Error != "" {
		t.Fatal(r.Error)
	}
	if got := InstalledModules(); got != `[{"path":"example.com/greet","version":"v1.0.0"},{"path":"example.com/util","version":"v1.1.0"}]` {
		t.Fatalf("installed = %s", got)
	}
	if len(msgs) == 0 {
		t.Error("no progress messages")
	}
	if _, err := os.Stat(filepath.Join(dir, "src/example.com/greet/greet.go")); err != nil {
		t.Fatal(err)
	}
	json.Unmarshal([]byte(MissingImports(code)), &missing)
	if len(missing) != 0 {
		t.Fatalf("still missing %v", missing)
	}

	// Runs from local source.
	if out := Run(code); out != "Hello, GO!!\n" {
		t.Fatalf("run = %q", out)
	}

	// A second module requires util v1.2.0: MVS upgrades it.
	code2 := "package main\n\nimport (\n\t\"fmt\"\n\t\"example.com/greet\"\n\t\"example.com/other\"\n)\n\nfunc main() { fmt.Println(greet.Hello(\"go\"), other.Name()) }\n"
	r = decodeFetch(t, FetchImports(code2, nil))
	if r.Error != "" {
		t.Fatal(r.Error)
	}
	if !strings.Contains(InstalledModules(), `"example.com/util","version":"v1.2.0"`) {
		t.Fatalf("util not upgraded: %s", InstalledModules())
	}
	if out := Run(code2); out != "Hello, GO!!! OTHER\n" {
		t.Fatalf("run = %q", out)
	}
}

func TestFetchNothingToDo(t *testing.T) {
	reqs := startFakeProxy(t, testModules, "")
	useModulesDir(t)
	r := decodeFetch(t, FetchImports("package main\nimport \"fmt\"\nfunc main() { fmt.Println() }\n", nil))
	if r.Error != "" || len(r.Installed) != 0 || *reqs != 0 {
		t.Fatalf("%+v, %d requests", r, *reqs)
	}
}

func TestFetchChecksumMismatch(t *testing.T) {
	startFakeProxy(t, testModules, "example.com/util")
	dir := useModulesDir(t)
	r := decodeFetch(t, FetchModule("example.com/util@v1.0.0", nil))
	if !strings.Contains(r.Error, "checksum mismatch") {
		t.Fatalf("got %+v", r)
	}
	if _, err := os.Stat(filepath.Join(dir, "src/example.com/util")); !os.IsNotExist(err) {
		t.Fatal("unverified module was unpacked")
	}
}

func TestFetchUnknownModule(t *testing.T) {
	startFakeProxy(t, testModules, "")
	useModulesDir(t)
	r := decodeFetch(t, FetchImports("package main\nimport \"example.com/nope/pkg\"\nfunc main() {}\n", nil))
	if !strings.Contains(r.Error, "no module found") {
		t.Fatalf("got %+v", r)
	}
}

func TestFetchWarnsAboutBlockedImports(t *testing.T) {
	startFakeProxy(t, testModules, "")
	useModulesDir(t)
	code := "package main\nimport _ \"example.com/netty\"\nfunc main() {}\n"
	r := decodeFetch(t, FetchImports(code, nil))
	if r.Error != "" || len(r.Warnings) != 1 || !strings.Contains(r.Warnings[0], `"os/exec"`) {
		t.Fatalf("got %+v", r)
	}
	if res := Execute(code, nil); res.Status != "error" {
		t.Fatalf("blocked package ran: %+v", res)
	}
}

func TestLibraryGoroutinePanicDoesNotCrash(t *testing.T) {
	startFakeProxy(t, testModules, "")
	useModulesDir(t)
	code := "package main\nimport \"example.com/other/sub/boom\"\nfunc main() { boom.Go() }\n"
	if r := decodeFetch(t, FetchImports(code, nil)); r.Error != "" {
		t.Fatal(r.Error)
	}
	res := Execute(code, nil)
	if res.Status != "panic" || !strings.Contains(res.Output, "nil map") {
		t.Fatalf("got %+v", res)
	}
}

func TestRemoveModuleKeepsNested(t *testing.T) {
	startFakeProxy(t, append(testModules,
		fakeModule{"example.com/util/v2", "v2.0.0", map[string]string{
			"go.mod": "module example.com/util/v2\n", "u.go": "package util\n\nfunc V() int { return 2 }\n"}},
	), "")
	dir := useModulesDir(t)
	for _, q := range []string{"example.com/util@v1.0.0", "example.com/util/v2"} {
		if r := decodeFetch(t, FetchModule(q, nil)); r.Error != "" {
			t.Fatal(r.Error)
		}
	}
	if e := RemoveModule("example.com/util"); e != "" {
		t.Fatal(e)
	}
	if _, err := os.Stat(filepath.Join(dir, "src/example.com/util/util.go")); !os.IsNotExist(err) {
		t.Error("util.go not removed")
	}
	if _, err := os.Stat(filepath.Join(dir, "src/example.com/util/v2/u.go")); err != nil {
		t.Error("nested module removed")
	}
	if InstalledModules() != `[{"path":"example.com/util/v2","version":"v2.0.0"}]` {
		t.Errorf("installed = %s", InstalledModules())
	}
}

func TestCheckSeesModules(t *testing.T) {
	startFakeProxy(t, testModules, "")
	useModulesDir(t)
	code := "package main\n\nimport \"example.com/util\"\n\nfunc main() {\n\tutil.Nope()\n}\n"
	var d []diagnostic
	json.Unmarshal([]byte(Check(code)), &d)
	if len(d) == 0 {
		t.Fatal("expected unresolved import error")
	}
	decodeFetch(t, FetchImports(code, nil))
	json.Unmarshal([]byte(Check(code)), &d)
	if len(d) != 1 || d[0].Line != 6 || !strings.Contains(d[0].Msg, "Nope") {
		t.Fatalf("got %v", d)
	}
}

type progressFunc func(string)

func (f progressFunc) Update(s string) { f(s) }

func TestCrossFileInitOrderInModule(t *testing.T) {
	startFakeProxy(t, []fakeModule{{"example.com/ids", "v1.0.0", map[string]string{
		"go.mod":  "module example.com/ids\n",
		"hash.go": "package ids\n\nvar NameSpace = Must(Parse(\"b\"))\n",
		"ids.go":  "package ids\n\nfunc Parse(s string) (int, error) { return int(table[s[0]-'a']), nil }\n\nfunc Must(v int, err error) int { return v }\n",
		"util.go": "package ids\n\nvar table = [3]byte{10, 20, 30}\n",
	}}}, "")
	useModulesDir(t)
	code := "package main\nimport (\"fmt\";\"example.com/ids\")\nfunc main() { fmt.Println(ids.NameSpace) }\n"
	if r := decodeFetch(t, FetchImports(code, nil)); r.Error != "" {
		t.Fatal(r.Error)
	}
	if got := Run(code); got != "20\n" {
		t.Fatalf("got %q (want 20; 0 means wrong init order)", got)
	}
}

func TestMultiValuePackageVars(t *testing.T) {
	startFakeProxy(t, []fakeModule{{"example.com/mv", "v1.0.0", map[string]string{
		"go.mod": "module example.com/mv\n",
		"a.go": `package mv

import "math"

var table = map[float64]string{-3: "m", 0: "", 3: "k"}

var lo, hi = func() (float64, float64) {
	min, max := math.Inf(1), math.Inf(-1)
	for k := range table {
		if k < min {
			min = k
		}
		if k > max {
			max = k
		}
	}
	return min, max
}()

var (
	Name, Size = pair()
	X          = 1
)

func pair() (name string, size int) { return "box", 3 }

func Range() (float64, float64) { return lo, hi }
`,
	}}}, "")
	useModulesDir(t)
	code := "package main\nimport (\"fmt\";\"example.com/mv\")\nfunc main() { fmt.Println(mv.Range()); fmt.Println(mv.Name, mv.Size, mv.X) }\n"
	if r := decodeFetch(t, FetchImports(code, nil)); r.Error != "" {
		t.Fatal(r.Error)
	}
	if got := Run(code); got != "-3 3\nbox 3 1\n" {
		t.Fatalf("got %q", got)
	}
}
