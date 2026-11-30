// Generic slice utilities (github.com/samber/lo)
package main

import (
	"fmt"

	"github.com/samber/lo"
)

func main() {
	nums := []int{1, 2, 2, 3, 4, 4, 5}
	fmt.Println(lo.Uniq(nums))
	fmt.Println(lo.Filter(nums, func(n int, _ int) bool { return n%2 == 0 }))
	fmt.Println(lo.Map(nums, func(n int, _ int) string { return fmt.Sprint(n * 10) }))
}



// Output:
// [1 2 3 4 5]
// [2 2 4 4]
// [10 20 20 30 40 40 50]
