// Colored terminal output (github.com/fatih/color)
// Depends on golang.org/x/sys/unix (syscall), which this app does not allow,
// so it is expected not to work.
package main

import "github.com/fatih/color"

func main() {
	color.Red("red text")
}

// Expect: error
