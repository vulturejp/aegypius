package playground

// Running a program with yaegi v2 (github.com/traefik/yaegi/v2), which
// type-checks with go/types and runs an SSA bytecode VM. It is patched for
// iOS and for this app: patches/yaegi-v2.0.1-ios.patch.

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"go/parser"
	"go/token"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"runtime"
	"strconv"
	"strings"
	"time"

	"github.com/traefik/yaegi/v2/vm"
)

// Packages user code may not import because they could damage or take
// over the app's own process. yaegi v2's restricted mode already refuses
// os/exec, plugin, unsafe and syscall; os/signal and the runtime knobs are
// refused here as well. Networking is allowed.
var blockedPkgs = map[string]bool{
	"os/exec": true, "os/signal": true, "syscall": true, "plugin": true,
	"unsafe":        true,
	"runtime/debug": true, "runtime/pprof": true, "runtime/trace": true,
}

func blocked(importPath string) bool { return blockedPkgs[importPath] }

// A target is what to load: a single-file program (GOPATH mode, see
// runProgram) or a project (module mode, see runProject).
type target struct {
	dir     string // Options.Dir
	gopath  string // Options.GoPath (GOPATH mode), "" for module mode
	root    string // Options.Root (module mode)
	pkgPath string // package to load
	// clean shortens the file paths in messages; userFile tells whether a
	// (cleaned) file name is one of the user's files, whose errors mark
	// lines in the editor.
	clean    func(string) string
	userFile func(string) bool
}

// runProgram loads code as package main of a temporary package and calls
// main. Output goes to out; standard input is a pipe registered in st so
// that SendInput and CloseInput write to it. It returns nil on success, or
// the Result for a build error or a panic; a cancelled run returns nil and
// the caller reports the cause.
func runProgram(ctx context.Context, st *runState, code string, opts *RunOptions, args []string, out *os.File) *Result {
	if r := checkBlockedImports(code, FileName); r != nil {
		return r
	}
	if r := checkBuiltinImports(code, FileName, false); r != nil {
		return r
	}
	code = stripBuiltinImports(code)
	// yaegi v2 reads modules from disk. Downloaded modules are a GOPATH
	// (<modules dir>/src/<path>), and GOPATH mode needs the program itself
	// under <GOPATH>/src, so it is written to src/_run/<random> for the run.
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
	dir, err := os.MkdirTemp(runRoot, "p")
	if err != nil {
		return internalError(err)
	}
	defer os.RemoveAll(dir)
	if err := os.WriteFile(filepath.Join(dir, FileName), []byte(code), 0o644); err != nil {
		return internalError(err)
	}
	return runTarget(ctx, st, target{
		dir: dir, gopath: gopath, pkgPath: "_run/" + filepath.Base(dir),
		clean:    func(s string) string { return cleanV2Paths(s, dir, gopath) },
		userFile: func(f string) bool { return f == "" || f == FileName },
	}, opts, args, out)
}

// runProject loads the main package at the root of the project directory
// (module mode: its go.mod and vendor directory) and calls main.
func runProject(ctx context.Context, st *runState, project string, opts *RunOptions, args []string, out *os.File) *Result {
	mod, err := projectModule(project)
	if err != nil {
		return &Result{Status: "error", ErrorMessage: err.Error(), Output: err.Error() + "\n\nGo build failed.\n"}
	}
	pkgs, _ := projectPackageDirs(project)
	if len(pkgs["."]) == 0 {
		msg := "no Go files in the project folder (package main is needed there)"
		return &Result{Status: "error", ErrorMessage: msg, Output: msg + "\n\nGo build failed.\n"}
	}
	for rel, files := range pkgs {
		for _, name := range files {
			fp := filepath.Join(project, filepath.FromSlash(rel), name)
			src, _ := os.ReadFile(fp)
			if r := checkBlockedImports(string(src), path.Join(rel, name)); r != nil {
				return r
			}
			if r := checkBuiltinImports(string(src), path.Join(rel, name), true); r != nil {
				return r
			}
		}
	}
	return runTarget(ctx, st, target{
		dir: project, root: project, pkgPath: mod,
		clean: func(s string) string { return cleanV2Paths(s, project, "") },
		userFile: func(f string) bool {
			return strings.HasSuffix(f, ".go") && !strings.HasPrefix(f, "vendor/") && !filepath.IsAbs(f) && !strings.HasPrefix(f, "$")
		},
	}, opts, args, out)
}

// runTarget runs t with the standard input, arguments and limits of opts.
func runTarget(ctx context.Context, st *runState, t target, opts *RunOptions, args []string, out *os.File) *Result {
	inR, inW, err := os.Pipe()
	if err != nil {
		return internalError(err)
	}
	defer inR.Close()
	stopProbe := probeStdinWait(ctx, st, inR)
	defer stopProbe()
	// A read blocked in native code does not see the cancellation: on a
	// stop, end standard input so that the read returns.
	runEnded := make(chan struct{})
	defer close(runEnded)
	go func() {
		select {
		case <-ctx.Done():
			stateMu.Lock()
			if st.inputPipe != nil {
				st.inputPipe.Close()
				st.inputPipe = nil
			}
			stateMu.Unlock()
		case <-runEnded:
		}
	}()
	stateMu.Lock()
	st.inputPipe = inW
	stateMu.Unlock()
	defer func() {
		stateMu.Lock()
		if st.inputPipe != nil {
			st.inputPipe.Close()
			st.inputPipe = nil
		}
		stateMu.Unlock()
	}()
	if opts.Input != "" || !opts.Interactive {
		go func() {
			stateMu.Lock()
			w := st.inputPipe
			stateMu.Unlock()
			if w == nil {
				return
			}
			w.WriteString(opts.Input)
			if !opts.Interactive {
				CloseInput()
			}
		}()
	}

	vopts := vm.Options{
		Dir:                         t.dir,
		GoPath:                      t.gopath,
		Root:                        t.root,
		Stdout:                      out,
		Stderr:                      out,
		Stdin:                       inR,
		Args:                        append([]string{ProgramName}, args...),
		Cancel:                      true,
		MaxMemory:                   MaxMemory,
		IgnoreInconsistentVendoring: true,
		GoPanic: func(r any) {
			st.panicOnce.Do(func() {
				if pe, ok := r.(*vm.PanicError); ok {
					st.panicMsg = strings.TrimPrefix(strings.TrimPrefix(pe.Error(), "panic: "), "vm: ")
					st.panicTrace = t.clean(pe.Trace)
				} else {
					st.panicMsg = strings.TrimPrefix(fmt.Sprint(r), "panic: ")
				}
				st.userFile = t.userFile
				st.cancel(errGoPanic)
			})
		},
	}
	p, err := vm.LoadContext(ctx, vopts, t.pkgPath)
	if err != nil {
		if ctx.Err() != nil {
			return nil
		}
		if code, ok := exitCode(err.Error()); ok { // os.Exit during init
			return &Result{Status: "ok", Output: fmt.Sprintf("\nProgram exited: status %d.\n", code)}
		}
		return buildError(t.clean(err.Error()), t.userFile)
	}
	defer p.Close()
	err = p.CallMain(ctx)
	switch {
	case err == nil:
		return nil
	case ctx.Err() != nil || errors.Is(err, vm.ErrCanceled):
		return nil
	}
	if code, ok := exitCode(err.Error()); ok {
		return &Result{Status: "ok", Output: fmt.Sprintf("\nProgram exited: status %d.\n", code)}
	}
	var pe *vm.PanicError
	if errors.As(err, &pe) {
		msg := strings.TrimPrefix(strings.TrimPrefix(pe.Error(), "panic: "), "vm: ")
		r := &Result{Status: "panic", ErrorMessage: msg}
		trace := t.clean(pe.Trace)
		r.ErrorFile, r.ErrorLine = firstUserFrame(trace, t.userFile)
		r.Output = "panic: " + msg + "\n"
		if trace != "" {
			r.Output += "\n" + strings.TrimRight(trace, "\n") + "\n"
		}
		r.Output += "\nProgram exited: status 2.\n"
		return r
	}
	if errors.Is(err, vm.ErrStackOverflow) {
		return &Result{Status: "panic", ErrorMessage: "stack overflow",
			Output: "\nruntime: goroutine stack exceeds limit\nfatal error: stack overflow (infinite recursion?)\n\nProgram exited: status 2.\n"}
	}
	return &Result{Status: "panic", ErrorMessage: err.Error(), Output: "panic: " + err.Error() + "\n\nProgram exited: status 2.\n"}
}

// cleanV2Paths shortens file paths in messages: the program becomes
// prog.go, module files become their import path.
func cleanV2Paths(s, dir, gopath string) string {
	s = strings.ReplaceAll(s, dir+string(filepath.Separator), "")
	if gopath != "" {
		s = strings.ReplaceAll(s, filepath.Join(gopath, "src")+string(filepath.Separator), "")
	}
	return dotSlashRE.ReplaceAllString(s, "$1")
}

// dotSlashRE matches "./" at the start of a file path in a message.
var dotSlashRE = regexp.MustCompile(`(^|[\s(])\./`)

// checkBlockedImports refuses the packages that are blocked for user code
// (see blockedPkgs) before loading.
func checkBlockedImports(code, file string) *Result {
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, file, code, parser.ImportsOnly)
	if err != nil || f == nil {
		return nil
	}
	for _, im := range f.Imports {
		p, _ := strconv.Unquote(im.Path.Value)
		if blocked(p) {
			pos := fset.Position(im.Path.Pos())
			d := diagnostic{File: file, Line: pos.Line, Col: pos.Column, Msg: fmt.Sprintf("package %s is not available in this app", p)}
			return &Result{Status: "error", ErrorFile: file, ErrorLine: d.Line, ErrorColumn: d.Col, ErrorMessage: d.Msg,
				Output: d.String() + "\n\nGo build failed.\n"}
		}
	}
	return nil
}

var exitRE = regexp.MustCompile(`os\.Exit\((-?\d+)\)`)

// exitCode recognizes the panic yaegi v2 uses for os.Exit in a restricted
// program ("vm: os.Exit(3)").
func exitCode(msg string) (int, bool) {
	m := exitRE.FindStringSubmatch(msg)
	if m == nil {
		return 0, false
	}
	n, _ := strconv.Atoi(m[1])
	return n, true
}

// buildError turns a load (parse or type) error, with cleaned paths, into
// a build-error Result. The first error in a user file gives the position.
func buildError(text string, userFile func(string) bool) *Result {
	r := &Result{Status: "error"}
	var b strings.Builder
	for _, line := range strings.Split(strings.TrimSpace(text), "\n") {
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		// Messages may be prefixed with "load: " or the package path, and
		// "could not import p (file:line:col: msg)" wraps the error in
		// another file: keep the innermost located error.
		if ms := fileLineRE.FindAllStringIndex(line, -1); len(ms) > 0 {
			last := ms[len(ms)-1]
			inner := line[last[0]:]
			if len(ms) > 1 {
				inner = strings.TrimSuffix(inner, ")")
			}
			line = inner
		}
		d := parseDiagnostic(line)
		if d.Line > 0 && !userFile(d.File) {
			d = diagnostic{Msg: line}
		}
		if r.ErrorMessage == "" {
			r.ErrorFile, r.ErrorLine, r.ErrorColumn, r.ErrorMessage = d.File, d.Line, d.Col, d.Msg
		}
		b.WriteString(d.String() + "\n")
	}
	b.WriteString("\nGo build failed.\n")
	r.Output = b.String()
	return r
}

var fileLineRE = regexp.MustCompile(`[^\s:(]+\.go:\d+:\d+: `)

var traceFrameRE = regexp.MustCompile(`(?m)^\s+(\S+\.go):(\d+)`)

// firstUserFrame returns the innermost user file and line of a trace.
func firstUserFrame(trace string, userFile func(string) bool) (string, int) {
	for _, m := range traceFrameRE.FindAllStringSubmatch(trace, -1) {
		if userFile(m[1]) {
			n, _ := strconv.Atoi(m[2])
			return m[1], n
		}
	}
	return "", 0
}

// probeStdinWait tells whether the program is blocked reading standard
// input. yaegi v2 needs a real *os.File for os.Stdin, so reads cannot be
// observed directly; instead, every 100 ms the goroutine stacks are checked
// for os.(*File).Read on that file (the traceback shows the receiver's
// address).
func probeStdinWait(ctx context.Context, st *runState, f *os.File) (stop func()) {
	needle := []byte("os.(*File).Read(" + fmt.Sprintf("%p", f) + ",")
	done := make(chan struct{})
	ended := make(chan struct{})
	go func() {
		defer close(ended)
		t := time.NewTicker(100 * time.Millisecond)
		defer t.Stop()
		buf := make([]byte, 1<<20)
		for {
			select {
			case <-done:
				return
			case <-ctx.Done(): // also ends the probe of a program left behind
				st.pipeWait.Store(false)
				return
			case <-t.C:
				n := runtime.Stack(buf, true)
				st.pipeWait.Store(bytes.Contains(buf[:n], needle))
			}
		}
	}()
	return func() {
		close(done)
		<-ended
		st.pipeWait.Store(false)
	}
}

// MaxMemory is the approximate memory quota of a program (yaegi v2's
// MaxMemory): past it, an allocation panics instead of the app being killed
// by iOS for using too much memory.
const MaxMemory = 1 << 30
