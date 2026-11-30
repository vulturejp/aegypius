package playground

// Projects: a directory with a go.mod. Its packages are the directories
// below it (the module path plus the relative directory); downloaded
// modules live in its vendor directory, recorded in vendor/modules.txt and
// in the require lines of go.mod, as "go mod vendor" does. The project can
// be copied to a computer and built with "go build -mod=vendor".

import (
	"bufio"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"

	"golang.org/x/mod/modfile"
	"golang.org/x/mod/module"
)

// projectModule returns the module path declared in dir/go.mod.
func projectModule(dir string) (string, error) {
	data, err := os.ReadFile(filepath.Join(dir, "go.mod"))
	if err != nil {
		return "", fmt.Errorf("not a project (no go.mod): %w", err)
	}
	mp := modfile.ModulePath(data)
	if mp == "" {
		return "", errors.New("go.mod has no module line")
	}
	return mp, nil
}

// ProjectModulePath returns the module path of the project in dir, or "".
func ProjectModulePath(dir string) string {
	mp, _ := projectModule(dir)
	return mp
}

// projectPackageDirs returns the directories (relative, "." for the root)
// of the project's own packages, with their Go files that match the build
// context (no tests). vendor, testdata, hidden and _ directories and nested
// modules are skipped.
func projectPackageDirs(dir string) (map[string][]string, error) {
	ctx := buildContext()
	out := map[string][]string{}
	err := filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		name := d.Name()
		if d.IsDir() {
			if p != dir {
				if name == "vendor" || name == "testdata" || strings.HasPrefix(name, ".") || strings.HasPrefix(name, "_") {
					return filepath.SkipDir
				}
				if _, err := os.Stat(filepath.Join(p, "go.mod")); err == nil {
					return filepath.SkipDir // a nested module
				}
			}
			return nil
		}
		if !strings.HasSuffix(name, ".go") || strings.HasSuffix(name, "_test.go") {
			return nil
		}
		pd := filepath.Dir(p)
		if ok, err := ctx.MatchFile(pd, name); err != nil || !ok {
			return nil
		}
		rel, _ := filepath.Rel(dir, pd)
		out[filepath.ToSlash(rel)] = append(out[filepath.ToSlash(rel)], name)
		return nil
	})
	return out, err
}

// projectImports lists the import paths of the project's own Go files
// (excluding its own packages and the standard library).
func projectImports(dir string) ([]string, error) {
	mod, err := projectModule(dir)
	if err != nil {
		return nil, err
	}
	pkgs, err := projectPackageDirs(dir)
	if err != nil {
		return nil, err
	}
	seen := map[string]bool{}
	var out []string
	for rel := range pkgs {
		imps, _ := packageImports(filepath.Join(dir, filepath.FromSlash(rel)))
		for _, p := range imps {
			if isStd(p) || p == mod || strings.HasPrefix(p, mod+"/") || seen[p] {
				continue
			}
			seen[p] = true
			out = append(out, p)
		}
	}
	sort.Strings(out)
	return out, nil
}

// directModules returns the installed modules that provide a package the
// project imports itself (nil for the shared store).
func directModules(st *store, reg map[string]string) map[string]bool {
	if st.project == "" {
		return nil
	}
	imps, _ := projectImports(st.project)
	out := map[string]bool{}
	for _, p := range imps {
		best := ""
		for m := range reg {
			if (p == m || strings.HasPrefix(p, m+"/")) && len(m) > len(best) {
				best = m
			}
		}
		if best != "" {
			out[best] = true
		}
	}
	return out
}

// loadVendorRegistry reads the "# path version" lines of
// vendor/modules.txt, keeping the modules whose source is present.
func loadVendorRegistry(vendor string) map[string]string {
	reg := map[string]string{}
	f, err := os.Open(filepath.Join(vendor, "modules.txt"))
	if err != nil {
		return reg
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		fields := strings.Fields(sc.Text())
		if len(fields) >= 3 && fields[0] == "#" && !strings.Contains(fields[1], "=>") {
			if _, err := os.Stat(filepath.Join(vendor, filepath.FromSlash(fields[1]))); err == nil {
				reg[fields[1]] = fields[2]
			}
		}
	}
	return reg
}

// saveProjectModules writes vendor/modules.txt and the require lines of
// go.mod for the vendored modules reg.
func saveProjectModules(project, vendor string, reg map[string]string, direct map[string]bool) error {
	os.RemoveAll(filepath.Join(vendor, ".tmp"))
	mods := make([]string, 0, len(reg))
	for m := range reg {
		mods = append(mods, m)
	}
	sort.Strings(mods)

	// vendor/modules.txt
	if len(mods) == 0 {
		os.Remove(filepath.Join(vendor, "modules.txt"))
		os.Remove(vendor) // only if empty
	} else {
		var b strings.Builder
		for _, m := range mods {
			fmt.Fprintf(&b, "# %s %s\n", m, reg[m])
			explicit := "## explicit"
			if data, err := os.ReadFile(filepath.Join(vendor, filepath.FromSlash(m), "go.mod")); err == nil {
				if mf, err := modfile.ParseLax("go.mod", data, nil); err == nil && mf.Go != nil {
					explicit += "; go " + mf.Go.Version
				}
			}
			b.WriteString(explicit + "\n")
			for _, p := range modulePackages(vendor, m, mods) {
				b.WriteString(p + "\n")
			}
		}
		if err := os.WriteFile(filepath.Join(vendor, "modules.txt"), []byte(b.String()), 0o644); err != nil {
			return err
		}
	}

	// go.mod
	gomodPath := filepath.Join(project, "go.mod")
	data, err := os.ReadFile(gomodPath)
	if err != nil {
		return err
	}
	mf, err := modfile.Parse("go.mod", data, nil)
	if err != nil {
		return fmt.Errorf("go.mod: %w", err)
	}
	var reqs []*modfile.Require
	for _, m := range mods {
		reqs = append(reqs, &modfile.Require{Mod: module.Version{Path: m, Version: reg[m]}, Indirect: !direct[m]})
	}
	mf.SetRequireSeparateIndirect(reqs)
	mf.Cleanup()
	out, err := mf.Format()
	if err != nil {
		return err
	}
	if string(out) == string(data) {
		return nil
	}
	return os.WriteFile(gomodPath, out, 0o644)
}

// modulePackages lists the packages (import paths) with Go files in module
// m of the vendor directory, excluding nested modules in mods.
func modulePackages(vendor, m string, mods []string) []string {
	root := filepath.Join(vendor, filepath.FromSlash(m))
	var out []string
	filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil || !d.IsDir() {
			return nil
		}
		rel, _ := filepath.Rel(vendor, p)
		ip := filepath.ToSlash(rel)
		if p != root {
			name := d.Name()
			if name == "testdata" || name == "vendor" || strings.HasPrefix(name, ".") || strings.HasPrefix(name, "_") {
				return filepath.SkipDir
			}
			for _, other := range mods {
				if other != m && ip == other {
					return filepath.SkipDir
				}
			}
		}
		if dirHasGo(p) {
			out = append(out, ip)
		}
		return nil
	})
	sort.Strings(out)
	return out
}

// NewProjectGoMod returns the go.mod text for a new project with the given
// module path (a sanitized folder name is fine).
func NewProjectGoMod(modulePath string) string {
	mp := sanitizeModulePath(modulePath)
	return "module " + mp + "\n\ngo 1.26\n"
}

func sanitizeModulePath(s string) string {
	var b strings.Builder
	for _, r := range strings.ToLower(strings.TrimSpace(s)) {
		switch {
		case r >= 'a' && r <= 'z', r >= '0' && r <= '9', r == '-', r == '_', r == '.', r == '/':
			b.WriteRune(r)
		case r == ' ':
			b.WriteRune('-')
		}
	}
	mp := strings.Trim(path.Clean("/"+b.String()), "/")
	if mp == "" || mp == "." || module.CheckImportPath(mp) != nil {
		return "app"
	}
	return mp
}
