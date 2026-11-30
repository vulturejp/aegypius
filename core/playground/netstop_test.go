package playground

import (
	"net/http"
	"strings"
	"testing"
	"time"
)

// Programs that wait in native network calls stop at once, and their port
// is free for the next run (patched yaegi v2: vm/netclose.go).
func TestStopNetworkServers(t *testing.T) {
	cases := map[string]string{
		"http.ListenAndServe": `package main

import (
	"fmt"
	"io"
	"net/http"
	"time"
)

func main() {
	http.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "hi") })
	go func() {
		time.Sleep(200 * time.Millisecond)
		resp, err := http.Get("http://localhost:18181/")
		if err != nil {
			fmt.Println("client:", err)
			return
		}
		b, _ := io.ReadAll(resp.Body)
		fmt.Println("got", string(b))
	}()
	http.ListenAndServe(":18181", nil)
}
`,
		"http.Server": `package main

import (
	"fmt"
	"io"
	"net/http"
	"time"
)

func main() {
	mux := http.NewServeMux()
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "hi") })
	s := &http.Server{Addr: "127.0.0.1:18181", Handler: mux}
	go func() {
		time.Sleep(200 * time.Millisecond)
		resp, err := http.Get("http://127.0.0.1:18181/")
		if err != nil {
			fmt.Println("client:", err)
			return
		}
		b, _ := io.ReadAll(resp.Body)
		fmt.Println("got", string(b))
	}()
	s.ListenAndServe()
}
`,
		"net.Listen": `package main

import (
	"bufio"
	"fmt"
	"net"
	"time"
)

func main() {
	l, err := net.Listen("tcp", "127.0.0.1:18181")
	if err != nil {
		panic(err)
	}
	go func() {
		time.Sleep(200 * time.Millisecond)
		c, err := net.Dial("tcp", "127.0.0.1:18181")
		if err != nil {
			fmt.Println("client:", err)
			return
		}
		fmt.Fprintln(c, "hi")
		// Wait on the open connection (a native read).
		bufio.NewReader(c).ReadString('\n')
	}()
	for {
		c, err := l.Accept()
		if err != nil {
			return
		}
		line, _ := bufio.NewReader(c).ReadString('\n')
		fmt.Print("got ", line)
	}
}
`,
	}
	for name, prog := range cases {
		t.Run(name, func(t *testing.T) {
			for run := 1; run <= 2; run++ { // the second run needs the port again
				o := NewRunOptions()
				o.TimeLimitSeconds = 0
				done := make(chan *Result, 1)
				go func() { done <- ExecuteWith(prog, o, nil) }()
				time.Sleep(time.Second)
				Stop()
				select {
				case r := <-done:
					if r.Status != "stopped" || !strings.Contains(r.Output, "got hi") {
						t.Fatalf("run %d: status %s, output:\n%s", run, r.Status, r.Output)
					}
				case <-time.After(3 * time.Second):
					t.Fatalf("run %d: Stop did not stop the program", run)
				}
			}
		})
	}
}

// A server left running by a goroutine stops when main returns, as the
// process of a Go program exits.
func TestServerEndsWithMain(t *testing.T) {
	prog := `package main

import (
	"net/http"
	"time"
)

func main() {
	go http.ListenAndServe("127.0.0.1:18182", nil)
	time.Sleep(200 * time.Millisecond)
}
`
	for run := 1; run <= 2; run++ {
		r := ExecuteWith(prog, nil, nil)
		if r.Status != "ok" {
			t.Fatalf("run %d: %s\n%s", run, r.Status, r.Output)
		}
		if _, err := httpGetQuick("http://127.0.0.1:18182/"); err == nil {
			t.Fatalf("run %d: server still answers after main returned", run)
		}
	}
}

func httpGetQuick(url string) (int, error) {
	c := &http.Client{Timeout: 500 * time.Millisecond}
	resp, err := c.Get(url)
	if err != nil {
		return 0, err
	}
	resp.Body.Close()
	return resp.StatusCode, nil
}

// A listening server is not stopped by the time limit, and the sink gets
// its URL.
func TestServerTimeLimitAndURL(t *testing.T) {
	prog := `package main

import (
	"fmt"
	"net/http"
	"time"
)

func main() {
	time.Sleep(300 * time.Millisecond) // counts against the limit
	http.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) { fmt.Fprint(w, "ok") })
	http.ListenAndServe(":18183", nil)
}
`
	o := NewRunOptions()
	o.TimeLimitSeconds = 1
	c := &collect{}
	done := make(chan *Result, 1)
	go func() { done <- ExecuteWith(prog, o, c) }()
	time.Sleep(2500 * time.Millisecond)
	if code, err := httpGetQuick("http://localhost:18183/"); err != nil || code != 200 {
		t.Fatalf("server after the time limit: %d %v", code, err)
	}
	Stop()
	r := <-done
	if r.Status != "stopped" {
		t.Fatalf("status %s\n%s", r.Status, r.Output)
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if len(c.urls) != 2 || c.urls[0] != "http://localhost:18183" || c.urls[1] != "" {
		t.Fatalf("urls %q", c.urls)
	}
}

// Programs blocked in native code end after a stop or the time limit: pipes
// are closed, and a program waiting on a lock is left behind. The next run
// works either way.
func TestAbandonBlockedProgram(t *testing.T) {
	cases := map[string]string{
		"WaitGroup": `var wg sync.WaitGroup; wg.Add(1); wg.Wait()`,
		"Mutex":     `var mu sync.Mutex; mu.Lock(); mu.Lock()`,
		"Cond":      `var mu sync.Mutex; c := sync.NewCond(&mu); mu.Lock(); c.Wait()`,
		"io.Pipe":   `r, _ := io.Pipe(); r.Read(make([]byte, 1))`,
		"os.Pipe":   `r, w, _ := os.Pipe(); _ = w; r.Read(make([]byte, 1))`,
	}
	for name, body := range cases {
		t.Run(name, func(t *testing.T) {
			prog := "package main\n\nimport (\n\t\"fmt\"\n\t\"io\"\n\t\"os\"\n\t\"sync\"\n)\n\nvar _ = io.EOF\nvar _ = os.Pipe\nvar _ sync.Mutex\n\nfunc main() {\n\tfmt.Println(\"start\")\n\t" + body + "\n}\n"
			// Stop button.
			o := NewRunOptions()
			o.TimeLimitSeconds = 0
			done := make(chan *Result, 1)
			go func() { done <- ExecuteWith(prog, o, nil) }()
			time.Sleep(300 * time.Millisecond)
			start := time.Now()
			Stop()
			select {
			case r := <-done:
				// Pipes are closed (netclose.go) and end at once; locks are left behind.
				closable := strings.Contains(name, "Pipe")
				if r.Status != "stopped" || !strings.Contains(r.Output, "start\n") || strings.Contains(r.Output, "left behind") == closable {
					t.Fatalf("stop: %s\n%s", r.Status, r.Output)
				}
				if d := time.Since(start); d > 2*time.Second {
					t.Fatalf("stop took %v", d)
				}
			case <-time.After(4 * time.Second):
				t.Fatal("Stop did not end the run")
			}
			// Time limit.
			o.TimeLimitSeconds = 1
			r := ExecuteWith(prog, o, nil)
			if r.Status != "timeout" || strings.Contains(r.Output, "left behind") == strings.Contains(name, "Pipe") {
				t.Fatalf("time limit: %s\n%s", r.Status, r.Output)
			}
			// The next run is not held up.
			if r := Run("package main\n\nfunc main() { println(\"next\") }\n"); !strings.Contains(r, "next") {
				t.Fatalf("next run: %q", r)
			}
		})
	}
}
