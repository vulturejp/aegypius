package playground

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// User programs use SQLite through database/sql with the driver built
// into the core (modernc.org/sqlite; user code may not import unsafe).
const sqliteProgram = `package main

import (
	"database/sql"
	"fmt"
)

func main() {
	db, err := sql.Open("sqlite", DSN)
	if err != nil {
		fmt.Println("open:", err)
		return
	}
	defer db.Close()
	if _, err := db.Exec("CREATE TABLE IF NOT EXISTS gophers (id INTEGER PRIMARY KEY, name TEXT, age INTEGER)"); err != nil {
		fmt.Println("create:", err)
		return
	}
	tx, _ := db.Begin()
	for _, g := range []struct {
		name string
		age  int
	}{{"Gopher", 16}, {"Ferris", 10}} {
		tx.Exec("INSERT INTO gophers (name, age) VALUES (?, ?)", g.name, g.age)
	}
	tx.Commit()
	rows, err := db.Query("SELECT name, age FROM gophers WHERE age > ? ORDER BY name", 5)
	if err != nil {
		fmt.Println("query:", err)
		return
	}
	defer rows.Close()
	for rows.Next() {
		var name string
		var age int
		rows.Scan(&name, &age)
		fmt.Println(name, age)
	}
	var version string
	db.QueryRow("SELECT sqlite_version()").Scan(&version)
	fmt.Println(version != "")
}
`

func TestSQLiteInMemory(t *testing.T) {
	src := strings.Replace(sqliteProgram, "DSN", `":memory:"`, 1)
	if got := Run(src); got != "Ferris 10\nGopher 16\ntrue\n" {
		t.Fatalf("got %q", got)
	}
}

func TestSQLiteFileInWorkDir(t *testing.T) {
	dir := t.TempDir()
	src := strings.Replace(sqliteProgram, "DSN", `"data.db"`, 1)
	r := ExecuteWith(src, &RunOptions{WorkDir: dir, TimeLimitSeconds: 30}, nil)
	if r.Status != "ok" || r.Output != "Ferris 10\nGopher 16\ntrue\n" {
		t.Fatalf("got %q %q", r.Status, r.Output)
	}
	if _, err := os.Stat(filepath.Join(dir, "data.db")); err != nil {
		t.Fatalf("no database file in the working directory: %v", err)
	}
	// The data stays: a second run adds to it.
	r = ExecuteWith(src, &RunOptions{WorkDir: dir, TimeLimitSeconds: 30}, nil)
	if !strings.HasPrefix(r.Output, "Ferris 10\nFerris 10\nGopher 16\nGopher 16\n") {
		t.Fatalf("second run: %q", r.Output)
	}
}

// As with go run, programs may import the driver themselves.
func TestSQLiteDriverImport(t *testing.T) {
	src := strings.Replace(strings.Replace(sqliteProgram, "DSN", `":memory:"`, 1),
		`"fmt"
)`, `"fmt"

	_ "modernc.org/sqlite"
)`, 1)
	if got := Run(src); got != "Ferris 10\nGopher 16\ntrue\n" {
		t.Fatalf("got %q", got)
	}
	if d := Check(src); d != "[]" && d != "" && d != "null" {
		t.Fatalf("check: %s", d)
	}
	if m := MissingProjectImports("", src); m != "[]" && m != "" && m != "null" {
		t.Fatalf("missing imports: %s", m)
	}
}

func TestSQLiteNamedImportIsExplained(t *testing.T) {
	src := "package main\n\nimport sqlite \"modernc.org/sqlite\"\n\nvar _ = sqlite.Error{}\n\nfunc main() {}\n"
	r := ExecuteWith(src, &RunOptions{TimeLimitSeconds: 10}, nil)
	if r.Status != "error" || r.ErrorLine != 3 || !strings.Contains(r.ErrorMessage, "built into this app") {
		t.Fatalf("got %q line %d: %q", r.Status, r.ErrorLine, r.ErrorMessage)
	}
}

func TestSQLiteImportInProjectIsExplained(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "go.mod"), []byte("module app\n\ngo 1.24\n"), 0o644)
	os.WriteFile(filepath.Join(dir, "main.go"), []byte("package main\n\nimport (\n\t\"database/sql\"\n\n\t_ \"modernc.org/sqlite\"\n)\n\nfunc main() { sql.Open(\"sqlite\", \":memory:\") }\n"), 0o644)
	r := ExecuteProject(dir, &RunOptions{TimeLimitSeconds: 10}, nil)
	if r.Status != "error" || r.ErrorLine != 6 || !strings.Contains(r.ErrorMessage, "remove this import") {
		t.Fatalf("got %q line %d: %q", r.Status, r.ErrorLine, r.ErrorMessage)
	}
	// Without the import, the project uses the driver.
	os.WriteFile(filepath.Join(dir, "main.go"), []byte("package main\n\nimport (\n\t\"database/sql\"\n\t\"fmt\"\n)\n\nfunc main() {\n\tdb, _ := sql.Open(\"sqlite\", \":memory:\")\n\tvar n int\n\tfmt.Println(db.QueryRow(\"SELECT 40 + 2\").Scan(&n), n)\n}\n"), 0o644)
	r = ExecuteProject(dir, &RunOptions{TimeLimitSeconds: 10}, nil)
	if r.Status != "ok" || r.Output != "<nil> 42\n" {
		t.Fatalf("got %q %q", r.Status, r.Output)
	}
}
