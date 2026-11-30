// Package playground is the Go core of the app: it runs, checks, formats and
// completes Go source entirely on-device. Programs run with the yaegi v2
// interpreter (patched for iOS, see patches/). It is bound to Swift with
// `gomobile bind`, so the exported API only uses gomobile-compatible types
// (string, int, bool, pointers to structs with such fields, and interfaces).
package playground

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"
)

// Timeout is the default time limit (see RunOptions.TimeLimitSeconds).
const Timeout = 5 * time.Second

// MaxOutput is the maximum number of bytes of program output kept.
// When exceeded, the program is stopped.
const MaxOutput = 1 << 20

// OutputSink receives program output while it runs. It is implemented on the
// Swift side. Write is called from a background goroutine, at most every
// flushInterval, with the text produced since the previous call.
type OutputSink interface {
	Write(text string)
	// InputWaiting is called when the program starts or stops waiting for
	// standard input (see SendInput).
	InputWaiting(waiting bool)
	// Listening is called when the program starts or stops listening for
	// connections: url is the address of its first open TCP listener as
	// an http URL on localhost ("http://localhost:8080"), or "" when there
	// is none any more.
	Listening(url string)
}

// Result describes a finished run.
type Result struct {
	// Output is everything the program wrote to stdout and stderr, followed
	// by an error/panic description if there was one.
	Output string
	// ErrorFile is the file of ErrorLine: "" or "prog.go" for a single-file
	// program, a path relative to the project folder for a project.
	ErrorFile string
	// ErrorLine is the 1-based source line of the compile error or panic,
	// or 0 when unknown / no error.
	ErrorLine int
	// ErrorColumn is the 1-based column for ErrorLine, or 0.
	ErrorColumn int
	// ErrorMessage is the error text without position, or "" on success.
	ErrorMessage string
	// Status is one of "ok", "error" (compile error), "panic", "timeout",
	// "stopped", "output-limit".
	Status string
}

const flushInterval = 50 * time.Millisecond

var (
	runMu   sync.Mutex // serialises runs
	stateMu sync.Mutex // guards current and runState.inputPipe
	current *runState
)

type runState struct {
	cancel context.CancelCauseFunc

	panicOnce  sync.Once
	panicMsg   string
	panicTrace string // traceback of a goroutine panic
	userFile   func(string) bool

	inputPipe *os.File     // write end of standard input, guarded by stateMu
	pipeWait  *atomic.Bool // a goroutine is blocked reading standard input
	echo      io.Writer    // where SendInput echoes typed input (interactive runs)

	// basePorts: the TCP ports the process listened on before the run
	// (not the program's).
	basePorts       map[int]bool
	listenMu        sync.Mutex
	listenAt        time.Time
	listenURLCached string
}

// listenURL returns http://localhost:<port> for a TCP port the program
// listens on, or "". The app itself never listens, so a listening socket
// of the process that was not there before the run is the program's
// (listen.go). Rescanned at most every 200 ms.
func (st *runState) listenURL() string {
	st.listenMu.Lock()
	defer st.listenMu.Unlock()
	if time.Since(st.listenAt) < 200*time.Millisecond {
		return st.listenURLCached
	}
	st.listenAt = time.Now()
	st.listenURLCached = ""
	best := 0
	for port := range listeningPorts() {
		if !st.basePorts[port] && (best == 0 || port < best) {
			best = port
		}
	}
	if best != 0 {
		st.listenURLCached = "http://localhost:" + strconv.Itoa(best)
	}
	return st.listenURLCached
}

// waiting reports whether the program is blocked reading standard input.
func (st *runState) waiting() bool {
	return st.pipeWait != nil && st.pipeWait.Load()
}

var (
	errStopped     = errors.New("stopped")
	errOutputLimit = errors.New("output limit")
	errGoPanic     = errors.New("goroutine panic")
)

// Run executes code with the default options (5 s limit, empty standard
// input) and returns its combined output, like the Go Playground.
func Run(code string) string {
	return Execute(code, nil).Output
}

// Stop stops the currently running program, if any. Safe to call from any
// goroutine/thread.
func Stop() {
	stateMu.Lock()
	defer stateMu.Unlock()
	if current != nil {
		current.cancel(errStopped)
	}
}

// IsRunning reports whether a program is currently executing.
func IsRunning() bool {
	stateMu.Lock()
	defer stateMu.Unlock()
	return current != nil
}

// Execute runs code with the default options; see ExecuteWith.
func Execute(code string, sink OutputSink) *Result {
	return ExecuteWith(code, nil, sink)
}

// ExecuteProject runs the project in dir (a folder with a go.mod): the main
// package at its root, with its own packages and vendor directory. Errors
// name files relative to dir (Result.ErrorFile).
func ExecuteProject(dir string, opts *RunOptions, sink OutputSink) *Result {
	return execute(func(ctx context.Context, st *runState, opts *RunOptions, args []string, out *os.File) *Result {
		return runProject(ctx, st, dir, opts, args, out)
	}, opts, sink)
}

// ExecuteWith runs code with opts (nil: NewRunOptions()), streaming output
// to sink (which may be nil), and returns a structured Result. The sink is
// only a live preview of raw program output; Result.Output is the final
// text that should replace it. Only one program runs at a time; concurrent
// calls wait.
func ExecuteWith(code string, opts *RunOptions, sink OutputSink) *Result {
	return execute(func(ctx context.Context, st *runState, opts *RunOptions, args []string, out *os.File) *Result {
		return runProgram(ctx, st, code, opts, args, out)
	}, opts, sink)
}

type runFunc func(ctx context.Context, st *runState, opts *RunOptions, args []string, out *os.File) *Result

func execute(run runFunc, opts *RunOptions, sink OutputSink) *Result {
	if opts == nil {
		opts = NewRunOptions()
	}
	args, err := splitArgs(opts.Args)
	if err != nil {
		return &Result{Status: "error", ErrorMessage: err.Error(), Output: "invalid arguments: " + err.Error() + "\n"}
	}
	limit := time.Duration(opts.TimeLimitSeconds) * time.Second

	runMu.Lock()
	defer runMu.Unlock()

	ctx, cancel := context.WithCancelCause(context.Background())
	st := &runState{cancel: cancel, pipeWait: new(atomic.Bool), basePorts: listeningPorts()}
	stateMu.Lock()
	current = st
	stateMu.Unlock()
	defer func() {
		stateMu.Lock()
		current = nil
		stateMu.Unlock()
		cancel(nil)
	}()

	out := newOutput(MaxOutput, func() { cancel(errOutputLimit) })

	// One pipe for stdout and stderr keeps their relative order.
	pr, pw, err := os.Pipe()
	if err != nil {
		return internalError(err)
	}
	if opts.Interactive {
		st.echo = pw
	}
	copied := make(chan struct{})
	go func() {
		io.Copy(out, pr)
		pr.Close()
		close(copied)
	}()

	stopFlush, flushed := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(flushed)
		if sink == nil {
			return
		}
		t := time.NewTicker(flushInterval)
		defer t.Stop()
		waiting := false
		url := ""
		for {
			select {
			case <-t.C:
				if s := out.take(); s != "" {
					sink.Write(s)
				}
				if w := st.waiting(); w != waiting {
					waiting = w
					sink.InputWaiting(w)
				}
				if u := st.listenURL(); u != url {
					url = u
					sink.Listening(u)
				}
			case <-stopFlush:
				if waiting {
					sink.InputWaiting(false)
				}
				if url != "" {
					sink.Listening("")
				}
				return
			}
		}
	}()

	// The time limit counts only the time not spent waiting for input or
	// for connections (a server waits for its clients as a program waits
	// for its input).
	clockStop, clockDone := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(clockDone)
		if limit <= 0 {
			<-clockStop
			return
		}
		t := time.NewTicker(20 * time.Millisecond)
		defer t.Stop()
		var active time.Duration
		last := time.Now()
		for {
			select {
			case <-t.C:
				now := time.Now()
				if !st.waiting() && st.listenURL() == "" {
					active += now.Sub(last)
				}
				last = now
				if active >= limit {
					cancel(context.DeadlineExceeded)
					return
				}
			case <-clockStop:
				return
			}
		}
	}()

	if opts.WorkDir != "" {
		if prev, err := os.Getwd(); err == nil {
			if err := os.Chdir(opts.WorkDir); err == nil {
				defer os.Chdir(prev)
			}
		}
	}

	// A program blocked in native code (a lock, a pipe, a socket that
	// nothing closes) does not see the cancellation. Like a killed process,
	// it is then left behind: the run ends abandonGrace after the stop, and
	// the program's goroutines stay blocked (with their memory and ports)
	// until the app quits.
	resc := make(chan *Result, 1)
	go func() { resc <- run(ctx, st, opts, args, pw) }()
	var res *Result
	abandoned := false
	select {
	case res = <-resc:
	case <-ctx.Done():
		select {
		case res = <-resc:
		case <-time.After(abandonGrace):
			abandoned = true
		}
	}

	close(clockStop)
	<-clockDone
	pw.Close()
	select {
	case <-copied:
	case <-time.After(500 * time.Millisecond): // a leaked goroutine still holds the pipe
	}
	close(stopFlush)
	<-flushed
	if sink != nil {
		if s := out.take(); s != "" {
			sink.Write(s)
		}
	}
	r := finish(res, context.Cause(ctx), st, opts, out.String())
	if abandoned {
		r.Output += abandonNote
	}
	return r
}

// abandonGrace is how long a stopped program may take to end before it is
// left behind (see execute).
const abandonGrace = time.Second

const abandonNote = "The program was waiting in native code (a lock, a pipe or the network) and could not end;\n" +
	"it was left behind. Its memory and ports may stay in use until the app is restarted.\n"

// finish combines the program's result with the cause of a stop and puts
// the program output in front of the status text.
func finish(r *Result, cause error, st *runState, opts *RunOptions, body string) *Result {
	if cause != nil && !errors.Is(cause, context.Canceled) {
		r = describeStop(cause, st, opts.TimeLimitSeconds)
	} else if r == nil {
		r = &Result{Status: "ok"}
	}
	if r.Status == "output-limit" {
		body += "\n...\n"
	}
	if body != "" && r.Output != "" && !strings.HasSuffix(body, "\n") {
		body += "\n"
	}
	r.Output = body + r.Output
	return r
}

// describeStop returns the Result of a run ended by cause.
func describeStop(cause error, st *runState, limitSeconds int) *Result {
	switch {
	case errors.Is(cause, errStopped):
		return &Result{Status: "stopped", Output: "\nProgram stopped.\n", ErrorMessage: "stopped"}
	case errors.Is(cause, errOutputLimit):
		return &Result{Status: "output-limit", Output: "Program stopped: too much output.\n", ErrorMessage: "too much output"}
	case errors.Is(cause, errGoPanic):
		r := &Result{Status: "panic", ErrorMessage: st.panicMsg, Output: "panic: " + st.panicMsg + "\n"}
		if st.panicTrace != "" {
			r.Output += "\n" + strings.TrimRight(st.panicTrace, "\n") + "\n"
			if st.userFile != nil {
				r.ErrorFile, r.ErrorLine = firstUserFrame(st.panicTrace, st.userFile)
			}
		}
		r.Output += "\nProgram exited: status 2.\n"
		return r
	case errors.Is(cause, context.DeadlineExceeded):
		return &Result{Status: "timeout", Output: fmt.Sprintf("\ntimeout running program (%ds)\n", limitSeconds), ErrorMessage: "timeout"}
	}
	return &Result{Status: "stopped", Output: "\nProgram stopped: " + cause.Error() + "\n", ErrorMessage: cause.Error()}
}

func internalError(err error) *Result {
	return &Result{Status: "error", ErrorMessage: err.Error(), Output: "internal error: " + err.Error() + "\n"}
}

// output is a size-limited, concurrency-safe buffer that also remembers how
// much has already been handed to the sink.
type output struct {
	mu      sync.Mutex
	buf     []byte
	sent    int
	limit   int
	onLimit func()
	over    bool
}

func newOutput(limit int, onLimit func()) *output {
	return &output{limit: limit, onLimit: onLimit}
}

func (o *output) Write(p []byte) (int, error) {
	o.mu.Lock()
	defer o.mu.Unlock()
	if o.over {
		return len(p), nil
	}
	if room := o.limit - len(o.buf); len(p) > room {
		o.buf = append(o.buf, p[:room]...)
		o.over = true
		go o.onLimit()
		return len(p), nil
	}
	o.buf = append(o.buf, p...)
	return len(p), nil
}

func (o *output) String() string {
	o.mu.Lock()
	defer o.mu.Unlock()
	return strings.ToValidUTF8(string(o.buf), "�")
}

// take returns output not yet sent to the sink, without splitting a UTF-8
// sequence at the end.
func (o *output) take() string {
	o.mu.Lock()
	defer o.mu.Unlock()
	end := len(o.buf)
	for k := end - 1; k >= o.sent && k >= end-utf8.UTFMax; k-- {
		if utf8.RuneStart(o.buf[k]) {
			if !utf8.FullRune(o.buf[k:end]) {
				end = k
			}
			break
		}
	}
	s := string(o.buf[o.sent:end])
	o.sent = end
	return s
}
