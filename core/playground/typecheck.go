package playground

// The program is type-checked with go/types,
// as the go command would, against the standard library types embedded in
// yaegi v2 and the source of downloaded modules. Only errors of the user's
// file are reported (including "declared and not used").

import (
	"encoding/json"
	"errors"
	"fmt"
	"go/ast"
	"go/build"
	"go/parser"
	"go/types"
	"os"
	"path"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"

	"github.com/traefik/yaegi/v2/stdtypes"
)

func checkTypes(code string) []diagnostic {
	u, err := stdtypes.Load()
	if err != nil {
		return []diagnostic{{Msg: err.Error()}}
	}
	fset := u.Fset
	f, err := parser.ParseFile(fset, FileName, code, parser.AllErrors|parser.SkipObjectResolution)
	if err != nil {
		return limitDiags(splitErrors(err))
	}
	var diags []diagnostic
	src := ""
	if d := currentModulesDir(); d != "" {
		src = filepath.Join(d, "src")
	}
	conf := types.Config{
		Importer:  &moduleImporter{u: u, src: src},
		GoVersion: u.GoVersion,
		Error: func(err error) {
			if te, ok := err.(types.Error); ok {
				p := te.Fset.Position(te.Pos)
				if p.Filename == FileName {
					diags = append(diags, diagnostic{Line: p.Line, Col: p.Column, Msg: te.Msg})
				}
			}
		},
	}
	conf.Check("main", fset, []*ast.File{f}, nil)
	return limitDiags(diags)
}

func limitDiags(d []diagnostic) []diagnostic {
	if d == nil {
		d = []diagnostic{}
	}
	sort.SliceStable(d, func(i, j int) bool {
		if d[i].Line != d[j].Line {
			return d[i].Line < d[j].Line
		}
		return d[i].Col < d[j].Col
	})
	if len(d) > maxDiagnostics {
		d = d[:maxDiagnostics]
	}
	return d
}

// moduleImporter imports standard packages from the embedded types and the
// other packages by type-checking their source: the project's own packages
// below project (module path module), the others below src (the shared
// <modules>/src or the project's vendor directory).
type moduleImporter struct {
	u       *stdtypes.Universe
	src     string
	project string
	module  string
}

// local reports whether p is one of the project's own packages.
func (m *moduleImporter) local(p string) bool {
	return m.module != "" && (p == m.module || strings.HasPrefix(p, m.module+"/"))
}

// dirOf returns the source directory of import path p.
func (m *moduleImporter) dirOf(p string) string {
	if m.local(p) {
		return filepath.Join(m.project, filepath.FromSlash(strings.TrimPrefix(strings.TrimPrefix(p, m.module), "/")))
	}
	if m.src == "" {
		return ""
	}
	return filepath.Join(m.src, filepath.FromSlash(p))
}

var (
	srcTypesMu    sync.Mutex
	srcTypesCache = map[string]cachedTypes{} // source directory -> package
)

type cachedTypes struct {
	sig string
	pkg *types.Package
}

func (m *moduleImporter) Import(path string) (*types.Package, error) {
	if isBuiltin(path) {
		return builtinTypesPackage(path), nil
	}
	if m.local(path) {
		return m.importSource(path, map[string]bool{})
	}
	if stdtypes.IsStd(path) || m.u.Has(path) {
		return m.u.Import(path)
	}
	return m.importSource(path, map[string]bool{})
}

func (m *moduleImporter) importSource(path string, visiting map[string]bool) (*types.Package, error) {
	if visiting[path] {
		return nil, errors.New("import cycle")
	}
	visiting[path] = true
	defer delete(visiting, path)

	dir := m.dirOf(path)
	if dir == "" {
		return nil, fmt.Errorf("package %s is not downloaded", path)
	}
	ctx := build.Default
	ctx.GOOS, ctx.GOARCH, ctx.CgoEnabled = runtime.GOOS, runtime.GOARCH, false
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, fmt.Errorf("package %s is not downloaded", path)
	}
	var names []string
	var sig strings.Builder
	for _, e := range entries {
		n := e.Name()
		if e.IsDir() || !strings.HasSuffix(n, ".go") || strings.HasSuffix(n, "_test.go") {
			continue
		}
		if ok, err := ctx.MatchFile(dir, n); err != nil || !ok {
			continue
		}
		names = append(names, n)
		if info, err := e.Info(); err == nil {
			fmt.Fprintf(&sig, "%s:%d:%d;", n, info.Size(), info.ModTime().UnixNano())
		}
	}
	if len(names) == 0 {
		return nil, fmt.Errorf("package %s has no Go files", path)
	}
	srcTypesMu.Lock()
	c, ok := srcTypesCache[dir]
	srcTypesMu.Unlock()
	if ok && c.sig == sig.String() {
		return c.pkg, nil
	}
	var files []*ast.File
	for _, n := range names {
		f, err := parser.ParseFile(m.u.Fset, filepath.Join(dir, n), nil, parser.SkipObjectResolution)
		if err == nil {
			files = append(files, f)
		}
	}
	conf := types.Config{
		Importer: importerFunc(func(p string) (*types.Package, error) {
			if !m.local(p) && (stdtypes.IsStd(p) || m.u.Has(p)) {
				return m.u.Import(p)
			}
			return m.importSource(p, visiting)
		}),
		GoVersion: m.u.GoVersion,
		Error:     func(error) {}, // errors in modules are not the user's
	}
	pkg, _ := conf.Check(path, m.u.Fset, files, nil)
	if pkg == nil {
		return nil, fmt.Errorf("package %s could not be type-checked", path)
	}
	srcTypesMu.Lock()
	srcTypesCache[dir] = cachedTypes{sig.String(), pkg}
	srcTypesMu.Unlock()
	return pkg, nil
}

type importerFunc func(string) (*types.Package, error)

func (f importerFunc) Import(path string) (*types.Package, error) { return f(path) }

// CheckProject type-checks the package of file (a path relative to the
// project folder dir) with code as that file's current text and the other
// files of the package as saved. It returns the errors of that file as
// JSON, like Check.
func CheckProject(dir, file, code string) string {
	b, _ := json.Marshal(checkProject(dir, file, code))
	return string(b)
}

func checkProject(dir, file, code string) []diagnostic {
	u, err := stdtypes.Load()
	if err != nil {
		return []diagnostic{{Msg: err.Error()}}
	}
	mod, err := projectModule(dir)
	if err != nil {
		return []diagnostic{{Msg: err.Error()}}
	}
	file = filepath.ToSlash(filepath.Clean(file))
	fset := u.Fset
	cur, err := parser.ParseFile(fset, file, code, parser.AllErrors|parser.SkipObjectResolution)
	if err != nil {
		var diags []diagnostic
		for _, d := range splitErrors(err) {
			d.File = ""
			diags = append(diags, d)
		}
		return limitDiags(diags)
	}
	// The other files of the same package, as saved.
	rel := path.Dir(file)
	files := []*ast.File{cur}
	pkgs, _ := projectPackageDirs(dir)
	for _, name := range pkgs[rel] {
		if path.Join(rel, name) == file {
			continue
		}
		fp := filepath.Join(dir, filepath.FromSlash(rel), name)
		src, err := os.ReadFile(fp)
		if err != nil {
			continue
		}
		if f, err := parser.ParseFile(fset, path.Join(rel, name), src, parser.SkipObjectResolution); err == nil && f.Name.Name == cur.Name.Name {
			files = append(files, f)
		}
	}
	pkgPath := mod
	if rel != "." {
		pkgPath = mod + "/" + rel
	}
	var diags []diagnostic
	conf := types.Config{
		Importer:  &moduleImporter{u: u, src: filepath.Join(dir, "vendor"), project: dir, module: mod},
		GoVersion: u.GoVersion,
		Error: func(err error) {
			if te, ok := err.(types.Error); ok {
				p := te.Fset.Position(te.Pos)
				if p.Filename == file {
					diags = append(diags, diagnostic{Line: p.Line, Col: p.Column, Msg: te.Msg})
				}
			}
		},
	}
	conf.Check(pkgPath, fset, files, nil)
	return limitDiags(diags)
}
