package playground

// Third-party modules.
//
// The app itself only uses the network to download modules, when the user
// asks for it (user programs may of course use the network themselves). Modules are fetched from the Go module proxy, verified
// against the checksum database, and unpacked as plain source into a
// GOPATH-style tree:
//
//	<modules dir>/src/<module path>/...   module source (Yaegi reads this)
//	<modules dir>/modules.json            installed module -> version
//
// Running code never downloads anything: yaegi v2 loads the unpacked
// source as a GOPATH (see engine.go).

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"go/build"
	"go/parser"
	"go/token"
	"io"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/traefik/yaegi/v2/stdtypes"
	"golang.org/x/mod/modfile"
	"golang.org/x/mod/module"
	"golang.org/x/mod/semver"
	"golang.org/x/mod/sumdb/dirhash"
	modzip "golang.org/x/mod/zip"
)

var (
	modMu      sync.Mutex // guards modulesDir and all changes below it
	modulesDir string

	proxyURL   = "https://proxy.golang.org"
	sumURL     = "https://sum.golang.org"
	httpClient = &http.Client{Timeout: 60 * time.Second}
)

// Progress receives human-readable status while modules download.
type Progress interface {
	Update(message string)
}

// SetModulesDir sets the directory holding downloaded modules. Call once at
// startup. An empty string disables third-party imports.
func SetModulesDir(dir string) {
	modMu.Lock()
	defer modMu.Unlock()
	modulesDir = dir
}

func currentModulesDir() string {
	modMu.Lock()
	defer modMu.Unlock()
	return modulesDir
}

type moduleInfo struct {
	Path    string `json:"path"`
	Version string `json:"version"`
}

type fetchResult struct {
	Installed []moduleInfo `json:"installed"`
	Warnings  []string     `json:"warnings"`
	Error     string       `json:"error,omitempty"`
}

// A store is where module source is kept: the shared GOPATH of single-file
// programs (<modules dir>/src, registry modules.json), or the vendor
// directory of a project (registry vendor/modules.txt, plus the require
// lines of its go.mod).
type store struct {
	src     string // directory holding <module path>/...
	tmp     string // scratch directory for downloads
	project string // project root ("" for the shared store)
	module  string // the project's module path: its own packages are not downloaded
}

func sharedStore() (*store, error) {
	if modulesDir == "" {
		return nil, errors.New("modules directory not set")
	}
	return &store{src: filepath.Join(modulesDir, "src"), tmp: filepath.Join(modulesDir, ".tmp")}, nil
}

// storeFor returns the store of project ("" means the shared store).
func storeFor(project string) (*store, error) {
	if project == "" {
		return sharedStore()
	}
	mod, err := projectModule(project)
	if err != nil {
		return nil, err
	}
	return &store{src: filepath.Join(project, "vendor"), tmp: filepath.Join(project, "vendor", ".tmp"), project: project, module: mod}, nil
}

// local reports whether import path p belongs to the project itself.
func (s *store) local(p string) bool {
	return s.module != "" && (p == s.module || strings.HasPrefix(p, s.module+"/"))
}

func (s *store) load() map[string]string {
	if s.project == "" {
		return loadRegistry(modulesDir)
	}
	return loadVendorRegistry(s.src)
}

// save records the installed modules; direct lists the modules the
// project imports itself (the others are // indirect in go.mod).
func (s *store) save(reg map[string]string, direct map[string]bool) error {
	if s.project == "" {
		return saveRegistry(modulesDir, reg)
	}
	return saveProjectModules(s.project, s.src, reg, direct)
}

// InstalledModules returns a JSON array of {"path","version"} for the
// shared store.
func InstalledModules() string { return ProjectModules("") }

// ProjectModules returns the modules of project ("" for the shared store)
// as a JSON array of {"path","version"}.
func ProjectModules(project string) string {
	modMu.Lock()
	defer modMu.Unlock()
	out := []moduleInfo{}
	if st, err := storeFor(project); err == nil {
		for p, v := range st.load() {
			out = append(out, moduleInfo{p, v})
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Path < out[j].Path })
	return marshal(out)
}

// RemoveModule deletes a module of the shared store. It returns "" or an
// error message.
func RemoveModule(modPath string) string { return RemoveProjectModule("", modPath) }

// RemoveProjectModule deletes a module of project ("" for the shared store).
func RemoveProjectModule(project, modPath string) string {
	modMu.Lock()
	defer modMu.Unlock()
	st, err := storeFor(project)
	if err != nil {
		return err.Error()
	}
	reg := st.load()
	if _, ok := reg[modPath]; !ok {
		return "not installed: " + modPath
	}
	if err := removeModuleFiles(st.src, modPath, reg); err != nil {
		return err.Error()
	}
	delete(reg, modPath)
	if err := st.save(reg, directModules(st, reg)); err != nil {
		return err.Error()
	}
	return ""
}

// MissingImports returns a JSON array of the non-standard-library import
// paths in code whose source is not installed in the shared store.
func MissingImports(code string) string { return MissingProjectImports("", code) }

// MissingProjectImports is MissingImports for a file of project ("" for
// the shared store); the project's own packages are never missing.
func MissingProjectImports(project, code string) string {
	out := []string{}
	st, _ := storeFor(project)
	for _, p := range fileImports(code) {
		if isStd(p) || isBuiltin(p) || (st != nil && st.local(p)) {
			continue
		}
		if st == nil || !pkgInstalled(st.src, p) {
			out = append(out, p)
		}
	}
	return marshal(out)
}

// FetchImports downloads into the shared store every module needed by the
// imports of code, including transitive dependencies. It returns JSON
// {"installed":[...],"warnings":[...],"error":"..."}.
func FetchImports(code string, progress Progress) string {
	modMu.Lock()
	defer modMu.Unlock()
	f, err := newFetcher("", progress)
	if err != nil {
		return marshal(fetchResult{Error: err.Error()})
	}
	return marshal(f.result(f.resolve(fileImports(code), false)))
}

// FetchProjectImports downloads into the project's vendor directory every
// module that the project's Go files import, and updates go.mod and
// vendor/modules.txt.
func FetchProjectImports(project string, progress Progress) string {
	modMu.Lock()
	defer modMu.Unlock()
	f, err := newFetcher(project, progress)
	if err != nil {
		return marshal(fetchResult{Error: err.Error()})
	}
	imports, err := projectImports(project)
	if err != nil {
		return marshal(fetchResult{Error: err.Error()})
	}
	return marshal(f.result(f.resolve(imports, false)))
}

// FetchModule downloads one module (and what it needs) into the shared
// store. query is "path" or "path@version"; without a version the latest
// is used.
func FetchModule(query string, progress Progress) string {
	return FetchProjectModule("", query, progress)
}

// FetchProjectModule is FetchModule for project ("" for the shared store).
func FetchProjectModule(project, query string, progress Progress) string {
	p, v, _ := strings.Cut(strings.TrimSpace(query), "@")
	if p == "" {
		return marshal(fetchResult{Error: "empty module path"})
	}
	modMu.Lock()
	defer modMu.Unlock()
	f, err := newFetcher(project, progress)
	if err != nil {
		return marshal(fetchResult{Error: err.Error()})
	}
	if v != "" && v != "latest" {
		if !semver.IsValid(v) {
			return marshal(fetchResult{Error: "invalid version: " + v})
		}
		f.want[p] = v // an explicit version wins, even if lower
	}
	f.direct[p] = true
	if _, err := f.ensureModule(p, true); err != nil {
		return marshal(f.result(err))
	}
	// Install what the module's own packages import.
	var pkgs []string
	root := filepath.Join(f.st.src, filepath.FromSlash(p))
	filepath.WalkDir(root, func(fp string, d os.DirEntry, err error) error {
		if err != nil || !d.IsDir() {
			return nil
		}
		if name := d.Name(); fp != root && (name == "testdata" || name == "vendor" || strings.HasPrefix(name, ".") || strings.HasPrefix(name, "_")) {
			return filepath.SkipDir
		}
		rel, _ := filepath.Rel(f.st.src, fp)
		pkgs = append(pkgs, filepath.ToSlash(rel))
		return nil
	})
	return marshal(f.result(f.resolve(pkgs, true)))
}

func marshal(v any) string {
	b, _ := json.Marshal(v)
	return string(b)
}

// fetcher resolves imports to modules with Minimal Version Selection: each
// module gets the highest version required by any go.mod seen so far.
type fetcher struct {
	st        *store
	reg       map[string]string // installed: module path -> version
	want      map[string]string // required:  module path -> max version
	direct    map[string]bool   // modules the project imports itself
	progress  Progress
	installed []moduleInfo
	warnings  []string
	warned    map[string]bool
}

func newFetcher(project string, progress Progress) (*fetcher, error) {
	st, err := storeFor(project)
	if err != nil {
		return nil, err
	}
	f := &fetcher{
		st:       st,
		reg:      st.load(),
		want:     map[string]string{},
		direct:   map[string]bool{},
		progress: progress,
		warned:   map[string]bool{},
	}
	for p, v := range f.reg {
		f.want[p] = maxVersion(f.want[p], v)
		if data, err := os.ReadFile(filepath.Join(st.src, filepath.FromSlash(p), "go.mod")); err == nil {
			f.addRequires(data)
		}
	}
	if st.project != "" { // versions written in the project's go.mod
		if data, err := os.ReadFile(filepath.Join(st.project, "go.mod")); err == nil {
			f.addRequires(data)
		}
	}
	return f, nil
}

func (f *fetcher) result(err error) fetchResult {
	r := fetchResult{Installed: f.installed, Warnings: f.warnings}
	if r.Installed == nil {
		r.Installed = []moduleInfo{}
	}
	if r.Warnings == nil {
		r.Warnings = []string{}
	}
	if err != nil {
		r.Error = err.Error()
	}
	return r
}

func (f *fetcher) say(format string, args ...any) {
	if f.progress != nil {
		f.progress.Update(fmt.Sprintf(format, args...))
	}
}

func (f *fetcher) warn(msg string) {
	if !f.warned[msg] {
		f.warned[msg] = true
		f.warnings = append(f.warnings, msg)
	}
}

func (f *fetcher) addRequires(gomod []byte) {
	mf, err := modfile.ParseLax("go.mod", gomod, nil)
	if err != nil {
		return
	}
	for _, r := range mf.Require {
		f.want[r.Mod.Path] = maxVersion(f.want[r.Mod.Path], r.Mod.Version)
	}
}

// resolve installs modules for the given packages and everything they import,
// repeating until versions stop changing (a later go.mod may raise the
// version of a module installed earlier).
func (f *fetcher) resolve(pkgs []string, quietMissing bool) error {
	roots := map[string]bool{}
	for _, p := range pkgs {
		roots[p] = true
	}
	defer func() {
		for m := range directModules(f.st, f.reg) {
			f.direct[m] = true
		}
		f.st.save(f.reg, f.direct)
	}()
	for round := 0; round < 10; round++ {
		changed := false
		seen := map[string]bool{}
		queue := append([]string(nil), pkgs...)
		for len(queue) > 0 {
			p := queue[0]
			queue = queue[1:]
			if seen[p] || isStd(p) || isBuiltin(p) || f.st.local(p) {
				continue
			}
			seen[p] = true
			mod, err := f.moduleFor(p)
			if err != nil {
				return err
			}
			if roots[p] {
				f.direct[mod] = true
			}
			did, err := f.ensureModule(mod, false)
			if err != nil {
				return err
			}
			changed = changed || did
			dir := filepath.Join(f.st.src, filepath.FromSlash(p))
			if !dirHasGo(dir) {
				if quietMissing {
					continue
				}
				return fmt.Errorf("package %s is not in module %s@%s", p, mod, f.reg[mod])
			}
			imps, cgo := packageImports(dir)
			if cgo {
				f.warn(fmt.Sprintf("%s uses cgo and cannot run in the interpreter", p))
			}
			for _, ip := range imps {
				if isStd(ip) {
					if blocked(ip) || stdMissing(ip) {
						f.warn(fmt.Sprintf("%s imports %q, which is not available in this app", p, ip))
					}
					continue
				}
				queue = append(queue, ip)
			}
		}
		if !changed {
			return nil
		}
	}
	return nil
}

// moduleFor finds the module providing import path p: the longest prefix
// already known (installed or required), otherwise the longest prefix the
// proxy knows.
func (f *fetcher) moduleFor(p string) (string, error) {
	known := ""
	for c := p; c != "." && c != "/" && c != ""; c = path.Dir(c) {
		if _, ok := f.want[c]; ok {
			known = c
			break
		}
		if _, ok := f.reg[c]; ok {
			known = c
			break
		}
	}
	if known != "" && (known == p || pkgInstalled(f.st.src, p) || f.reg[known] == "") {
		return known, nil
	}
	f.say("Looking up %s…", p)
	for c := p; strings.Contains(c, "/") || strings.Contains(c, "."); c = path.Dir(c) {
		if known != "" && len(c) <= len(known) {
			return known, nil // nested module not found; fall back to the known one
		}
		if v, err := latestVersion(c); err == nil {
			f.want[c] = maxVersion(f.want[c], v)
			return c, nil
		} else if !errors.Is(err, errNotFound) {
			return "", err
		}
		if !strings.Contains(c, "/") {
			break
		}
	}
	if known != "" {
		return known, nil
	}
	return "", fmt.Errorf("no module found for import %q", p)
}

// ensureModule installs module mod at its wanted version (or latest) if the
// installed version is older. It reports whether anything was installed.
func (f *fetcher) ensureModule(mod string, explicit bool) (bool, error) {
	v := f.want[mod]
	if v == "" {
		f.say("Looking up %s…", mod)
		lv, err := latestVersion(mod)
		if err != nil {
			return false, fmt.Errorf("%s: %w", mod, err)
		}
		v = lv
		f.want[mod] = v
	}
	if cur := f.reg[mod]; cur != "" && semver.Compare(cur, v) >= 0 {
		return false, nil
	}
	f.say("Downloading %s@%s…", mod, v)
	gomod, err := installModule(f.st, mod, v, f.reg)
	if err != nil {
		return false, fmt.Errorf("%s@%s: %w", mod, v, err)
	}
	f.reg[mod] = v
	f.addRequires(gomod)
	f.installed = append(f.installed, moduleInfo{mod, v})
	return true, nil
}

var errNotFound = errors.New("not found")

func get(url string) ([]byte, error) {
	req, err := http.NewRequest("GET", url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "playground-module-fetcher")
	resp, err := httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 500<<20))
	if err != nil {
		return nil, err
	}
	switch {
	case resp.StatusCode == http.StatusNotFound || resp.StatusCode == http.StatusGone:
		return nil, errNotFound
	case resp.StatusCode != http.StatusOK:
		return nil, fmt.Errorf("%s: %s", url, resp.Status)
	}
	return body, nil
}

func latestVersion(mod string) (string, error) {
	esc, err := module.EscapePath(mod)
	if err != nil {
		return "", errNotFound
	}
	body, err := get(proxyURL + "/" + esc + "/@latest")
	if err != nil {
		return "", err
	}
	var info struct{ Version string }
	if err := json.Unmarshal(body, &info); err != nil || !semver.IsValid(info.Version) {
		return "", fmt.Errorf("bad @latest response for %s", mod)
	}
	return info.Version, nil
}

// installModule downloads, verifies and unpacks mod@v, returning its go.mod.
func installModule(st *store, mod, v string, reg map[string]string) ([]byte, error) {
	escPath, err := module.EscapePath(mod)
	if err != nil {
		return nil, err
	}
	escVer, err := module.EscapeVersion(v)
	if err != nil {
		return nil, err
	}
	base := proxyURL + "/" + escPath + "/@v/" + escVer
	zipData, err := get(base + ".zip")
	if err != nil {
		return nil, err
	}
	gomod, err := get(base + ".mod")
	if err != nil {
		return nil, err
	}
	if err := verifyChecksums(mod, v, zipData, gomod); err != nil {
		return nil, err
	}

	tmp := st.tmp
	if err := os.MkdirAll(tmp, 0o755); err != nil {
		return nil, err
	}
	zf, err := os.CreateTemp(tmp, "mod-*.zip")
	if err != nil {
		return nil, err
	}
	defer os.Remove(zf.Name())
	if _, err := zf.Write(zipData); err != nil {
		zf.Close()
		return nil, err
	}
	zf.Close()
	ex, err := os.MkdirTemp(tmp, "unzip-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(ex)
	unpacked := filepath.Join(ex, "m")
	// modzip.Unzip validates paths and sizes (no "zip slip").
	if err := modzip.Unzip(unpacked, module.Version{Path: mod, Version: v}, zf.Name()); err != nil {
		return nil, err
	}
	if err := removeModuleFiles(st.src, mod, reg); err != nil {
		return nil, err
	}
	dest := filepath.Join(st.src, filepath.FromSlash(mod))
	if err := moveTree(unpacked, dest); err != nil {
		return nil, err
	}
	return gomod, nil
}

// verifyChecksums checks the zip and go.mod hashes against the Go checksum
// database (sum.golang.org), like the go command does.
func verifyChecksums(mod, v string, zipData, gomod []byte) error {
	escPath, _ := module.EscapePath(mod)
	escVer, _ := module.EscapeVersion(v)
	body, err := get(sumURL + "/lookup/" + escPath + "@" + escVer)
	if err != nil {
		return fmt.Errorf("checksum lookup: %w", err)
	}
	var wantZip, wantMod string
	for _, line := range strings.Split(string(body), "\n") {
		f := strings.Fields(line)
		if len(f) != 3 || f[0] != mod {
			continue
		}
		switch f[1] {
		case v:
			wantZip = f[2]
		case v + "/go.mod":
			wantMod = f[2]
		}
	}
	if wantZip == "" || wantMod == "" {
		return errors.New("checksum database has no entry")
	}
	gotZip, err := hashZipBytes(zipData)
	if err != nil {
		return err
	}
	gotMod, err := dirhash.Hash1([]string{"go.mod"}, func(string) (io.ReadCloser, error) {
		return io.NopCloser(bytes.NewReader(gomod)), nil
	})
	if err != nil {
		return err
	}
	if gotZip != wantZip || gotMod != wantMod {
		return fmt.Errorf("checksum mismatch (SECURITY ERROR): got %s %s, want %s %s", gotZip, gotMod, wantZip, wantMod)
	}
	return nil
}

func hashZipBytes(data []byte) (string, error) {
	f, err := os.CreateTemp("", "hash-*.zip")
	if err != nil {
		return "", err
	}
	defer os.Remove(f.Name())
	if _, err := f.Write(data); err != nil {
		f.Close()
		return "", err
	}
	f.Close()
	return dirhash.HashZip(f.Name(), dirhash.Hash1)
}

// removeModuleFiles deletes mod's files but keeps nested directories that
// belong to other installed modules (e.g. a/b/v2 inside a/b).
func removeModuleFiles(src, mod string, reg map[string]string) error {
	root := filepath.Join(src, filepath.FromSlash(mod))
	if _, err := os.Stat(root); os.IsNotExist(err) {
		return nil
	}
	var nested []string
	for p := range reg {
		if strings.HasPrefix(p, mod+"/") {
			nested = append(nested, filepath.Join(src, filepath.FromSlash(p)))
		}
	}
	isNested := func(fp string) bool {
		for _, n := range nested {
			if fp == n {
				return true
			}
		}
		return false
	}
	hasNestedBelow := func(fp string) bool {
		for _, n := range nested {
			if strings.HasPrefix(n, fp+string(filepath.Separator)) {
				return true
			}
		}
		return false
	}
	var walk func(string) error
	walk = func(d string) error {
		entries, err := os.ReadDir(d)
		if err != nil {
			return err
		}
		for _, e := range entries {
			fp := filepath.Join(d, e.Name())
			switch {
			case e.IsDir() && isNested(fp):
				continue
			case e.IsDir() && hasNestedBelow(fp):
				if err := walk(fp); err != nil {
					return err
				}
			default:
				if err := os.RemoveAll(fp); err != nil {
					return err
				}
			}
		}
		return nil
	}
	if err := walk(root); err != nil {
		return err
	}
	if len(nested) == 0 {
		return os.RemoveAll(root)
	}
	return nil
}

// moveTree moves the contents of src into dst, merging directories.
func moveTree(src, dst string) error {
	if _, err := os.Stat(dst); os.IsNotExist(err) {
		if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
			return err
		}
		return os.Rename(src, dst)
	}
	entries, err := os.ReadDir(src)
	if err != nil {
		return err
	}
	for _, e := range entries {
		s, d := filepath.Join(src, e.Name()), filepath.Join(dst, e.Name())
		if e.IsDir() {
			if err := moveTree(s, d); err != nil {
				return err
			}
			continue
		}
		if err := os.Rename(s, d); err != nil {
			return err
		}
	}
	return nil
}

func loadRegistry(dir string) map[string]string {
	reg := map[string]string{}
	if dir == "" {
		return reg
	}
	if data, err := os.ReadFile(filepath.Join(dir, "modules.json")); err == nil {
		json.Unmarshal(data, &reg)
	}
	return reg
}

func saveRegistry(dir string, reg map[string]string) error {
	data, _ := json.MarshalIndent(reg, "", "  ")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(dir, "modules.json"), data, 0o644)
}

func maxVersion(a, b string) string {
	if a == "" || semver.Compare(b, a) > 0 {
		return b
	}
	return a
}

// isStd follows the go command's rule: standard library import paths have
// no dot in their first element.
func isStd(p string) bool {
	first, _, _ := strings.Cut(p, "/")
	return !strings.Contains(first, ".")
}

// stdMissing reports standard library import paths the interpreter does
// not have (internal packages, "C", …).
func stdMissing(p string) bool {
	if p == "C" {
		return true
	}
	u, err := stdtypes.Load()
	return err == nil && !u.Has(p)
}

func fileImports(code string) []string {
	f, err := parser.ParseFile(token.NewFileSet(), FileName, code, parser.ImportsOnly)
	if err != nil && f == nil {
		return nil
	}
	var out []string
	for _, im := range f.Imports {
		if p, err := strconv.Unquote(im.Path.Value); err == nil {
			out = append(out, p)
		}
	}
	return out
}

func pkgInstalled(src, p string) bool {
	return dirHasGo(filepath.Join(src, filepath.FromSlash(p)))
}

func dirHasGo(dir string) bool {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return false
	}
	for _, e := range entries {
		if !e.IsDir() && strings.HasSuffix(e.Name(), ".go") && !strings.HasSuffix(e.Name(), "_test.go") {
			return true
		}
	}
	return false
}

// buildContext selects files as yaegi v2 does on the device: the go build
// rules for the running platform, without cgo.
func buildContext() build.Context {
	ctx := build.Default
	ctx.GOOS, ctx.GOARCH = runtime.GOOS, runtime.GOARCH
	ctx.CgoEnabled = false
	return ctx
}

// packageImports lists the imports of the non-test files in dir that match
// the build context, and whether any uses cgo.
func packageImports(dir string) (imports []string, cgo bool) {
	ctx := buildContext()
	entries, _ := os.ReadDir(dir)
	seen := map[string]bool{}
	for _, e := range entries {
		name := e.Name()
		if e.IsDir() || !strings.HasSuffix(name, ".go") || strings.HasSuffix(name, "_test.go") {
			continue
		}
		if ok, err := ctx.MatchFile(dir, name); err != nil || !ok {
			continue
		}
		f, err := parser.ParseFile(token.NewFileSet(), filepath.Join(dir, name), nil, parser.ImportsOnly)
		if err != nil {
			continue
		}
		for _, im := range f.Imports {
			p, err := strconv.Unquote(im.Path.Value)
			if err != nil {
				continue
			}
			if p == "C" {
				cgo = true
				continue
			}
			if !seen[p] {
				seen[p] = true
				imports = append(imports, p)
			}
		}
	}
	return imports, cgo
}
