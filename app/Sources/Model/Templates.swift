import Foundation

/// Starter programs offered when creating a file.
struct Templates {
    let title: String
    let fileName: String
    let code: String

    static let all: [Templates] = [hello, empty, loops, structs, goroutines, packages, database]

    static let empty = Templates(title: String(localized: "空のプログラム"), fileName: "main", code: """
    package main

    func main() {
    \t
    }

    """)

    static let hello = Templates(title: String(localized: "Hello, World"), fileName: "hello", code: """
    package main

    import "fmt"

    func main() {
    \tfmt.Println("Hello, 世界")
    }

    """)

    static let loops = Templates(title: String(localized: "ループとスライス"), fileName: "loops", code: """
    package main

    import "fmt"

    func main() {
    \tnums := []int{3, 1, 4, 1, 5, 9, 2, 6}
    \tsum := 0
    \tfor i, n := range nums {
    \t\tfmt.Printf("%d: %d\\n", i, n)
    \t\tsum += n
    \t}
    \tfmt.Println("\(String(localized: "合計:"))", sum)
    }

    """)

    static let structs = Templates(title: String(localized: "構造体とメソッド"), fileName: "shapes", code: """
    package main

    import (
    \t"fmt"
    \t"math"
    )

    type Shape interface {
    \tArea() float64
    }

    type Circle struct{ R float64 }

    type Rect struct{ W, H float64 }

    func (c Circle) Area() float64 { return math.Pi * c.R * c.R }

    func (r Rect) Area() float64 { return r.W * r.H }

    func main() {
    \tshapes := []Shape{Circle{R: 1}, Rect{W: 2, H: 3}}
    \tfor _, s := range shapes {
    \t\tfmt.Printf("%T: %.2f\\n", s, s.Area())
    \t}
    }

    """)

    static let goroutines = Templates(title: String(localized: "ゴルーチンとチャネル"), fileName: "channels", code: """
    package main

    import (
    \t"fmt"
    \t"time"
    )

    func worker(id int, jobs <-chan int, results chan<- string) {
    \tfor j := range jobs {
    \t\ttime.Sleep(100 * time.Millisecond)
    \t\tresults <- fmt.Sprintf("worker %d: job %d", id, j)
    \t}
    }

    func main() {
    \tjobs := make(chan int, 5)
    \tresults := make(chan string, 5)
    \tfor w := 1; w <= 3; w++ {
    \t\tgo worker(w, jobs, results)
    \t}
    \tfor j := 1; j <= 5; j++ {
    \t\tjobs <- j
    \t}
    \tclose(jobs)
    \tfor i := 0; i < 5; i++ {
    \t\tfmt.Println(<-results)
    \t}
    }

    """)

    static let packages = Templates(title: String(localized: "外部パッケージ（UUID）"), fileName: "uuid", code: """
    package main

    // \(String(localized: "github.com/google/uuid は外部パッケージです。"))
    // \(String(localized: "画面下の「ダウンロード」を押すと取得できます（通信するのはこのときだけです）。"))

    import (
    \t"fmt"

    \t"github.com/google/uuid"
    )

    func main() {
    \tid := uuid.New()
    \tfmt.Println("UUID:", id.String())
    \tfmt.Println("version:", id.Version().String())
    }

    """)

    static let database = Templates(title: String(localized: "SQLite データベース"), fileName: "database", code: """
    package main

    import (
    \t"database/sql"
    \t"fmt"
    \t"time"
    )

    // \(String(localized: "SQLite はアプリに組み込まれています。ドライバの import は不要です。"))
    func main() {
    \t// \(String(localized: "作業ディレクトリに memo.db を作ります（\":memory:\" ならメモリ上）。"))
    \tdb, err := sql.Open("sqlite", "memo.db")
    \tif err != nil {
    \t\tpanic(err)
    \t}
    \tdefer db.Close()

    \t_, err = db.Exec(`CREATE TABLE IF NOT EXISTS memos (
    \t\tid      INTEGER PRIMARY KEY,
    \t\tbody    TEXT NOT NULL,
    \t\tcreated TEXT NOT NULL
    \t)`)
    \tif err != nil {
    \t\tpanic(err)
    \t}

    \t// \(String(localized: "実行するたびに 1 件増えます（? の値は後ろの引数で渡します）。"))
    \tnow := time.Now().Format("2006-01-02 15:04:05")
    \tif _, err := db.Exec("INSERT INTO memos (body, created) VALUES (?, ?)", "Hello, SQLite", now); err != nil {
    \t\tpanic(err)
    \t}

    \trows, err := db.Query("SELECT id, body, created FROM memos ORDER BY id")
    \tif err != nil {
    \t\tpanic(err)
    \t}
    \tdefer rows.Close()
    \tfor rows.Next() {
    \t\tvar id int
    \t\tvar body, created string
    \t\tif err := rows.Scan(&id, &body, &created); err != nil {
    \t\t\tpanic(err)
    \t\t}
    \t\tfmt.Printf("%d  %s  %s\\n", id, created, body)
    \t}
    }

    """)
}
