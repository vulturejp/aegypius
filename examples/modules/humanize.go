// Human-readable numbers and sizes (github.com/dustin/go-humanize)
package main

import (
	"fmt"

	"github.com/dustin/go-humanize"
)

func main() {
	fmt.Println(humanize.Bytes(82854982))
	fmt.Println(humanize.Comma(1234567890))
	fmt.Println(humanize.Ordinal(23))
	fmt.Println(humanize.SI(0.00000000223, "M"))
}

// Output:
// 83 MB
// 1,234,567,890
// 23rd
// 2.23 nM
