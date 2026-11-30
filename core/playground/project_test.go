package playground

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// writeProject creates a project folder from relative path -> content.
func writeProject(t *testing.T, files map[string]string) string {
	t.Helper()
	dir := filepath.Join(t.TempDir(), "myapp")
	for name, content := range files {
		p := filepath.Join(dir, filepath.FromSlash(name))
		os.MkdirAll(filepath.Dir(p), 0o755)
		if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return dir
}

var baseProject = map[string]string{
	"go.mod":         NewProjectGoMod("myapp"),
	"main.go":        "package main\n\nimport (\n\t\"fmt\"\n\n\t\"myapp/greet\"\n)\n\nfunc main() {\n\tfmt.Println(greet.Hello(name()))\n}\n",
	"util.go":        "package main\n\nfunc name() string { return \"Gopher\" }\n",
	"greet/greet.go": "package greet\n\n// Hello greets.\nfunc Hello(n string) string { return \"Hello, \" + n }\n",
}

func copyFiles(m map[string]string, extra map[string]string) map[string]string {
	out := map[string]string{}
	for k, v := range m {
		out[k] = v
	}
	for k, v := range extra {
		out[k] = v
	}
	return out
}

func TestProjectRunsAllFilesAndOwnPackages(t *testing.T) {
	dir := writeProject(t, baseProject)
	r := ExecuteProject(dir, nil, nil)
	if r.Status != "ok" || r.Output != "Hello, Gopher\n" {
		t.Fatalf("got %+v", r)
	}
	if ProjectModulePath(dir) != "myapp" {
		t.Fatal("module path")
	}
}

func TestProjectBuildErrorNamesTheFile(t *testing.T) {
	dir := writeProject(t, copyFiles(baseProject, map[string]string{
		"greet/greet.go": "package greet\n\nfunc Hello(n string) string {\n\treturn undefinedThing + n\n}\n",
	}))
	r := ExecuteProject(dir, nil, nil)
	if r.Status != "error" || r.ErrorFile != "greet/greet.go" || r.ErrorLine != 4 || !strings.Contains(r.Output, "greet/greet.go:4:9: undefined: undefinedThing") {
		t.Fatalf("got %+v", r)
	}
}

func TestProjectPanicNamesTheFile(t *testing.T) {
	dir := writeProject(t, copyFiles(baseProject, map[string]string{
		"greet/greet.go": "package greet\n\nfunc Hello(n string) string {\n\tvar m map[string]int\n\tm[n] = 1\n\treturn n\n}\n",
	}))
	r := ExecuteProject(dir, nil, nil)
	if r.Status != "panic" || r.ErrorFile != "greet/greet.go" || r.ErrorLine != 5 || !strings.Contains(r.Output, "assignment to entry in nil map") {
		t.Fatalf("got %+v", r)
	}
}

func TestProjectBlockedImport(t *testing.T) {
	dir := writeProject(t, copyFiles(baseProject, map[string]string{
		"greet/run.go": "package greet\n\nimport _ \"os/exec\"\n",
	}))
	r := ExecuteProject(dir, nil, nil)
	if r.Status != "error" || r.ErrorFile != "greet/run.go" || r.ErrorLine != 3 {
		t.Fatalf("got %+v", r)
	}
}

func TestProjectNeedsMainAtRoot(t *testing.T) {
	dir := writeProject(t, map[string]string{"go.mod": NewProjectGoMod("x"), "lib/lib.go": "package lib\n"})
	if r := ExecuteProject(dir, nil, nil); r.Status != "error" || !strings.Contains(r.Output, "package main") {
		t.Fatalf("got %+v", r)
	}
}

func TestCheckProject(t *testing.T) {
	dir := writeProject(t, baseProject)
	get := func(file, code string) []diagnostic {
		var d []diagnostic
		json.Unmarshal([]byte(CheckProject(dir, file, code)), &d)
		return d
	}
	if d := get("main.go", baseProject["main.go"]); len(d) != 0 {
		t.Fatalf("clean project: %v", d)
	}
	// Unsaved edit of main.go: name() comes from util.go, greet from the project.
	edited := "package main\n\nimport (\n\t\"fmt\"\n\n\t\"myapp/greet\"\n)\n\nfunc main() {\n\tx := 1\n\tfmt.Println(greet.Hello(name()), greet.Nope)\n}\n"
	d := get("main.go", edited)
	if len(d) != 2 || d[0].Line != 10 || !strings.Contains(d[0].Msg, "declared and not used") || !strings.Contains(d[1].Msg, "Nope") {
		t.Fatalf("edited: %v", d)
	}
	if d := get("greet/greet.go", baseProject["greet/greet.go"]); len(d) != 0 {
		t.Fatalf("package greet: %v", d)
	}
	if d := get("main.go", "package main\nfunc main( {\n"); len(d) == 0 || d[0].File != "" {
		t.Fatalf("syntax: %v", d)
	}
}

func TestCompleteProject(t *testing.T) {
	dir := writeProject(t, baseProject)
	get := func(prefix string) string {
		var cs []completion
		json.Unmarshal([]byte(CompleteProject(dir, "main.go", baseProject["main.go"], prefix)), &cs)
		var l []string
		for _, c := range cs {
			l = append(l, c.Label+":"+c.Detail)
		}
		return strings.Join(l, ",")
	}
	if got := get("\tna"); !strings.Contains(got, "name:") {
		t.Errorf("sibling name: %s", got)
	}
	if got := get("\tgreet.He"); got != "Hello:(n string) string" {
		t.Errorf("own package: %s", got)
	}
}

func TestProjectModulesVendor(t *testing.T) {
	startFakeProxy(t, testModules, "")
	dir := writeProject(t, copyFiles(baseProject, map[string]string{
		"main.go": "package main\n\nimport (\n\t\"fmt\"\n\n\t\"example.com/greet\"\n\tmygreet \"myapp/greet\"\n)\n\nfunc main() {\n\tfmt.Println(greet.Hello(\"go\"), mygreet.Hello(name()))\n}\n",
	}))
	var missing []string
	json.Unmarshal([]byte(MissingProjectImports(dir, baseProject["main.go"])), &missing)
	if len(missing) != 0 {
		t.Fatalf("own package reported missing: %v", missing)
	}
	code, _ := os.ReadFile(filepath.Join(dir, "main.go"))
	json.Unmarshal([]byte(MissingProjectImports(dir, string(code))), &missing)
	if len(missing) != 1 || missing[0] != "example.com/greet" {
		t.Fatalf("missing = %v", missing)
	}

	r := decodeFetch(t, FetchProjectImports(dir, nil))
	if r.Error != "" {
		t.Fatal(r.Error)
	}
	if got := ProjectModules(dir); got != `[{"path":"example.com/greet","version":"v1.0.0"},{"path":"example.com/util","version":"v1.1.0"}]` {
		t.Fatalf("modules = %s", got)
	}
	gomod, _ := os.ReadFile(filepath.Join(dir, "go.mod"))
	if !strings.Contains(string(gomod), "require example.com/greet v1.0.0\n") || !strings.Contains(string(gomod), "example.com/util v1.1.0 // indirect") {
		t.Fatalf("go.mod:\n%s", gomod)
	}
	mt, _ := os.ReadFile(filepath.Join(dir, "vendor", "modules.txt"))
	want := "# example.com/greet v1.0.0\n## explicit; go 1.21\nexample.com/greet\n# example.com/util v1.1.0\n## explicit\nexample.com/util\n"
	if string(mt) != want {
		t.Fatalf("modules.txt:\n%s", mt)
	}
	if out := ExecuteProject(dir, nil, nil); out.Output != "Hello, GO!! Hello, Gopher\n" {
		t.Fatalf("run: %+v", out)
	}
	var d []diagnostic
	json.Unmarshal([]byte(CheckProject(dir, "main.go", string(code))), &d)
	if len(d) != 0 {
		t.Fatalf("check with vendor: %v", d)
	}
	var cs []completion
	json.Unmarshal([]byte(CompleteProject(dir, "main.go", string(code), "greet.He")), &cs)
	if len(cs) != 1 || cs[0].Label != "Hello" {
		t.Fatalf("vendor completion: %v", cs)
	}

	// The real go command accepts the vendor directory.
	if goBin, err := exec.LookPath("go"); err == nil {
		cmd := exec.Command(goBin, "build", "-mod=vendor", "-o", os.DevNull, ".")
		cmd.Dir = dir
		cmd.Env = append(os.Environ(), "GOFLAGS=", "GOPROXY=off", "GOWORK=off")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("go build -mod=vendor: %v\n%s", err, out)
		}
	}

	// Removing a module updates go.mod and modules.txt.
	if e := RemoveProjectModule(dir, "example.com/util"); e != "" {
		t.Fatal(e)
	}
	gomod, _ = os.ReadFile(filepath.Join(dir, "go.mod"))
	if strings.Contains(string(gomod), "example.com/util") {
		t.Fatalf("go.mod after remove:\n%s", gomod)
	}
}

func TestNewProjectGoMod(t *testing.T) {
	for in, want := range map[string]string{"My App": "my-app", "hello": "hello", "日本語": "app", "a/b": "a/b"} {
		if got := NewProjectGoMod(in); got != "module "+want+"\n\ngo 1.26\n" {
			t.Errorf("%q: %q", in, got)
		}
	}
}
