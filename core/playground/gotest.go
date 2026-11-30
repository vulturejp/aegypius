package playground

// go test: running the Test, Benchmark and Fuzz (seed corpus) functions of
// a package.
//
// The native testing package cannot be driven by an interpreted program
// (yaegi v2 refuses testing.Main and friends, and a *testing.T cannot be
// made outside of the test binary), so the tests run against a stand-in
// written in Go and interpreted with them (testshim/testing.go.txt). For a
// run, the package is copied, and in the copy:
//
//   - the _test.go files are renamed to *_test.aeg.go (the loader leaves
//     out _test.go files); messages name them as _test.go again;
//   - their import "testing" becomes the stand-in, by editing the import
//     path in place (every line keeps its number);
//   - external test files (package p_test) go to a package of their own
//     below the package (aegypius_xtest);
//   - a generated main calls the stand-in's Main with the functions found
//     in the files. In a main package, the generated main replaces func
//     main, which is renamed in place.
//
// The output is the one of go test -v; Result.Status is "ok" when every
// test passed, "test-failed" otherwise (or "panic", "error", ... as for a
// run).

import (
	"context"
	_ "embed"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"unicode"
	"unicode/utf8"
)

//go:embed testshim/testing.go.txt
var testShimSource string

const (
	shimDir    = "aegypiustesting"
	xtestDir   = "aegypius_xtest"
	testMainPk = "aegypius_testmain"
	testSuffix = ".aeg.go" // x_test.go → x_test.aeg.go
)

// HasTests reports whether code (a single-file program) declares Test,
// Benchmark or Fuzz functions.
func HasTests(code string) bool {
	f, err := parser.ParseFile(token.NewFileSet(), FileName, code, parser.SkipObjectResolution)
	if err != nil || f == nil {
		return false
	}
	return len(findTests(f).all()) > 0
}

// ProjectHasTests reports whether the package in dir/rel (rel "" or "."
// for the root) of a project has _test.go files.
func ProjectHasTests(dir, rel string) bool {
	ents, err := os.ReadDir(filepath.Join(dir, filepath.FromSlash(rel)))
	if err != nil {
		return false
	}
	for _, e := range ents {
		if !e.IsDir() && strings.HasSuffix(e.Name(), "_test.go") {
			return true
		}
	}
	return false
}

// TestFile runs the tests of a single-file program (Test functions next
// to the code, as the Go Playground runs them). RunOptions.Args are the
// test flags (-run, -skip, -bench, -benchtime, -short).
func TestFile(code string, opts *RunOptions, sink OutputSink) *Result {
	return execute(func(ctx context.Context, st *runState, opts *RunOptions, args []string, out *os.File) *Result {
		return testProgram(ctx, st, code, opts, args, out)
	}, opts, sink).testResult("")
}

// TestProject runs the tests of the package in dir/rel (rel "" or "." for
// the root) of a project. The working directory is the package directory,
// as with go test. Errors name files relative to dir.
func TestProject(dir, rel string, opts *RunOptions, sink OutputSink) *Result {
	if opts == nil {
		opts = NewRunOptions()
	}
	rel = path.Clean(filepath.ToSlash(rel))
	if rel == "" {
		rel = "."
	}
	o := *opts
	o.WorkDir = filepath.Join(dir, filepath.FromSlash(rel))
	return execute(func(ctx context.Context, st *runState, opts *RunOptions, args []string, out *os.File) *Result {
		return testProject(ctx, st, dir, rel, opts, args, out)
	}, &o, sink).testResult(rel)
}

// testResult turns the exit status of the test program into the status of
// the tests, and points at the first failure in a test file.
func (r *Result) testResult(rel string) *Result {
	if r.Status != "ok" {
		return r
	}
	for _, code := range []string{"1", "2"} {
		if s := "\nProgram exited: status " + code + ".\n"; strings.HasSuffix(r.Output, s) {
			r.Output = strings.TrimSuffix(r.Output, s)
			r.Status = "test-failed"
			r.ErrorMessage = "tests failed"
		}
	}
	if r.Status == "test-failed" {
		if file, line, msg, ok := firstTestFailure(r.Output); ok {
			r.ErrorFile = file
			if rel != "." && rel != "" {
				r.ErrorFile = path.Join(rel, file)
			}
			r.ErrorLine, r.ErrorMessage = line, msg
		}
	}
	return r
}

// testLocRE matches a message of a test ("    x_test.go:12: msg") or the
// place of a panic ("    x_test.go:12").
var testLocRE = regexp.MustCompile(`^\s+(\S+\.go):(\d+)(?::\s?(.*))?$`)

// firstTestFailure returns the place of a panic, or else the first message
// of the first failed test that has one.
func firstTestFailure(out string) (file string, line int, msg string, ok bool) {
	lines := strings.Split(out, "\n")
	for i, l := range lines {
		if strings.HasPrefix(l, "panic: ") && strings.HasSuffix(l, " [recovered]") && i+1 < len(lines) {
			if m := testLocRE.FindStringSubmatch(lines[i+1]); m != nil {
				n, _ := strconv.Atoi(m[2])
				return m[1], n, strings.TrimSuffix(strings.TrimPrefix(l, "panic: "), " [recovered]"), true
			}
		}
	}
	first := map[string][]string{}
	current := ""
	for _, l := range lines {
		t := strings.TrimSpace(l)
		switch {
		case strings.HasPrefix(t, "=== RUN   "):
			current = strings.TrimPrefix(t, "=== RUN   ")
		case strings.HasPrefix(t, "--- FAIL: "):
			name, _, _ := strings.Cut(strings.TrimPrefix(t, "--- FAIL: "), " (")
			if m := first[name]; m != nil {
				n, _ := strconv.Atoi(m[2])
				return m[1], n, strings.TrimSpace(m[3]), true
			}
		default:
			if m := testLocRE.FindStringSubmatch(l); m != nil && current != "" && first[current] == nil {
				first[current] = m
			}
		}
	}
	return "", 0, "", false
}

// testFuncs are the test functions of a package, by kind.
type testFuncs struct {
	tests, benchmarks, fuzz []string
	testMain                bool
}

func (t testFuncs) all() []string {
	out := append(append(append([]string{}, t.tests...), t.benchmarks...), t.fuzz...)
	if t.testMain {
		out = append(out, "TestMain")
	}
	return out
}

func (t *testFuncs) add(o testFuncs) {
	t.tests = append(t.tests, o.tests...)
	t.benchmarks = append(t.benchmarks, o.benchmarks...)
	t.fuzz = append(t.fuzz, o.fuzz...)
	t.testMain = t.testMain || o.testMain
}

// findTests returns the test functions of f: TestXxx(*testing.T),
// BenchmarkXxx(*testing.B), FuzzXxx(*testing.F) and TestMain(*testing.M),
// where testing is the file's name for package testing.
func findTests(f *ast.File) testFuncs {
	var tf testFuncs
	name := ""
	for _, im := range f.Imports {
		if p, _ := strconv.Unquote(im.Path.Value); p == "testing" {
			name = "testing"
			if im.Name != nil {
				name = im.Name.Name
			}
		}
	}
	if name == "" || name == "_" {
		return tf
	}
	for _, d := range f.Decls {
		fd, ok := d.(*ast.FuncDecl)
		if !ok || fd.Recv != nil || fd.Type.TypeParams != nil || fd.Type.Params.NumFields() != 1 || fd.Type.Results.NumFields() != 0 {
			continue
		}
		star, ok := fd.Type.Params.List[0].Type.(*ast.StarExpr)
		if !ok {
			continue
		}
		sel, ok := star.X.(*ast.SelectorExpr)
		if !ok {
			continue
		}
		if id, ok := sel.X.(*ast.Ident); !ok || id.Name != name {
			continue
		}
		n := fd.Name.Name
		switch {
		case n == "TestMain" && sel.Sel.Name == "M":
			tf.testMain = true
		case isTestName(n, "Test") && sel.Sel.Name == "T":
			tf.tests = append(tf.tests, n)
		case isTestName(n, "Benchmark") && sel.Sel.Name == "B":
			tf.benchmarks = append(tf.benchmarks, n)
		case isTestName(n, "Fuzz") && sel.Sel.Name == "F":
			tf.fuzz = append(tf.fuzz, n)
		}
	}
	return tf
}

// isTestName is go test's rule: the prefix, then nothing or a character
// that is not a lower-case letter.
func isTestName(name, prefix string) bool {
	if !strings.HasPrefix(name, prefix) {
		return false
	}
	if len(name) == len(prefix) {
		return true
	}
	r, _ := utf8.DecodeRuneInString(name[len(prefix):])
	return !unicode.IsLower(r)
}

// edit replaces src[off:off+n] (byte offsets) with s.
type edit struct {
	off, n int
	s      string
}

func applyEdits(src string, edits []edit) string {
	sort.Slice(edits, func(i, j int) bool { return edits[i].off > edits[j].off })
	for _, e := range edits {
		src = src[:e.off] + e.s + src[e.off+e.n:]
	}
	return src
}

// rewriteTestFile points the import of testing at the stand-in (keeping
// the name testing), renames func main when renameMain is set, and sets
// the package name when pkgName is not "". Each edit stays on its line.
func rewriteTestFile(fset *token.FileSet, f *ast.File, src, shimPath string, renameMain bool, pkgName string) string {
	var edits []edit
	off := func(p token.Pos) int { return fset.Position(p).Offset }
	for _, im := range f.Imports {
		if p, _ := strconv.Unquote(im.Path.Value); p == "testing" {
			s := strconv.Quote(shimPath)
			if im.Name == nil {
				s = "testing " + s
			}
			edits = append(edits, edit{off(im.Path.Pos()), len(im.Path.Value), s})
		}
	}
	if renameMain {
		for _, d := range f.Decls {
			if fd, ok := d.(*ast.FuncDecl); ok && fd.Recv == nil && fd.Name.Name == "main" {
				edits = append(edits, edit{off(fd.Name.Pos()), len("main"), "_aegypiusMain"})
			}
		}
	}
	if pkgName != "" && f.Name.Name != pkgName {
		edits = append(edits, edit{off(f.Name.Pos()), len(f.Name.Name), pkgName})
	}
	return applyEdits(src, edits)
}

// testMainSource is the generated main: pkgs maps a package qualifier to
// its import path ("" qualifier: the functions are in package main itself).
func testMainSource(report, shimPath string, imports map[string]string, funcs map[string]testFuncs) string {
	var b strings.Builder
	b.WriteString("package main\n\nimport (\n")
	fmt.Fprintf(&b, "\taegt %q\n", shimPath)
	var quals []string
	for q := range funcs {
		quals = append(quals, q)
	}
	sort.Strings(quals)
	for _, q := range quals {
		if imports[q] != "" {
			fmt.Fprintf(&b, "\t%s %q\n", q, imports[q])
		}
	}
	b.WriteString(")\n\nfunc main() {\n")
	ref := func(q, n string) string {
		if q == "" {
			return n
		}
		return q + "." + n
	}
	b.WriteString("\taegt.Main(" + strconv.Quote(report) + ",\n\t\t[]aegt.InternalTest{")
	for _, q := range quals {
		for _, n := range funcs[q].tests {
			fmt.Fprintf(&b, "{%q, %s}, ", n, ref(q, n))
		}
	}
	b.WriteString("},\n\t\t[]aegt.InternalBenchmark{")
	for _, q := range quals {
		for _, n := range funcs[q].benchmarks {
			fmt.Fprintf(&b, "{%q, %s}, ", n, ref(q, n))
		}
	}
	b.WriteString("},\n\t\t[]aegt.InternalFuzzTarget{")
	for _, q := range quals {
		for _, n := range funcs[q].fuzz {
			fmt.Fprintf(&b, "{%q, %s}, ", n, ref(q, n))
		}
	}
	b.WriteString("},\n\t\t")
	main := "nil"
	for _, q := range quals {
		if funcs[q].testMain {
			main = ref(q, "TestMain")
		}
	}
	b.WriteString(main + ")\n}\n")
	return b.String()
}

// testProgram runs the tests of a single-file program: the file becomes
// package main (with its func main renamed) next to the generated main.
func testProgram(ctx context.Context, st *runState, code string, opts *RunOptions, args []string, out *os.File) *Result {
	if r := checkBlockedImports(code, FileName); r != nil {
		return r
	}
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, FileName, code, parser.SkipObjectResolution)
	if err != nil {
		return buildError(err.Error(), func(string) bool { return true })
	}
	tf := findTests(f)
	if len(tf.all()) == 0 {
		msg := "no test functions (func TestXxx(t *testing.T)) in the file"
		return &Result{Status: "error", ErrorMessage: msg, Output: msg + "\n"}
	}
	gopath := currentModulesDir()
	if gopath == "" {
		tmp, err := os.MkdirTemp("", "gopath-")
		if err != nil {
			return internalError(err)
		}
		defer os.RemoveAll(tmp)
		gopath = tmp
	}
	runRoot := filepath.Join(gopath, "src", "_run")
	if err := os.MkdirAll(runRoot, 0o755); err != nil {
		return internalError(err)
	}
	dir, err := os.MkdirTemp(runRoot, "t")
	if err != nil {
		return internalError(err)
	}
	defer os.RemoveAll(dir)
	pkg := "_run/" + filepath.Base(dir)
	shimPath := pkg + "/" + shimDir
	src := rewriteTestFile(fset, f, code, shimPath, true, "main")
	files := map[string]string{
		FileName:                src,
		"aegypius_testmain.go":  testMainSource("prog", shimPath, nil, map[string]testFuncs{"": tf}),
		shimDir + "/testing.go": testShimSource,
	}
	for name, s := range files {
		p := filepath.Join(dir, filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			return internalError(err)
		}
		if err := os.WriteFile(p, []byte(s), 0o644); err != nil {
			return internalError(err)
		}
	}
	return runTarget(ctx, st, target{
		dir: dir, gopath: gopath, pkgPath: pkg,
		clean:    func(s string) string { return cleanV2Paths(s, dir, gopath) },
		userFile: func(f string) bool { return f == "" || f == FileName },
	}, opts, args, out)
}

// testProject copies the project, prepares the package rel for its tests
// (see the comment at the top) and runs them.
func testProject(ctx context.Context, st *runState, project, rel string, opts *RunOptions, args []string, out *os.File) *Result {
	mod, err := projectModule(project)
	if err != nil {
		return &Result{Status: "error", ErrorMessage: err.Error(), Output: err.Error() + "\n\nGo build failed.\n"}
	}
	tmp, err := os.MkdirTemp("", "gotest-")
	if err != nil {
		return internalError(err)
	}
	defer os.RemoveAll(tmp)
	copyDir := filepath.Join(tmp, filepath.Base(project))
	if err := copyTree(project, copyDir); err != nil {
		return internalError(err)
	}
	pkgDir := filepath.Join(copyDir, filepath.FromSlash(rel))
	pkgPath := mod
	if rel != "." {
		pkgPath = mod + "/" + rel
	}
	shimPath := mod + "/" + shimDir
	if err := writeFile(filepath.Join(copyDir, shimDir, "testing.go"), testShimSource); err != nil {
		return internalError(err)
	}

	ctxb := buildContext()
	ents, err := os.ReadDir(pkgDir)
	if err != nil {
		return internalError(err)
	}
	// The package name, from the non-test files (or the in-package tests).
	pkgName := ""
	type goFile struct {
		name string
		src  string
		f    *ast.File
		fset *token.FileSet
	}
	var plain, inTests, xTests []goFile
	for _, e := range ents {
		name := e.Name()
		if e.IsDir() || !strings.HasSuffix(name, ".go") {
			continue
		}
		if ok, err := ctxb.MatchFile(pkgDir, name); err != nil || !ok {
			continue
		}
		data, err := os.ReadFile(filepath.Join(pkgDir, name))
		if err != nil {
			return internalError(err)
		}
		fset := token.NewFileSet()
		f, err := parser.ParseFile(fset, name, data, parser.SkipObjectResolution)
		if err != nil {
			return buildError(path.Join(rel, name)+strings.TrimPrefix(err.Error(), name), func(string) bool { return true })
		}
		if r := checkBlockedImports(string(data), path.Join(rel, name)); r != nil {
			return r
		}
		gf := goFile{name, string(data), f, fset}
		switch {
		case !strings.HasSuffix(name, "_test.go"):
			plain = append(plain, gf)
			pkgName = f.Name.Name
		case strings.HasSuffix(f.Name.Name, "_test"):
			xTests = append(xTests, gf)
		default:
			inTests = append(inTests, gf)
			if pkgName == "" {
				pkgName = f.Name.Name
			}
		}
	}
	if len(inTests)+len(xTests) == 0 {
		msg := "no test files in " + path.Join(path.Base(project), rel)
		return &Result{Status: "error", ErrorMessage: msg, Output: msg + "\n"}
	}
	isMain := pkgName == "main"
	if isMain && len(xTests) > 0 {
		msg := "external tests (package main_test) of a main package are not supported"
		return &Result{Status: "error", ErrorMessage: msg, Output: msg + "\n"}
	}

	funcs := map[string]testFuncs{}
	imports := map[string]string{}
	inQual, xQual := "_p", "_x"
	if isMain {
		inQual = ""
	}
	var inTF, xTF testFuncs
	for _, gf := range plain {
		if isMain {
			src := rewriteTestFile(gf.fset, gf.f, gf.src, shimPath, true, "")
			if err := writeFile(filepath.Join(pkgDir, gf.name), src); err != nil {
				return internalError(err)
			}
		}
	}
	for _, gf := range inTests {
		inTF.add(findTests(gf.f))
		src := rewriteTestFile(gf.fset, gf.f, gf.src, shimPath, isMain, "")
		os.Remove(filepath.Join(pkgDir, gf.name))
		if err := writeFile(filepath.Join(pkgDir, strings.TrimSuffix(gf.name, ".go")+testSuffix), src); err != nil {
			return internalError(err)
		}
	}
	for _, gf := range xTests {
		xTF.add(findTests(gf.f))
		src := rewriteTestFile(gf.fset, gf.f, gf.src, shimPath, false, "")
		os.Remove(filepath.Join(pkgDir, gf.name))
		if err := writeFile(filepath.Join(pkgDir, xtestDir, strings.TrimSuffix(gf.name, ".go")+testSuffix), src); err != nil {
			return internalError(err)
		}
	}
	funcs[inQual] = inTF
	if len(xTests) > 0 {
		funcs[xQual] = xTF
		imports[xQual] = pkgPath + "/" + xtestDir
	}
	if !isMain {
		imports[inQual] = pkgPath
	}
	mainSrc := testMainSource(pkgPath, shimPath, imports, funcs)
	mainDir, mainPkg := pkgDir, pkgPath
	if !isMain {
		mainDir, mainPkg = filepath.Join(copyDir, testMainPk), mod+"/"+testMainPk
	}
	if err := writeFile(filepath.Join(mainDir, "aegypius_testmain.go"), mainSrc); err != nil {
		return internalError(err)
	}
	clean := func(s string) string {
		s = cleanV2Paths(s, copyDir, "")
		s = strings.ReplaceAll(s, "/"+xtestDir+"/", "/")
		s = strings.ReplaceAll(s, xtestDir+"/", "")
		return strings.ReplaceAll(s, testSuffix, ".go")
	}
	return runTarget(ctx, st, target{
		dir: copyDir, root: copyDir, pkgPath: mainPkg,
		clean: clean,
		userFile: func(f string) bool {
			return strings.HasSuffix(f, ".go") && !strings.HasPrefix(f, "vendor/") && !filepath.IsAbs(f) &&
				!strings.HasPrefix(f, "$") && !strings.HasPrefix(f, shimDir+"/") && !strings.HasPrefix(f, testMainPk+"/") &&
				!strings.HasSuffix(f, "aegypius_testmain.go")
		},
	}, opts, args, out)
}

func writeFile(p, s string) error {
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		return err
	}
	return os.WriteFile(p, []byte(s), 0o644)
}

// copyTree copies the regular files and directories of src to dst
// (hidden entries are left out).
func copyTree(src, dst string) error {
	return filepath.WalkDir(src, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(src, p)
		if rel != "." && strings.HasPrefix(d.Name(), ".") {
			if d.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		target := filepath.Join(dst, rel)
		if d.IsDir() {
			return os.MkdirAll(target, 0o755)
		}
		if !d.Type().IsRegular() {
			return nil
		}
		data, err := os.ReadFile(p)
		if err != nil {
			return err
		}
		return os.WriteFile(target, data, 0o644)
	})
}
