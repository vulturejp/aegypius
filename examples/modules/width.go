// Convert between half-width and full-width characters (golang.org/x/text/width)
package main

import (
	"fmt"

	"golang.org/x/text/width"
)

func main() {
	fmt.Println(width.Widen.String("Go 1.22"))
	fmt.Println(width.Narrow.String("ＡＢＣ１２３"))
	fmt.Println(width.LookupRune('ア').Kind())
}

// Output:
// Ｇｏ　１．２２
// ABC123
// EastAsianWide
