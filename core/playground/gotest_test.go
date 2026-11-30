package playground

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestGoTestSingleFile(t *testing.T) {
	code := `package main

import (
	"fmt"
	"testing"
)

func Add(a, b int) int { return a + b }

func main() { fmt.Println(Add(1, 2)) }

func check(t *testing.T, got, want int) {
	t.Helper()
	if got != want {
		t.Errorf("got %d, want %d", got, want)
	}
}

func TestAdd(t *testing.T) {
	check(t, Add(1, 2), 3)
	t.Log("fine")
}

func TestTable(t *testing.T) {
	for _, c := range []struct{ a, b, want int }{{1, 1, 2}, {2, 2, 5}} {
		t.Run(fmt.Sprint(c.a, "+", c.b), func(t *testing.T) {
			check(t, Add(c.a, c.b), c.want)
		})
	}
}

func TestFatal(t *testing.T) {
	t.Fatal("stop here")
	t.Log("not reached")
}

func TestSkip(t *testing.T) { t.Skip("later") }
`
	r := TestFile(code, nil, nil)
	want := []string{
		"=== RUN   TestAdd\n    prog.go:21: fine\n--- PASS: TestAdd (",
		"=== RUN   TestTable/2+2\n        prog.go:27: got 4, want 5\n",
		"--- FAIL: TestTable (",
		"    --- PASS: TestTable/1+1 (",
		"    --- FAIL: TestTable/2+2 (",
		"    prog.go:33: stop here\n--- FAIL: TestFatal (",
		"--- SKIP: TestSkip (",
		"FAIL\nFAIL\tprog\t",
	}
	for _, w := range want {
		if !strings.Contains(r.Output, w) {
			t.Errorf("missing %q", w)
		}
	}
	if strings.Contains(r.Output, "not reached") || strings.Contains(r.Output, "Program exited") {
		t.Errorf("unexpected text")
	}
	if r.Status != "test-failed" || r.ErrorLine != 27 || r.ErrorMessage != "got 4, want 5" {
		t.Errorf("status %s line %d msg %q", r.Status, r.ErrorLine, r.ErrorMessage)
	}
	if t.Failed() {
		t.Log(r.Output)
	}

	o := NewRunOptions()
	o.Args = "-run Add"
	r = TestFile(code, o, nil)
	if r.Status != "ok" || !strings.Contains(r.Output, "PASS\nok  \tprog\t") || strings.Contains(r.Output, "TestTable") {
		t.Errorf("-run: %s\n%s", r.Status, r.Output)
	}
	if !HasTests(code) || HasTests("package main\nfunc main() {}\n") {
		t.Error("HasTests")
	}
}

func TestGoTestPanicAndMain(t *testing.T) {
	code := `package main

import (
	"fmt"
	"os"
	"testing"
)

func TestMain(m *testing.M) {
	fmt.Println("setup")
	code := m.Run()
	fmt.Println("teardown")
	os.Exit(code)
}

func TestBoom(t *testing.T) {
	var s []int
	_ = s[3]
}

func TestAfter(t *testing.T) {}
`
	r := TestFile(code, nil, nil)
	for _, w := range []string{"setup\n", "--- FAIL: TestBoom", "panic: runtime error: index out of range [3] with length 0 [recovered]\n    prog.go:18\n", "teardown\n"} {
		if !strings.Contains(r.Output, w) {
			t.Errorf("missing %q", w)
		}
	}
	if strings.Contains(r.Output, "TestAfter") || r.Status != "test-failed" || r.ErrorLine != 18 {
		t.Errorf("status %s line %d", r.Status, r.ErrorLine)
	}
	if t.Failed() {
		t.Log(r.Output)
	}
}

func TestGoTestBenchAndFuzz(t *testing.T) {
	code := `package main

import (
	"strings"
	"testing"
)

func BenchmarkRepeat(b *testing.B) {
	for b.Loop() {
		strings.Repeat("x", 10)
	}
}

func FuzzUpper(f *testing.F) {
	f.Add("abc")
	f.Add("Go")
	f.Fuzz(func(t *testing.T, s string) {
		if strings.ToUpper(s) == s {
			t.Errorf("%q is upper already", s)
		}
	})
}
`
	o := NewRunOptions()
	o.Args = "-bench . -benchtime 100ms -run Nothing"
	r := TestFile(code, o, nil)
	if r.Status != "ok" || !strings.Contains(r.Output, "BenchmarkRepeat ") || !strings.Contains(r.Output, " ns/op") {
		t.Errorf("bench: %s\n%s", r.Status, r.Output)
	}
	r = TestFile(code, nil, nil)
	if r.Status != "ok" || !strings.Contains(r.Output, "--- PASS: FuzzUpper/seed#1") {
		t.Errorf("fuzz: %s\n%s", r.Status, r.Output)
	}
}

func TestGoTestProject(t *testing.T) {
	dir := t.TempDir()
	files := map[string]string{
		"go.mod": "module calc\n\ngo 1.22\n",
		"main.go": `package main

import (
	"fmt"
	"calc/mathx"
)

func main() { fmt.Println(mathx.Double(2)) }

func greeting() string { return "hi" }
`,
		"main_test.go": `package main

import "testing"

func TestGreeting(t *testing.T) {
	if greeting() != "hi" {
		t.Fatal("bad")
	}
}
`,
		"mathx/mathx.go": "package mathx\n\nfunc Double(n int) int { return n * 2 }\n\nfunc half(n int) int { return n / 2 }\n",
		"mathx/mathx_test.go": `package mathx

import (
	"os"
	"testing"
)

func TestHalf(t *testing.T) {
	if half(4) != 2 {
		t.Error("half")
	}
}

func TestData(t *testing.T) {
	b, err := os.ReadFile("testdata/in.txt")
	if err != nil || string(b) != "data" {
		t.Errorf("testdata: %q %v", b, err)
	}
}
`,
		"mathx/testdata/in.txt": "data",
		"mathx/ext_test.go": `package mathx_test

import (
	"testing"

	"calc/mathx"
)

func TestDouble(t *testing.T) {
	if got := mathx.Double(3); got != 7 {
		t.Errorf("Double(3) = %d", got)
	}
}
`,
	}
	for name, s := range files {
		p := filepath.Join(dir, name)
		os.MkdirAll(filepath.Dir(p), 0o755)
		os.WriteFile(p, []byte(s), 0o644)
	}
	r := TestProject(dir, ".", nil, nil)
	if r.Status != "ok" || !strings.Contains(r.Output, "--- PASS: TestGreeting") || !strings.Contains(r.Output, "ok  \tcalc\t") {
		t.Errorf("root: %s\n%s", r.Status, r.Output)
	}
	r = TestProject(dir, "mathx", nil, nil)
	for _, w := range []string{"--- PASS: TestHalf", "--- PASS: TestData", "    ext_test.go:11: Double(3) = 6\n--- FAIL: TestDouble", "FAIL\tcalc/mathx\t"} {
		if !strings.Contains(r.Output, w) {
			t.Errorf("mathx: missing %q", w)
		}
	}
	if r.Status != "test-failed" || r.ErrorFile != "mathx/ext_test.go" || r.ErrorLine != 11 {
		t.Errorf("mathx: %s %s:%d", r.Status, r.ErrorFile, r.ErrorLine)
	}
	if t.Failed() {
		t.Log(r.Output)
	}
	// A compile error in a test file names it.
	os.WriteFile(filepath.Join(dir, "mathx/mathx_test.go"), []byte("package mathx\n\nimport \"testing\"\n\nfunc TestX(t *testing.T) { undefinedThing() }\n"), 0o644)
	r = TestProject(dir, "mathx", nil, nil)
	if r.Status != "error" || r.ErrorFile != "mathx/mathx_test.go" || r.ErrorLine != 5 {
		t.Errorf("build error: %s %s:%d\n%s", r.Status, r.ErrorFile, r.ErrorLine, r.Output)
	}
	if !ProjectHasTests(dir, "mathx") || ProjectHasTests(dir, "mathx/testdata") {
		t.Error("ProjectHasTests")
	}
}
