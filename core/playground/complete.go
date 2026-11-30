package playground

import (
	"encoding/json"
	"go/ast"
	"go/parser"
	"go/token"
	"go/types"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"unicode"

	"github.com/traefik/yaegi/v2/stdtypes"
)

// Completion kinds.
const (
	KindKeyword = "keyword"
	KindBuiltin = "builtin"
	KindPackage = "package"
	KindFunc    = "func"
	KindType    = "type"
	KindVar     = "var"
	KindConst   = "const"
	KindSnippet = "snippet"
	KindLocal   = "local"
	maxComplete = 50
)

type completion struct {
	Label  string `json:"label"`  // text shown in the list
	Insert string `json:"insert"` // text replacing the typed prefix
	Kind   string `json:"kind"`
	Detail string `json:"detail,omitempty"`
}

var keywords = []string{
	"break", "case", "chan", "const", "continue", "default", "defer", "else",
	"fallthrough", "for", "func", "go", "goto", "if", "import", "interface",
	"map", "package", "range", "return", "select", "struct", "switch", "type", "var",
}

var builtins = []string{
	"append", "cap", "clear", "close", "complex", "copy", "delete", "imag", "len",
	"make", "max", "min", "new", "panic", "print", "println", "real", "recover",
	"bool", "byte", "comparable", "complex64", "complex128", "error", "float32",
	"float64", "int", "int8", "int16", "int32", "int64", "rune", "string",
	"uint", "uint8", "uint16", "uint32", "uint64", "uintptr", "any",
	"true", "false", "nil", "iota",
}

type pkgInfo struct {
	path    string
	name    string
	members []completion // sorted by label
}

var (
	indexOnce sync.Once
	pkgByName map[string][]*pkgInfo
	pkgNames  []string
)

// buildIndex lists the exported names of the standard library from the
// types embedded in yaegi v2 (the same data the type checker uses).
func buildIndex() {
	pkgByName = map[string][]*pkgInfo{}
	u, err := stdtypes.Load()
	if err != nil {
		return
	}
	for _, tp := range u.Packages() {
		path := tp.Path()
		if blocked(path) || strings.Contains(path, "internal") || strings.HasPrefix(path, "vendor/") || strings.HasPrefix(path, "cmd/") {
			continue
		}
		p := &pkgInfo{path: path, name: tp.Name()}
		scope := tp.Scope()
		for _, name := range scope.Names() {
			if token.IsExported(name) {
				p.members = append(p.members, describeObject(scope.Lookup(name), tp))
			}
		}
		pkgByName[p.name] = append(pkgByName[p.name], p)
	}
	for name, ps := range pkgByName {
		sort.Slice(ps, func(i, j int) bool { return ps[i].path < ps[j].path })
		pkgNames = append(pkgNames, name)
	}
	sort.Strings(pkgNames)
}

// describeObject classifies an exported object and gives its type, e.g.
// Println "(a ...any) (n int, err error)".
func describeObject(obj types.Object, pkg *types.Package) completion {
	q := types.RelativeTo(pkg)
	name := obj.Name()
	c := completion{Label: name, Insert: name}
	switch o := obj.(type) {
	case *types.Func:
		c.Kind = KindFunc
		c.Detail = strings.TrimPrefix(types.TypeString(o.Type(), q), "func")
		c.Insert = name + "()"
	case *types.TypeName:
		c.Kind = KindType
		switch u := o.Type().Underlying().(type) {
		case *types.Struct:
			c.Detail = "struct"
		case *types.Interface:
			c.Detail = "interface"
		default:
			c.Detail = types.TypeString(u, q)
		}
	case *types.Var:
		c.Kind, c.Detail = KindVar, types.TypeString(o.Type(), q)
	case *types.Const:
		c.Kind, c.Detail = KindConst, types.TypeString(o.Type(), q)
	}
	c.Detail = strings.ReplaceAll(c.Detail, "interface{}", "any")
	return c
}

// Complete returns completions for the identifier being typed. prefix is the
// text immediately before the cursor, e.g. "fmt.Pri" or "pri"; code is the
// whole buffer, used for import aliases and identifiers declared by the user.
// The result is a JSON array of {"label","insert","kind","detail"}.
func Complete(code, prefix string) string {
	b, _ := json.Marshal(complete(code, prefix, nil))
	return string(b)
}

// CompleteProject is Complete for file (relative to the project folder dir):
// it also offers the names declared in the other files of the package and
// the members of the project's own and vendored packages.
func CompleteProject(dir, file, code, prefix string) string {
	b, _ := json.Marshal(complete(code, prefix, &projectRef{dir: dir, file: file}))
	return string(b)
}

type projectRef struct{ dir, file string }

// importer returns the source importer for non-standard packages.
func (p *projectRef) importer() *moduleImporter {
	u, err := stdtypes.Load()
	if err != nil {
		return nil
	}
	if p == nil {
		d := currentModulesDir()
		if d == "" {
			return nil
		}
		return &moduleImporter{u: u, src: filepath.Join(d, "src")}
	}
	mod, err := projectModule(p.dir)
	if err != nil {
		return nil
	}
	return &moduleImporter{u: u, src: filepath.Join(p.dir, "vendor"), project: p.dir, module: mod}
}

// siblingNames returns the top-level names of the other files of the
// file's package.
func (p *projectRef) siblingNames() []string {
	if p == nil {
		return nil
	}
	rel := path.Dir(filepath.ToSlash(p.file))
	pkgs, _ := projectPackageDirs(p.dir)
	var out []string
	for _, name := range pkgs[rel] {
		if path.Join(rel, name) == filepath.ToSlash(p.file) {
			continue
		}
		f, err := parser.ParseFile(token.NewFileSet(), name, mustRead(filepath.Join(p.dir, filepath.FromSlash(rel), name)), parser.SkipObjectResolution)
		if err != nil && f == nil {
			continue
		}
		for _, d := range f.Decls {
			switch d := d.(type) {
			case *ast.FuncDecl:
				if d.Recv == nil {
					out = append(out, d.Name.Name)
				}
			case *ast.GenDecl:
				for _, sp := range d.Specs {
					switch sp := sp.(type) {
					case *ast.ValueSpec:
						for _, n := range sp.Names {
							out = append(out, n.Name)
						}
					case *ast.TypeSpec:
						out = append(out, sp.Name.Name)
					}
				}
			}
		}
	}
	return out
}

func mustRead(p string) []byte {
	b, _ := os.ReadFile(p)
	return b
}

// externalMembers lists the exported names of a non-standard package.
func externalMembers(imp *moduleImporter, importPath string) []completion {
	if imp == nil {
		return nil
	}
	tp, err := imp.Import(importPath)
	if err != nil || tp == nil {
		return nil
	}
	var out []completion
	scope := tp.Scope()
	for _, name := range scope.Names() {
		if token.IsExported(name) {
			out = append(out, describeObject(scope.Lookup(name), tp))
		}
	}
	return out
}

func complete(code, prefix string, proj *projectRef) []completion {
	indexOnce.Do(buildIndex)
	out := []completion{}
	pkg, word, qualified := splitPrefix(prefix)
	imports, locals := scanCode(code)
	locals = append(locals, proj.siblingNames()...)

	if qualified {
		if p, ok := imports[pkg]; ok && !inStd(p) {
			for _, m := range externalMembers(proj.importer(), p) {
				if matches(m.Label, word) {
					out = append(out, m)
				}
			}
			return rank(out, word)
		}
		var ps []*pkgInfo
		if p, ok := imports[pkg]; ok { // imported (possibly under an alias)
			for _, cand := range pkgByName[path.Base(p)] {
				if cand.path == p {
					ps = append(ps, cand)
				}
			}
		} else {
			ps = pkgByName[pkg]
		}
		seen := map[string]bool{}
		for _, p := range ps {
			for _, m := range p.members {
				if seen[m.Label] || !matches(m.Label, word) {
					continue
				}
				seen[m.Label] = true
				out = append(out, m)
			}
		}
		return rank(out, word)
	}

	if word == "" {
		return out
	}
	seen := map[string]bool{}
	add := func(c completion) {
		if !seen[c.Label] && matches(c.Label, word) && c.Label != word {
			seen[c.Label] = true
			out = append(out, c)
		}
	}
	for _, l := range locals {
		add(completion{Label: l, Insert: l, Kind: KindLocal})
	}
	for alias, p := range imports {
		add(completion{Label: alias, Insert: alias, Kind: KindPackage, Detail: strconv.Quote(p)})
	}
	for _, k := range keywords {
		add(completion{Label: k, Insert: k, Kind: KindKeyword})
	}
	for _, s := range snippets {
		add(s)
	}
	for _, bi := range builtins {
		add(completion{Label: bi, Insert: bi, Kind: KindBuiltin})
	}
	for _, n := range pkgNames {
		add(completion{Label: n, Insert: n, Kind: KindPackage, Detail: strconv.Quote(pkgByName[n][0].path)})
	}
	return rank(out, word)
}

var snippets = []completion{
	{Label: "fori", Insert: "for i := 0; i < n; i++ {\n\t\n}", Kind: KindSnippet, Detail: "for i := 0; i < n; i++"},
	{Label: "forr", Insert: "for i, v := range xs {\n\t\n}", Kind: KindSnippet, Detail: "for i, v := range"},
	{Label: "iferr", Insert: "if err != nil {\n\treturn err\n}", Kind: KindSnippet, Detail: "if err != nil"},
	{Label: "main", Insert: "func main() {\n\t\n}", Kind: KindSnippet, Detail: "func main()"},
}

// splitPrefix extracts "pkg" and "word" from text ending at the cursor.
func splitPrefix(prefix string) (pkg, word string, qualified bool) {
	end := len(prefix)
	start := end
	for start > 0 {
		r := rune(prefix[start-1])
		if r == '_' || r >= 0x80 || unicode.IsLetter(r) || unicode.IsDigit(r) {
			start--
			continue
		}
		break
	}
	word = prefix[start:end]
	if start > 0 && prefix[start-1] == '.' {
		ps := start - 1
		for ps > 0 {
			r := rune(prefix[ps-1])
			if r == '_' || unicode.IsLetter(r) || unicode.IsDigit(r) {
				ps--
				continue
			}
			break
		}
		if ps < start-1 {
			return prefix[ps : start-1], word, true
		}
	}
	return "", word, false
}

// matches is a case-insensitive prefix match.
func matches(label, word string) bool {
	return len(label) >= len(word) && strings.EqualFold(label[:len(word)], word)
}

// rank puts exact-case prefix matches first, keeps the rest stable, and
// truncates the list.
func rank(cs []completion, word string) []completion {
	sort.SliceStable(cs, func(i, j int) bool {
		a, b := strings.HasPrefix(cs[i].Label, word), strings.HasPrefix(cs[j].Label, word)
		if a != b {
			return a
		}
		return false
	})
	if len(cs) > maxComplete {
		cs = cs[:maxComplete]
	}
	return cs
}

// scanCode returns the file's imports (local name -> path) and identifiers it
// declares. It tolerates syntax errors, since the user is mid-edit.
func scanCode(code string) (map[string]string, []string) {
	imports := map[string]string{}
	fset := token.NewFileSet()
	f, _ := parser.ParseFile(fset, FileName, code, parser.AllErrors|parser.SkipObjectResolution)
	if f == nil {
		return imports, nil
	}
	for _, im := range f.Imports {
		p, err := strconv.Unquote(im.Path.Value)
		if err != nil {
			continue
		}
		name := path.Base(p)
		if im.Name != nil {
			name = im.Name.Name
		}
		if name != "_" && name != "." {
			imports[name] = p
		}
	}
	seen := map[string]bool{}
	var locals []string
	addID := func(id *ast.Ident) {
		if id != nil && id.Name != "_" && !seen[id.Name] {
			seen[id.Name] = true
			locals = append(locals, id.Name)
		}
	}
	ast.Inspect(f, func(n ast.Node) bool {
		switch d := n.(type) {
		case *ast.FuncDecl:
			addID(d.Name)
		case *ast.TypeSpec:
			addID(d.Name)
		case *ast.ValueSpec:
			for _, id := range d.Names {
				addID(id)
			}
		case *ast.AssignStmt:
			if d.Tok == token.DEFINE {
				for _, e := range d.Lhs {
					if id, ok := e.(*ast.Ident); ok {
						addID(id)
					}
				}
			}
		case *ast.Field:
			for _, id := range d.Names {
				addID(id)
			}
		case *ast.RangeStmt:
			if id, ok := d.Key.(*ast.Ident); ok {
				addID(id)
			}
			if id, ok := d.Value.(*ast.Ident); ok {
				addID(id)
			}
		}
		return true
	})
	sort.Strings(locals)
	return imports, locals
}

// inStd reports whether p is a standard library package (a module path
// without a dot, such as "myapp", is not).
func inStd(p string) bool {
	u, err := stdtypes.Load()
	if err != nil {
		return isStd(p)
	}
	return u.Has(p)
}
