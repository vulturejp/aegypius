// Decimal arithmetic without floating-point error (github.com/shopspring/decimal)
package main

import (
	"fmt"

	"github.com/shopspring/decimal"
)

func main() {
	x, y := 0.1, 0.2
	fmt.Println("float64:", x+y)

	a := decimal.RequireFromString("0.1")
	b := decimal.RequireFromString("0.2")
	fmt.Println("decimal:", a.Add(b))

	price := decimal.NewFromInt(1980)
	tax := price.Mul(decimal.RequireFromString("0.1")).Round(0)
	fmt.Println("tax-included:", price.Add(tax))
}

// Output:
// float64: 0.30000000000000004
// decimal: 0.3
// tax-included: 2178
