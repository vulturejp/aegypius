package playground

import (
	"encoding/json"
	"fmt"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"
)

func prog(body string) string {
	return "package main\n\nimport \"fmt\"\n\nfunc main() {\n" + body + "\n}\n"
}

func TestHelloRunsMainOnce(t *testing.T) {
	r := Execute(prog(`	fmt.Println("hello")`), nil)
	if r.Status != "ok" || r.Output != "hello\n" {
		t.Fatalf("got %q %q", r.Status, r.Output)
	}
	if got := Run(prog(`	fmt.Println("x")`)); strings.Count(got, "x") != 1 {
		t.Fatalf("main ran %d times: %q", strings.Count(got, "x"), got)
	}
}

func TestInitRunsBeforeMain(t *testing.T) {
	src := "package main\nimport \"fmt\"\nfunc init() { fmt.Print(\"i\") }\nfunc main() { fmt.Print(\"m\") }\n"
	if got := Run(src); got != "im" {
		t.Fatalf("got %q", got)
	}
}

func TestStdoutStderrCaptured(t *testing.T) {
	src := "package main\nimport (\"fmt\";\"os\")\nfunc main() { fmt.Fprintln(os.Stdout, \"o\"); fmt.Fprintln(os.Stderr, \"e\"); println(\"p\") }\n"
	if got := Run(src); got != "o\ne\np\n" {
		t.Fatalf("got %q", got)
	}
}

func TestCompileErrorHasLine(t *testing.T) {
	r := Execute("package main\n\nfunc main() {\n\tx := 1\n\ty = 2\n}\n", nil)
	if r.Status != "error" || r.ErrorLine != 5 || r.ErrorColumn != 2 {
		t.Fatalf("got %+v", r)
	}
	if !strings.Contains(r.Output, "prog.go:5:2: undefined: y") {
		t.Fatalf("output %q", r.Output)
	}
}

func TestSyntaxErrorHasLine(t *testing.T) {
	r := Execute("package main\n\nfunc main() {\n\tfmt.Println(\n}\n", nil)
	if r.Status != "error" || r.ErrorLine != 5 {
		t.Fatalf("got %+v", r)
	}
}

func TestPanicHasLineAndTrace(t *testing.T) {
	r := Execute("package main\n\nfunc f(a []int) int { return a[3] }\n\nfunc main() {\n\tprintln(\"before\")\n\tf(nil)\n}\n", nil)
	if r.Status != "panic" {
		t.Fatalf("got %+v", r)
	}
	if r.ErrorLine != 3 {
		t.Errorf("line = %d, want 3; output %q", r.ErrorLine, r.Output)
	}
	// v0: "main.f()\n\tprog.go:3:30", v2: "main.f(...)\n\tprog.go:3 +0x0"
	if !strings.HasPrefix(r.Output, "before\npanic: ") || !regexp.MustCompile(`main\.f\(.*\)\n\tprog\.go:3\b`).MatchString(r.Output) {
		t.Errorf("output %q", r.Output)
	}
}

func TestOsExitDoesNotKillHost(t *testing.T) {
	r := Execute("package main\nimport \"os\"\nfunc main() { println(\"a\"); os.Exit(3) }\n", nil)
	if !strings.Contains(r.Output, "status 3") {
		t.Fatalf("got %+v", r)
	}
}

func TestTimeout(t *testing.T) {
	start := time.Now()
	r := Execute("package main\nfunc main() { n := 0; for { n++ } }\n", nil)
	if r.Status != "timeout" {
		t.Fatalf("got %+v", r)
	}
	if d := time.Since(start); d < Timeout || d > Timeout+2*time.Second {
		t.Fatalf("took %v", d)
	}
}

func TestStopInfiniteLoopAndGoroutines(t *testing.T) {
	before := runtime.NumGoroutine()
	go func() {
		time.Sleep(300 * time.Millisecond)
		if !IsRunning() {
			t.Error("not running")
		}
		Stop()
	}()
	start := time.Now()
	r := Execute("package main\nfunc main() { for i := 0; i < 4; i++ { go func() { for {} }() }; for {} }\n", nil)
	if r.Status != "stopped" {
		t.Fatalf("got %+v", r)
	}
	if d := time.Since(start); d > 2*time.Second {
		t.Fatalf("stop took %v", d)
	}
	if IsRunning() {
		t.Fatal("still running")
	}
	time.Sleep(200 * time.Millisecond)
	if after := runtime.NumGoroutine(); after > before+1 {
		t.Errorf("goroutines leaked: before %d after %d", before, after)
	}
}

func TestGoroutinePanicDoesNotCrash(t *testing.T) {
	src := `package main

import "time"

func main() {
	go func() {
		var m map[string]int
		m["a"] = 1
	}()
	time.Sleep(time.Second)
}
`
	r := Execute(src, nil)
	// yaegi v2 gives no traceback for goroutine panics yet: no line.
	if r.Status != "panic" || !strings.Contains(r.Output, "nil map") {
		// yaegi v0.16.3 sometimes reports the preceding statement's position.
		t.Fatalf("got %+v", r)
	}
}

func TestGoroutineArgsEvaluatedEarly(t *testing.T) {
	src := `package main

import (
	"fmt"
	"sync"
)

const N = 3

func show(i int, f float64, wg *sync.WaitGroup) { defer wg.Done(); fmt.Println(i, f) }

func main() {
	var wg sync.WaitGroup
	x := 1
	wg.Add(2)
	go show(x, N, &wg)
	x = 100
	go show(x*2, 1.5, &wg)
	wg.Wait()
	ch := make(chan int)
	go func(c chan int) { c <- 42 }(ch)
	fmt.Println(<-ch)
}
`
	r := Execute(src, nil)
	if r.Status != "ok" {
		t.Fatalf("got %+v", r)
	}
	lines := strings.Split(strings.TrimSpace(r.Output), "\n")
	if len(lines) != 3 || lines[2] != "42" || !strings.Contains(r.Output, "1 3\n") || !strings.Contains(r.Output, "200 1.5\n") {
		t.Fatalf("output %q", r.Output)
	}
}

func TestGoroutineRewriteKeepsLineNumbers(t *testing.T) {
	src := "package main\n\nfunc main() {\n\tgo func() {}()\n\tundefinedThing()\n}\n"
	r := Execute(src, nil)
	if r.ErrorLine != 5 {
		t.Fatalf("got %+v", r)
	}
}

func TestOutputLimit(t *testing.T) {
	r := Execute(prog(`	for { fmt.Println("xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx") }`), nil)
	if r.Status != "output-limit" || len(r.Output) > MaxOutput+200 {
		t.Fatalf("status %s len %d", r.Status, len(r.Output))
	}
}

func TestHostPackagesBlocked(t *testing.T) {
	for _, imp := range []string{"os/exec", "os/signal", "syscall", "unsafe", "runtime/debug"} {
		r := Execute("package main\nimport _ \""+imp+"\"\nfunc main() {}\n", nil)
		if r.Status != "error" {
			t.Errorf("%s: got %+v", imp, r)
		}
	}
	if r := Execute("package main\nimport (\"fmt\";\"net/url\")\nfunc main() { u, _ := url.Parse(\"https://a.b/c\"); fmt.Println(u.Host) }\n", nil); r.Output != "a.b\n" {
		t.Errorf("net/url: %+v", r)
	}
}

func TestLocalImportNotReadFromDisk(t *testing.T) {
	r := Execute("package main\nimport \"github.com/x/y\"\nfunc main() { y.Z() }\n", nil)
	if r.Status != "error" {
		t.Fatalf("got %+v", r)
	}
}

func TestStdinIsEmpty(t *testing.T) {
	r := Execute(prog(`	var s string
	n, err := fmt.Scan(&s)
	fmt.Println(n, err)`), nil)
	if r.Output != "0 EOF\n" {
		t.Fatalf("got %q", r.Output)
	}
}

type collect struct {
	mu    sync.Mutex
	b     strings.Builder
	n     int
	waits []bool
	urls  []string
}

func (c *collect) Write(s string) { c.mu.Lock(); c.b.WriteString(s); c.n++; c.mu.Unlock() }

func (c *collect) InputWaiting(w bool) {
	c.mu.Lock()
	c.waits = append(c.waits, w)
	c.mu.Unlock()
}

func (c *collect) Listening(url string) {
	c.mu.Lock()
	c.urls = append(c.urls, url)
	c.mu.Unlock()
}

func TestStreamingSink(t *testing.T) {
	c := &collect{}
	src := "package main\nimport (\"fmt\";\"time\")\nfunc main() { for i := 0; i < 3; i++ { fmt.Println(\"tick\", i, \"あ\"); time.Sleep(80*time.Millisecond) } }\n"
	r := Execute(src, c)
	if r.Status != "ok" || c.b.String() != r.Output {
		t.Fatalf("sink %q result %q", c.b.String(), r.Output)
	}
	if c.n < 2 {
		t.Errorf("expected incremental writes, got %d", c.n)
	}
}

func TestTypicalBeginnerPrograms(t *testing.T) {
	cases := map[string]string{
		"struct-method": `package main
import "fmt"
type P struct{ X, Y int }
func (p P) Sum() int { return p.X + p.Y }
func (p *P) Scale(k int) { p.X *= k; p.Y *= k }
func main() { p := P{1, 2}; p.Scale(2); fmt.Println(p.Sum(), p) }`,
		"interface": `package main
import ("fmt"; "math")
type Shape interface{ Area() float64 }
type C struct{ R float64 }
func (c C) Area() float64 { return math.Pi * c.R * c.R }
func main() { var s Shape = C{1}; fmt.Printf("%.2f\n", s.Area()) }`,
		"map-slice-sort": `package main
import ("fmt"; "sort"; "strings")
func main() { m := map[string]int{"b": 2, "a": 1}; ks := []string{}; for k := range m { ks = append(ks, k) }; sort.Strings(ks); fmt.Println(strings.Join(ks, ","), len(m)) }`,
		"channels-select": `package main
import ("fmt"; "time")
func main() { c := make(chan int); go func() { for i := 0; i < 3; i++ { c <- i }; close(c) }(); for v := range c { fmt.Print(v) }; select { case <-time.After(10*time.Millisecond): fmt.Println(" done") } }`,
		"errors": `package main
import ("errors"; "fmt"; "strconv")
func main() { _, err := strconv.Atoi("x"); fmt.Println(err != nil, errors.New("e")) }`,
		"generics-1": `package main
import "fmt"
func Sum[T int | float64](xs []T) T { var s T; for _, x := range xs { s += x }; return s }
func main() { fmt.Println(Sum([]int{1, 2, 3}), Sum([]float64{1.5, 2})) }`,
		"closure-defer-recover": `package main
import "fmt"
func safe() (err error) { defer func() { if r := recover(); r != nil { err = fmt.Errorf("recovered: %v", r) } }(); panic("boom") }
func main() { f := func() func() int { n := 0; return func() int { n++; return n } }(); f(); fmt.Println(f(), safe()) }`,
		"range-int": `package main
import "fmt"
func main() { for i := range 3 { fmt.Print(i) }; fmt.Println() }`,
	}
	want := map[string]string{
		"struct-method": "6 {2 4}\n", "interface": "3.14\n", "map-slice-sort": "a,b 2\n",
		"channels-select": "012 done\n", "errors": "true e\n", "generics-1": "6 3.5\n",
		"closure-defer-recover": "2 recovered: boom\n", "range-int": "012\n",
	}
	for name, src := range cases {
		t.Run(name, func(t *testing.T) {
			r := Execute(src+"\n", nil)
			if r.Output != want[name] {
				t.Fatalf("got %q (%s), want %q", r.Output, r.Status, want[name])
			}
		})
	}
}

func TestFormat(t *testing.T) {
	got := Format("package main\nimport \"fmt\"\nfunc main(){fmt.Println( 1 )}")
	want := "package main\n\nimport \"fmt\"\n\nfunc main() { fmt.Println(1) }\n"
	if got != want {
		t.Fatalf("got %q", got)
	}
	bad := "package main\nfunc main( {"
	if Format(bad) != bad {
		t.Fatal("bad code changed")
	}
}

func TestCheck(t *testing.T) {
	var d []diagnostic
	json.Unmarshal([]byte(Check(prog(`	fmt.Println("ok")`))), &d)
	if len(d) != 0 {
		t.Fatalf("got %v", d)
	}
	json.Unmarshal([]byte(Check("package main\n\nfunc main() {\n\tfmt.Println(\n}\n")), &d)
	if len(d) == 0 || d[0].Line != 5 {
		t.Fatalf("syntax: got %v", d)
	}
	json.Unmarshal([]byte(Check("package main\n\nfunc main() {\n\tvar x int = \"s\"\n\t_ = x\n}\n")), &d)
	if len(d) == 0 || d[0].Line != 4 {
		t.Fatalf("type: got %v", d)
	}
	// Check must not run the program.
	start := time.Now()
	Check("package main\nfunc main() { for {} }\n")
	if time.Since(start) > time.Second {
		t.Fatal("check ran the program")
	}
}

func TestComplete(t *testing.T) {
	get := func(code, prefix string) []completion {
		var cs []completion
		if err := json.Unmarshal([]byte(Complete(code, prefix)), &cs); err != nil {
			t.Fatal(err)
		}
		return cs
	}
	labels := func(cs []completion) string {
		var s []string
		for _, c := range cs {
			s = append(s, c.Label)
		}
		return strings.Join(s, ",")
	}
	cs := get("", "\tfmt.Pri")
	if l := labels(cs); !strings.Contains(l, "Println") || !strings.Contains(l, "Printf") {
		t.Fatalf("fmt.Pri: %s", l)
	}
	if cs[0].Kind != KindFunc || !strings.HasPrefix(cs[0].Detail, "(") {
		t.Errorf("first: %+v", cs[0])
	}
	if l := labels(get("", "strings.Builder")); !strings.Contains(l, "Builder") {
		t.Errorf("type: %s", l)
	}
	if l := labels(get("package main\nimport str \"strings\"\n", "x := str.ToU")); l != "ToUpper,ToUpperSpecial" {
		t.Errorf("alias: %s", l)
	}
	if l := labels(get("package main\nfunc helperFunc() {}\n", "  hel")); !strings.HasPrefix(l, "helperFunc") {
		t.Errorf("local: %s", l)
	}
	if l := labels(get("", "fu")); !strings.Contains(l, "func") {
		t.Errorf("keyword: %s", l)
	}
	if l := labels(get("", "str")); !strings.Contains(l, "strings") || !strings.Contains(l, "strconv") {
		t.Errorf("package: %s", l)
	}
	if l := labels(get("", "sysc")); strings.Contains(l, "syscall") {
		t.Errorf("blocked package suggested: %s", l)
	}
	if len(get("", "")) != 0 {
		t.Error("empty prefix should give nothing")
	}
}

var raceEnabled bool

func TestInfiniteRecursionDoesNotCrash(t *testing.T) {
	r := Execute("package main\n\nfunc f(n int) int { return f(n+1) + 1 }\n\nfunc main() {\n\tprintln(f(0))\n}\n", nil)
	if r.Status != "panic" || !strings.Contains(r.Output, "stack overflow") {
		t.Fatalf("got %+v", r)
	}
	// Deep but finite recursion still works, and the counter is reset.
	depth := 50000
	if raceEnabled {
		depth = 5000 // race-instrumented frames are much larger
	}
	r = Execute(fmt.Sprintf("package main\nimport \"fmt\"\nfunc f(n int) int { if n == 0 { return 0 }; return f(n-1) + 1 }\nfunc main() { fmt.Println(f(%d)) }\n", depth), nil)
	if r.Output != fmt.Sprintf("%d\n", depth) {
		t.Fatalf("got %+v", r)
	}
	// Many goroutines are not mistaken for deep recursion. (Skipped with
	// -race: instrumented stacks are much larger, and yaegi itself has a data
	// race in closures started as goroutines.)
	if raceEnabled {
		return
	}
	r = Execute("package main\nimport (\"fmt\";\"sync\")\nfunc main() { var wg sync.WaitGroup; var mu sync.Mutex; n := 0; for i := 0; i < 10000; i++ { wg.Add(1); go func() { defer wg.Done(); mu.Lock(); n++; mu.Unlock() }() }; wg.Wait(); fmt.Println(n) }\n", nil)
	if r.Output != "10000\n" {
		t.Fatalf("goroutines: %+v", r)
	}
}

func TestMinMaxBuiltins(t *testing.T) {
	src := `package main

import "fmt"

func main() {
	a, b := 3, 7
	fmt.Println(max(a, b), min(a, b), max(1, 2, 3))
	fmt.Println(max(2, 3.5), min(-1, 0.5))
	fmt.Println(max("apple", "banana"))
	type Score int
	fmt.Println(min(Score(10), Score(4)))
	max := 0 // shadowing as a variable still works
	for _, n := range []int{4, 9, 2} {
		if n > max {
			max = n
		}
	}
	fmt.Println(max)
}
`
	want := "7 3 3\n3.5 -1\nbanana\n4\n9\n"
	if got := Run(src); got != want {
		t.Fatalf("got %q", got)
	}
	var d []diagnostic
	json.Unmarshal([]byte(Check(src)), &d)
	if len(d) != 0 {
		t.Fatalf("check: %v", d)
	}
	// A user-defined max is left alone.
	own := "package main\nimport \"fmt\"\nfunc max(a, b int) int { return 42 }\nfunc main() { fmt.Println(max(1, 2)) }\n"
	if got := Run(own); got != "42\n" {
		t.Fatalf("own max: %q", got)
	}
}

func TestStringerWithNumericVerbs(t *testing.T) {
	src := `package main

import "fmt"

type Version byte

func (v Version) String() string { return fmt.Sprintf("VERSION_%d", v) }

type Celsius float64

func (c Celsius) String() string { return fmt.Sprintf("%.1f°C", float64(c)) }

func main() {
	v := Version(4)
	fmt.Println(v, v.String())
	fmt.Printf("%d %v %s %q|%5s|\n", v, v, v, v, v)
	fmt.Println(Celsius(21.5))
}
`
	want := "VERSION_4 VERSION_4\n4 VERSION_4 VERSION_4 \"VERSION_4\"|VERSION_4|\n21.5°C\n"
	if got := Run(src); got != want {
		t.Fatalf("got  %q\nwant %q", got, want)
	}
}

func TestVirtualIterPackage(t *testing.T) {
	src := `package main

import (
	"fmt"
	"iter"
)

func Count(n int) iter.Seq[int] {
	return func(yield func(int) bool) {
		for i := 0; i < n; i++ {
			if !yield(i) {
				return
			}
		}
	}
}

func main() {
	Count(3)(func(v int) bool { fmt.Print(v); return true })
	fmt.Println()
	// yaegi cannot infer type arguments across packages: iter.Pull[int].
	next, stop := iter.Pull[int](Count(5))
	a, _ := next()
	b, _ := next()
	stop()
	_, ok := next()
	fmt.Println(a, b, ok)
}
`
	if got := Run(src); got != "012\n0 1 false\n" {
		t.Fatalf("got %q", got)
	}
	var missing []string
	json.Unmarshal([]byte(MissingImports(src)), &missing)
	if len(missing) != 0 {
		t.Fatalf("iter reported missing: %v", missing)
	}
}

func TestGenericStdlib(t *testing.T) {
	src := `package main

import (
	"cmp"
	"fmt"
	"maps"
	"slices"
	"strings"
)

type Person struct {
	Name string
	Age  int
}

func main() {
	nums := []int{5, 2, 8, 2, 1}
	slices.Sort(nums)
	fmt.Println(nums, slices.Contains(nums, 8), slices.Index(nums, 8), slices.Max(nums))
	nums = slices.Compact(nums)
	fmt.Println(nums, len(nums))

	people := []Person{{"Bob", 30}, {"Alice", 25}, {"Carol", 35}}
	slices.SortFunc(people, func(a, b Person) int { return cmp.Compare(a.Age, b.Age) })
	fmt.Println(people[0].Name, people[2].Name)

	ages := map[string]int{"bob": 30, "alice": 25}
	fmt.Println(slices.Sorted(maps.Keys(ages)))
	fmt.Println(cmp.Or("", "default"), strings.Join(slices.Collect(maps.Keys(map[string]bool{"x": true})), ","))

	m := map[string]int{"a": 1}
	clear(m)
	s := []int{1, 2}
	clear(s)
	fmt.Println(len(m), s)
}
`
	want := "[1 2 2 5 8] true 4 8\n[1 2 5 8] 4\nAlice Carol\n[alice bob]\ndefault x\n0 [0 0]\n"
	if got := Run(src); got != want {
		t.Fatalf("got  %q\nwant %q", got, want)
	}
}

func TestRangeOverFunc(t *testing.T) {
	src := `package main

import (
	"fmt"
	"iter"
	"maps"
	"slices"
)

func Fib() iter.Seq[int] {
	return func(yield func(int) bool) {
		a, b := 0, 1
		for {
			if !yield(a) {
				return
			}
			a, b = b, a+b
		}
	}
}

func Enum(xs []string) iter.Seq2[int, string] {
	return func(yield func(int, string) bool) {
		for i, x := range xs {
			if !yield(i, x) {
				return
			}
		}
	}
}

func firstOver(limit int) (int, bool) {
	for v := range Fib() {
		if v > limit {
			return v, true
		}
	}
	return 0, false
}

func sum(seq iter.Seq[int]) (total int) {
	for v := range seq {
		if v%2 == 0 {
			continue
		}
		total += v
		if total > 100 {
			break
		}
	}
	return
}

func main() {
	for v := range Fib() { // infinite iterator: must stay lazy
		if v > 50 {
			break
		}
		fmt.Print(v, " ")
	}
	fmt.Println()
	fmt.Println(firstOver(1000))
	for i, s := range Enum([]string{"a", "b"}) {
		for j := range Enum([]string{"x", "y"}) {
			if j == 1 {
				continue
			}
			fmt.Print(i, s, j, " ")
		}
	}
	fmt.Println()
	fmt.Println(sum(Fib()))
	m := map[string]int{"b": 2, "a": 1}
	n := 0
	for k := range maps.Keys(m) {
		n += len(k)
	}
	for _, v := range slices.All([]int{10, 20}) {
		n += v
	}
	fmt.Println(n)
	var last int
	for last = range Fib() {
		if last > 10 {
			break
		}
	}
	fmt.Println(last)
}
`
	want := "0 1 1 2 3 5 8 13 21 34 \n1597 true\n0a0 1b0 \n188\n32\n13\n" // checked with the real Go toolchain
	r := Execute(src, nil)
	if r.Output != want {
		t.Fatalf("got  %q\nwant %q", r.Output, want)
	}
	var d []diagnostic
	json.Unmarshal([]byte(Check(src)), &d)
	if len(d) != 0 {
		t.Fatalf("check: %v", d)
	}
}

// TestNetworkWorks runs a real HTTP exchange over the loopback interface:
// programs may use the network (they run on the device, not on a server).
func TestNetworkWorks(t *testing.T) {
	src := `package main

import (
	"fmt"
	"io"
	"net"
	"net/http"
)

func main() {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		fmt.Println(err)
		return
	}
	srv := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprintf(w, "hello %s", r.URL.Query().Get("name"))
	})}
	go srv.Serve(ln)
	res, err := http.Get("http://" + ln.Addr().String() + "/?name=gopher")
	if err != nil {
		fmt.Println(err)
		return
	}
	body, _ := io.ReadAll(res.Body)
	res.Body.Close()
	fmt.Println(res.StatusCode, string(body))
	srv.Close()
}
`
	if got := Run(src); got != "200 hello gopher\n" {
		t.Fatalf("got %q", got)
	}
}
