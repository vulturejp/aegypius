package playground

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// waitFor polls cond for up to 3 seconds.
func waitFor(t *testing.T, cond func() bool) {
	t.Helper()
	for i := 0; i < 300; i++ {
		if cond() {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("condition not reached")
}

func TestInteractiveStdin(t *testing.T) {
	src := `package main

import (
	"bufio"
	"fmt"
	"os"
)

func main() {
	fmt.Print("名前: ")
	var name string
	fmt.Scanln(&name)
	fmt.Print("数を入力: ")
	sc := bufio.NewScanner(os.Stdin)
	sum := 0
	for sc.Scan() {
		var n int
		fmt.Sscan(sc.Text(), &n)
		sum += n
	}
	fmt.Printf("こんにちは %s さん、合計 %d\n", name, sum)
}
`
	c := &collect{}
	opts := NewRunOptions()
	opts.Interactive = true
	opts.TimeLimitSeconds = 2
	done := make(chan *Result)
	go func() { done <- ExecuteWith(src, opts, c) }()

	waitFor(t, IsWaitingForInput)
	time.Sleep(2500 * time.Millisecond) // longer than the limit: waiting does not count
	if !SendInput("太郎\n") {
		t.Fatal("SendInput failed")
	}
	waitFor(t, IsWaitingForInput)
	SendInput("3\n")
	SendInput("4\n")
	waitFor(t, IsWaitingForInput)
	CloseInput()
	r := <-done
	want := "名前: 太郎\n数を入力: 3\n4\nこんにちは 太郎 さん、合計 7\n"
	if r.Status != "ok" || r.Output != want {
		t.Fatalf("status %s\n got %q\nwant %q", r.Status, r.Output, want)
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if len(c.waits) < 2 || !c.waits[0] || c.waits[len(c.waits)-1] {
		t.Errorf("InputWaiting calls: %v", c.waits)
	}
	if SendInput("late\n") {
		t.Error("SendInput succeeded after the run")
	}
}

func TestPrefilledInput(t *testing.T) {
	opts := NewRunOptions()
	opts.Input = "1 2\n3\n"
	r := ExecuteWith("package main\nimport \"fmt\"\nfunc main() { s := 0; for { var n int; if _, err := fmt.Scan(&n); err != nil { break }; s += n }; fmt.Println(s) }\n", opts, nil)
	if r.Output != "6\n" {
		t.Fatalf("got %+v", r)
	}
}

func TestStopWhileWaitingForInput(t *testing.T) {
	opts := NewRunOptions()
	opts.Interactive = true
	done := make(chan *Result)
	go func() {
		done <- ExecuteWith("package main\nimport \"fmt\"\nfunc main() { var s string; fmt.Scan(&s) }\n", opts, nil)
	}()
	waitFor(t, IsWaitingForInput)
	Stop()
	select {
	case r := <-done:
		if r.Status != "stopped" {
			t.Fatalf("got %+v", r)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("did not stop")
	}
}

func TestTimeLimitOption(t *testing.T) {
	loop := "package main\nfunc main() { for {} }\n"
	opts := NewRunOptions()
	opts.TimeLimitSeconds = 1
	start := time.Now()
	r := ExecuteWith(loop, opts, nil)
	if r.Status != "timeout" || !strings.Contains(r.Output, "(1s)") || time.Since(start) > 2*time.Second {
		t.Fatalf("got %+v after %v", r, time.Since(start))
	}
	// No limit: runs until stopped.
	opts.TimeLimitSeconds = 0
	go func() { time.Sleep(6 * time.Second); Stop() }()
	start = time.Now()
	r = ExecuteWith(loop, opts, nil)
	if r.Status != "stopped" || time.Since(start) < 5500*time.Millisecond {
		t.Fatalf("got %+v after %v", r, time.Since(start))
	}
}

func TestArgsAndFlags(t *testing.T) {
	src := `package main

import (
	"flag"
	"fmt"
	"os"
)

func main() {
	n := flag.Int("n", 1, "回数")
	name := flag.String("name", "world", "名前")
	flag.Parse()
	fmt.Println(len(os.Args), os.Args[0], *n, *name, flag.Args(), flag.NArg())
}
`
	opts := NewRunOptions()
	opts.Args = `-n 3 -name "Go 言語" a 'b c' d\ e`
	want := "8 prog 3 Go 言語 [a b c d e] 3\n"
	for i := 0; i < 2; i++ { // the second run must not fail with "flag redefined"
		if r := ExecuteWith(src, opts, nil); r.Output != want {
			t.Fatalf("run %d: got %q", i, r.Output)
		}
	}
	opts.Args = "-bogus"
	r := ExecuteWith(src, opts, nil)
	if !strings.Contains(r.Output, "flag provided but not defined: -bogus") || !strings.Contains(r.Output, "Usage of prog:") || !strings.Contains(r.Output, "status 2") {
		t.Fatalf("bad flag: %q", r.Output)
	}
	opts.Args = `"unterminated`
	if r := ExecuteWith(src, opts, nil); r.Status != "error" {
		t.Fatalf("unterminated quote: %+v", r)
	}
}

func TestWorkDir(t *testing.T) {
	dir := t.TempDir()
	before, _ := os.Getwd()
	opts := NewRunOptions()
	opts.WorkDir = dir
	src := "package main\nimport (\"fmt\";\"os\")\nfunc main() { os.WriteFile(\"out.txt\", []byte(\"hi\"), 0o644); b, err := os.ReadFile(\"out.txt\"); fmt.Println(string(b), err) }\n"
	if r := ExecuteWith(src, opts, nil); r.Output != "hi <nil>\n" {
		t.Fatalf("got %+v", r)
	}
	if b, _ := os.ReadFile(filepath.Join(dir, "out.txt")); string(b) != "hi" {
		t.Fatal("file not written to WorkDir")
	}
	if after, _ := os.Getwd(); after != before {
		t.Fatalf("working directory not restored: %s", after)
	}
}
